/**
 * Inbox Zero's sign-in through Authentik, written into its database before
 * its server starts.
 *
 * Inbox Zero 2.30.0 carries Better Auth's SSO plugin (1.6.10), which reads
 * each identity provider from a row of ssoProvider and starts a sign-in at
 * POST /api/auth/sign-in/sso by the row's providerId. Upstream registers a
 * provider only through its admin page, by SAML metadata: this writes the
 * household's OpenID client instead, from the container's environment, at
 * every start, so a rotated secret reaches it with the next restart.
 *
 * Better Auth finds the user of a sign-in by the provider's subject first,
 * then by e-mail, and joins a sign-in to an account it finds by e-mail only
 * from a provider it trusts, which a row of this table never is. The client
 * keys on the claim CLAIM, which Authentik gives only for an address an
 * administrator has vouched for, so each account made before this client
 * gets that subject here, once, and its owner's first sign-in through
 * Authentik finds it.
 */
import { readFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

/** The providerId the sign-in page asks for, and the callback's last segment. */
export const PROVIDER = "authentik";
/** The claim the gateway's scope inbox_zero gives: the verified address, lowercased. */
export const CLAIM = "inbox_zero_email";
/** Where the image's own Postgres client lives, which the build checks. */
export const PG = "/app/node_modules/.pnpm/pg@8.20.0/node_modules/";

/**
 * The provider's settings as Better Auth's OIDCConfig has them, or the
 * reason the environment cannot give them. Every endpoint is Authentik's,
 * under the issuer's /application/o/, so no discovery runs at sign-in.
 * @param {Record<string, string | undefined>} env
 * @param {string} origin the address the image was built for
 * @returns {{ config?: object, issuer?: string, skip?: string, error?: string }}
 */
export function settings(env, origin) {
  const clientId = env.ESTATE_SSO_CLIENT_ID ?? "";
  const clientSecret = env.ESTATE_SSO_CLIENT_SECRET ?? "";
  if (!clientId || !clientSecret) {
    return { skip: "ESTATE_SSO_CLIENT_ID or ESTATE_SSO_CLIENT_SECRET is empty" };
  }
  const issuer = env.ESTATE_SSO_ISSUER ?? "";
  const m = /^(https?:\/\/[^/\s]+\/application\/o\/)[A-Za-z0-9_-]+\/$/.exec(issuer);
  if (!m) return { error: `ESTATE_SSO_ISSUER ${JSON.stringify(issuer)} is not an Authentik application's issuer` };
  const want = `${origin.replace(/\/+$/, "")}/api/auth/sso/callback/${PROVIDER}`;
  if (env.ESTATE_SSO_REDIRECT_URI !== want) {
    return { error: `ESTATE_SSO_REDIRECT_URI is ${JSON.stringify(env.ESTATE_SSO_REDIRECT_URI ?? "")}, not ${want}, where Better Auth returns` };
  }
  const scopes = (env.ESTATE_SSO_SCOPES ?? "").split(/\s+/).filter(Boolean);
  if (!scopes.includes("openid")) return { error: "ESTATE_SSO_SCOPES lacks openid" };
  const base = m[1];
  return {
    issuer,
    config: {
      issuer,
      pkce: true,
      clientId,
      clientSecret,
      discoveryEndpoint: `${issuer}.well-known/openid-configuration`,
      authorizationEndpoint: `${base}authorize/`,
      tokenEndpoint: `${base}token/`,
      tokenEndpointAuthentication: "client_secret_basic",
      userInfoEndpoint: `${base}userinfo/`,
      jwksEndpoint: `${issuer}jwks/`,
      scopes,
      mapping: { id: CLAIM, email: CLAIM },
    },
  };
}

/**
 * The provider's row, written only where it differs, and each account
 * without this provider's subject given its own address as one. Of two whose
 * addresses differ in case alone, one is.
 * @param {{ query: (text: string, values?: unknown[]) => Promise<{ rows: any[], rowCount: number | null }> }} db
 * @param {string} issuer
 * @param {object} config
 * @param {string} domain
 * @returns {Promise<{ provider: "written" | "unchanged", linked: number }>}
 */
export async function converge(db, issuer, config, domain) {
  await db.query("BEGIN");
  try {
    const written = await db.query(
      `INSERT INTO "ssoProvider" (id, issuer, "oidcConfig", "providerId", domain)
       VALUES ($1, $2, $3, $4, $5)
       ON CONFLICT ("providerId") DO UPDATE
         SET issuer = EXCLUDED.issuer, "oidcConfig" = EXCLUDED."oidcConfig", domain = EXCLUDED.domain,
             "samlConfig" = NULL, "organizationId" = NULL, "emailAccountId" = NULL
         WHERE ("ssoProvider".issuer, "ssoProvider"."oidcConfig", "ssoProvider".domain)
                 IS DISTINCT FROM (EXCLUDED.issuer, EXCLUDED."oidcConfig", EXCLUDED.domain)
            OR "ssoProvider"."samlConfig" IS NOT NULL OR "ssoProvider"."organizationId" IS NOT NULL
            OR "ssoProvider"."emailAccountId" IS NOT NULL
       RETURNING id`,
      [`estate-${PROVIDER}`, issuer, JSON.stringify(config), PROVIDER, domain],
    );
    const linked = await db.query(
      `INSERT INTO "Account" (id, "userId", provider, type, "providerAccountId", "updatedAt")
       SELECT 'estate-' || $1 || '-' || u.id, u.id, $1, 'oidc', lower(u.email), now()
       FROM "User" u
       WHERE NOT EXISTS (
         SELECT 1 FROM "Account" a
         WHERE a.provider = $1 AND (a."userId" = u.id OR a."providerAccountId" = lower(u.email)))
       ON CONFLICT DO NOTHING
       RETURNING "userId"`,
      [PROVIDER],
    );
    await db.query("COMMIT");
    return { provider: written.rowCount ? "written" : "unchanged", linked: linked.rowCount ?? 0 };
  } catch (e) {
    await db.query("ROLLBACK").catch(() => {});
    throw e;
  }
}

async function main() {
  const origin = (await readFile(new URL("./origin", import.meta.url), "utf8")).trim();
  const s = settings(process.env, origin);
  if (s.skip) {
    process.stdout.write(`[sso] no sign-in through Authentik: ${s.skip}\n`);
    return;
  }
  if (s.error) {
    process.stderr.write(`[sso] ${s.error}\n`);
    process.exit(1);
  }
  const { Client } = createRequire(PG)("pg");
  const db = new Client({ connectionString: process.env.DATABASE_URL });
  await db.connect();
  try {
    const r = await converge(db, s.issuer, s.config, new URL(origin).hostname);
    process.stdout.write(`[sso] Authentik's client ${r.provider}, ${r.linked} account(s) given its subject\n`);
  } finally {
    await db.end();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
