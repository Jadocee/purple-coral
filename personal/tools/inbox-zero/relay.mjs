/**
 * Inbox Zero's two links to the outside world, both started from inside.
 *
 * Gmail tells Inbox Zero of new mail through Pub/Sub. Upstream has Pub/Sub
 * push each notification to the app's public webhook. Here nothing is
 * public, so this pulls the notifications from a subscription, as the
 * service account the household made for it, posts each to the app's own
 * webhook on the stack's internal network, shaped as a push would be, and
 * acknowledges it once the app has taken it. One the app refuses stays in
 * the subscription and comes back.
 *
 * It also makes the calls upstream's hosted service makes on a timer: the
 * scheduled actions, the renewal of each mailbox's watch, which Gmail ends
 * after seven days, and two daily clean-ups.
 *
 * It keeps its state in STATUS as JSON, and touches PULLED after each pull
 * Google answered, whose age the container's health check reads.
 */
import { sign } from "node:crypto";
import { writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

export const TOKEN_URI = "https://oauth2.googleapis.com/token";
export const PUBSUB = "https://pubsub.googleapis.com/v1";
export const SCOPE = "https://www.googleapis.com/auth/pubsub";
const MINUTE = 60_000;
const HOUR = 60 * MINUTE;

/** The scheduled calls: each path, how often, and how long after start the first. */
export const JOBS = [
  { path: "/api/cron/scheduled-actions", every: 5 * MINUTE, first: MINUTE },
  { path: "/api/watch/all", every: 6 * HOUR, first: 2 * MINUTE },
  { path: "/api/cron/draft-cleanup", every: 24 * HOUR, first: 30 * MINUTE },
  { path: "/api/cron/reasoning-retention", every: 24 * HOUR, first: 40 * MINUTE },
];

/**
 * The service account's key, from its JSON file base64-encoded as .env holds
 * it. Refuses anything but a service account's key whose token endpoint is
 * Google's: the signed assertion goes there.
 * @param {string} b64
 */
export function parseKey(b64) {
  let key;
  try {
    key = JSON.parse(Buffer.from(b64 ?? "", "base64").toString("utf8"));
  } catch {
    throw new Error("PUBSUB_KEY is not a base64-encoded JSON key");
  }
  if (key?.type !== "service_account") throw new Error("PUBSUB_KEY is not a service account's key");
  if (typeof key.client_email !== "string" || !key.client_email.includes("@")) {
    throw new Error("PUBSUB_KEY names no client_email");
  }
  if (typeof key.private_key !== "string" || !key.private_key.includes("PRIVATE KEY")) {
    throw new Error("PUBSUB_KEY holds no private_key");
  }
  if ((key.token_uri ?? TOKEN_URI) !== TOKEN_URI) {
    throw new Error(`PUBSUB_KEY's token_uri is ${key.token_uri}, not ${TOKEN_URI}`);
  }
  return { email: key.client_email, privateKey: key.private_key, keyId: key.private_key_id ?? "" };
}

const b64url = (buf) => Buffer.from(buf).toString("base64url");

/**
 * The assertion Google's token endpoint exchanges for an access token.
 * @param {{ email: string, privateKey: string, keyId: string }} key
 * @param {number} now seconds since the epoch
 */
export function assertion(key, now) {
  const header = { alg: "RS256", typ: "JWT", ...(key.keyId ? { kid: key.keyId } : {}) };
  const claims = { iss: key.email, scope: SCOPE, aud: TOKEN_URI, iat: now, exp: now + 3600 };
  const input = `${b64url(JSON.stringify(header))}.${b64url(JSON.stringify(claims))}`;
  return `${input}.${b64url(sign("RSA-SHA256", Buffer.from(input), key.privateKey))}`;
}

/**
 * The body Pub/Sub's push would have posted for one pulled message.
 * @param {{ message?: Record<string, unknown> }} received
 * @param {string} subscription
 */
export function pushBody(received, subscription) {
  const m = received.message ?? {};
  return {
    message: {
      data: m.data ?? "",
      attributes: m.attributes ?? {},
      messageId: m.messageId,
      message_id: m.messageId,
      publishTime: m.publishTime,
      publish_time: m.publishTime,
    },
    subscription,
  };
}

/** A request's signal: its time limit, and the relay's stop where it is given one. */
const within = (ms, stop) => AbortSignal.any([AbortSignal.timeout(ms), ...(stop ? [stop] : [])]);

/** Access tokens for the service account, each kept until a minute before it ends. */
export class Tokens {
  constructor(key, fetchImpl = fetch) {
    this.key = key;
    this.fetch = fetchImpl;
    this.token = "";
    this.until = 0;
  }

  /** @param {AbortSignal} [stop] ends the request for a new one */
  async get(stop) {
    if (this.token && Date.now() < this.until) return this.token;
    const res = await this.fetch(TOKEN_URI, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
        assertion: assertion(this.key, Math.floor(Date.now() / 1000)),
      }),
      signal: within(30_000, stop),
    });
    const body = await res.json().catch(() => ({}));
    if (!res.ok || !body.access_token) {
      throw new Error(`Google refused the service account's assertion: ${res.status} ${body.error ?? ""}`.trim());
    }
    this.token = body.access_token;
    this.until = Date.now() + (Number(body.expires_in ?? 3600) - 60) * 1000;
    return this.token;
  }
}

