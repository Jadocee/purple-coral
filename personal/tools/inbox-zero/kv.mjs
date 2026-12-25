/**
 * Inbox Zero's cache, answered from the stack's Valkey.
 *
 * Inbox Zero 2.30.0 reaches Redis only through @upstash/redis 1.38.0, a
 * client that speaks HTTP: one command posted to /, a batch to /pipeline,
 * a transaction to /multi-exec, each a JSON array, with a bearer token. This
 * answers that protocol on the stack's internal network and passes each
 * command to Valkey through the ioredis the image's own worker carries, so
 * no other image is needed. With Upstash-Encoding: base64, the client's
 * default, every string in a reply is base64 and decoded by the client.
 *
 * Blocking, subscribing and connection-state commands would stall or
 * change the one connection every request shares, and administrative ones
 * have no use here: each is refused.
 */
import { createHash, timingSafeEqual } from "node:crypto";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

export const REFUSED = new Set([
  "acl", "auth", "bgrewriteaof", "bgsave", "blmove", "blmpop", "blpop", "brpop", "brpoplpush", "bzmpop",
  "bzpopmax", "bzpopmin", "client", "cluster", "config", "debug", "discard", "exec", "failover", "flushall",
  "flushdb", "hello", "migrate", "module", "monitor", "multi", "psubscribe", "psync", "punsubscribe", "quit",
  "replicaof", "reset", "save", "select", "shutdown", "slaveof", "ssubscribe", "subscribe", "sunsubscribe",
  "swapdb", "sync", "unsubscribe", "unwatch", "wait", "waitaof", "watch",
]);

const LIMIT = 16 * 1024 * 1024;

/**
 * A reply as the client reads it: strings base64 when asked, numbers and
 * nulls as they are, arrays element by element. ioredis turns HGETALL's
 * reply into an object, which goes back to the flat list Valkey sent.
 * @param {unknown} value
 * @param {boolean} base64
 * @returns {unknown}
 */
export function encode(value, base64) {
  if (value === null || value === undefined) return null;
  if (typeof value === "number") return value;
  if (typeof value === "bigint") return Number(value);
  if (Buffer.isBuffer(value)) return base64 ? value.toString("base64") : value.toString("utf8");
  if (typeof value === "string") return base64 ? Buffer.from(value, "utf8").toString("base64") : value;
  if (Array.isArray(value)) return value.map((v) => encode(v, base64));
  if (typeof value === "object" && !(value instanceof Error)) {
    return Object.entries(value).flatMap(([k, v]) => [encode(k, base64), encode(v, base64)]);
  }
  return null;
}

/**
 * The command a body names, its arguments as Valkey takes them, or the
 * reason it is refused.
 * @param {unknown} body
 * @returns {{ command?: string[], error?: string }}
 */
export function command(body) {
  if (!Array.isArray(body) || body.length === 0) return { error: "ERR a command is a non-empty JSON array" };
  const args = [];
  for (const part of body) {
    if (typeof part === "string") args.push(part);
    else if (typeof part === "number" || typeof part === "boolean") args.push(String(part));
    else if (part !== null && typeof part === "object") args.push(JSON.stringify(part));
    else return { error: "ERR a command's arguments are strings, numbers or booleans" };
  }
  const name = args[0].toLowerCase();
  if (REFUSED.has(name)) return { error: `ERR ${name} is not served here` };
  if ((name === "xread" || name === "xreadgroup") && args.some((a) => a.toLowerCase() === "block")) {
    return { error: `ERR ${name} with BLOCK is not served here` };
  }
  return { command: args };
}

/**
 * Whether an Authorization header carries the token, compared in constant
 * time.
 * @param {string | undefined} header
 * @param {string} token
 */
export function authorised(header, token) {
  const given = /^Bearer (.+)$/.exec(header ?? "")?.[1] ?? "";
  const a = createHash("sha256").update(given).digest();
  const b = createHash("sha256").update(token).digest();
  return given.length > 0 && timingSafeEqual(a, b);
}

/**
 * One request's answer: its status and the JSON body to send.
 * @param {{ method: string, path: string, authorization?: string, encoding?: string, body: Buffer }} req
 * @param {{ token: string, redis: any }} ctx
 * @returns {Promise<{ status: number, body: unknown }>}
 */
