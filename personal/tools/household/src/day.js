// Days as Actual writes them, YYYY-MM-DD, and sums over them.

export const DAY_MS = 86_400_000;
const pad = (n) => String(n).padStart(2, '0');

/**
 * The day a time falls on in the job's time zone (TZ, from .env), such as one
 * Up gives with its own offset.
 * @param {number|string|Date} time
 * @returns {string} YYYY-MM-DD
 */
export function localDay(time) {
  const d = new Date(time);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** Today in the job's time zone. @returns {string} YYYY-MM-DD */
export const today = () => localDay(Date.now());

/**
 * @param {string} date YYYY-MM-DD
 * @returns {number} days since 1970-01-01
 */
export const dayOf = (date) => Math.round(Date.parse(`${date}T00:00:00Z`) / DAY_MS);

/**
 * @param {number} day days since 1970-01-01
 * @returns {string} YYYY-MM-DD
 */
export const dateOf = (day) => new Date(day * DAY_MS).toISOString().slice(0, 10);

/**
 * @param {string} date YYYY-MM-DD
 * @param {number} n how many days on, or back where negative
 * @returns {string} YYYY-MM-DD
 */
export const addDays = (date, n) => dateOf(dayOf(date) + n);
