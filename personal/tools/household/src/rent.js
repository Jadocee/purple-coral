// rent [--show] [--dry-run]: the rent book (docs/06-household.md, section
// 13), kept in the budget rent is paid from. Each payment is found there by
// the reference the landlord gave, in its imported payee or its notes, where
// Up's feed puts a payment's message. From the last statement and the
// payments since, the job works out where rent stands, then keeps three
// things. A schedule named Rent due, dated the first day not paid for, which
// Actual shows as upcoming in the week before that day, due on it and missed
// after it (getStatus, @actual-app/core 26.12.0). A dashboard page named
// Rent, with an overview and the history. And /data/rent.json, from which
// scripts/rent.sh sends the household's notices.
//
// What it prints carries no amount and no payee, as the timer's journal keeps
// every line, but for --show, which a person runs to read the book. The
// schedule, the cards and the file hold amounts, inside Actual and this VM.

import path from 'node:path';
import * as log from './log.js';
import { api, openBudget, query, saveSchedule, sync } from './actual.js';
import { PREFIX } from './ledger.js';
import { writeWhole } from './files.js';
import { addDays, dayOf, today as todayHere } from './day.js';
import { HISTORY, OVERVIEW, bothBodies, historyCard, overview, rentBook } from './rentbook.js';
import { plural } from './words.js';

/** The schedule the job keeps, by its name. */
export const SCHEDULE = 'Rent due';
/** The dashboard page the job keeps, by its name. */
export const PAGE = 'Rent';
/** The file the job leaves in its data directory for scripts/rent.sh. */
export const FILE = 'rent.json';
/** A statement older than this many days is worth replacing with the next. */
export const STALE_DAYS = 120;
// The days a payment may take to reach the landlord, over a weekend and a
// public holiday, so that a statement dated within them may not hold it.
const IN_TRANSIT = 4;
// Each card's place on the page's grid, which is 12 columns wide.
const LAYOUT = {
  [OVERVIEW]: { x: 0, y: 0, width: 6, height: 7 },
  [HISTORY]: { x: 6, y: 0, width: 6, height: 7 },
};

/**
 * The payments in the open budget that carry a reference: money out, each
 * transaction whole, never a transfer between its own accounts or a row the
 * mirror wrote. A payment carrying two references is the longer one's, so a
 * non-rent reference that holds the rent's stays the non-rent account's.
 * @param {string[]} references
 * @param {string} from the first day to read
 * @param {string} today
 * @returns {Promise<Map<string, Array<import('./rentbook.js').Payment & {accountId: string, payee: string|null}>>>}
 */
async function findPayments(references, from, today) {
  const like = references.flatMap((r) => [{ imported_payee: { $like: `%${r}%` } }, { notes: { $like: `%${r}%` } }]);
  // Each bound an object of its own: ActualQL reads one operator from each
  // (compileConditions, @actual-app/core 26.12.0) and drops the rest unsaid.
  const rows = await query({ date: [{ $gte: from }, { $lte: today }], amount: { $lt: 0 }, transfer_id: null, $or: like },
    ['id', 'date', 'amount', 'account', 'account.name', 'payee', 'imported_payee', 'notes', 'imported_id'], 'none');
  const longest = [...references].sort((x, y) => y.length - x.length);
  const found = new Map(references.map((r) => [r, []]));
  for (const t of rows) {
    if (t.imported_id?.startsWith(PREFIX)) continue;
    const text = [t.imported_payee, t.notes].map((s) => (s ?? '').toLowerCase());
    const reference = longest.find((r) => text.some((s) => s.includes(r.toLowerCase())));
    if (!reference) continue;
    found.get(reference).push({ id: t.id, date: t.date, amount: -t.amount, account: t['account.name'] ?? null, accountId: t.account, payee: t.payee ?? null });
  }
  return found;
}

