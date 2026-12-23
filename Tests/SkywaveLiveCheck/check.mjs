// Exercise the production Swift sender against an isolated Go relay. No
// recorded samples, real radios, user credentials or persistent app state.
import { randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { once } from "node:events";
import assert from "node:assert/strict";
import { setTimeout as sleep } from "node:timers/promises";

const env = { ...process.env, SKYWAVE_PUBLISH_TOKEN: randomUUID() };
const out = ".build/skywave-live";
let relay, sender, viewer, port, restart, audio = 0, rtl = 0, rsp = 0;
let hopped = false, silentAgain = false, cleared = false, resumed = false, stopped = false;
const streams = new Set();
async function launch() {
  relay = spawn(out + "/test-relay", ["-publisher", "-port", port ?? "0"], { env });
  const [line] = await once(relay.stderr, "data", { signal: AbortSignal.timeout(4000) });
  const match = /127\.0\.0\.1:(\d+)\/live/.exec(String(line));
  assert(match, String(line));
  port = match[1];
  viewer = new WebSocket("ws://127.0.0.1:" + port + "/stream");
  viewer.onmessage = ({ data }) => {
    const batch = JSON.parse(data);
    assert.equal(batch.source, "publisher");
    for (const f of batch.frames) {
      if (f.type === "disconnect") {
        if (f.receiver === "rsp") cleared = true;
        if (f.receiver === "rtl" && streams.size > 1) stopped = true;
        continue;
      }
      assert.equal(Buffer.from(f.levels, "base64").length, 512);
      if (f.receiver === "rtl") {
        streams.add(f.streamId);
        rtl++;
        if (audio > 0 && !f.audioEnabled) silentAgain = true;
      } else {
        assert.equal(f.audioEnabled ?? false, false);
        rsp++;
        if (f.frequency === 11850000 && f.lowerHz === 11750000) hopped = true;
        if (cleared) resumed = true;
      }
    }
    for (const a of batch.audio ?? []) {
      assert(!silentAgain && a.receiver === "rtl" && a.codec === "mulaw" && a.sampleRate === 8000);
      assert(Buffer.from(a.data, "base64").every(x => x === 255));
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
  assert(audio > 0 && silentAgain && hopped && cleared && resumed && stopped && streams.size === 2 && rtl >= 22 && rsp >= 22,
    JSON.stringify({audio,silentAgain,hopped,cleared,resumed,stopped,streams: streams.size,rtl,rsp}));
  console.log("PASS two receivers, independent audio opt-in/off, tuning, disconnect, session replacement and stop");
} finally {
  sender?.kill();
  viewer?.close();
  relay?.kill();
}
