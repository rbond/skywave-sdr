// Exercise the production Swift sender against an isolated Go relay. No
// recorded samples, real radios, user credentials or persistent app state.
import { randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { once } from "node:events";
import assert from "node:assert/strict";
import { setTimeout as sleep } from "node:timers/promises";

const env = { ...process.env, SKYWAVE_PUBLISH_TOKEN: randomUUID() };
const out = ".build/skywave-live";
const legacy = env.SKYWAVE_TEST_LEGACY_RELAY;
const heard = new Set(), hdStreams = new Set();
let relay, sender, viewer, port, restart, audio = 0, rtl = 0, rsp = 0;
let hopped = false, silentAgain = false, cleared = false, resumed = false, stopped = false;
const streams = new Set(), visits = new Set(), monitoringStreams = new Set();
async function launch() {
  relay = spawn(legacy ?? out + "/test-relay", ["-publisher", "-port", port ?? "0"], { env });
  const [line] = await once(relay.stderr, "data", { signal: AbortSignal.timeout(4000) });
  const match = /127\.0\.0\.1:(\d+)\/live/.exec(String(line));
  assert(match, String(line));
  port = match[1];
  viewer = new WebSocket("ws://127.0.0.1:" + port + "/stream?monitor=1&opus=1");
  viewer.onmessage = ({ data }) => {
    const batch = JSON.parse(data);
    assert.equal(batch.source, "publisher");
    for (const f of batch.frames) {
      if (f.type === "disconnect") {
        if (f.receiver === "rsp") cleared = true;
        if (f.receiver === "rtl" && streams.size === 3) stopped = true;
        continue;
      }
      assert.equal(Buffer.from(f.levels, "base64").length, 512);
      if (f.receiver === "rtl") {
        assert.equal(f.monitor, undefined);
        streams.add(f.streamId);
        rtl++;
        if (audio > 0 && !f.audioEnabled) silentAgain = true;
      } else {
        assert.equal(f.audioEnabled ?? false, false);
        rsp++;
        // The first frame is compatible with an older relay. Only a relay
        // advertising monitor support may receive the current visit.
        if (f.sequence === 1) assert.equal(f.monitor, undefined);
        if (f.monitor) {
          assert.deepEqual(f.monitor, {
            v: 1, state: "rotation", reliable: true, dc: "filtered", signalsHz: [f.frequency],
          });
          visits.add(f.frequency);
          monitoringStreams.add(f.streamId);
        }
        if (f.frequency === 11850000 && f.lowerHz === 11750000) hopped = true;
        if (cleared) resumed = true;
      }
    }
    for (const a of batch.audio ?? []) {
      assert.equal(a.receiver, "rtl");
      heard.add(a.mode);
      const broadcast = a.mode === "Broadcast FM" || a.mode === "HD Radio / IBOC";
      if (a.mode === "HD Radio / IBOC") hdStreams.add(a.streamId);
      const bytes = Buffer.from(a.data, "base64");
      if (!legacy && broadcast) {
        assert.equal(a.codec, "opus");
        assert.equal(a.channels, 2);
        assert.equal(a.sampleRate, 48000);
        assert.equal(bytes.length, 2420);
        for (let i = 0; i < bytes.length; i += 242) {
          assert.equal(bytes.readUInt16BE(i), 240);
          assert(bytes[i + 2] & 4);
        }
      } else {
        assert.equal(a.codec, "mulaw");
        assert.equal(a.channels, undefined);
        assert.equal(a.sampleRate, 8000);
        if (a.mode === "GMRS FM") assert(!silentAgain);
        if (!broadcast) assert(bytes.every(x => x === 255));
      }
      audio++;
    }
    if (viewer.readyState === WebSocket.OPEN)
      viewer.send(JSON.stringify({ ack: batch.id, listen: ["rtl", "rsp"] }));
    if (!restart && rtl >= 15) restart = restartRelay();
  };
  await once(viewer, "open", { signal: AbortSignal.timeout(4000) });
}
async function restartRelay() {
  const done = once(relay,"exit");
  relay.kill();
  await done;
  await sleep(400);
  await launch();
}
try {
  await launch();
  sender = spawn(out + "/sender", [], {
    env: { ...env, SKYWAVE_TEST_PORT: port },
    stdio: "inherit",
  });
  const [code] = await once(sender, "exit", { signal: AbortSignal.timeout(20000) });
  assert.equal(code, 0);
  await restart;
  await sleep(200);
  assert(audio > 0 && silentAgain && hopped && cleared && resumed && stopped && streams.size === 3 && rtl >= 22 && rsp >= 22,
    JSON.stringify({audio,silentAgain,hopped,cleared,resumed,stopped,streams: streams.size,rtl,rsp}));
  assert.deepEqual([...heard], ["GMRS FM", "Broadcast FM", "HD Radio / IBOC", "Shortwave AM"]);
  assert.equal(hdStreams.size, 2);
  assert.deepEqual([...visits], legacy ? [] : [9650000, 11850000]);
  if (!legacy) assert(monitoringStreams.size >= 2, "Monitor capability did not renegotiate after reconnect");
  console.log("PASS two receivers, independent audio opt-in/off, tuning, disconnect, session replacement and stop");
  console.log(legacy ? "PASS legacy relay mono fallback" :
    "PASS negotiated monitor visits and stereo Opus, filtered detections, changed axis and capability recovery");
} finally {
  sender?.kill();
  viewer?.close();
  relay?.kill();
}