/**
 * What rent is paid from: the accounts HOUSEHOLD_RENT_FUNDS names, or the
 * one the latest payment came from.
 * @param {string[]} names
 * @param {{accountId: string}|undefined} latest
 * @returns {Promise<{name: string, balance: number}|null>}
 */
async function fundsOf(names, latest) {
  const open = (await api.getAccounts()).filter((a) => !a.closed);
  let chosen;
  if (names.length) {
    chosen = names.map((n) => open.find((a) => a.name === n));
    const missing = names.filter((n, i) => !chosen[i]);
    if (missing.length) {
      log.fail(`the rent budget has no open account named ${missing.join(' or ')}, which HOUSEHOLD_RENT_FUNDS lists`);
      return null;
    }
  } else {
    chosen = open.filter((a) => a.id === latest?.accountId);
    if (!chosen.length) return null;
  }
  let balance = 0;
  for (const a of chosen) balance += await api.getAccountBalance(a.id);
  return { name: chosen.map((a) => a.name).join(' and '), balance };
}

/**
 * The schedule Rent due: once, on the first day not paid for, at the usual
 * payment, to the payee and from the account of the latest payment. A
 * payment Actual links to it marks it paid, and the next run moves it on.
 * @returns {Promise<boolean>} whether it changed
 */
async function keepSchedule(book, latest, dryRun) {
  const conditions = [
    { op: 'is', field: 'date', value: book.due },
    { op: 'isapprox', field: 'amount', value: -book.usual },
  ];
  if (latest?.payee) conditions.push({ op: 'is', field: 'payee', value: latest.payee });
  if (latest?.accountId) conditions.push({ op: 'is', field: 'account', value: latest.accountId });
  const mine = (await api.getSchedules()).find((s) => s.name === SCHEDULE);
  if (mine && typeof mine.date !== 'string') {
    log.fail(`the schedule ${SCHEDULE} repeats, so it is the household's own and not the job's: rename it in Actual, and the next run makes the job's`);
    return false;
  }
  if (mine && !mine.completed && !mine.posts_transaction && mine.date === book.due && mine.amount === -book.usual
      && mine.amountOp === 'isapprox' && (!latest?.payee || mine.payee === latest.payee)
      && (!latest?.accountId || mine.account === latest.accountId)) {
    log.ok(`the schedule ${SCHEDULE} is on ${book.due}`);
    return false;
  }
  if (dryRun) {
    log.note(`would ${mine ? 'move' : 'make'} the schedule ${SCHEDULE}, on ${book.due}`);
    return false;
  }
  await saveSchedule(mine
    ? { id: mine.id, name: SCHEDULE, posts_transaction: false, completed: false }
    : { name: SCHEDULE, posts_transaction: false }, conditions);
  log.set(`${mine ? 'moved' : 'made'} the schedule ${SCHEDULE}, on ${book.due}`);
  return true;
}

/**
 * The dashboard page Rent and the job's two cards on it, each known by its
 * first line. A card the household adds there is left alone.
 * @param {Record<string, string>} cards markdown by its first line
 * @returns {Promise<boolean>} whether anything changed
 */
