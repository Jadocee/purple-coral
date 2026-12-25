import assert from "node:assert/strict";
import { createServer, request } from "node:http";
import { test } from "node:test";
import { answer, authorised, command, encode, listener, REFUSED } from "../kv.mjs";

const TOKEN = "t".repeat(40);
const b64 = (s) => Buffer.from(s).toString("base64");

function fakeRedis(replies = {}) {
  const calls = [];
  const run = async (args) => {
    calls.push(args);
    const r = replies[args[0].toLowerCase()];
    if (r instanceof Error) throw r;
    return typeof r === "function" ? r(args) : r;
  };
  const batch = (kind) => {
    const queued = [];
    return {
      callBuffer: (...args) => queued.push(args),
      exec: async () => {
        if (kind === "multi" && replies.execNull) return null;
        const out = [];
        for (const args of queued) {
          try { out.push([null, await run(args)]); } catch (e) { out.push([e, null]); }
        }
        return out;
      },
    };
  };
  return {
    calls,
    ping: async () => replies.ping ?? "PONG",
    callBuffer: (...args) => run(args),
    pipeline: () => batch("pipeline"),
    multi: () => batch("multi"),
  };
}

const post = (path, body, extra = {}) => ({
  method: "POST",
  path,
  authorization: `Bearer ${TOKEN}`,
  encoding: "base64",
  body: Buffer.from(JSON.stringify(body)),
  ...extra,
});

test("encode returns base64 strings, numbers and nulls as the client decodes them", () => {
  assert.equal(encode(Buffer.from("OK"), true), b64("OK"));
  assert.equal(encode(Buffer.from("héllo ✓"), true), b64("héllo ✓"));
  assert.equal(encode(Buffer.from("plain"), false), "plain");
  assert.equal(encode(42, true), 42);
  assert.equal(encode(null, true), null);
  assert.deepEqual(encode([Buffer.from("0"), [Buffer.from("k1"), null, 3]], true), [b64("0"), [b64("k1"), null, 3]]);
});

test("encode flattens the object ioredis makes of HGETALL's reply back into its list", () => {
  assert.deepEqual(encode({ openaiCalls: Buffer.from("1"), cost: Buffer.from("0.5") }, true),
    [b64("openaiCalls"), b64("1"), b64("cost"), b64("0.5")]);
  assert.deepEqual(encode({}, true), []);
  assert.equal(encode(new Error("x"), true), null);
});

test("command passes arguments as strings and refuses what would stall or change the shared connection", () => {
  assert.deepEqual(command(["SET", "k", 1, true, { a: 1 }]).command, ["SET", "k", "1", "true", '{"a":1}']);
  for (const name of ["BLPOP", "subscribe", "Select", "CONFIG", "flushall", "multi", "MONITOR"]) {
    assert.match(command([name, "x"]).error, /not served here/);
  }
  assert.match(command(["XREAD", "BLOCK", "0", "STREAMS", "s", "$"]).error, /BLOCK/);
  assert.equal(command(["XREAD", "COUNT", "1", "STREAMS", "s", "0"]).error, undefined);
  assert.match(command([]).error, /non-empty/);
  assert.match(command("GET k").error, /non-empty/);
  assert.match(command(["GET", null]).error, /strings, numbers or booleans/);
  assert.ok(REFUSED.has("blmove") && !REFUSED.has("eval") && !REFUSED.has("scan"));
});

test("authorised accepts the bearer token alone", () => {
  assert.ok(authorised(`Bearer ${TOKEN}`, TOKEN));
  assert.ok(!authorised(`Bearer ${TOKEN}x`, TOKEN));
  assert.ok(!authorised(TOKEN, TOKEN));
  assert.ok(!authorised("Bearer ", TOKEN));
  assert.ok(!authorised(undefined, TOKEN));
});

test("one command answers { result } or 400 { error }, as Upstash does", async () => {
  const redis = fakeRedis({ get: Buffer.from("v"), set: Buffer.from("OK"), evalsha: Object.assign(new Error("NOSCRIPT No matching script."), {}) });
  assert.deepEqual(await answer(post("/", ["GET", "k"]), { token: TOKEN, redis }), { status: 200, body: { result: b64("v") } });
  assert.deepEqual(await answer(post("/", ["SET", "k", "v", "EX", 60]), { token: TOKEN, redis }), { status: 200, body: { result: b64("OK") } });
  const r = await answer(post("/", ["EVALSHA", "abc", 0]), { token: TOKEN, redis });
  assert.equal(r.status, 400);
  assert.match(r.body.error, /^NOSCRIPT/);
  assert.deepEqual(redis.calls[1], ["SET", "k", "v", "EX", "60"]);
});

