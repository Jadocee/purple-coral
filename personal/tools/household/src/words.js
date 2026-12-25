// An amount and a count, as the notices, the cards and the job's own lines
// write them.

/**
 * @param {number} cents
 * @returns {string} such as $1,365.00, with a minus sign before a negative
 */
export function money(cents) {
  const abs = Math.abs(cents);
  const whole = String(Math.floor(abs / 100)).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  return `${cents < 0 ? '-' : ''}$${whole}.${String(abs % 100).padStart(2, '0')}`;
}

/**
 * @param {number} n
 * @param {string} word
 * @returns {string} such as 1 day or 3 days
 */
export const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
