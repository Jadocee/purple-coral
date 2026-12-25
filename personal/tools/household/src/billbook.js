// The bills (docs/06-household.md, section 14), worked out from what
// bills.js reads of Actual: each schedule, the dates it falls on, whether a
// payment is linked to the first, and the balance of each account a schedule
// names. A bill is a schedule that pays money out to a payee: never a
// transfer between a budget's own accounts and never money in, though both
// count toward an account's balance on the days ahead. Nothing here reads
// Actual or the clock.

import { addDays, dateOf, dayOf } from './day.js';
import { longDate, shortDate } from './rentbook.js';
import { money, plural } from './words.js';

/**
 * A bill this many days past its date with no payment linked to it is told
 * of, once, while it is no more than PAST_DAYS past it: older, it is news to
 * no one, and a first run would tell of every schedule long forgotten.
 */
export const LATE_DAYS = 3;
/** The calendar holds the bills of this many days before today... */
export const PAST_DAYS = 31;
/** ...and of this many after it. */
export const AHEAD_DAYS = 365;
/** --show lists the bills due within this many days. */
export const SHOW_DAYS = 31;
/** The calendar's events, and the part of each UID after the schedule and the day. */
const UID_DOMAIN = 'household-bills';

/**
 * @typedef {object} Schedule a schedule as bills.js hands it over
 * @property {string} id
 * @property {string} label its name, or its payee's when it has none
 * @property {string} budget the budget's name in Actual
 * @property {{id: string, name: string}|null} account the account it is paid from or into
 * @property {number} low its amount in cents, negative for money out, or the lower bound of a range
 * @property {number} high the upper bound of a range, or low again
 * @property {string|null} transfer the account at the other end, for a transfer between the budget's own
 * @property {boolean} rent whether it is the rent book's own schedule, which scripts/rent.sh tells of
 * @property {string} next the first date Actual has not moved past
 * @property {boolean} paid whether a payment is linked to next
 * @property {string[]} dates each date it falls on from PAST_DAYS before today, or next if earlier,
 *   to AHEAD_DAYS after
 * @property {boolean} skips whether it repeats on a day some months lack
 */

/**
 * @typedef {object} Account
 * @property {string} name
 * @property {number} balance in cents, today
 * @property {boolean} credit whether a credit limit, which Actual does not hold, covers its bills,
 *   so that nothing tells whether it may be short
 */

const compact = (date) => date.replaceAll('-', '');
const isBill = (s) => s.high < 0 && !s.transfer;
const named = (labels) => (labels.length < 2 ? labels.join('') : `${labels.slice(0, -1).join(', ')} and ${labels.at(-1)}`);

/**
 * A bill's label as a notice's title carries it: printable ASCII alone, as a
 * header must be, with accents dropped and at most 60 characters. A label
 * with anything else is A bill there, and whole in the body.
 * @param {string} label
 * @returns {string}
 */
export function titled(label) {
  const plain = label.normalize('NFKD').replace(/\p{M}/gu, '').replace(/\s+/g, ' ').trim();
  if (!/^[ -~]+$/.test(plain)) return 'A bill';
  return plain.length > 60 ? `${plain.slice(0, 57).trimEnd()}...` : plain;
}

/**
 * Whether a schedule repeats on a day some months lack, such as the 31st.
 * Actual gives it no date in one of those, so no notice, event or funds
 * check comes for it there. The interface's Last Day, -1, is in every month.
 * @param {unknown} date the schedule's date as Actual holds it: a day, or how it repeats
 * @returns {boolean}
 */
export function skipsMonths(date) {
  const { start, frequency, patterns } = Object(date);
  if (frequency === 'yearly') return start.endsWith('-02-29');
  if (frequency !== 'monthly') return false;
  if (!patterns?.length) return Number(start.slice(8, 10)) > 28;
  const days = patterns.filter((p) => p.type === 'day').map((p) => p.value);
  return days.some((n) => n > 28) && !days.includes(-1);
}

/**
 * The dates still to pay: next, unless a payment is linked to it, and every
 * one after it.
 * @param {Schedule} s
 * @returns {string[]}
 */
export function unpaid(s) {
  const later = s.dates.filter((d) => d > s.next);
  return s.paid ? later : [s.next, ...later];
}