async function keepPage(cards, dryRun) {
  let page = (await api.getDashboardPages()).find((p) => p.name === PAGE);
  if (!page && dryRun) {
    log.note(`would make the dashboard page ${PAGE}`);
    return false;
  }
  let changed = false;
  if (!page) {
    page = { id: await api.createDashboardPage(PAGE) };
    log.set(`made the dashboard page ${PAGE}`);
    changed = true;
  }
  const widgets = await api.getDashboardWidgets(page.id);
  for (const [mark, content] of Object.entries(cards)) {
    const have = widgets.find((w) => w.type === 'markdown-card' && String(w.meta?.content ?? '').split('\n')[0] === mark);
    const name = mark.replace(/^#+\s*/, '');
    if (have?.meta.content === content) continue;
    if (dryRun) {
      log.note(`would ${have ? 'update' : 'add'} the card ${name}`);
      continue;
    }
    if (have) await api.updateDashboardWidget({ id: have.id, meta: { ...have.meta, content } });
    else await api.addDashboardWidget({ type: 'markdown-card', dashboard_page_id: page.id, ...LAYOUT[mark], meta: { content } });
    changed = true;
  }
  if (changed) log.set(`wrote the dashboard page ${PAGE}`);
  else log.ok(`the dashboard page ${PAGE} is current`);
  return changed;
}

/**
 * @param {{rent: import('./config.js').Rent, dataDir: string}} config
 * @param {{show: boolean, dryRun: boolean}} options
 */
export async function rent(config, { show, dryRun }) {
  const r = config.rent;
  const today = todayHere();
  await openBudget(r.budget.budget, r.budget.e2ePassword);

  // The year's payments for the overview's summary, and all since the
  // statement, however old.
  const yearAgo = addDays(today, -365);
  const from = r.terms.statement < yearAgo ? r.terms.statement : yearAgo;
  const found = await findPayments([r.reference, ...(r.other ? [r.other.reference] : [])], from, today);
  const payments = found.get(r.reference);
  const book = rentBook(r.terms, payments, today);
  const other = r.other ? rentBook(r.other.terms, found.get(r.other.reference), today) : null;
  const latest = [...payments].sort((x, y) => y.date.localeCompare(x.date) || y.id.localeCompare(x.id))[0];
  const funds = await fundsOf(r.funds, latest);

  const standing = book.ahead > 0 ? `${plural(book.ahead, 'day')} ahead` : book.ahead === 0 ? 'which is today' : `${plural(-book.ahead, 'day')} behind`;
  (book.ahead >= 0 ? log.ok : log.note)(`rent is paid to ${book.paidTo}, ${standing}, with ${plural(book.payments.length, 'payment')} found since the statement of ${r.terms.statement}`);
  if (dayOf(today) - dayOf(r.terms.statement) > STALE_DAYS) {
    log.note(`the statement is ${dayOf(today) - dayOf(r.terms.statement)} days old: set HOUSEHOLD_RENT_STATEMENT and HOUSEHOLD_RENT_OWING from the next one (docs/06-household.md, section 13)`);
  }
  for (const [reference, owing] of [[r.reference, 'HOUSEHOLD_RENT_OWING'], [r.other?.reference, 'HOUSEHOLD_RENT_OTHER_OWING']]) {
    for (const p of found.get(reference) ?? []) {
      const before = dayOf(r.terms.statement) - dayOf(p.date);
      if (before < 0 || before > IN_TRANSIT) continue;
      log.note(`the payment of ${p.date} is taken as in the statement's balance: if the statement does not list it, take its amount off ${owing} (docs/06-household.md, section 13)`);
    }
  }
  if (!latest) log.note(`no payment in the budget "${r.budget.budget}" carries HOUSEHOLD_RENT_REFERENCE since ${from}`);

  const card = overview(book, { history: payments, funds, other });
  const history = historyCard(book);
  const said = bothBodies(book, { remind: r.remind, funds, other });
  if (!dryRun) {
    const state = { today, paidTo: book.paidTo, ahead: book.ahead, due: book.due, notices: said };
    if (writeWhole(path.join(config.dataDir, FILE), `${JSON.stringify(state, null, 2)}\n`)) {
      log.set(`wrote ${FILE}, with ${plural(said.length, 'notice')} for today`);
    } else {
      log.ok(`${FILE} is current, with ${plural(said.length, 'notice')} for today`);
    }
  }
  // Each in turn, so a schedule Actual refuses still leaves the page written.
  let changed = false;
  for (const keep of [() => keepSchedule(book, latest, dryRun), () => keepPage({ [OVERVIEW]: card, [HISTORY]: history }, dryRun)]) {
    try {
      changed = (await keep()) || changed;
    } catch (e) {
      log.fail(e?.message || String(e));
    }
  }
  if (changed) await sync();
  if (show) {
    log.answer('');
    log.answer(card);
    log.answer('');
    log.answer(history);
  }
}
