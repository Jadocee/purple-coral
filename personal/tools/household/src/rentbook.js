// The rent book: where a tenancy's rent stands, from its last statement and
// the payments made since (docs/06-household.md, section 13). Pure, so its
// tests need no server: days are YYYY-MM-DD and amounts whole cents.
//
// Rent is charged a week ahead on one weekday, and a payment pays the oldest
// rent first. So the balance alone says how far rent is paid. A balance owed
// is that many days' rent unpaid before the end of the week charged last, and
// a credit as many days paid beyond it. A day part paid counts as paid, as a
// landlord's statement counts it. So 1,105.00 owed on Monday 9 March 2026,
// the day 455.00 a week is charged, is 17 days unpaid before Monday 16 March,
// and rent is paid to Thursday 26 February, 11 days behind.

import { dateOf, dayOf } from './day.js';
import { money, plural } from './words.js';

const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** The first line of the overview card, by which the job knows it as its own. */
export const OVERVIEW = '## Rent';
/** The first line of the history card. */
export const HISTORY = '## Rent history';
/** How many of the latest rows the history card shows. */
export const HISTORY_ROWS = 30;
/** A payment dated within this many days of today is announced. */
export const RECENT_DAYS = 7;
/** How many days behind raise an alert's priority, then raise it again. */
export const BEHIND_HIGH = 7;
export const BEHIND_URGENT = 14;

/**
 * @param {number} day days since 1970-01-01, which was a Thursday
 * @returns {number} 0 for Sunday to 6 for Saturday
 */
export const weekdayOf = (day) => (((day + 4) % 7) + 7) % 7;

/**
 * A weekday by its name, whole or its first three letters, in any case.
 * @param {string} name
 * @returns {number} 0 for Sunday to 6 for Saturday, or -1 for no weekday
 */
export function weekdayNamed(name) {
  const key = name.trim().toLowerCase();
  return key.length < 3 ? -1 : WEEKDAYS.findIndex((w) => w.toLowerCase().startsWith(key) && (key.length === 3 || w.toLowerCase() === key));
}

/**
 * Dollars and cents as .env writes them, such as 455.00 or -12.5.
 * @param {string} text
 * @param {{signed?: boolean}} [options] whether a minus sign is allowed
 * @returns {number|null} cents, or null when it is no amount
 */
export function centsOf(text, { signed = false } = {}) {
  const m = /^(-?)(\d{1,7})(?:\.(\d{1,2}))?$/.exec(text.trim());
  if (!m || (m[1] && !signed)) return null;
  const cents = Number(m[2]) * 100 + Number((m[3] ?? '').padEnd(2, '0'));
  return m[1] && cents ? -cents : cents;
}

// floor(a / b) for a whole a and a positive whole b, exact even where the
// float quotient lands a hair beside a whole number.
function floorDiv(a, b) {
  let q = Math.floor(a / b);
  if (q * b > a) q -= 1;
  else if ((q + 1) * b <= a) q += 1;
  return q;
}

/**
 * @typedef {object} Terms
 * @property {string} statement the day of the last statement, whose balance holds every charge and payment to it
 * @property {number} owing that balance in cents, positive while rent is owed and negative in credit
 * @property {number} weekly the rent for a week in cents, or 0 for an account charged nothing weekly
 * @property {number} chargeDay the weekday rent is charged on, 0 for Sunday to 6 for Saturday
 * @property {number} every the days between payments, which the usual payment covers
 */

/**
 * @typedef {object} Payment
 * @property {string} id the transaction's ID in Actual
 * @property {string} date YYYY-MM-DD
 * @property {number} amount cents paid, positive
 * @property {string|null} account the account it was paid from, by name
 * @property {boolean} [madeUp] of one a book counts, whether it made up what was behind
 */

/**
 * @typedef {object} Row
 * @property {string} date
 * @property {'statement'|'charge'|'payment'} kind
 * @property {number} amount cents: what the statement held, a charge or a payment as a negative
 * @property {number} balance cents owed after it, negative in credit
 * @property {string|null} paidTo the last day paid for after it
 * @property {string|null} account the account a payment came from
 */

