// The rent book, end to end: the job's rent command against a real
// actual-server at the pinned version, in two budgets made through the API
// as household.test.mjs makes them. Rent is paid from the first. Each
// payment carries a made-up reference in its imported payee or its notes, as
// a bank's file or Up's feed leaves it, and one arrives through Up's feed.
// Beside them are rows that carry the reference and are no payment: money
// in, a transfer, the mirror's own row, a row deleted, one dated after today
// and one in the other budget. What the job writes is held to what
// rentbook.js makes of the payments it should find, so a row found wrongly,
// or missed, changes a card. The steps run in order and build on each other,
// as the household's own use would.
//
//   npm test                                     the job from src/, with node
//   HOUSEHOLD_TEST_IMAGE=personal-household:26.12.0 npm test
//                                                the job in its built image

import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import api from '@actual-app/api';
import { quietConsole } from '../src/log.js';
import { HISTORY, OVERVIEW, bothBodies, historyCard, longDate, overview, rentBook } from '../src/rentbook.js';
import { ENGINE, OWN_IDS, startServer, stopServers } from './server.mjs';

const TZ = 'Australia/Sydney';
process.env.TZ = TZ;

const here = path.dirname(fileURLToPath(import.meta.url));
const MAIN = path.join(here, '..', 'src', 'main.js');
const CONFIG = path.resolve(here, '..', '..', '..', 'config', 'static', 'household');
const IMAGE = process.env.HOUSEHOLD_TEST_IMAGE || '';
const PREFIX = process.env.HOUSEHOLD_TEST_PREFIX || 'household-rent-test';
const A = 'Rent test A';
const B = 'Rent test B';
const REFERENCE = 'RENT4711';
const OTHER = 'RENT4711NR';
// What docs/06-household.md, section 13, names, written out here so that a
// rename in the job fails the test.
const SCHEDULE = 'Rent due';
const PAGE = 'Rent';
const LAYOUT = { [OVERVIEW]: { x: 0, y: 0, width: 6, height: 7 }, [HISTORY]: { x: 6, y: 0, width: 6, height: 7 } };

/** n days ago, local time, as Actual writes dates. */
function day(n) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

/** A wall-clock time in TZ on a YYYY-MM-DD date, with the offset Up gives it then. */
function upTime(date, time) {
  const offset = -new Date(`${date}T${time}`).getTimezoneOffset();
  const abs = Math.abs(offset);
  return `${date}T${time}${offset < 0 ? '-' : '+'}${String(Math.floor(abs / 60)).padStart(2, '0')}:${String(abs % 60).padStart(2, '0')}`;
}

// The statement: 1,500.00 owed on its day, at 455.00 a week charged on
// Mondays and paid each fortnight. The three payments since it come to less
// than the weeks charged, whichever weekday the test runs on, so the book
// starts at least two days behind.
const TERMS = { statement: day(30), owing: 150000, weekly: 45500, chargeDay: 1, every: 14 };
const OTHER_TERMS = { statement: day(30), owing: 12000, weekly: 2000, chargeDay: 1, every: 14 };
// The rows each book should find, by the import ID the harness gave them.
// csv-pre is before the statement, so it is in the year's summary alone.
const RENT = ['csv-pre', 'csv-p1', 'csv-p2', 'up:up-rent-1'];
const NON_RENT = ['csv-nr'];
const UP_OPENING = 200000;

let server;
let work;
let feeds;
let lib;
const syncId = {};
let env;

// As household.test.mjs: on SIGINT or SIGTERM the server and the work
// directory go first, and the process then ends by that signal.
function onSignal(signal) {
  stopServers();
  if (work) fs.rmSync(work, { recursive: true, force: true });
  process.off('SIGINT', onSignal).off('SIGTERM', onSignal);
  process.kill(process.pid, signal);
}
process.on('SIGINT', onSignal).on('SIGTERM', onSignal);
for (const stream of [process.stdout, process.stderr]) stream.on('error', () => {});

const row = (importedId, n, amount, fields = {}) => ({ date: day(n), amount, payee_name: 'Housing Co', imported_id: importedId, ...fields });

