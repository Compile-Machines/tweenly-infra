import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { createPower } from "../src/worker.js";

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const PASSWORD = "a-long-power-password";

/** A pretend AWS, website, storage and clock. */
let now, server, site, shown, store, calls, power;
beforeEach(() => {
  now = Date.parse("2027-01-10T02:00:00Z"); // 10:00 in Manila
  server = { state: "stopped", startedAt: 0 };
  site = { up: true, running: 0, uploads: 0, idleSeconds: 0 };
  shown = { plans: { pro: { maxFactor: 8 } } };
  store = new Map();
  calls = [];
  const env = {
    AWS_REGION: "ap-southeast-2", INSTANCE_ID: "i-1", AWS_ACCESS_KEY_ID: "id", AWS_SECRET_ACCESS_KEY: "secret",
    API_URL: "https://api.test", POWER_KEY: "power-key", POWER_PASSWORD: PASSWORD,
    POWER: { get: async (key) => JSON.parse(store.get(key) ?? "null"), put: async (key, value) => void store.set(key, value) },
  };
  const fetcher = async (url, options = {}) => {
    if (url.startsWith("https://api.test")) {
      if (server.state !== "running" || !site.up) throw new Error("no answer");
      if (url.endsWith("/health")) return new Response("{}");
      if (url.endsWith("/api/site")) return shown ? Response.json(shown) : new Response("{}", { status: 404 });
      assert.equal(options.headers["x-power-key"], "power-key");
      return Response.json(site);
    }
    const action = new URLSearchParams(options.body).get("Action");
    if (action !== "DescribeInstances") calls.push(action);
    if (action === "StartInstances") server = { state: "running", startedAt: now };
    if (action === "StopInstances") server = { ...server, state: "stopped" };
    return new Response(`<r><instanceState><code>16</code><name>${server.state}</name></instanceState><launchTime>${new Date(server.startedAt).toISOString()}</launchTime></r>`);
  };
  power = createPower(env, { fetcher, clock: () => now });
});

const get = async (path) => (await power.handle(new Request(`https://power.test${path}`))).json();
const post = async (path, body, password) => {
  const response = await power.handle(new Request(`https://power.test${path}`, { method: "POST", body: JSON.stringify(body ?? {}), headers: password ? { authorization: `Bearer ${password}` } : {} }));
  return { status: response.status, body: await response.json() };
};
const admin = (body) => post("/admin", body, PASSWORD);
/** Lets time pass with a check every 5 minutes. */
const pass = async (minutes, busy = {}) => {
  for (let i = 0; i < minutes; i += 5) {
    now += 5 * MINUTE;
    site.idleSeconds += 300;
    Object.assign(site, busy);
    await power.check();
  }
};

test("anybody can wake it, and it sleeps after 20 quiet minutes", async () => {
  assert.deepEqual(await get("/status"), { state: "asleep" });
  assert.deepEqual((await post("/wake")).body, { state: "waking" });
  assert.deepEqual(await get("/status"), { state: "ready" });
  await pass(15);
  assert.equal(server.state, "running");
  await pass(5);
  assert.equal(server.state, "stopped");
  assert.deepEqual(calls, ["StartInstances", "StopInstances"]);
});

test("waking twice starts it once", async () => {
  await post("/wake");
  assert.deepEqual((await post("/wake")).body, { state: "ready" });
  server.state = "pending";
  assert.deepEqual((await post("/wake")).body, { state: "waking" });
  server.state = "stopping";
  assert.deepEqual((await post("/wake")).body, { state: "stopping" });
  assert.deepEqual(calls, ["StartInstances"]);
});

test("a running video, an upload or a visitor keeps it awake", async () => {
  await post("/wake");
  await pass(60, { running: 1 });
  await pass(60, { running: 0, uploads: 1 });
  await pass(60, { uploads: 0, idleSeconds: 30 });
  assert.equal(server.state, "running");
});

test("today's hours: running videos get 30 minutes more, then nobody can wake it until midnight in Manila", async () => {
  await post("/wake");
  await pass(4 * 60 + 25, { running: 1 });
  assert.equal(server.state, "running");
  await pass(5, { running: 1 });
  assert.equal(server.state, "stopped");
  assert.deepEqual((await post("/wake")).body, { state: "limit", opensAt: "2027-01-10T16:00:00.000Z" });
  now = Date.parse("2027-01-10T16:01:00Z");
  assert.deepEqual((await post("/wake")).body, { state: "waking" });
});

test("one missed answer at the limit doesn't cut off a video", async () => {
  await post("/wake");
  await pass(4 * 60, { running: 1 });
  site.up = false;
  await pass(5);
  site.up = true;
  await pass(5, { running: 1 });
  assert.equal(server.state, "running");
});