/**
 * @typedef {object} Book
 * @property {string} today
 * @property {Terms} terms
 * @property {number} balance cents owed today, to the end of the week charged last
 * @property {number} accrued cents owed for the days to today alone, negative in credit
 * @property {string|null} paidTo the last day paid for, null for an account charged nothing weekly
 * @property {number|null} ahead days paid beyond today, negative behind
 * @property {string|null} due the first day not paid for
 * @property {string} weekEnds the last day of the week today falls in
 * @property {string} lastCharge the charge day that began it
 * @property {number} usual cents of the usual payment, the rent for its days
 * @property {Row[]} rows the statement, then each charge and payment since, oldest first
 * @property {Payment[]} payments those after the statement and up to today
 */

/**
 * Where rent stands today.
 * @param {Terms} terms
 * @param {Payment[]} payments every payment found, in any order. Those on or
 *   before the statement's day are in its balance already, and those after
 *   today have not happened
 * @param {string} today YYYY-MM-DD
 * @returns {Book}
 * @throws {RangeError} when the statement is dated after today
 */
export function rentBook(terms, payments, today) {
  const { statement, owing, weekly, chargeDay, every } = terms;
  const from = dayOf(statement);
  const now = dayOf(today);
  if (now < from) throw new RangeError(`the statement's day, ${statement}, is after today, ${today}`);
  // The day after the week charged last ends: the week charged on or before
  // the statement's day is in its balance.
  let end = from - ((weekdayOf(from) - chargeDay + 7) % 7) + 7;
  const paidThrough = (balance) => (weekly > 0 ? end - 1 - floorDiv(balance * 7, weekly) : null);
  // Of a balance, what the days to one of them come to.
  const owedTo = (day, balance) => (weekly > 0 ? balance - Math.round(((end - 1 - day) * weekly) / 7) : balance);
  const dated = (day) => (day === null ? null : dateOf(day));
  const usual = Math.round((every * weekly) / 7);

  const counted = payments
    .filter((p) => dayOf(p.date) > from && dayOf(p.date) <= now)
    .sort((x, y) => x.date.localeCompare(y.date) || x.id.localeCompare(y.id))
    .map((p) => ({ ...p }));
  const events = [];
  for (let day = end; weekly > 0 && day <= now; day += 7) events.push({ day, amount: weekly });
  for (const p of counted) events.push({ day: dayOf(p.date), amount: -p.amount, payment: p });
  // A charge falls at the start of its day, so a payment that day pays it.
  events.sort((x, y) => x.day - y.day || Number(Boolean(x.payment)) - Number(Boolean(y.payment)));

  let balance = owing;
  const rows = [{ date: statement, kind: 'statement', amount: owing, balance, paidTo: dated(paidThrough(balance)), account: null }];
  for (const e of events) {
    if (e.payment) {
      // More than the usual payment, or just what was owed: to that day, to
      // the day before, whose card it was read from, or to the week's end.
      const owed = owedTo(e.day, balance);
      e.payment.madeUp = owed > 0 && (-e.amount > usual || [owed, owedTo(e.day - 1, balance), balance].includes(-e.amount));
    }
    balance += e.amount;
    if (!e.payment) end = e.day + 7;
    rows.push({
      date: dateOf(e.day),
      kind: e.payment ? 'payment' : 'charge',
      amount: e.amount,
      balance,
      paidTo: dated(paidThrough(balance)),
      account: e.payment?.account ?? null,
    });
  }
  const paidTo = paidThrough(balance);
  // The week today falls in began on the charge day on or before it, which
  // an account charged nothing weekly has too.
  const weekBegan = now - ((weekdayOf(now) - chargeDay + 7) % 7);
  return {
    today,
    terms,
    balance,
    accrued: owedTo(now, balance),
    paidTo: dated(paidTo),
    ahead: paidTo === null ? null : paidTo - now,
    due: paidTo === null ? null : dateOf(paidTo + 1),
    weekEnds: dateOf(weekBegan + 6),
    lastCharge: dateOf(weekBegan),
    usual,
    rows,
    payments: counted,
  };
}

/**
 * A payment against whole weeks of rent: how many it is nearest and by how
 * much it misses them.
 * @param {number} amount cents
 * @param {number} weekly cents
 * @returns {{weeks: number, off: number}} off: cents over, negative when short
 */