before(async () => {
  quietConsole(false);
  server = await startServer(PREFIX);
  work = fs.mkdtempSync(path.join(os.tmpdir(), 'household-rent-test-'));
  fs.mkdirSync(path.join(work, 'job'));
  fs.mkdirSync(path.join(work, 'harness'));
  // As host-prep.sh makes it, before Docker could make it as root.
  feeds = path.join(work, 'job', 'feeds');
  fs.mkdirSync(feeds, { mode: 0o750 });
  env = {
    TZ,
    ACTUAL_SERVER_URL: server.url,
    HOUSEHOLD_TOKEN: server.token,
    HOUSEHOLD_DATA_DIR: path.join(work, 'job'),
    HOUSEHOLD_CONFIG_DIR: CONFIG,
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_BUDGET: A,
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_BUDGET: B,
    HOUSEHOLD_UP: 'true',
    HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending',
    HOUSEHOLD_A_UP_SINCE: day(40),
    HOUSEHOLD_RENT_REFERENCE: REFERENCE,
    HOUSEHOLD_RENT_STATEMENT: TERMS.statement,
    HOUSEHOLD_RENT_OWING: '1500.00',
    HOUSEHOLD_RENT_WEEKLY: '455.00',
    HOUSEHOLD_RENT_OTHER_REFERENCE: OTHER,
    HOUSEHOLD_RENT_OTHER_OWING: '120.00',
    HOUSEHOLD_RENT_OTHER_WEEKLY: '20.00',
  };
  lib = await api.init({ serverURL: server.url, dataDir: path.join(work, 'harness'), sessionToken: server.token });

  await lib.send('create-budget', { budgetName: A });
  const id = {};
  for (const name of ['Everyday', 'Saver', 'Up Spending', 'IOU Bob']) id[name] = await api.createAccount({ name, offbudget: false }, 0);
  const toSaver = (await api.getPayees()).find((p) => p.transfer_acct === id.Saver).id;
  await api.importTransactions(id.Everyday, [
    row('csv-open', 50, 500000, { payee_name: 'Statement' }),
    row('csv-pre', 44, -90500, { imported_payee: `HOUSING CO ${REFERENCE}` }),
    // The reference in the notes alone, in lower case.
    row('csv-p1', 27, -90500, { imported_payee: 'Housing Co', notes: `ref ${REFERENCE.toLowerCase()}` }),
    row('csv-refund', 20, 5000, { imported_payee: `Housing Co ${REFERENCE} refund` }),
    // Split in Actual, its lines carrying the reference too: the payment is
    // the whole, once.
    row('csv-p2', 13, -95500, {
      imported_payee: `Housing Co ${REFERENCE}`,
      subtransactions: [{ amount: -90500, notes: `${REFERENCE} rent` }, { amount: -5000, notes: `${REFERENCE} parking` }],
    }),
    row('csv-xfer', 10, -30000, { payee_name: undefined, payee: toSaver, notes: `${REFERENCE} put aside` }),
    row('csv-nr', 6, -8000, { imported_payee: `Housing Co ${OTHER}` }),
    row('csv-gone', 4, -90500, { imported_payee: `Housing Co ${REFERENCE}` }),
    row('csv-later', -5, -90500, { imported_payee: `Housing Co ${REFERENCE}` }),
  ]);
  await api.importTransactions(id['Up Spending'], [row('csv-open-up', 41, UP_OPENING, { payee_name: 'Statement' })]);
  await api.importTransactions(id['IOU Bob'], [row('mirror:test:rent', 12, -90500, { imported_payee: `Housing Co ${REFERENCE}` })]);
  const gone = (await api.getTransactions(id.Everyday, '2000-01-01', '2999-12-31')).find((t) => t.imported_id === 'csv-gone');
  await api.deleteTransaction(gone.id);
  await api.sync();
  await lib.send('close-budget');

  await lib.send('create-budget', { budgetName: B });
  const everyday = await api.createAccount({ name: 'B Everyday', offbudget: false }, 0);
  await api.importTransactions(everyday, [
    row('csv-open-b', 50, 300000, { payee_name: 'Statement' }),
    row('csv-b-rent', 5, -90500, { imported_payee: `Housing Co ${REFERENCE}` }),
  ]);
  await api.sync();
  await lib.send('close-budget');
  for (const b of await api.getBudgets()) if (b.state === 'remote') syncId[b.name] = b.groupId;
  assert.ok(syncId[A] && syncId[B], 'both test budgets reached the server');

  // What up-fetch would have written of Alice's Spending: a payment whose
  // message carries the reference, as a payment made in the Up app does.
  fs.mkdirSync(path.join(feeds, 'A'), { mode: 0o750 });
  const at = upTime(day(2), '12:00:00');
  const feed = {
    version: 1,
    partner: 'A',
    from: day(40),
    accounts: [{
      up: 'Spending',
      upId: 'a-spend',
      settledBalance: UP_OPENING - 90500,
      transactions: [{
        id: 'up-rent-1', status: 'SETTLED', createdAt: at, settledAt: at, amount: -90500, description: 'Housing Co', rawText: null,
        message: REFERENCE, note: null, category: null, transferAccount: null, foreign: null, cashback: null,
      }],
    }],
  };
  fs.writeFileSync(path.join(feeds, 'A', 'up-20260101T000000Z-0000abcd.json'), JSON.stringify(feed), { mode: 0o600 });
});

