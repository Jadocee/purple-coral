import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { generateKeyPairSync, verify } from "node:crypto";
import { once } from "node:events";
import { createServer } from "node:http";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { assertion, call, JOBS, parseKey, PUBSUB, pullOnce, pushBody, reason, SCOPE, TOKEN_URI, Tokens } from "../relay.mjs";

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const pem = privateKey.export({ type: "pkcs8", format: "pem" });
const keyFile = (over = {}) => Buffer.from(JSON.stringify({
  type: "service_account",
  client_email: "relay@household.iam.gserviceaccount.com",
  private_key: pem,
  private_key_id: "k1",
  token_uri: TOKEN_URI,
  ...over,
})).toString("base64");
const SUB = "projects/household/subscriptions/gmail-pull";

test("parseKey takes a service account's key and refuses anything else", () => {
  assert.equal(parseKey(keyFile()).email, "relay@household.iam.gserviceaccount.com");
  assert.throws(() => parseKey("not base64 json"), /base64-encoded JSON/);
  assert.throws(() => parseKey(keyFile({ type: "authorized_user" })), /service account/);
  assert.throws(() => parseKey(keyFile({ private_key: "" })), /private_key/);
  assert.throws(() => parseKey(keyFile({ token_uri: "https://elsewhere.example/token" })), /token_uri/);
});

test("the assertion is an RS256 JWT for Pub/Sub, signed by the key, valid an hour", () => {
  const jwt = assertion(parseKey(keyFile()), 1_000_000);
  const [h, c, s] = jwt.split(".");
  const header = JSON.parse(Buffer.from(h, "base64url"));
  const claims = JSON.parse(Buffer.from(c, "base64url"));
  assert.deepEqual(header, { alg: "RS256", typ: "JWT", kid: "k1" });
  assert.deepEqual(claims, { iss: "relay@household.iam.gserviceaccount.com", scope: SCOPE, aud: TOKEN_URI, iat: 1_000_000, exp: 1_003_600 });
  assert.ok(verify("RSA-SHA256", Buffer.from(`${h}.${c}`), publicKey, Buffer.from(s, "base64url")));
});

test("pushBody shapes a pulled message as Pub/Sub's push", () => {
  const data = Buffer.from(JSON.stringify({ emailAddress: "a@b.c", historyId: 9 })).toString("base64");
  assert.deepEqual(pushBody({ ackId: "x", message: { data, messageId: "1", publishTime: "t" } }, SUB), {
    message: { data, attributes: {}, messageId: "1", message_id: "1", publishTime: "t", publish_time: "t" },
    subscription: SUB,
  });
});

function google({ messages = [], webhook = () => 200, pull = 200, ack = 200 } = {}) {
  const seen = { acked: [], posted: [], tokens: 0 };
  const fetchImpl = async (url, init) => {
    if (url === TOKEN_URI) {
      seen.tokens += 1;
      return Response.json({ access_token: "at", expires_in: 3600 });
    }
    if (url === `${PUBSUB}/${SUB}:pull`) {
      assert.equal(init.headers.authorization, "Bearer at");
      return pull === 200 ? Response.json(messages.length ? { receivedMessages: messages } : {}) : Response.json({ error: { status: "PERMISSION_DENIED" } }, { status: pull });
    }
    if (url === `${PUBSUB}/${SUB}:acknowledge`) {
      seen.acked.push(...JSON.parse(init.body).ackIds);
      return Response.json({}, { status: ack });
    }
    if (url.startsWith("http://inbox-zero:3000/api/google/webhook")) {
      const body = JSON.parse(init.body);
      seen.posted.push(body);
      return new Response("{}", { status: webhook(body) });
    }
    throw new Error(`unexpected ${url}`);
  };
  return { seen, fetchImpl };
}

test("pullOnce delivers each message and acknowledges those the webhook took", async () => {
  const msg = (id) => ({ ackId: `ack-${id}`, message: { data: Buffer.from(`{"emailAddress":"x","historyId":${id}}`).toString("base64"), messageId: id } });
  const { seen, fetchImpl } = google({ messages: [msg("1"), msg("2"), msg("3")], webhook: (b) => (b.message.messageId === "2" ? 503 : 200) });
  const tokens = new Tokens(parseKey(keyFile()), fetchImpl);
  const r = await pullOnce({ tokens, subscription: SUB, webhook: "http://inbox-zero:3000/api/google/webhook?token=v", fetchImpl });
  assert.deepEqual(r, { delivered: 2, refused: 1, answered: true });
  assert.deepEqual(seen.acked, ["ack-1", "ack-3"]);
  assert.equal(seen.posted.length, 3);
});

test("an empty pull acknowledges nothing, and the token is reused", async () => {
  const { seen, fetchImpl } = google();
  const tokens = new Tokens(parseKey(keyFile()), fetchImpl);
  const ctx = { tokens, subscription: SUB, webhook: "http://inbox-zero:3000/api/google/webhook?token=v", fetchImpl };
  assert.deepEqual(await pullOnce(ctx), { delivered: 0, refused: 0, answered: true });
  await pullOnce(ctx);
  assert.equal(seen.tokens, 1);
  assert.deepEqual(seen.acked, []);
});