test("without Upstash-Encoding the reply is plain text", async () => {
  const redis = fakeRedis({ get: Buffer.from("v") });
  const r = await answer(post("/", ["GET", "k"], { encoding: undefined }), { token: TOKEN, redis });
  assert.deepEqual(r.body, { result: "v" });
});

test("a pipeline answers each command's result or error in order", async () => {
  const redis = fakeRedis({ incr: 2, get: null, hgetall: [Buffer.from("f"), Buffer.from("1")], bad: new Error("ERR unknown command 'bad'") });
  const r = await answer(post("/pipeline", [["INCR", "c"], ["GET", "x"], ["HGETALL", "h"], ["BAD"]]), { token: TOKEN, redis });
  assert.equal(r.status, 200);
  assert.deepEqual(r.body, [{ result: 2 }, { result: null }, { result: [b64("f"), b64("1")] }, { error: "ERR unknown command 'bad'" }]);
});

test("a transaction discarded by Valkey answers 400", async () => {
  const redis = fakeRedis({ execNull: true });
  const r = await answer(post("/multi-exec", [["SET", "a", "1"]]), { token: TOKEN, redis });
  assert.equal(r.status, 400);
  assert.match(r.body.error, /EXECABORT/);
});

test("a batch holding a refused command runs none of it", async () => {
  const redis = fakeRedis({ set: Buffer.from("OK") });
  const r = await answer(post("/pipeline", [["SET", "a", "1"], ["FLUSHALL"]]), { token: TOKEN, redis });
  assert.equal(r.status, 400);
  assert.equal(redis.calls.length, 0);
});

test("requests without the token, other methods and other paths are refused", async () => {
  const redis = fakeRedis();
  assert.equal((await answer(post("/", ["GET", "k"], { authorization: "Bearer nope" }), { token: TOKEN, redis })).status, 401);
  assert.equal((await answer(post("/", ["GET", "k"], { method: "PUT" }), { token: TOKEN, redis })).status, 405);
  assert.equal((await answer(post("/get/k", ["GET", "k"]), { token: TOKEN, redis })).status, 404);
  assert.equal((await answer(post("/", ["GET"], { body: Buffer.from("{") }), { token: TOKEN, redis })).status, 400);
  assert.equal(redis.calls.length, 0);
});

test("health asks Valkey, without the token", async () => {
  assert.equal((await answer({ method: "GET", path: "/health", body: Buffer.alloc(0) }, { token: TOKEN, redis: fakeRedis() })).status, 200);
  const down = fakeRedis();
  down.ping = async () => { throw new Error("connection refused"); };
  assert.equal((await answer({ method: "GET", path: "/health", body: Buffer.alloc(0) }, { token: TOKEN, redis: down })).status, 503);
});

test("no request ends the server: a path that is no address, a body cut short or too large, or a fault of its own", async () => {
  const redis = fakeRedis({ get: Buffer.from("v") });
  const server = createServer(listener({ token: TOKEN, redis }));
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const ask = (path, { method = "POST", token = TOKEN, body = JSON.stringify(["GET", "k"]), length, cut = false } = {}) => new Promise((resolve, reject) => {
    const req = request({ host: "127.0.0.1", port: server.address().port, path, method, agent: false,
      headers: { authorization: `Bearer ${token}`, ...(length ? { "content-length": length } : {}) } }, (res) => {
      let out = "";
      res.on("data", (d) => { out += d; });
      res.on("end", () => resolve({ status: res.statusCode, body: JSON.parse(out) }));
    });
    req.on("error", cut ? () => resolve("cut") : reject);
    req.write(method === "GET" ? "" : body);
    if (cut) setTimeout(() => req.destroy(), 50);
    else req.end();
  });
  try {
    assert.equal((await ask("//", { method: "GET" })).status, 405);
    assert.equal((await ask("//", { token: "nope" })).status, 401);
    assert.equal((await ask("http://[", {})).status, 404);
    assert.equal(await ask("/", { length: 1000, cut: true }), "cut");
    assert.deepEqual(await ask("/", { body: Buffer.alloc(16 * 1024 * 1024 + 1, 32) }), { status: 413, body: { error: "ERR the body is too large" } });
    redis.pipeline = () => { throw new Error("no pipeline"); };
    assert.deepEqual(await ask("/pipeline", { body: JSON.stringify([["GET", "k"]]) }), { status: 500, body: { error: "ERR no pipeline" } });
    assert.deepEqual(await ask("/?x=1"), { status: 200, body: { result: "v" } }, "it still serves");
  } finally {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  }
});