export async function answer(req, ctx) {
  const path = req.path.replace(/\/+$/, "") || "/";
  if (req.method === "GET" && path === "/health") {
    try {
      const pong = await ctx.redis.ping();
      return pong === "PONG" ? { status: 200, body: { status: "ok" } } : { status: 503, body: { status: "unhealthy" } };
    } catch {
      return { status: 503, body: { status: "unhealthy" } };
    }
  }
  if (req.method !== "POST") return { status: 405, body: { error: "ERR only POST is served" } };
  if (!authorised(req.authorization, ctx.token)) return { status: 401, body: { error: "Unauthorized" } };
  if (!["/", "/pipeline", "/multi-exec"].includes(path)) return { status: 404, body: { error: "ERR no such endpoint" } };
  let body;
  try {
    body = JSON.parse(req.body.toString("utf8"));
  } catch {
    return { status: 400, body: { error: "ERR the body is not JSON" } };
  }
  const base64 = (req.encoding ?? "").toLowerCase() === "base64";

  if (path === "/") {
    const { command: args, error } = command(body);
    if (error) return { status: 400, body: { error } };
    try {
      return { status: 200, body: { result: encode(await ctx.redis.callBuffer(...args), base64) } };
    } catch (e) {
      return { status: 400, body: { error: message(e) } };
    }
  }

  if (!Array.isArray(body) || body.length === 0) {
    return { status: 400, body: { error: "ERR a batch is a non-empty JSON array of commands" } };
  }
  const parsed = body.map(command);
  const bad = parsed.find((p) => p.error);
  if (bad) return { status: 400, body: { error: bad.error } };
  const batch = path === "/pipeline" ? ctx.redis.pipeline() : ctx.redis.multi();
  for (const p of parsed) batch.callBuffer(...p.command);
  let results;
  try {
    results = await batch.exec();
  } catch (e) {
    return { status: 400, body: { error: message(e) } };
  }
  if (!results) return { status: 400, body: { error: "EXECABORT the transaction was discarded" } };
  return {
    status: 200,
    body: results.map(([err, value]) => (err ? { error: message(err) } : { result: encode(value, base64) })),
  };
}

function message(e) {
  return e instanceof Error ? e.message : String(e);
}

/**
 * Reads a request's body, or null past the limit. What follows is read and
 * dropped, so that the sender hears the answer.
 * @param {import("node:http").IncomingMessage} req
 * @returns {Promise<Buffer | null>}
 */
function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size <= LIMIT) chunks.push(chunk);
      else resolve(null);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

/**
 * What the server does with each request. An error that escaped would end
 * the process, and with it the app's cache, so any is answered 500.
 * @param {{ token: string, redis: any }} ctx
 * @returns {import("node:http").RequestListener}
 */
export function listener(ctx) {
  return async (req, res) => {
    let reply;
    try {
      const body = req.method === "POST" ? await readBody(req) : Buffer.alloc(0);
      reply = body === null
        ? { status: 413, body: { error: "ERR the body is too large" } }
        : await answer({
          method: req.method ?? "",
          path: (req.url ?? "/").split("?")[0],
          authorization: req.headers.authorization,
          encoding: req.headers["upstash-encoding"],
          body,
        }, ctx);
    } catch (e) {
      reply = { status: 500, body: { error: `ERR ${message(e)}` } };
    }
    if (reply.status >= 500 || reply.status === 401) {
      process.stderr.write(`[kv] ${req.method} ${req.url} answered ${reply.status}\n`);
    }
    const out = JSON.stringify(reply.body);
    res.writeHead(reply.status, { "content-type": "application/json", "content-length": Buffer.byteLength(out) });
    res.end(out);
  };
}

async function main() {
  const token = process.env.KV_TOKEN ?? "";
  const password = process.env.VALKEY_PASSWORD ?? "";
  const host = process.env.VALKEY_HOST ?? "inbox-zero-cache";
  const port = Number(process.env.PORT ?? "8079");
  if (token.length < 32 || !password) {
    process.stderr.write("[kv] KV_TOKEN (32 characters at least) and VALKEY_PASSWORD must be set\n");
    process.exit(1);
  }
  const Redis = createRequire("/app/apps/worker/package.json")("ioredis");
  const redis = new Redis({ host, port: 6379, password, maxRetriesPerRequest: 2, connectTimeout: 5000 });
  redis.on("error", (e) => process.stderr.write(`[kv] valkey: ${message(e)}\n`));

  const server = createServer(listener({ token, redis }));
  server.keepAliveTimeout = 65_000;
  server.listen(port, "0.0.0.0", () => process.stdout.write(`[kv] listening on ${port}, Valkey at ${host}\n`));

  for (const signal of ["SIGINT", "SIGTERM"]) {
    process.on(signal, () => {
      server.close();
      redis.quit().finally(() => process.exit(0));
    });
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
