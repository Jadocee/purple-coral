import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";
import { CLAIM, PG, PROVIDER, converge, settings } from "../sso.mjs";

const ORIGIN = "https://inbox.fixture.test";
const ISSUER = "https://auth.fixture.test/application/o/inbox-zero/";
const ENV = {
  ESTATE_SSO_ISSUER: ISSUER,
  ESTATE_SSO_CLIENT_ID: "inbox_zero",
  ESTATE_SSO_CLIENT_SECRET: "s".repeat(64),
  ESTATE_SSO_SCOPES: "openid profile inbox_zero",
  ESTATE_SSO_REDIRECT_URI: `${ORIGIN}/api/auth/sso/callback/${PROVIDER}`,
};

test("every endpoint is under the issuer's application path, with PKCE and the claim as subject and address", () => {
  const { config, issuer } = settings(ENV, ORIGIN);
  assert.equal(issuer, ISSUER);
  assert.deepEqual(config, {
    issuer: ISSUER,
    pkce: true,
    clientId: "inbox_zero",
    clientSecret: "s".repeat(64),
    discoveryEndpoint: `${ISSUER}.well-known/openid-configuration`,
    authorizationEndpoint: "https://auth.fixture.test/application/o/authorize/",
    tokenEndpoint: "https://auth.fixture.test/application/o/token/",
    tokenEndpointAuthentication: "client_secret_basic",
    userInfoEndpoint: "https://auth.fixture.test/application/o/userinfo/",
    jwksEndpoint: `${ISSUER}jwks/`,
    scopes: ["openid", "profile", "inbox_zero"],
    mapping: { id: CLAIM, email: CLAIM },
  });
});

test("an empty client is skipped, not refused, so the app starts before the secret is derived", () => {
  assert.match(settings({ ...ENV, ESTATE_SSO_CLIENT_SECRET: "" }, ORIGIN).skip, /empty/);
  assert.match(settings({ ...ENV, ESTATE_SSO_CLIENT_ID: undefined }, ORIGIN).skip, /empty/);
});

test("an issuer that is not an application's, a return address Better Auth never uses and no openid are refused", () => {
  for (const issuer of ["https://auth.fixture.test/application/o/inbox-zero", "https://auth.fixture.test/", ""]) {
    assert.match(settings({ ...ENV, ESTATE_SSO_ISSUER: issuer }, ORIGIN).error, /ESTATE_SSO_ISSUER/);
  }
  assert.match(settings({ ...ENV, ESTATE_SSO_REDIRECT_URI: `${ORIGIN}/api/auth/sso/callback/oidc` }, ORIGIN).error,
    /ESTATE_SSO_REDIRECT_URI/);
  assert.match(settings(ENV, "https://mail.fixture.test").error, /ESTATE_SSO_REDIRECT_URI/);
  assert.equal(settings(ENV, `${ORIGIN}/`).error, undefined);
  assert.match(settings({ ...ENV, ESTATE_SSO_SCOPES: "profile inbox_zero" }, ORIGIN).error, /openid/);
});

function fakeDb({ provider = 1, linked = 0, fail } = {}) {
  const calls = [];
  return {
    calls,
    async query(text, values) {
      calls.push({ text: text.trim().split(/\s+/).slice(0, 3).join(" "), values });
      if (fail && text.includes(fail)) throw new Error("refused");
      if (text.includes('INTO "ssoProvider"')) return { rows: [], rowCount: provider };
      if (text.includes('INTO "Account"')) return { rows: [], rowCount: linked };
      return { rows: [], rowCount: null };
    },
  };
}

test("the row and the subjects are written in one transaction, with the secret as a parameter", async () => {
  const { config } = settings(ENV, ORIGIN);
  const db = fakeDb({ linked: 2 });
  assert.deepEqual(await converge(db, ISSUER, config, "inbox.fixture.test"), { provider: "written", linked: 2 });
  assert.deepEqual(db.calls.map((c) => c.text), ["BEGIN", 'INSERT INTO "ssoProvider"', 'INSERT INTO "Account"', "COMMIT"]);
  const [id, issuer, stored, provider, domain] = db.calls[1].values;
  assert.deepEqual([id, issuer, provider, domain], [`estate-${PROVIDER}`, ISSUER, PROVIDER, "inbox.fixture.test"]);
  assert.deepEqual(JSON.parse(stored), config);
  assert.deepEqual(db.calls[2].values, [PROVIDER]);
});

test("a row that already holds the settings reads as unchanged", async () => {
  const { config } = settings(ENV, ORIGIN);
  assert.deepEqual(await converge(fakeDb({ provider: 0 }), ISSUER, config, "x"), { provider: "unchanged", linked: 0 });
});

test("a failure rolls the transaction back and is raised", async () => {
  const { config } = settings(ENV, ORIGIN);
  const db = fakeDb({ fail: 'INTO "Account"' });
  await assert.rejects(converge(db, ISSUER, config, "x"), /refused/);
  assert.equal(db.calls.at(-1).text, "ROLLBACK");
});

// The image's build has no database: tests/inbox-sso.sh gives an empty one
// that Inbox Zero's own migrations have made the tables of.
const DATABASE = process.env.TEST_DATABASE_URL;
test("on Inbox Zero's own tables, a second start changes nothing, and two addresses that differ in case alone stop none", { skip: !DATABASE }, async () => {
  const { Client } = createRequire(PG)("pg");
  const db = new Client({ connectionString: DATABASE });
  await db.connect();
  try {
    const start = (over = {}) => converge(db, ISSUER, { ...settings(ENV, ORIGIN).config, ...over }, "inbox.fixture.test");
    const user = (id, email) => db.query('INSERT INTO "User" (id, email, "updatedAt") VALUES ($1, $2, now())', [id, email]);
    await user("u1", "Alice@fixture.test");
    await user("u2", "bob@fixture.test");
    await user("u3", "alice@fixture.test");
    assert.deepEqual(await start(), { provider: "written", linked: 2 });
    assert.deepEqual(await start(), { provider: "unchanged", linked: 0 });
    await user("u4", "Carol@fixture.test");
    assert.deepEqual(await start({ clientSecret: "t".repeat(64) }), { provider: "written", linked: 1 });
    const { rows } = await db.query('SELECT "providerAccountId" AS subject, provider, type FROM "Account" ORDER BY 1');
    assert.deepEqual(rows, ["alice", "bob", "carol"].map((name) => ({ subject: `${name}@fixture.test`, provider: PROVIDER, type: "oidc" })));
    const clients = (await db.query('SELECT "providerId", "oidcConfig" FROM "ssoProvider"')).rows;
    assert.deepEqual(clients.map((c) => [c.providerId, JSON.parse(c.oidcConfig).clientSecret]), [[PROVIDER, "t".repeat(64)]]);
  } finally {
    await db.end();
  }
});
