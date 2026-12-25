/**
 * The household's way in: signed in already, straight to the mailbox step,
 * which goes on to the app once a mailbox is connected. Otherwise a sign-in
 * through Authentik, where the gateway's forward authentication has already
 * signed this browser in, so it returns at once.
 */
const status = document.getElementById("status");
const fallback = document.getElementById("fallback");

/**
 * The path to go on to: one of this site's own, never the sign-in itself.
 * @param {string | null} next
 * @returns {string}
 */
function onward(next) {
  if (!next || !/^\/(?!\/|\\)/.test(next) || /^\/login(?:[/?#]|$)/.test(next)) return "/welcome-redirect";
  return next;
}

const mailbox = `/connect-mailbox?next=${encodeURIComponent(onward(new URLSearchParams(location.search).get("next")))}`;

/**
 * Better Auth lets one address start three sign-ins in ten seconds and
 * names the wait in X-Retry-After, so a quick reload waits it out here.
 * @param {number} attempt
 * @returns {Promise<string>} Authentik's address for this sign-in
 */
async function start(attempt = 1) {
  const res = await fetch("/api/auth/sign-in/sso", {
    method: "POST",
    credentials: "same-origin",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ providerId: "authentik", callbackURL: mailbox, errorCallbackURL: "/login/error" }),
  });
  const body = await res.json().catch(() => null);
  if (res.status === 429 && attempt < 3) {
    const wait = Math.min(Math.max(Number(res.headers.get("X-Retry-After")) || 10, 1), 60);
    status.textContent = `Too many sign-ins from here just now. Trying again in ${wait} seconds.`;
    await new Promise((done) => setTimeout(done, wait * 1000));
    status.textContent = "Signing in through the household's account.";
    return start(attempt + 1);
  }
  if (!res.ok || typeof body?.url !== "string") throw new Error(body?.message ?? `HTTP ${res.status}`);
  return body.url;
}

try {
  const session = await fetch("/api/auth/get-session", { credentials: "same-origin", cache: "no-store" });
  if (session.ok && (await session.json().catch(() => null))?.user) {
    location.replace(mailbox);
  } else {
    location.replace(await start());
  }
} catch (e) {
  status.textContent = `Signing in through the household's account did not start (${e.message}).`;
  fallback.hidden = false;
}