after(async () => {
  let timer;
  try {
    await Promise.race([api.shutdown(), new Promise((resolve) => { timer = setTimeout(resolve, 60_000); })]);
  } finally {
    clearTimeout(timer);
    stopServers();
    if (work) fs.rmSync(work, { recursive: true, force: true });
  }
});

function run(command, argv, vars) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, argv, { env: vars });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    child.on('error', reject);
    child.on('close', (code) => resolve({ code, out }));
  });
}

const contained = ['--user', `${process.getuid()}:${process.getgid()}`, '--read-only', '--tmpfs', '/tmp', '--cap-drop', 'ALL',
  '--security-opt', 'no-new-privileges:true', '--init'];

/** Runs the job and resolves to its exit code and everything it printed. */
function job(args, extra = {}) {
  const vars = { ...env, ...extra };
  if (!IMAGE) return run(process.execPath, [MAIN, ...args], { ...process.env, ...vars });
  // As the stack runs it, sharing the server's network namespace instead of
  // personal_apps. Values reach the engine through its environment, not argv.
  vars.ACTUAL_SERVER_URL = 'http://127.0.0.1:5006';
  vars.HOUSEHOLD_DATA_DIR = '/data';
  vars.HOUSEHOLD_CONFIG_DIR = '/config';
  return run(ENGINE, ['run', '--rm', ...OWN_IDS, '--network', `container:${server.name}`, ...contained,
    '-v', `${path.join(work, 'job')}:/data`, '-v', `${CONFIG}:/config:ro`,
    ...Object.keys(vars).flatMap((k) => ['-e', k]), IMAGE, ...args], { ...process.env, ...vars });
}

/**
 * As household.test.mjs: waits, if need be, for the server to allow the
 * requests a step makes, from the harness's address and, for the job in its
 * image, from the server's own loopback.
 */
async function headroom(requests) {
  const r = await fetch(`${server.url}/health`);
  await r.arrayBuffer();
  const counts = [[r.headers.get('ratelimit-remaining'), r.headers.get('ratelimit-reset')]];
  if (IMAGE) counts.push(execFileSync(ENGINE, ['exec', server.name, 'node', '-e', ASK_LOOPBACK], { encoding: 'utf8' }).trim().split(' '));
  const wait = Math.max(0, ...counts.filter(([left]) => Number(left) < requests).map(([, reset]) => Number(reset) + 1));
  if (wait) await sleep(wait * 1000);
}

const ASK_LOOPBACK = `fetch('http://127.0.0.1:5006/health').then(async (a) => {
  await a.arrayBuffer();
  console.log(a.headers.get('ratelimit-remaining'), a.headers.get('ratelimit-reset'));
});`;

/** Opens budget A in the harness's own copy, synced with what the job wrote. */
async function openA() {
  await api.downloadBudget(syncId[A]);
  const accounts = await api.getAccounts();
  const id = (n) => accounts.find((x) => x.name === n)?.id;
  return {
    id,
    accounts,
    balance: (n) => api.getAccountBalance(id(n)),
    schedule: async () => (await api.getSchedules()).find((s) => s.name === SCHEDULE),
    page: async () => {
      const page = (await api.getDashboardPages()).find((p) => p.name === PAGE);
      return page ? { id: page.id, widgets: await api.getDashboardWidgets(page.id) } : null;
    },
  };
}