export function weeksOf(amount, weekly) {
  const weeks = Math.max(1, Math.round(amount / weekly));
  return { weeks, off: amount - weeks * weekly };
}

/**
 * How a payment misses whole weeks of rent, by which the account drifts.
 * @param {Payment} p
 * @param {number} weekly cents
 * @returns {string} such as $5.00 short of 2 weeks' rent, and nothing for whole weeks or for one
 *   that made up what was behind
 */
function missOf(p, weekly) {
  const { weeks, off } = weeksOf(p.amount, weekly);
  if (!off || p.madeUp) return '';
  return `${money(Math.abs(off))} ${off < 0 ? 'short of' : 'over'} ${weeks === 1 ? '1 week\'s' : `${weeks} weeks'`} rent`;
}

/**
 * Ways to clear the arrears to today on top of the usual payment, paid from
 * today at the usual rhythm.
 * @param {Book} book
 * @param {number[]} [spreads] how many payments each way spreads the arrears over
 * @returns {{payments: number, each: number, clearedOn: string}[]}
 *   each: cents of each payment, the usual one included
 */
export function catchUp(book, spreads = [1, 2, 6]) {
  if (book.accrued <= 0 || book.ahead === null) return [];
  const now = dayOf(book.today);
  return spreads.map((n) => ({
    payments: n,
    each: book.usual + Math.ceil(book.accrued / n),
    clearedOn: dateOf(now + (n - 1) * book.terms.every),
  }));
}

/**
 * What was paid over a span and how far apart the payments came.
 * @param {Payment[]} payments any found, in any order
 * @param {string} today
 * @param {number} [days] the span, ending today
 * @returns {{total: number, count: number, gaps: number[]}} gaps: days between successive payments
 */
export function paidOver(payments, today, days = 365) {
  const now = dayOf(today);
  const within = payments.filter((p) => dayOf(p.date) > now - days && dayOf(p.date) <= now);
  const sorted = within.map((p) => dayOf(p.date)).sort((x, y) => x - y);
  return {
    total: within.reduce((s, p) => s + p.amount, 0),
    count: within.length,
    gaps: sorted.slice(1).map((d, i) => d - sorted[i]).filter((g) => g > 0),
  };
}

/**
 * @param {string} date YYYY-MM-DD
 * @returns {string} such as Thu 26 Feb 2026
 */
export function longDate(date) {
  const [y, m, d] = date.split('-').map(Number);
  return `${WEEKDAYS[weekdayOf(dayOf(date))].slice(0, 3)} ${d} ${MONTHS[m - 1]} ${y}`;
}

/** @param {string} date @returns {string} such as Thu 26 Feb */
export const shortDate = (date) => longDate(date).replace(/ \d+$/, '');

/**
 * @typedef {object} Notice
 * @property {string} key what scripts/rent.sh records once it is delivered, so each is sent once
 * @property {string} title
 * @property {string} body
 * @property {number} priority ntfy's, 3 by default to 5 urgent
 * @property {string} tags ntfy's tags, its emoji by name
 */

/**
 * Today's notices for the household's phones. Without amounts, none names
 * one or a payee, for a URL that is a third party's.
 * @param {Book} book
 * @param {object} options
 * @param {number} options.remind days before the next payment is due to begin reminding. The day before
 *   and the day itself have notices of their own
 * @param {boolean} options.amounts whether a notice may carry an amount and an account's name
 * @param {{name: string, balance: number}|null} [options.funds] what rent is paid from
 * @param {Book|null} [options.other] the non-rent account, such as parking
 * @returns {Notice[]}
 */