/**
 * @param {Schedule} s a bill
 * @returns {string} such as $80.00, or $90.00 to $120.00 for a range
 */
export function amountText(s) {
  return s.low === s.high ? money(-s.low) : `${money(-s.high)} to ${money(-s.low)}`;
}

/**
 * What an account will hold at the end of a day, from its balance today:
 * less each payment out of it due by then, the day's own included, and more
 * each one into it due before then, as money due in on the day a bill is
 * taken may come after it. A range counts at its worst for the account.
 * Nothing past its date counts, as no one knows when it will be taken.
 * @param {string} accountId
 * @param {string} day YYYY-MM-DD
 * @param {Schedule[]} schedules
 * @param {number} balance in cents, today
 * @param {string} today
 * @returns {number} cents
 */
export function projected(accountId, day, schedules, balance, today) {
  let total = balance;
  for (const s of schedules) {
    const own = s.account?.id === accountId ? s.low : null;
    const other = s.transfer === accountId ? -s.high : null;
    if (own === null && other === null) continue;
    for (const d of unpaid(s)) {
      if (d < today || d > day) continue;
      for (const cents of [own, other]) {
        if (cents !== null && (cents < 0 || d < day)) total += cents;
      }
    }
  }
  return total;
}

/**
 * Each account that may be short: the first day from today to the last a
 * notice looks ahead to on which it may not cover the payments due out of
 * it, with the bills due that day. An account a credit limit covers is never
 * short here, as Actual does not hold its limit.
 * @param {Schedule[]} schedules
 * @param {Map<string, Account>} accounts
 * @param {string} today
 * @param {string} last
 * @returns {Array<{id: string, account: Account, day: string, left: number, due: Schedule[]}>}
 */
export function shortfalls(schedules, accounts, today, last) {
  const out = [];
  for (const [id, account] of accounts) {
    if (account.credit) continue;
    // A transfer is paid by the account at its other end where it is scheduled as money in.
    const debits = schedules.filter((s) => (s.account?.id === id && s.high < 0) || (s.transfer === id && s.low > 0));
    const days = [...new Set(debits.flatMap((s) => unpaid(s).filter((d) => d >= today && d <= last)))].sort();
    for (const day of days) {
      const left = projected(id, day, schedules, account.balance, today);
      if (left >= 0) continue;
      out.push({ id, account, day, left, due: debits.filter((s) => unpaid(s).includes(day)) });
      break;
    }
  }
  return out;
}

/**
 * Today's notices for the household's phones. The sender sends each key
 * once (scripts/notices.py), so a bill coming due has three: from remind days
 * ahead, the day before and the day itself. One with no payment linked
 * LATE_DAYS after its date is told of once, unless more than PAST_DAYS have
 * gone. So is an account that may not cover what is due out of it within
 * remind days, for the first day it may be short. Without amounts, none names
 * an amount or an account. The rent book's own schedule is left to
 * scripts/rent.sh, but its payment counts toward its account.
 * @param {Schedule[]} schedules
 * @param {Map<string, Account>} accounts
 * @param {object} options
 * @param {string} options.today
 * @param {number} options.remind days ahead to first tell of a bill, 0 for the day itself alone
 * @param {boolean} options.amounts whether a notice may carry an amount and an account's name
 * @returns {import('./rentbook.js').Notice[]}
 */