const cardsOf = (widgets) => Object.fromEntries(widgets.filter((w) => w.type === 'markdown-card')
  .map((w) => [String(w.meta?.content ?? '').split('\n')[0], w]));

/**
 * What the job should have made of budget A: the payments by the import IDs
 * the harness gave them, read back through the harness, put through
 * rentbook.js as the job would.
 * @param {{rent?: string[], other?: string[], funds?: string[]}} options
 */
async function expected({ rent = RENT, other = NON_RENT, funds = [] } = {}) {
  const b = await openA();
  const all = [];
  for (const a of b.accounts) {
    for (const t of await api.getTransactions(a.id, '2000-01-01', '2999-12-31')) all.push({ ...t, accountName: a.name });
  }
  const found = (ids) => ids.map((importedId) => {
    const t = all.find((x) => x.imported_id === importedId);
    assert.ok(t, `the harness has no row ${importedId}`);
    return { id: t.id, date: t.date, amount: -t.amount, account: t.accountName, accountId: t.account, payee: t.payee };
  });
  const payments = found(rent);
  const book = rentBook(TERMS, payments, day(0));
  const otherBook = rentBook(OTHER_TERMS, found(other), day(0));
  const latest = [...payments].sort((x, y) => y.date.localeCompare(x.date) || y.id.localeCompare(x.id))[0];
  const named = funds.length ? funds : [latest.account];
  let balance = 0;
  for (const n of named) balance += await b.balance(n);
  const held = { name: named.join(' and '), balance };
  return {
    book,
    latest,
    cards: { [OVERVIEW]: overview(book, { history: payments, funds: held, other: otherBook }), [HISTORY]: historyCard(book) },
    state: { today: day(0), paidTo: book.paidTo, ahead: book.ahead, due: book.due,
      notices: bothBodies(book, { remind: 2, funds: held, other: otherBook }) },
  };
}

const RENT_JSON = () => path.join(work, 'job', 'rent.json');
const readState = () => JSON.parse(fs.readFileSync(RENT_JSON(), 'utf8'));

/** The schedule, the page and rent.json, each as the expected book has them. */
async function holds(e) {
  const b = await openA();
  const s = await b.schedule();
  assert.ok(s, `no schedule ${SCHEDULE}`);
  assert.equal(s.date, e.book.due, 'the schedule is on the first day not paid for');
  assert.equal(s.next_date, e.book.due);
  assert.equal(s.amount, -e.book.usual);
  assert.equal(s.amountOp, 'isapprox');
  assert.equal(s.payee, e.latest.payee, 'the schedule is to the latest payment\'s payee');
  assert.equal(s.account, e.latest.accountId, 'and from its account');
  assert.equal(s.completed, false);
  assert.equal(s.posts_transaction, false);
  const page = await b.page();
  assert.ok(page, `no dashboard page ${PAGE}`);
  const cards = cardsOf(page.widgets);
  for (const [mark, content] of Object.entries(e.cards)) {
    assert.ok(cards[mark], `no card ${mark}`);
    assert.equal(cards[mark].meta.content, content, `the card ${mark}`);
    const { x, y, width, height } = cards[mark];
    assert.deepEqual({ x, y, width, height }, LAYOUT[mark]);
  }
  assert.deepEqual(readState(), e.state);
  assert.equal(fs.statSync(RENT_JSON()).mode & 0o777, 0o600);
}

// No line the job prints may carry an amount, a payee or the reference,
// but for what --show prints after them.
const quiet = (out) => {
  assert.doesNotMatch(out, /\d+\.\d\d/, 'printed an amount');
  assert.doesNotMatch(out, /HOUSING|RENT4711/i, 'printed a payee or the reference');
};
// Nor may a notice's title or plain body, which scripts/rent.sh sends to a
// third party's URL: its full body alone carries them.
const discreet = (state) => {
  for (const n of state.notices) assert.doesNotMatch(`${n.title} ${n.body}`, /\$|\d+\.\d\d|Housing|Everyday|Saver|Up Spending|RENT4711/i, n.key);
};

