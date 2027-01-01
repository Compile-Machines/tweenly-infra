// The power switch: a Cloudflare Worker, because a sleeping server can't wake itself. See docs/GO_LIVE.md.
//
//   GET  /status   is the server awake?
//   GET  /site     what the public pages say: mode, hours a day, and the last /api/site of the website
//   POST /wake     wake it. Anybody can, until today's hours are used up
//   POST /admin    settings, with the power password: { mode, hoursPerDay, keepAwakeMinutes }, all optional
//   every 5 minutes: stops the server when nobody uses it
//
// "settings" is only written by /admin, and "usage" and "site" only by the check every 5 minutes, so they never
// overwrite each other.

import { createServer } from "./aws.js";
import { countUsage, decide, DEFAULTS, describe, MODES } from "./power.js";

const CORS = {
  "access-control-allow-origin": "*", // no cookies here, only the password in a header
  "access-control-allow-headers": "authorization, content-type",
  "access-control-allow-methods": "GET, POST",
  "access-control-max-age": "86400",
};
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { ...CORS, "content-type": "application/json", "cache-control": "no-store" } });

const digest = async (text) => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
const samePassword = async (given, expected) => {
  const [a, b] = await Promise.all([digest(given), digest(expected)]);
  return a.reduce((difference, byte, i) => difference | (byte ^ b[i]), 0) === 0;
};

export const createPower = (env, { fetcher = (...args) => fetch(...args), clock = Date.now } = {}) => {
  const server = createServer(env, fetcher, clock);
  const readSettings = async () => ({ ...DEFAULTS, ...(await env.POWER.get("settings", "json")) });
  const readUsage = () => env.POWER.get("usage", "json");

  const isHealthy = async () => {
    try {
      return (await fetcher(`${env.API_URL}/api/health`, { signal: AbortSignal.timeout(5_000) })).ok;
    } catch {
      return false;
    }
  };
  const readActivity = async () => {
    try {
      const response = await fetcher(`${env.API_URL}/api/power/activity`, { headers: { "x-power-key": env.POWER_KEY }, signal: AbortSignal.timeout(15_000) });
      if (!response.ok) {
        console.warn(`the site answered ${response.status} about its activity`);
        return null;
      }
      const { running, uploads, idleSeconds } = await response.json();
      return [running, uploads, idleSeconds].every(Number.isFinite) ? { running, uploads, idleSeconds } : null;
    } catch {
      return null;
    }
  };

  /** Remembers the limits and the price, so the public pages can show them while the server sleeps. */
  const rememberSite = async () => {
    try {
      const response = await fetcher(`${env.API_URL}/api/site`, { signal: AbortSignal.timeout(5_000) });
      if (!response.ok) return; // an older version of the website doesn't have it
      const site = await response.json();
      const before = await env.POWER.get("site", "json");
      if (site?.plans && JSON.stringify(site) !== JSON.stringify(before)) await env.POWER.put("site", JSON.stringify(site));
    } catch {
      // next time
    }
  };

  const situation = async () => {
    const [settings, usage, now] = [await readSettings(), await readUsage(), clock()];
    const machine = await server.look();
    return { settings, usage, now, server: machine, healthy: machine.state === "running" && (await isHealthy()) };
  };

  /** Starts a sleeping server when that is allowed. */
  const wake = async (current) => {
    const status = describe(current);
    if (status.state !== "asleep") return status;
    await server.start();
    return { state: "waking" };
  };

  const admin = async (request) => {
    if ((env.POWER_PASSWORD ?? "").length < 16) return json(503, { message: "Set POWER_PASSWORD (at least 16 characters) first" });
    const given = /^Bearer (.+)$/.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
    if (!(await samePassword(given, env.POWER_PASSWORD))) return json(401, { message: "Wrong power password" });

    const { mode, hoursPerDay, keepAwakeMinutes } = (await request.json().catch(() => null)) ?? {};
    const isNumber = (value, max) => typeof value === "number" && value >= 0 && value <= max;
    if (mode !== undefined && !MODES.includes(mode)) return json(400, { message: "Mode must be auto, on or off" });
    if (hoursPerDay !== undefined && !isNumber(hoursPerDay, 24)) return json(400, { message: "Hours a day must be from 0 to 24" });
    if (keepAwakeMinutes !== undefined && !isNumber(keepAwakeMinutes, 120)) return json(400, { message: "Keep awake for at most 120 minutes" });

    let current = await situation();
    if (mode !== undefined || hoursPerDay !== undefined || keepAwakeMinutes !== undefined) {
      const { settings, now } = current;
      const next = { mode: mode ?? settings.mode, hoursPerDay: hoursPerDay ?? settings.hoursPerDay, holdUntil: settings.holdUntil };
      if (keepAwakeMinutes !== undefined) next.holdUntil = keepAwakeMinutes ? Math.max(next.holdUntil, now + keepAwakeMinutes * 60_000) : 0;
      await env.POWER.put("settings", JSON.stringify(next));
      current = { ...current, settings: next };
      if (next.mode === "off" && ["running", "pending"].includes(current.server.state)) {
        await server.stop();
        current = { ...current, healthy: false, server: { ...current.server, state: "stopping" } };
      } else if (next.mode !== "off" && (mode === "on" || keepAwakeMinutes) && (await wake(current)).state === "waking" && current.server.state === "stopped") {
        current = { ...current, server: { state: "pending", startedAt: now } };
      }
    }
    return json(200, {
      ...describe(current),
      ...current.settings,
      server: current.server.state,
      awakeSeconds: Math.round(countUsage(current.usage, current.server, current.now).awakeMs / 1000),
      activity: current.healthy ? await readActivity() : null,
      lastStop: (await env.POWER.get("lastStop", "json")) ?? null,
    });
  };

  return {
    async handle(request) {
      const { pathname } = new URL(request.url);
      const route = `${request.method} ${pathname}`;
      if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
      try {
        if (route === "GET /status") return json(200, describe(await situation()));
        if (route === "GET /site") {
          const [{ mode, hoursPerDay }, site] = await Promise.all([readSettings(), env.POWER.get("site", "json")]);
          return json(200, { mode, hoursPerDay, site: site ?? null });
        }
        if (route === "POST /wake") return json(200, await wake(await situation()));
        if (route === "POST /admin") return await admin(request);
        return json(404, { message: "Not found" });
      } catch (error) {
        console.error(error.message);
        return json(502, { message: "The server can't be reached right now. Try again in a minute." });
      }
    },

    /** Every 5 minutes. */
    async check() {
      if (!env.POWER_KEY) return console.log("POWER_KEY is not set: the server is left alone");
      const [settings, before, machine] = [await readSettings(), await readUsage(), await server.look()];
      const activity = machine.state === "running" ? await readActivity() : null;
      const now = clock();
      const { action, reason, usage } = decide({ settings, usage: before, server: machine, activity, now });
      // First stop, then write: when AWS refuses, the next check tries again
      if (action) {
        console.log(`${action}: ${reason}`);
        await (action === "stop" ? server.stop() : server.start());
      }
      if (action === "stop") await env.POWER.put("lastStop", JSON.stringify({ at: new Date(now).toISOString(), reason }));
      // Asleep: nothing to count, and Cloudflare allows 1000 writes a day
      const asleep = machine.state !== "running" && machine.state !== "pending";
      if (!asleep || before?.failingSince) await env.POWER.put("usage", JSON.stringify(usage));
      if (activity && action !== "stop") await rememberSite();
    },
  };
};

export default {
  fetch: (request, env) => createPower(env).handle(request),
  scheduled: (_event, env) => createPower(env).check(),
};