export function notices(schedules, accounts, { today, remind, amounts }) {
  const out = [];
  const now = dayOf(today);
  const last = dateOf(now + remind);
  for (const s of schedules) {
    if (!isBill(s) || s.rent) continue;
    const what = amounts ? ` It is ${amountText(s)}${s.account ? `, from ${s.account.name}` : ''}.` : '';
    const late = now - dayOf(s.next);
    if (!s.paid && late >= LATE_DAYS && late <= PAST_DAYS) {
      out.push({ key: `late:${s.id}-${compact(s.next)}`, title: `${titled(s.label)} not paid`, priority: 4, tags: 'warning',
        body: `${s.label} was due on ${longDate(s.next)}, ${plural(late, 'day')} ago, and no payment in Actual is linked to it. If it was paid, link the payment to its schedule there.${what}` });
    }
    for (const d of unpaid(s).filter((x) => x >= today && x <= last)) {
      const days = dayOf(d) - now;
      const when = days === 0 ? 'today' : days === 1 ? 'tomorrow' : shortDate(d);
      const within = days === 0 ? 'today' : days === 1 ? 'tomorrow' : `in ${plural(days, 'day')}`;
      const which = days === 0 ? 'today' : days === 1 ? 'last' : 'due';
      out.push({ key: `${which}:${s.id}-${compact(d)}`, title: `${titled(s.label)} due ${when}`, priority: 3, tags: 'date',
        body: `${s.label} is due ${within}, ${longDate(d)}.${what}` });
    }
  }
  for (const { id, account, day, left, due } of shortfalls(schedules, accounts, today, last)) {
    const labels = named(due.map((s) => s.label));
    const are = due.length === 1 ? 'is' : 'are';
    const title = due.length === 1 ? `Funds low for ${titled(due[0].label)}` : `Funds low for ${due.length} payments`;
    out.push({ key: `short:${id}-${compact(day)}`, title, priority: 4, tags: 'moneybag',
      body: amounts
        ? `${account.name} holds ${money(account.balance)} and may be ${money(-left)} short on ${longDate(day)}, when ${labels} ${are} due, counting what is due in and out of it by then.`
        : `The account ${labels} ${are} paid from may be short on ${longDate(day)}, counting what is due in and out of it by then.` });
  }
  return out;
}

/**
 * Today's notices as bills.json holds them, each body twice: without amounts
 * and with them. scripts/bills.sh, which knows where it sends, chooses.
 * @param {Schedule[]} schedules
 * @param {Map<string, Account>} accounts
 * @param {{today: string, remind: number}} options
 * @returns {import('./rentbook.js').Written[]}
 */
export function bothBodies(schedules, accounts, { today, remind }) {
  const plain = notices(schedules, accounts, { today, remind, amounts: false });
  const full = notices(schedules, accounts, { today, remind, amounts: true });
  if (plain.length !== full.length || plain.some((n, i) => n.key !== full[i].key || n.title !== full[i].title)) {
    throw new Error('a notice\'s key or title depends on its amounts, so the two bodies cannot be paired');
  }
  return plain.map((n, i) => ({ ...n, full: full[i].body }));
}

/**
 * A TEXT value as iCalendar escapes one, on one line.
 * @param {string} value
 * @returns {string}
 */
function text(value) {
  return String(value).replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/[\\;,]/g, (c) => `\\${c}`);
}

/**
 * A content line folded at 75 octets, as RFC 5545 section 3.1 asks, never
 * inside a character.
 * @param {string} line
 * @returns {string}
 */
export function fold(line) {
  const bytes = Buffer.from(line, 'utf8');
  const parts = [];
  for (let start = 0, limit = 75; start < bytes.length; limit = 74) {
    let end = Math.min(start + limit, bytes.length);
    while (end < bytes.length && (bytes[end] & 0xc0) === 0x80) end--;
    parts.push(bytes.subarray(start, end).toString('utf8'));
    start = end;
  }
  return parts.join('\r\n ');
}

/**
 * Every bill on each day it falls from PAST_DAYS before today to AHEAD_DAYS
 * after, in order. The rent book's schedule is a bill here like any other.
 * @param {Schedule[]} schedules
 * @param {string} today
 * @returns {Array<{d: string, s: Schedule}>}
 */
function events(schedules, today) {
  const now = dayOf(today);
  const [from, to] = [dateOf(now - PAST_DAYS), dateOf(now + AHEAD_DAYS)];
  return schedules.filter(isBill)
    .flatMap((s) => s.dates.filter((d) => d >= from && d <= to).map((d) => ({ d, s })))
    .sort((x, y) => x.d.localeCompare(y.d) || x.s.label.localeCompare(y.s.label) || x.s.id.localeCompare(y.s.id));
}

/**
 * The calendar, as iCalendar (RFC 5545). Each event lasts the day, shows as
 * free time and keeps its UID from run to run, so a phone updates it in
 * place.
 * @param {Schedule[]} schedules
 * @param {{today: string}} options
 * @returns {string}
 */