// --- the steps ----------------------------------------------------------------

test('a rent configuration that cannot work is refused before anything connects', async () => {
  let r = await job(['rent'], {
    HOUSEHOLD_RENT_REFERENCE: 'R47', HOUSEHOLD_RENT_STATEMENT: '2026-02-30', HOUSEHOLD_RENT_OWING: '12,50', HOUSEHOLD_RENT_WEEKLY: '0',
    HOUSEHOLD_RENT_CHARGE_DAY: 'Mon day', HOUSEHOLD_RENT_EVERY: '10', HOUSEHOLD_RENT_FUNDS: 'Saver,,Saver',
    HOUSEHOLD_RENT_BUDGET: 'C',
  });
  assert.equal(r.code, 2);
  for (const line of [
    'HOUSEHOLD_RENT_BUDGET=C is not A, B or JOINT',
    'HOUSEHOLD_RENT_REFERENCE is shorter than 4 characters, which would match ordinary payments',
    'HOUSEHOLD_RENT_STATEMENT=2026-02-30 is not a date as YYYY-MM-DD',
    'HOUSEHOLD_RENT_OWING is not an amount, such as 1234.50 or -80.00 in credit',
    'HOUSEHOLD_RENT_WEEKLY is not an amount, such as 455.00',
    'HOUSEHOLD_RENT_CHARGE_DAY=Mon day is not a weekday, such as Monday',
    'HOUSEHOLD_RENT_EVERY=10 is not 7, 14, 21 or 28 days',
    'HOUSEHOLD_RENT_FUNDS has an empty name between commas',
    'HOUSEHOLD_RENT_FUNDS names an account twice',
  ]) assert.ok(r.out.split('\n').includes(`FAIL  ${line}`), line);
  assert.doesNotMatch(r.out, /12,50/, 'a mistyped amount is kept out of the journal');

  r = await job(['rent'], { HOUSEHOLD_RENT_BUDGET: 'JOINT', HOUSEHOLD_RENT_REMIND: '14', HOUSEHOLD_RENT_OTHER_REFERENCE: 'rent4711',
    HOUSEHOLD_RENT_WEEKLY: '', HOUSEHOLD_RENT_STATEMENT: day(-3) });
  assert.equal(r.code, 2);
  for (const line of [
    'HOUSEHOLD_RENT_BUDGET is JOINT, and HOUSEHOLD_JOINT_BUDGET is empty',
    'HOUSEHOLD_RENT_REMIND=14 is not a whole number of days fewer than HOUSEHOLD_RENT_EVERY',
    'HOUSEHOLD_RENT_OTHER_REFERENCE is HOUSEHOLD_RENT_REFERENCE, so no payment could tell the two accounts apart',
    'HOUSEHOLD_RENT_WEEKLY is empty',
    `HOUSEHOLD_RENT_STATEMENT=${day(-3)} is after today, ${day(0)}`,
  ]) assert.ok(r.out.split('\n').includes(`FAIL  ${line}`), line);

  r = await job(['rent'], { HOUSEHOLD_RENT_OTHER_REFERENCE: '', HOUSEHOLD_RENT_OTHER_OWING: '' });
  assert.equal(r.code, 2);
  assert.match(r.out, /^FAIL  HOUSEHOLD_RENT_OTHER_OWING and HOUSEHOLD_RENT_OTHER_WEEKLY need HOUSEHOLD_RENT_OTHER_REFERENCE, the non-rent account's own reference$/m);
  r = await job(['rent'], { HOUSEHOLD_RENT_OTHER_OWING: '' });
  assert.equal(r.code, 2);
  assert.match(r.out, /^FAIL  HOUSEHOLD_RENT_OTHER_OWING is empty$/m);

  for (const args of [['rent', '--show', '--show'], ['rent', '--check'], ['rent', 'now']]) {
    r = await job(args);
    assert.equal(r.code, 2, args.join(' '));
    assert.match(r.out, /^usage: household .* \| rent \[--show\] \[--dry-run\]( \|.*)?$/m);
  }
  assert.ok(!fs.existsSync(RENT_JSON()), 'a refused run wrote nothing');
  assert.equal(fs.readdirSync(path.join(feeds, 'A')).length, 1, 'nor imported the feed');
});

test('the first run imports the feed, finds the payments and keeps the schedule, the page and rent.json', async () => {
  await headroom(150);
  const r = await job(['rent']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, /^SET   Alice's Up Spending: 1 transaction added from Up, 0 matched to rows already there$/m);
  assert.match(r.out, /^OK    Alice's fed accounts hold Up's balances, without its holds$/m);
  const e = await expected();
  assert.ok(e.book.ahead <= -2, 'the fixture starts the book behind');
  assert.match(r.out, new RegExp(`^note  rent is paid to ${e.book.paidTo}, ${-e.book.ahead} days behind, with 3 payments found since the statement of ${TERMS.statement}$`, 'm'));
  assert.match(r.out, new RegExp(`^SET   made the schedule ${SCHEDULE}, on ${e.book.due}$`, 'm'));
  assert.match(r.out, new RegExp(`^SET   made the dashboard page ${PAGE}$`, 'm'));
  assert.match(r.out, /^SET   wrote rent\.json, with 3 notices for today$/m);
  await holds(e);

  const state = readState();
  discreet(state);
  assert.deepEqual(state.notices.map((n) => n.key.split(':')[0]), ['behind', 'paid', 'other']);
  const paid = state.notices.find((n) => n.key.startsWith('paid:'));
  assert.equal(paid.key, `paid:${e.latest.id}`, 'the payment through Up is the latest');
  assert.match(paid.body, /It is not a whole number of weeks' rent, so the account drifts\.$/);
  // Two notes, the split's lines, carry the reference too, and the whole is
  // one payment of its full amount.
  assert.equal(e.book.payments.find((p) => p.amount === 95500)?.account, 'Everyday');
});

test('a second run changes nothing', async () => {
  await headroom(150);
  const before = (await (await openA()).page()).widgets;
  const r = await job(['rent']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.doesNotMatch(r.out, /^SET /m);
  const e = await expected();
  assert.match(r.out, new RegExp(`^OK    the schedule ${SCHEDULE} is on ${e.book.due}$`, 'm'));
  assert.match(r.out, new RegExp(`^OK    the dashboard page ${PAGE} is current$`, 'm'));
  assert.match(r.out, /^OK    rent\.json is current, with 3 notices for today$/m);
  assert.match(r.out, /^OK    Alice's Up feed: nothing new to import$/m);
  assert.deepEqual((await (await openA()).page()).widgets, before);
  await holds(e);
});

test('rent --show prints the book, amounts and all, after the quiet lines', async () => {
  await headroom(150);
  const r = await job(['rent', '--show']);
  assert.equal(r.code, 0, r.out);
  const e = await expected();
  const at = r.out.indexOf(`\n${OVERVIEW}\n`);
  assert.ok(at > 0, 'the overview is printed');
  quiet(r.out.slice(0, at));
  assert.ok(r.out.includes(`\n${e.cards[OVERVIEW]}\n`), 'as the card has it');
  assert.ok(r.out.includes(`\n${e.cards[HISTORY]}\n`), 'and the history');
  assert.match(e.cards[OVERVIEW], /\| Over 2 payments \| \$[\d,]+\.\d\d \|/);
  assert.match(e.cards[OVERVIEW], /### Non-rent account\n\n\$\d+\.\d\d owed, with \$20\.00 charged each week\./);
});

test('the accounts HOUSEHOLD_RENT_FUNDS names are what rent is paid from, and amounts reach a notice\'s full body alone', async () => {
  await headroom(150);
  let r = await job(['rent'], { HOUSEHOLD_RENT_FUNDS: 'Saver' });
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  const e = await expected({ funds: ['Saver'] });
  await holds(e);
  discreet(readState());
  const low = readState().notices.find((n) => n.key === `funds:${e.book.due}`);
  assert.ok(low, 'Saver holds less than the usual payment');
  assert.equal(low.full, `Saver holds $300.00, less than the usual rent payment of $910.00, due by ${longDate(e.book.due)}.`);
  assert.equal(low.body, `The account rent is paid from holds less than the usual payment, due by ${longDate(e.book.due)}.`);
  assert.ok(readState().notices.every((n) => !n.key.startsWith('behind:') || n.full.includes('$')), 'the arrears with their amount');

  r = await job(['rent'], { HOUSEHOLD_RENT_FUNDS: 'Saver,Nowhere' });
  assert.equal(r.code, 1);
  quiet(r.out);
  assert.match(r.out, /^FAIL  the rent budget has no open account named Nowhere, which HOUSEHOLD_RENT_FUNDS lists$/m);
  assert.match(r.out, /^SET   wrote the dashboard page Rent$/m, 'the page is kept all the same');

  r = await job(['rent']);
  assert.equal(r.code, 0, r.out);
  await holds(await expected());
});

test('a payment made just before the statement is named, as the landlord may not have had it by then', async () => {
  await headroom(150);
  const named = async (statement) => {
    const r = await job(['rent', '--dry-run'], { HOUSEHOLD_RENT_STATEMENT: statement });
    assert.equal(r.code, 0, r.out);
    quiet(r.out);
    return [...r.out.matchAll(/^note  the payment of (\S+) is taken as in the statement's balance: if the statement does not list it, take its amount off (\w+) /gm)]
      .map(([, date, owing]) => [date, owing]);
  };
  assert.deepEqual(await named(day(27)), [[day(27), 'HOUSEHOLD_RENT_OWING']], 'made on the statement\'s own day');
  assert.deepEqual(await named(day(23)), [[day(27), 'HOUSEHOLD_RENT_OWING']], 'four days before it');
  assert.deepEqual(await named(day(22)), [], 'five days before it');
  assert.deepEqual(await named(day(6)), [[day(6), 'HOUSEHOLD_RENT_OTHER_OWING']], 'to the non-rent account');
});

test('an edit to the job\'s card is put back, and a card of the household\'s is left alone', async () => {
  await headroom(150);
  let b = await openA();
  let page = await b.page();
  const overviewCard = cardsOf(page.widgets)[OVERVIEW];
  await api.updateDashboardWidget({ id: overviewCard.id, meta: { ...overviewCard.meta, content: `${OVERVIEW}\n\nEdited by hand.` } });
  await api.addDashboardWidget({ type: 'markdown-card', dashboard_page_id: page.id, x: 0, y: 7, width: 12, height: 2,
    meta: { content: '## Our notes\n\nThe landlord prefers a payment on a Friday.' } });
  const s = await b.schedule();
  await lib.send('schedule/update', { schedule: { id: s.id }, conditions: [{ op: 'isapprox', field: 'amount', value: -50000 }] });
  await api.sync();

  const r = await job(['rent']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  const e = await expected();
  assert.match(r.out, new RegExp(`^SET   moved the schedule ${SCHEDULE}, on ${e.book.due}$`, 'm'));
  assert.match(r.out, /^SET   wrote the dashboard page Rent$/m);
  await holds(e);
  b = await openA();
  page = await b.page();
  const ours = cardsOf(page.widgets)['## Our notes'];
  assert.ok(ours, 'the household\'s card is still there');
  assert.equal(ours.meta.content, '## Our notes\n\nThe landlord prefers a payment on a Friday.');
  assert.equal(page.widgets.filter((w) => w.type === 'markdown-card').length, 3);
});

test('a dry run says what it would change and changes nothing', async () => {
  await headroom(150);
  let b = await openA();
  // Four weeks' rent, today: the book catches up.
  await api.importTransactions(b.id('Everyday'), [row('csv-catchup', 0, -182000, { imported_payee: `Housing Co ${REFERENCE}` })]);
  await api.sync();
  const widgets = (await b.page()).widgets;
  const schedule = await b.schedule();
  const state = fs.readFileSync(RENT_JSON(), 'utf8');
  const mtime = fs.statSync(RENT_JSON()).mtimeMs;

  const r = await job(['rent', '--dry-run']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.doesNotMatch(r.out, /^SET /m);
  const e = await expected({ rent: [...RENT, 'csv-catchup'] });
  assert.ok(e.book.ahead > 2, 'four weeks puts the book ahead');
  assert.match(r.out, new RegExp(`^OK    rent is paid to ${e.book.paidTo}, ${e.book.ahead} days ahead, with 4 payments found since the statement of ${TERMS.statement}$`, 'm'));
  assert.match(r.out, new RegExp(`^note  would move the schedule ${SCHEDULE}, on ${e.book.due}$`, 'm'));
  assert.match(r.out, /^note  would update the card Rent$/m);
  assert.match(r.out, /^note  would update the card Rent history$/m);
  b = await openA();
  assert.deepEqual((await b.page()).widgets, widgets);
  assert.deepEqual(await b.schedule(), schedule);
  assert.equal(fs.readFileSync(RENT_JSON(), 'utf8'), state);
  assert.equal(fs.statSync(RENT_JSON()).mtimeMs, mtime);
});

test('a new payment moves the schedule on and is announced once it is in', async () => {
  await headroom(150);
  const r = await job(['rent']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  const e = await expected({ rent: [...RENT, 'csv-catchup'] });
  assert.match(r.out, new RegExp(`^SET   moved the schedule ${SCHEDULE}, on ${e.book.due}$`, 'm'));
  await holds(e);
  assert.equal(e.latest.account, 'Everyday', 'the schedule follows the latest payment to its account');
  const keys = readState().notices.map((n) => n.key);
  assert.deepEqual(keys.map((k) => k.split(':')[0]), ['paid', 'paid', 'other']);
  const catchUp = readState().notices.find((n) => n.key === `paid:${e.latest.id}`);
  assert.doesNotMatch(catchUp.body, /drifts/, 'four weeks\' rent exactly');
  discreet(readState());
});

test('a repeating schedule named Rent due is the household\'s and is left alone', async () => {
  await headroom(150);
  let b = await openA();
  const mine = await b.schedule();
  await api.deleteSchedule(mine.id);
  await lib.send('schedule/create', {
    schedule: { name: SCHEDULE, posts_transaction: false },
    conditions: [
      { op: 'isapprox', field: 'date', value: { start: day(0), frequency: 'weekly', interval: 2, patterns: [], skipWeekend: false, weekendSolveMode: 'after', endMode: 'never' } },
      { op: 'isapprox', field: 'amount', value: -91000 },
    ],
  });
  await api.sync();
  const theirs = await b.schedule();

  let r = await job(['rent']);
  assert.equal(r.code, 1);
  quiet(r.out);
  assert.match(r.out, new RegExp(`^FAIL  the schedule ${SCHEDULE} repeats, so it is the household's own and not the job's: rename it in Actual, and the next run makes the job's$`, 'm'));
  assert.match(r.out, /^OK    the dashboard page Rent is current$/m, 'the page is kept all the same');
  b = await openA();
  assert.deepEqual(await b.schedule(), theirs);

  await api.deleteSchedule(theirs.id);
  await api.sync();
  r = await job(['rent']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`^SET   made the schedule ${SCHEDULE}, on `, 'm'));
  await holds(await expected({ rent: [...RENT, 'csv-catchup'] }));
});

test('with no payment found, the book stands on the statement alone', async () => {
  await headroom(150);
  const r = await job(['rent', '--dry-run'], { HOUSEHOLD_RENT_REFERENCE: 'NOPE9999', HOUSEHOLD_RENT_OTHER_REFERENCE: '', HOUSEHOLD_RENT_OTHER_OWING: '', HOUSEHOLD_RENT_OTHER_WEEKLY: '' });
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, new RegExp(`^note  no payment in the budget "${A}" carries HOUSEHOLD_RENT_REFERENCE since ${day(365)}$`, 'm'));
  const book = rentBook(TERMS, [], day(0));
  assert.match(r.out, new RegExp(`^note  rent is paid to ${book.paidTo}, ${-book.ahead} days behind, with 0 payments found since the statement of ${TERMS.statement}$`, 'm'));
  assert.match(r.out, /^note  would update the card Rent$/m);
});

test('a statement more than 120 days old is worth replacing', async () => {
  await headroom(150);
  const r = await job(['rent', '--dry-run'], { HOUSEHOLD_RENT_STATEMENT: day(121), HOUSEHOLD_RENT_OWING: '0.00' });
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, /^note  the statement is 121 days old: set HOUSEHOLD_RENT_STATEMENT and HOUSEHOLD_RENT_OWING from the next one \(docs\/06-household\.md, section 13\)$/m);
});
