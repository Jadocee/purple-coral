// bills [--show] [--dry-run]: every bill scheduled in Actual
// (docs/06-household.md, section 14), in each budget HOUSEHOLD_BILLS_BUDGETS
// names. Each schedule is read as Actual's own service reads it, with the
// dates it falls on and whether a payment is linked to the first, and each
// account it names with its balance. From these the job writes
// /data/bills.json, today's notices for scripts/bills.sh, and
// /data/calendar/bills.ics, the calendar the bills service serves. It changes
// nothing in Actual.
//
// What it prints carries no amount and no payee, as the timer's journal keeps
// every line, but for --show, which a person runs to read the bills.

import fs from 'node:fs';
import path from 'node:path';
import * as log from './log.js';
import { api, openBudget, query } from './actual.js';
import { writeWhole } from './files.js';
import { SCHEDULE as RENT_SCHEDULE } from './rent.js';
import { AHEAD_DAYS, LATE_DAYS, PAST_DAYS, bothBodies, calendar, counts, skipsMonths, table } from './billbook.js';
import { addDays, today as todayHere } from './day.js';
import { longDate } from './rentbook.js';
import { plural } from './words.js';

/** The file the job leaves in its data directory for scripts/bills.sh. */
export const FILE = 'bills.json';
/** The calendar, under the data directory, in the folder the bills service mounts. */
export const CALENDAR = path.join('calendar', 'bills.ics');

/**
 * The first day a payment linked to a schedule's next date counts from: the
 * day itself for a schedule whose date is exact or that posts its own
 * transaction, else two days before (getScheduleOccurrenceMatchStartDate,
 * @actual-app/core 26.12.0).
 * @param {{next_date: string, posts_transaction: boolean, _conditions?: Array<{field: string, op: string}>}} s
 * @returns {string}
 */
function matchFrom(s) {
  const exact = (s._conditions ?? []).find((c) => c.field === 'date')?.op === 'is';
  return exact || s.posts_transaction ? s.next_date : addDays(s.next_date, -2);
}

/**
 * A schedule's amount as the lowest and highest it may be, in cents.
 * @param {unknown} amount
 * @param {string} op
 * @returns {{low: number, high: number}|null} null for an amount Actual would not have written
 */
function bounds(amount, op) {
  const values = op === 'isbetween' && amount && typeof amount === 'object'
    ? [Number(amount.num1), Number(amount.num2)]
    : [Number(amount)];
  if (!values.every(Number.isInteger)) return null;
  return { low: Math.min(...values), high: Math.max(...values) };
}

/**
 * The open budget's schedules, those not completed on an open account or on
 * none, as Actual's own service selects them (advanceSchedulesService,
 * @actual-app/core 26.12.0), and the accounts they name, each with its
 * balance today.
 * @param {string} budget the budget's name, for each schedule and for what is printed
 * @param {string} today
 * @param {string[]} credit the accounts, by name, a credit limit covers
 * @returns {Promise<{schedules: import('./billbook.js').Schedule[], accounts: Map<string, import('./billbook.js').Account>,
 *   names: string[]}>} names: every open account's
 */