export function calendar(schedules, { today }) {
  const lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//household//bills//EN', 'CALSCALE:GREGORIAN',
    'X-WR-CALNAME:Bills', 'REFRESH-INTERVAL;VALUE=DURATION:PT4H', 'X-PUBLISHED-TTL:PT4H'];
  for (const { d, s } of events(schedules, today)) {
    const where = s.account ? `From ${s.account.name}, in the budget ${s.budget}.` : `In the budget ${s.budget}.`;
    lines.push('BEGIN:VEVENT', `UID:${s.id}-${compact(d)}@${UID_DOMAIN}`, `DTSTAMP:${compact(today)}T000000Z`,
      `DTSTART;VALUE=DATE:${compact(d)}`, `DTEND;VALUE=DATE:${compact(addDays(d, 1))}`,
      `SUMMARY:${text(`${s.label} ${amountText(s)}`)}`, `DESCRIPTION:${text(where)}`, 'TRANSP:TRANSPARENT', 'END:VEVENT');
  }
  lines.push('END:VCALENDAR');
  return `${lines.map(fold).join('\r\n')}\r\n`;
}

/**
 * Counts for the job's own lines, which name no bill and no amount.
 * @param {Schedule[]} schedules
 * @param {Map<string, Account>} accounts
 * @param {{today: string, remind: number}} options
 * @returns {{bills: number, due: number, late: number, skips: number, short: number, events: number, last: string}}
 */
export function counts(schedules, accounts, { today, remind }) {
  const last = addDays(today, remind);
  const bills = schedules.filter(isBill);
  return {
    bills: bills.length,
    due: bills.reduce((n, s) => n + unpaid(s).filter((d) => d >= today && d <= last).length, 0),
    late: bills.filter((s) => !s.rent && !s.paid && dayOf(today) - dayOf(s.next) >= LATE_DAYS).length,
    skips: schedules.filter((s) => s.skips).length,
    short: shortfalls(schedules, accounts, today, last).length,
    events: events(schedules, today).length,
    last,
  };
}

/**
 * What --show prints, amounts and accounts included: each bill due within
 * SHOW_DAYS, each past its date with no payment linked, each schedule on a
 * day some months lack, and each account that may be short within remind days.
 * @param {Schedule[]} schedules
 * @param {Map<string, Account>} accounts
 * @param {{today: string, remind: number}} options
 * @returns {string}
 */
export function table(schedules, accounts, { today, remind }) {
  const now = dayOf(today);
  const end = dateOf(now + SHOW_DAYS);
  const bills = schedules.filter(isBill);
  const due = bills.flatMap((s) => unpaid(s).filter((d) => d >= today && d <= end).map((d) => ({ d, s })))
    .sort((x, y) => x.d.localeCompare(y.d) || x.s.label.localeCompare(y.s.label));
  const late = bills.filter((s) => !s.paid && s.next < today).sort((x, y) => x.next.localeCompare(y.next));
  const listed = [...due.map(({ s }) => s), ...late];
  const labelWidth = Math.max(0, ...listed.map((s) => s.label.length));
  const amountWidth = Math.max(0, ...listed.map((s) => amountText(s).length));
  const row = (d, s) => `  ${longDate(d).padEnd(16)} ${s.label.padEnd(labelWidth)}  ${amountText(s).padStart(amountWidth)}${s.account ? `  from ${s.account.name}` : ''}`;
  const lines = [due.length ? `Bills due by ${longDate(end)}:` : `No bill is due by ${longDate(end)}.`];
  lines.push(...due.map(({ d, s }) => row(d, s)));
  if (late.length) {
    lines.push('', 'Past their date, with no payment linked:');
    lines.push(...late.map((s) => `${row(s.next, s)}, ${plural(now - dayOf(s.next), 'day')} ago`));
  }
  const skips = schedules.filter((s) => s.skips);
  if (skips.length) lines.push('', 'On a day some months lack, with no date in those:', ...skips.map((s) => `  ${s.label}`));
  const short = shortfalls(schedules, accounts, today, dateOf(now + remind));
  if (short.length) {
    lines.push('', 'May be short:');
    lines.push(...short.map(({ account, day, left }) => `  ${account.name} holds ${money(account.balance)}, and may be ${money(-left)} short on ${longDate(day)}`));
  }
  return lines.join('\n');
}