export function notices(book, { remind, amounts, funds = null, other = null }) {
  const out = [];
  const { ahead, due, paidTo, today } = book;
  const usual = amounts ? ` The usual payment is ${money(book.usual)}.` : '';
  if (ahead > 0 && ahead < remind) {
    out.push({ key: `remind:${due}`, title: `Rent due ${shortDate(due)}`, priority: 3, tags: 'date',
      body: `Rent is paid to ${longDate(paidTo)}, so the next payment is due by ${longDate(due)}, in ${plural(ahead + 1, 'day')}.${usual}` });
  } else if (ahead === 0) {
    out.push({ key: `last:${due}`, title: 'Rent due tomorrow', priority: 4, tags: 'date',
      body: `Rent is paid to today, so the next payment is due by tomorrow, ${longDate(due)}.${usual}` });
  } else if (ahead === -1) {
    out.push({ key: `today:${due}`, title: 'Rent due today', priority: 4, tags: 'warning',
      body: `Rent is paid to yesterday, so a payment is due today, ${longDate(due)}.${usual}` });
  } else if (ahead < -1) {
    const days = -ahead;
    const owed = amounts ? ` ${money(book.accrued)} is owed to today.` : '';
    out.push({ key: `behind:${today}`, title: `Rent ${plural(days, 'day')} behind`,
      priority: days >= BEHIND_URGENT ? 5 : days >= BEHIND_HIGH ? 4 : 3,
      tags: days >= BEHIND_URGENT ? 'rotating_light' : 'warning',
      body: `Rent is paid to ${longDate(paidTo)}, ${plural(days, 'day')} behind.${owed}` });
  }

  const now = dayOf(today);
  for (const p of book.payments.filter((x) => now - dayOf(x.date) < RECENT_DAYS)) {
    const where = ahead > 0 ? `, ${plural(ahead, 'day')} ahead` : ahead < 0 ? `, still ${plural(-ahead, 'day')} behind` : ', which is today';
    const miss = missOf(p, book.terms.weekly);
    let body = `A rent payment on ${longDate(p.date)} is in. Rent is paid to ${longDate(paidTo)}${where}.`;
    if (amounts) body += ` It was ${money(p.amount)}.`;
    if (miss) body += ` ${amounts ? `That is ${miss}` : 'It is not a whole number of weeks\' rent'}, so the account drifts.`;
    out.push({ key: `paid:${p.id}`, title: 'Rent payment in', priority: 3, tags: 'white_check_mark', body });
  }

  if (funds && ahead < remind && funds.balance < book.usual) {
    out.push({ key: `funds:${due}`, title: 'Rent: funds low', priority: 4, tags: 'moneybag',
      body: amounts
        ? `${funds.name} holds ${money(funds.balance)}, less than the usual rent payment of ${money(book.usual)}, due by ${longDate(due)}.`
        : `The account rent is paid from holds less than the usual payment, due by ${longDate(due)}.` });
  }

  if (other && other.balance > 0) {
    out.push({ key: `other:${other.lastCharge}`, title: 'Non-rent account owing', priority: 3, tags: 'warning',
      body: amounts ? `The non-rent account owes ${money(other.balance)}.` : 'The non-rent account owes money.' });
  }
  return out;
}

/**
 * @typedef {Notice & {full: string}} Written a notice as rent.json holds it: body without amounts, full with them
 */

/**
 * Today's notices as rent.json holds them, each body twice: without amounts
 * and with them. scripts/rent.sh, which knows where it sends, chooses, so
 * the household's own ntfy is told amounts and a third party is not.
 * @param {Book} book
 * @param {object} options as notices() takes them, but for amounts
 * @param {number} options.remind
 * @param {{name: string, balance: number}|null} [options.funds]
 * @param {Book|null} [options.other]
 * @returns {Written[]}
 */
export function bothBodies(book, { remind, funds = null, other = null }) {
  const plain = notices(book, { remind, amounts: false, funds, other });
  const full = notices(book, { remind, amounts: true, funds, other });
  if (plain.length !== full.length || plain.some((n, i) => n.key !== full[i].key || n.title !== full[i].title)) {
    throw new Error('a notice\'s key or title depends on its amounts, so the two bodies cannot be paired');
  }
  return plain.map((n, i) => ({ ...n, full: full[i].body }));
}

const owedText = (cents) => (cents < 0 ? `${money(-cents)} in credit` : money(cents));

/**
 * The overview card's markdown. Actual's markdown card breaks a line at
 * every newline, so each paragraph is one line.
 * @param {Book} book
 * @param {object} options
 * @param {Payment[]} options.history the year's payments, before the statement too
 * @param {{name: string, balance: number}|null} [options.funds]
 * @param {Book|null} [options.other]
 * @returns {string}
 */