/**
 * One pull: the messages waiting, each posted to the webhook, those it took
 * acknowledged. Returns how many were delivered and how many refused. Told to
 * stop, it ends the request it waits on and acknowledges what the webhook
 * took. The rest stay in the subscription and come back.
 * @param {{ tokens: Tokens, subscription: string, webhook: string, fetchImpl?: typeof fetch, stop?: AbortSignal }} ctx
 */
export async function pullOnce({ tokens, subscription, webhook, fetchImpl = fetch, stop }) {
  const auth = { authorization: `Bearer ${await tokens.get(stop)}`, "content-type": "application/json" };
  let res;
  try {
    res = await fetchImpl(`${PUBSUB}/${subscription}:pull`, {
      method: "POST",
      headers: auth,
      body: JSON.stringify({ maxMessages: 10 }),
      signal: within(120_000, stop),
    });
  } catch (e) {
    if (e?.name === "TimeoutError") return { delivered: 0, refused: 0, answered: false };
    throw e;
  }
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(`Pub/Sub refused the pull: ${res.status} ${body?.error?.status ?? ""}`.trim());
  const received = body.receivedMessages ?? [];
  const taken = [];
  let refused = 0;
  for (const r of received) {
    if (stop?.aborted) break;
    let status = 0;
    try {
      const posted = await fetchImpl(webhook, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(pushBody(r, subscription)),
        signal: within(60_000, stop),
      });
      status = posted.status;
      await posted.body?.cancel();
    } catch {
      if (stop?.aborted) break;
      status = 0;
    }
    if (status >= 200 && status < 300) taken.push(r.ackId);
    else refused += 1;
    if (status === 403) process.stderr.write("[relay] the webhook refused the verification token\n");
  }
  if (taken.length) {
    const ack = await fetchImpl(`${PUBSUB}/${subscription}:acknowledge`, {
      method: "POST",
      headers: auth,
      body: JSON.stringify({ ackIds: taken }),
      signal: AbortSignal.timeout(30_000),
    });
    if (!ack.ok) throw new Error(`Pub/Sub refused the acknowledgement: ${ack.status}`);
  }
  return { delivered: taken.length, refused, answered: true };
}

/**
 * An error as the log and the state carry it. Node's fetch says only "fetch
 * failed", and keeps what did in the cause's code, such as ENOTFOUND, which
 * holds no address and so no token.
 * @param {Error} e
 */
export function reason(e) {
  return e.cause?.code ? `${e.message} (${e.cause.code})` : e.message;
}

