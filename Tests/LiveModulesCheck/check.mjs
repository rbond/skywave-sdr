// Authenticated local account relay, synthetic signals only. Never connects
// to the operator's running app, account database, station or network.
import { strict as assert } from "node:assert";
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { mkdtemp, mkdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = await mkdtemp(join(tmpdir(), "skywave-live-modules-"));
const relay = join(process.env.SKYWAVE_LIVE_ROOT || "../skywave_live", ".build/phase11/native-relay");
const username = "operator", password = "Aa1!" + randomUUID();
const env = {
  ...process.env, SKYWAVE_PUBLISH_TOKEN: randomUUID(),
  SKYWAVE_ADMIN_USER: username, SKYWAVE_ADMIN_PASSWORD: password,
};
let child;
try {
  await mkdir(join(root, "Library", "Preferences"), { recursive: true });
  child = spawn(relay, ["-port", "0", "-publisher", "-accounts", join(root, "accounts.sqlite")], { env });
  const [message] = await once(child.stderr, "data", { signal: AbortSignal.timeout(5000) });
  const port = /http:\/\/127\.0\.0\.1:(\d+)\/live/.exec(String(message))?.[1];
  assert(port, "Local relay did not start");
  const base = "http://127.0.0.1:" + port;
  const login = await fetch(base + "/api/login", {
    method: "POST",
    headers: { Origin: base, "Content-Type": "application/json", "X-Skywave-Request": "1" },
    body: JSON.stringify({ username, password }),
  });
  assert(login.ok, "Disposable account unavailable");
  const cookie = login.headers.get("set-cookie").split(";")[0];
  const sender = spawn(".build/skywave-live/phase11/check", [], {
    env: {
      ...env, HOME: root, CFFIXED_USER_HOME: root, TMPDIR: root + "/",
      SKYWAVE_TEST_LOG_DIRECTORY: root, SKYWAVE_CHECK_PORT: port,
    },
    stdio: "inherit",
    timeout: 25000,
  });
  assert.equal((await once(sender, "exit"))[0], 0);
  async function get(path) {
    const response = await fetch(base + "/api/" + path, { headers: { cookie } });
    assert(response.ok, path);
    return response;
  }
  const files = (await (await get("recordings")).json()).recordings;
  assert.equal(files.length, 2);
  for (const file of files) {
    const content = Buffer.from(await (await get("recordings/" + file.id)).arrayBuffer());
    assert.equal(content.length, file.kind === "clips" ? 204 : 4800);
    assert.equal(content.includes("PRIVATE!"), false);
  }
  for (const [module, count] of Object.entries({ aircraft: 2, aprs: 1, digital: 3, calendar: 1, discoveries: 1 })) {
    const result = await (await get("modules/" + module)).json();
    assert.equal(result.snapshots.length, 1);
    const [snapshot] = result.snapshots;
    assert.equal(snapshot.receiver, "rsp");
    assert.equal(snapshot.items.length, count);
    assert(!JSON.stringify(result).includes("PRIVATE!"));
    if (module === "discoveries") {
      assert.equal(snapshot.items[0].calendarHz, 6099900);
      assert.equal(snapshot.items[0].frequency, 6100000);
      assert.equal(snapshot.items[0].clipId, files.find((f) => f.kind === "clips").id);
      assert.equal(snapshot.items[0].iqId, files.find((f) => f.kind === "iq").id);
    }
  }
  console.log("PASS authenticated account reads both file formats, five modules and linked captures without private metadata");
} finally {
  if (child?.exitCode === null) {
    const stopped = once(child, "exit");
    child.kill();
    await stopped;
  }
  await rm(root, { recursive: true, force: true });
}