export function overview(book, { history, funds = null, other = null }) {
  const { ahead, paidTo, due, terms } = book;
  const lines = [OVERVIEW, ''];
  if (ahead > 0) {
    lines.push(`**Paid ${plural(ahead, 'day')} ahead.** Rent is paid to ${longDate(paidTo)}. The next payment is due by ${longDate(due)}.`);
  } else if (ahead === 0) {
    lines.push(`**Paid to today.** The next payment is due by tomorrow, ${longDate(due)}.`);
  } else {
    lines.push(`**${plural(-ahead, 'day')} behind.** Rent is paid to ${longDate(paidTo)}, and ${owedText(book.accrued)} is owed to today.`);
  }
  lines.push('');
  lines.push(`- **Owed to today:** ${owedText(book.accrued)}`);
  lines.push(`- **Owed to the end of this week, ${longDate(book.weekEnds)}:** ${owedText(book.balance)}`);
  lines.push(`- **The usual payment:** ${money(book.usual)} every ${terms.every} days`);
  lines.push(`- **Rent:** ${money(terms.weekly)} a week, charged on ${WEEKDAYS[terms.chargeDay]}s`);
  const last = [...history].sort((x, y) => y.date.localeCompare(x.date))[0];
  if (last) {
    const miss = missOf(book.payments.find((p) => p.id === last.id) ?? last, terms.weekly);
    lines.push(`- **Last payment:** ${money(last.amount)} on ${longDate(last.date)}${miss && `, ${miss}`}`);
  }
  const year = paidOver(history, book.today);
  if (year.count) {
    const [least, most] = [Math.min(...year.gaps), Math.max(...year.gaps)];
    const mean = Math.round(year.gaps.reduce((s, g) => s + g, 0) / (year.gaps.length || 1));
    const span = !year.gaps.length ? '' : least === most ? `, every ${least} days` : `, ${least} to ${most} days apart, ${mean} on average`;
    lines.push(`- **Paid in the last 12 months:** ${money(year.total)} in ${plural(year.count, 'payment')}${span}`);
  }
  if (funds) {
    lines.push(`- **${funds.name}:** ${money(funds.balance)}, ${funds.balance >= book.usual ? 'enough' : 'not enough'} for the usual payment`);
  }

  const ways = catchUp(book);
  if (ways.length) {
    lines.push('', '### To catch up', '');
    lines.push('| | Each payment | Arrears cleared |', '|---|---:|---|');
    for (const w of ways) {
      lines.push(w.payments === 1
        ? `| All at once | ${money(w.each)}, then ${money(book.usual)} | ${longDate(w.clearedOn)} |`
        : `| Over ${w.payments} payments | ${money(w.each)} | ${longDate(w.clearedOn)} |`);
    }
  }
  if (other) {
    lines.push('', '### Non-rent account', '');
    const charged = other.terms.weekly ? `, with ${money(other.terms.weekly)} charged each week` : '';
    const standing = other.balance > 0 ? `${money(other.balance)} owed` : other.balance < 0 ? `${money(-other.balance)} in credit` : 'Nothing owed';
    lines.push(`${standing}${charged}.`);
  }
  lines.push('', `_As at ${longDate(book.today)}, from the statement of ${longDate(terms.statement)} and the payments since. The household job writes this card each day and replaces any edit._`);
  return lines.join('\n');
}

/**
 * The history card's markdown: the latest rows, newest first.
 * @param {Book} book
 * @returns {string}
 */
export function historyCard(book) {
  const lines = [HISTORY, '', `Since the statement of ${longDate(book.terms.statement)}, newest first.`, ''];
  lines.push('| Date | | Amount | Owed after | Paid to |', '|---|---|---:|---:|---|');
  const rows = [...book.rows].reverse();
  for (const r of rows.slice(0, HISTORY_ROWS)) {
    const what = r.kind === 'statement' ? 'Statement' : r.kind === 'charge' ? 'Rent charged' : r.account ? `Paid from ${r.account}` : 'Paid';
    const amount = r.kind === 'statement' ? '' : money(r.amount);
    lines.push(`| ${longDate(r.date)} | ${what} | ${amount} | ${owedText(r.balance)} | ${r.paidTo ? shortDate(r.paidTo) : ''} |`);
  }
  if (rows.length > HISTORY_ROWS) lines.push('', `_${plural(rows.length - HISTORY_ROWS, 'earlier row')} not shown._`);
  return lines.join('\n');
}