async function readBudget(budget, today, credit) {
  const { data } = await api.aqlQuery(api.q('schedules')
    .filter({ completed: false, $or: [{ '_account.closed': false }, { _account: null }] })
    .select('*'));
  const live = data.filter((s) => typeof s.next_date === 'string');
  const linked = live.length
    ? await query({ $or: live.map((s) => ({ $and: { schedule: s.id, date: { $gte: matchFrom(s) } } })) }, ['schedule'])
    : [];
  const paid = new Set(linked.map((t) => t.schedule));
  const payees = new Map((await api.getPayees()).map((p) => [p.id, p]));
  const open = new Map((await api.getAccounts()).filter((a) => !a.closed).map((a) => [a.id, a]));
  const end = addDays(today, AHEAD_DAYS);
  const from = addDays(today, -PAST_DAYS);

  const schedules = [];
  let odd = 0;
  for (const s of live) {
    const range = bounds(s._amount, s._amountOp);
    if (!range) {
      odd += 1;
      continue;
    }
    let dates;
    try {
      dates = await api.getScheduleDates(s._date, { start: s.next_date < from ? s.next_date : from, end });
    } catch {
      // Its next date alone, as Actual shows it, so the bill is still told of.
      odd += 1;
      dates = [s.next_date];
    }
    const payee = payees.get(s._payee);
    const transfer = payee?.transfer_acct && open.has(payee.transfer_acct) ? payee.transfer_acct : null;
    const account = open.get(s._account);
    schedules.push({
      id: s.id,
      label: (s.name || payee?.name || 'A bill').trim(),
      budget,
      account: account ? { id: account.id, name: account.name } : null,
      ...range,
      transfer,
      rent: s.name === RENT_SCHEDULE,
      next: s.next_date,
      paid: paid.has(s.id),
      dates,
      skips: skipsMonths(s._date),
    });
  }
  if (odd) log.note(`${plural(odd, 'schedule')} in the budget "${budget}" ${odd === 1 ? 'has' : 'have'} an amount or a date the job cannot read whole: make bills shows what it made of each`);

  const named = new Set(schedules.flatMap((s) => [s.account?.id, s.transfer]).filter(Boolean));
  const accounts = new Map();
  for (const id of named) {
    const { name } = open.get(id);
    accounts.set(id, { name, balance: await api.getAccountBalance(id), credit: credit.includes(name) });
  }
  return { schedules, accounts, names: [...open.values()].map((a) => a.name) };
}

/**
 * @param {{bills: import('./config.js').Bills, dataDir: string}} config
 * @param {{show: boolean, dryRun: boolean}} options
 */
export async function bills(config, { show, dryRun }) {
  const { budgets, remind, credit } = config.bills;
  const today = todayHere();
  const schedules = [];
  const accounts = new Map();
  const names = new Set();
  for (const b of budgets) {
    await openBudget(b.budget, b.e2ePassword);
    const read = await readBudget(b.budget, today, credit);
    schedules.push(...read.schedules);
    for (const [id, a] of read.accounts) accounts.set(id, a);
    for (const n of read.names) names.add(n);
  }
  const missing = credit.filter((n) => !names.has(n));
  if (missing.length) log.fail(`no budget the bills are read from has an open account named ${missing.join(' or ')}, which HOUSEHOLD_BILLS_CREDIT lists`);
  schedules.sort((x, y) => x.next.localeCompare(y.next) || x.label.localeCompare(y.label) || x.id.localeCompare(y.id));

  const n = counts(schedules, accounts, { today, remind });
  log.ok(`${plural(n.bills, 'bill')} scheduled in ${plural(budgets.length, 'budget')}, ${plural(n.due, 'payment')} of them due by ${longDate(n.last)}`);
  if (n.late) log.note(`${plural(n.late, 'bill')} ${LATE_DAYS} or more days past ${n.late === 1 ? 'its' : 'their'} date with no payment linked: make bills shows which`);
  if (n.skips) log.note(`${plural(n.skips, 'schedule')} ${n.skips === 1 ? 'repeats on a day some months lack and has' : 'repeat on a day some months lack and have'} no date in those: make bills shows which`);
  if (n.short) log.note(`${plural(n.short, 'account')} may not cover what is due out of ${n.short === 1 ? 'it' : 'them'} by ${longDate(n.last)}: make bills shows which`);

  const said = bothBodies(schedules, accounts, { today, remind });
  const ics = calendar(schedules, { today });
  if (dryRun) {
    log.note(`would write ${FILE}, with ${plural(said.length, 'notice')} for today, and ${CALENDAR}, with ${plural(n.events, 'event')}`);
  } else {
    const wrote = writeWhole(path.join(config.dataDir, FILE), `${JSON.stringify({ today, notices: said }, null, 2)}\n`);
    (wrote ? log.set : log.ok)(`${wrote ? `wrote ${FILE}` : `${FILE} is current`}, with ${plural(said.length, 'notice')} for today`);
    fs.mkdirSync(path.join(config.dataDir, path.dirname(CALENDAR)), { recursive: true, mode: 0o750 });
    const fed = writeWhole(path.join(config.dataDir, CALENDAR), ics);
    (fed ? log.set : log.ok)(`${fed ? `wrote ${CALENDAR}` : `${CALENDAR} is current`}, with ${plural(n.events, 'event')}`);
  }
  if (show) {
    log.answer('');
    log.answer(table(schedules, accounts, { today, remind }));
  }
}
