import ipaddr from "ipaddr.js";

const WINDOW_MS = 15 * 60 * 1000;
const LIMIT = 10;
const GUESSES = new Set([40, 41, 44]);
const windows = new Map();

setInterval(() => {
  const now = Date.now();
  for (const [key, window] of windows) if (window.resetAt <= now) windows.delete(key);
}, WINDOW_MS).unref();

function clientKey(ip) {
  if (!ipaddr.isValid(ip)) return String(ip);
  const address = ipaddr.process(ip);
  return address.kind() === "ipv6"
    ? address.toByteArray().slice(0, 7).join(".")
    : address.toString();
}

/**
 * Authenticates one call to Aurral's Subsonic API under a limit on failures,
 * keyed as Aurral keys its own sign-in limit.
 *
 * @param {import("hono").Context} c the request, whose clientIp Aurral has settled
 * @param {() => {error?: [number, ...unknown[]]}} authenticate Aurral's own check
 * @returns {Response | {error?: [number, ...unknown[]]}} 429 once the client has
 *   given a wrong password, token or API key LIMIT times in WINDOW_MS, else
 *   the check's outcome
 */
export function guardSubsonic(c, authenticate) {
  const now = Date.now();
  const key = clientKey(c.var.clientIp);
  let window = windows.get(key);
  if (window && window.resetAt <= now) {
    windows.delete(key);
    window = undefined;
  }
  if (window && window.hits >= LIMIT) {
    c.header("Retry-After", String(Math.ceil((window.resetAt - now) / 1000)));
    return c.text("Too many requests, please try again later.", 429);
  }
  const outcome = authenticate();
  if (outcome.error && GUESSES.has(outcome.error[0])) {
    if (!window) {
      window = { hits: 0, resetAt: now + WINDOW_MS };
      windows.set(key, window);
    }
    window.hits += 1;
  }
  return outcome;
}
