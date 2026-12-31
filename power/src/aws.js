// The three EC2 calls the power switch needs, signed by hand (AWS Signature Version 4), so there is nothing to install.

const encoder = new TextEncoder();
const hex = (buffer) => [...new Uint8Array(buffer)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
const sha256 = async (text) => hex(await crypto.subtle.digest("SHA-256", encoder.encode(text)));
const hmac = async (key, text) => {
  const imported = await crypto.subtle.importKey("raw", typeof key === "string" ? encoder.encode(key) : key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return crypto.subtle.sign("HMAC", imported, encoder.encode(text));
};

/** The headers for one signed POST. */
export const sign = async ({ host, region, body, accessKeyId, secretAccessKey, now }) => {
  const time = new Date(now).toISOString().replace(/[-:]|\.\d{3}/g, ""); // 20270101T080000Z
  const day = time.slice(0, 8);
  const type = "application/x-www-form-urlencoded; charset=utf-8";
  const names = "content-type;host;x-amz-date";
  const request = ["POST", "/", "", `content-type:${type}`, `host:${host}`, `x-amz-date:${time}`, "", names, await sha256(body)].join("\n");
  const scope = `${day}/${region}/ec2/aws4_request`;
  const text = ["AWS4-HMAC-SHA256", time, scope, await sha256(request)].join("\n");
  let key = `AWS4${secretAccessKey}`;
  for (const part of [day, region, "ec2", "aws4_request"]) key = await hmac(key, part);
  const signature = hex(await hmac(key, text));
  return {
    "content-type": type,
    "x-amz-date": time,
    authorization: `AWS4-HMAC-SHA256 Credential=${accessKeyId}/${scope}, SignedHeaders=${names}, Signature=${signature}`,
  };
};

export const createServer = (env, fetcher, clock) => {
  const host = `ec2.${env.AWS_REGION}.amazonaws.com`;
  const call = async (action) => {
    const body = new URLSearchParams({ Action: action, Version: "2016-11-15", "InstanceId.1": env.INSTANCE_ID }).toString();
    const headers = await sign({ host, region: env.AWS_REGION, body, accessKeyId: env.AWS_ACCESS_KEY_ID, secretAccessKey: env.AWS_SECRET_ACCESS_KEY, now: clock() });
    const response = await fetcher(`https://${host}/`, { method: "POST", headers, body, signal: AbortSignal.timeout(10_000) });
    const xml = await response.text();
    if (!response.ok) throw new Error(`AWS ${action}: ${/<Code>([^<]+)/.exec(xml)?.[1] ?? response.status}`);
    return xml;
  };
  return {
    /** state: pending, running, stopping, stopped (or terminated). startedAt: the last time it was switched on. */
    async look() {
      const xml = await call("DescribeInstances");
      const state = /<instanceState>\s*<code>\d+<\/code>\s*<name>([a-z-]+)<\/name>/.exec(xml)?.[1];
      if (!state) throw new Error("AWS DescribeInstances: the server was not found");
      return { state, startedAt: Date.parse(/<launchTime>([^<]+)/.exec(xml)?.[1] ?? "") || 0 };
    },
    start: () => call("StartInstances"),
    stop: () => call("StopInstances"),
  };
};