test("a refused pull is an error", async () => {
  const { fetchImpl } = google({ pull: 403 });
  const tokens = new Tokens(parseKey(keyFile()), fetchImpl);
  await assert.rejects(pullOnce({ tokens, subscription: SUB, webhook: "http://inbox-zero:3000/api/google/webhook?token=v", fetchImpl }), /PERMISSION_DENIED/);
});

test("a refused acknowledgement is an error, as what the webhook took comes back", async () => {
  const { seen, fetchImpl } = google({ messages: [{ ackId: "ack-1", message: { data: "", messageId: "1" } }], ack: 503 });
  const tokens = new Tokens(parseKey(keyFile()), fetchImpl);
  await assert.rejects(pullOnce({ tokens, subscription: SUB, webhook: "http://inbox-zero:3000/api/google/webhook?token=v", fetchImpl }), /acknowledgement: 503/);
  assert.deepEqual([seen.posted.length, seen.acked], [1, ["ack-1"]]);
});

test("told to stop, it ends the delivery it waits on, posts no more and acknowledges what the webhook took", async () => {
  const msg = (id) => ({ ackId: `ack-${id}`, message: { data: "", messageId: id } });
  const { seen, fetchImpl } = google({ messages: [msg("1"), msg("2"), msg("3")] });
  const stop = new AbortController();
  const slow = (url, init) => {
    if (!url.startsWith("http://inbox-zero:3000") || JSON.parse(init.body).message.messageId !== "2") return fetchImpl(url, init);
    stop.abort();
    return Promise.reject(init.signal.reason);
  };
  const tokens = new Tokens(parseKey(keyFile()), slow);
  const r = await pullOnce({ tokens, subscription: SUB, webhook: "http://inbox-zero:3000/api/google/webhook?token=v", fetchImpl: slow, stop: stop.signal });
  assert.deepEqual(r, { delivered: 1, refused: 0, answered: true });
  assert.deepEqual(seen.acked, ["ack-1"]);
  assert.equal(seen.posted.length, 1);
});

test("the relay ends when it is told to, in the middle of a pull or with no answer from Google", async () => {
  for (const held of [":pull", "/token"]) {
    // Google answers all but the held request, which waits for its signal.
    const google = `globalThis.fetch = (url, init) => {
      if (!String(url).endsWith(${JSON.stringify(held)})) return Promise.resolve(Response.json({ access_token: "at", expires_in: 3600 }));
      process.stdout.write("held\\n");
      return new Promise((resolve, reject) => init.signal.addEventListener("abort", () => reject(init.signal.reason)));
    };`;
    const child = spawn(process.execPath, ["--import", `data:text/javascript,${encodeURIComponent(google)}`, fileURLToPath(new URL("../relay.mjs", import.meta.url))],
      { env: { ...process.env, PUBSUB_SUBSCRIPTION: SUB, PUBSUB_KEY: keyFile(), PUBSUB_TOKEN: "v", CRON_SECRET: "s", STATUS: "/dev/null", PULLED: "/dev/null" } });
    let out = "";
    child.stderr.on("data", (d) => { out += d; });
    await new Promise((resolve) => {
      child.stdout.on("data", (d) => { out += d; if (out.includes("held\n")) resolve(); });
      child.on("exit", resolve);
    });
    const kill = setTimeout(() => child.kill("SIGKILL"), 10_000);
    child.kill("SIGTERM");
    const [code] = child.exitCode === null ? await once(child, "close") : [child.exitCode];
    clearTimeout(kill);
    assert.equal(code, 0, `${held}: ${out}`);
    assert.match(out, /^\[relay\] stopped$/m);
    assert.doesNotMatch(out, /abort/i, "a stop is no failure to log");
  }
});

test("a refused assertion is an error", async () => {
  const tokens = new Tokens(parseKey(keyFile()), async () => Response.json({ error: "invalid_grant" }, { status: 400 }));
  await assert.rejects(tokens.get(), /invalid_grant/);
});

test("a scheduled call carries the cron secret as a bearer token", async () => {
  let seen;
  const status = await call("http://inbox-zero:3000", "/api/watch/all", "s3cret", async (url, init) => {
    seen = { url, auth: init.headers.authorization };
    return new Response("{}", { status: 200 });
  });
  assert.equal(status, 200);
  assert.deepEqual(seen, { url: "http://inbox-zero:3000/api/watch/all", auth: "Bearer s3cret" });
});

test("a connection that failed is told of with its reason", async () => {
  const server = createServer().listen(0, "127.0.0.1");
  await once(server, "listening");
  const { port } = server.address();
  await new Promise((resolve) => server.close(resolve));
  const closed = await call(`http://127.0.0.1:${port}`, "/", "s3cret").catch((e) => e);
  assert.equal(reason(closed), "fetch failed (ECONNREFUSED)");
  assert.equal(reason(new Error("Pub/Sub refused the pull: 403")), "Pub/Sub refused the pull: 403");
});

test("every scheduled path is one of upstream's cron routes, the watch renewed well inside Gmail's seven days", () => {
  for (const j of JOBS) assert.match(j.path, /^\/api\/(cron\/[a-z-]+|watch\/all)$/);
  const watch = JOBS.find((j) => j.path === "/api/watch/all");
  assert.ok(watch.every <= 24 * 3600_000);
});