/**
 * One scheduled call, as upstream's cron makes it. Five minutes is as long
 * as Node's fetch waits for an answer to begin, whatever its signal allows.
 * @param {string} app
 * @param {string} path
 * @param {string} secret
 * @param {typeof fetch} fetchImpl
 */
export async function call(app, path, secret, fetchImpl = fetch) {
  const res = await fetchImpl(`${app}${path}`, {
    headers: { authorization: `Bearer ${secret}` },
    signal: AbortSignal.timeout(5 * MINUTE),
  });
  await res.body?.cancel();
  return res.status;
}

const sleep = (ms, signal) => new Promise((resolve) => {
  const t = setTimeout(resolve, ms);
  signal.addEventListener("abort", () => { clearTimeout(t); resolve(); }, { once: true });
});

function log(line) {
  process.stdout.write(`[relay] ${line}\n`);
}

async function main() {
  const env = process.env;
  const app = (env.APP_URL ?? "http://inbox-zero:3000").replace(/\/+$/, "");
  const status = env.STATUS ?? "/tmp/relay.status";
  const pulled = env.PULLED ?? "/tmp/relay.pulled";
  const subscription = env.PUBSUB_SUBSCRIPTION ?? "";
  if (!/^projects\/[^/]+\/subscriptions\/[^/]+$/.test(subscription)) {
    process.stderr.write("[relay] PUBSUB_SUBSCRIPTION must be projects/<project>/subscriptions/<name>\n");
    process.exit(1);
  }
  if (!env.CRON_SECRET || !env.PUBSUB_TOKEN) {
    process.stderr.write("[relay] CRON_SECRET and PUBSUB_TOKEN must be set\n");
    process.exit(1);
  }
  let key;
  try {
    key = parseKey(env.PUBSUB_KEY ?? "");
  } catch (e) {
    process.stderr.write(`[relay] ${e.message}\n`);
    process.exit(1);
  }
  const tokens = new Tokens(key);
  const webhook = `${app}/api/google/webhook?token=${encodeURIComponent(env.PUBSUB_TOKEN)}`;
  const stop = new AbortController();
  for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => stop.abort());

  const started = Date.now();
  const running = new Set();
  const due = new Map(JOBS.map((j) => [j.path, started + j.first]));
  const timer = setInterval(() => {
    for (const job of JOBS) {
      if (Date.now() < due.get(job.path) || running.has(job.path)) continue;
      due.set(job.path, Date.now() + job.every);
      running.add(job.path);
      call(app, job.path, env.CRON_SECRET)
        .then((code) => { if (code !== 200) log(`${job.path} answered ${code}`); })
        .catch((e) => log(`${job.path} failed: ${reason(e)}`))
        .finally(() => running.delete(job.path));
    }
  }, 15_000);

  log(`pulling ${subscription} for ${webhook.split("?")[0]}`);
  const state = { pulledAt: null, delivered: 0, refused: 0, lastError: null };
  const save = () => writeFile(status, JSON.stringify(state)).catch(() => {});
  let backoff = 5_000;
  while (!stop.signal.aborted) {
    try {
      const r = await pullOnce({ tokens, subscription, webhook, stop: stop.signal });
      if (r.answered) {
        state.pulledAt = new Date().toISOString();
        await writeFile(pulled, "").catch(() => {});
      }
      state.delivered += r.delivered;
      state.refused += r.refused;
      state.lastError = r.refused ? `the webhook refused ${r.refused} notification(s)` : null;
      await save();
      if (r.refused) {
        log(state.lastError);
        await sleep(backoff, stop.signal);
        backoff = Math.min(backoff * 2, 5 * MINUTE);
      } else {
        backoff = 5_000;
      }
    } catch (e) {
      if (stop.signal.aborted) break;
      state.lastError = reason(e);
      await save();
      log(state.lastError);
      await sleep(backoff, stop.signal);
      backoff = Math.min(backoff * 2, 5 * MINUTE);
    }
  }
  // The app finishes a scheduled call it has begun, whoever waits for it.
  clearInterval(timer);
  log("stopped");
  process.exit(0);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