test("without a video it stops exactly at the limit, also when it is set to on", async () => {
  await admin({ mode: "on" });
  await pass(3 * 60 + 55);
  assert.equal(server.state, "running");
  await pass(5);
  assert.equal(server.state, "stopped");
  await pass(30);
  assert.equal(server.state, "stopped");
});

test("keeping it awake doesn't go over the limit either", async () => {
  await admin({ hoursPerDay: 1, keepAwakeMinutes: 120 });
  await pass(60);
  assert.equal(server.state, "stopped");
  assert.equal((await admin({ keepAwakeMinutes: 60 })).body.state, "limit");
  assert.equal(server.state, "stopped");
});

test("only the hours since midnight count for the new day", async () => {
  now = Date.parse("2027-01-10T15:00:00Z"); // 23:00
  await post("/wake");
  await pass(120, { running: 1 });
  assert.equal((await admin({})).body.awakeSeconds, 3600);
});

test("missed checks are counted later", async () => {
  await post("/wake");
  now += 2 * HOUR;
  await power.check();
  assert.equal(JSON.parse(store.get("usage")).awakeMs, 2 * HOUR);
});

test("time asleep is not counted", async () => {
  await post("/wake");
  await pass(20);
  await pass(120);
  await post("/wake");
  await pass(10, { idleSeconds: 0 });
  assert.equal((await admin({})).body.awakeSeconds, 30 * 60);
});

test("a site that doesn't answer is stopped after 15 minutes, but not while it is kept awake", async () => {
  await post("/wake");
  site.up = false;
  assert.deepEqual(await get("/status"), { state: "waking" });
  await pass(15);
  assert.equal(server.state, "running");
  await pass(5);
  assert.equal(server.state, "stopped");
  assert.match((await admin({})).body.lastStop.reason, /did not answer/);

  await admin({ keepAwakeMinutes: 60 });
  await pass(55);
  assert.equal(server.state, "running");
});

test("a short problem is forgotten", async () => {
  await post("/wake");
  site.up = false;
  await pass(10);
  site.up = true;
  await pass(5, { idleSeconds: 0 });
  site.up = false;
  await pass(15);
  assert.equal(server.state, "running");
});

test("the public pages get the mode, the hours and the site's last settings, also while it sleeps", async () => {
  assert.deepEqual(await get("/site"), { mode: "auto", hoursPerDay: 4, site: null });
  await post("/wake");
  await pass(5, { idleSeconds: 0 });
  shown = { plans: { pro: { maxFactor: 6 } } };
  await pass(5, { idleSeconds: 0 });
  shown = null; // a broken or older website: what is known stays
  await pass(20);
  assert.equal(server.state, "stopped");
  await admin({ mode: "off", hoursPerDay: 6, keepAwakeMinutes: 0 });
  assert.deepEqual(await get("/site"), { mode: "off", hoursPerDay: 6, site: { plans: { pro: { maxFactor: 6 } } } });
});

test("off beats everything", async () => {
  await post("/wake");
  assert.equal((await admin({ mode: "off" })).body.state, "closed");
  assert.equal(server.state, "stopped");
  assert.deepEqual((await post("/wake")).body, { state: "closed" });
  assert.equal((await admin({ keepAwakeMinutes: 60 })).body.state, "closed");
  server = { state: "running", startedAt: now }; // started by hand in AWS, or a wake that was faster than off
  await power.check();
  assert.equal(server.state, "stopped");
});

test("without its key it leaves the server alone, instead of thinking that the site is broken", async () => {
  const early = createPower({ POWER: { get: () => assert.fail("read") } }, { fetcher: () => assert.fail("asked"), clock: () => now });
  await early.check();
});

test("on starts it and ignores idling", async () => {
  assert.equal((await admin({ mode: "on" })).body.state, "waking");
  await pass(120);
  assert.equal(server.state, "running");
});

test("the settings need the password and good values", async () => {
  assert.equal((await post("/admin", { mode: "off" })).status, 401);
  assert.equal((await post("/admin", { mode: "off" }, "wrong")).status, 401);
  for (const bad of [{ mode: "always" }, { hoursPerDay: 25 }, { hoursPerDay: "4" }, { keepAwakeMinutes: 500 }]) {
    assert.equal((await admin(bad)).status, 400);
  }
  assert.equal(store.has("settings"), false);
});

test("when AWS refuses, visitors get an error and the next check tries again", async () => {
  await post("/wake");
  const works = server;
  const broken = createPower({ AWS_REGION: "x", POWER_KEY: "k", API_URL: "https://api.test", POWER: { get: async () => null } }, { fetcher: async () => new Response("<Code>UnauthorizedOperation</Code>", { status: 403 }), clock: () => now });
  assert.equal((await broken.handle(new Request("https://power.test/status"))).status, 502);
  await assert.rejects(broken.check(), /UnauthorizedOperation/);
  assert.equal(works.state, "running");
});
