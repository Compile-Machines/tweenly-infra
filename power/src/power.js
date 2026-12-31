// The rules: when the server sleeps, who may wake it, and how many hours a day it may be awake.

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const MANILA = 8 * HOUR; // UTC+8 all year

export const IDLE = 20 * MINUTE; // without a video, an upload or somebody using the site
export const NO_ANSWER = 15 * MINUTE; // the site doesn't answer: it probably crashed
export const FINISH = 30 * MINUTE; // extra time for running videos when today's hours are used up
export const DEFAULTS = { mode: "auto", hoursPerDay: 4, holdUntil: 0 };
export const MODES = ["auto", "on", "off"];

const dayStart = (now) => Math.floor((now + MANILA) / (24 * HOUR)) * 24 * HOUR - MANILA;
const isAwake = (server) => server.state === "running" || server.state === "pending";

/**
 * How long the server was awake today (Manila time). `usage` is what the last check wrote down. Time is counted from
 * that check, from when the server started or from midnight, whichever is latest, so a missed check loses nothing.
 */
export const countUsage = (usage, server, now) => {
  const midnight = dayStart(now);
  const known = usage?.day === midnight ? usage : { day: midnight, awakeMs: 0, checkedAt: 0, failingSince: usage?.failingSince ?? 0, limitSince: 0 };
  const from = Math.max(known.checkedAt, server.startedAt, midnight);
  return { ...known, awakeMs: known.awakeMs + (isAwake(server) ? Math.max(0, now - from) : 0), checkedAt: now };
};

const limitReached = (usage, settings) => usage.awakeMs >= settings.hoursPerDay * HOUR;

/**
 * What to do now: "start", "stop" or null.
 * activity: { running, uploads, idleSeconds }, or null when the site doesn't answer.
 */
export const decide = ({ settings, server, activity, usage: before, now }) => {
  const usage = countUsage(before, server, now);
  const done = (action, reason) => ({ action, reason, usage });

  if (!isAwake(server)) {
    usage.failingSince = 0;
    if (settings.mode === "on" && server.state === "stopped" && !limitReached(usage, settings)) return done("start", "it is set to on");
    return done(null, null);
  }
  if (server.state === "pending") return done(null, null);
  if (settings.mode === "off") return done("stop", "it is set to off");

  usage.failingSince = activity ? 0 : usage.failingSince || now;
  // One missed answer must not cut off a video
  const busy = activity ? activity.running > 0 || activity.uploads > 0 : now - usage.failingSince < NO_ANSWER;
  if (limitReached(usage, settings)) {
    usage.limitSince ||= now;
    if (!busy || now - usage.limitSince >= FINISH) return done("stop", "today's hours are used up");
    return done(null, null);
  }
  usage.limitSince = 0;

  if (now < settings.holdUntil) return done(null, null);
  if (!activity) return busy ? done(null, null) : done("stop", "the site did not answer for 15 minutes");
  if (settings.mode === "auto" && !busy && activity.idleSeconds * 1000 >= IDLE) return done("stop", "nobody used it for 20 minutes");
  return done(null, null);
};

/** What visitors see. opensAt is only there when today's hours are used up. */
export const describe = ({ settings, server, healthy, usage: before, now }) => {
  const usage = countUsage(before, server, now);
  if (server.state === "running" && healthy) return { state: "ready" };
  if (settings.mode === "off") return { state: "closed" };
  if (limitReached(usage, settings)) return { state: "limit", opensAt: new Date(usage.day + 24 * HOUR).toISOString() };
  if (isAwake(server)) return { state: "waking" };
  return { state: server.state === "stopping" ? "stopping" : "asleep" };
};
