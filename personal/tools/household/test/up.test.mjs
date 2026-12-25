// Up's feed, end to end: up-fetch against a fake of Up's API, then the job's
// feeds and mirror against a real actual-server at the pinned version, with
// two budgets made through the API as household.test.mjs makes them. The
// fake serves what Up publishes (github.com/up-banking/api): listings two to
// a page, followed by their next links, behind each partner's bearer token.
// Settled and held transactions, a hold settling at another amount,
// transfers and Round Ups between the owner's accounts, cashback, a foreign
// amount, a note and a message. The steps run in order and build on each
// other, as the household's own use would. Each check that guards something
// is also made to fail here, on purpose. up-fetch is the Rust build in
// ../up-fetch, made there first with cargo build --release.
//
//   npm test                                     the job from src/, with node
//   HOUSEHOLD_TEST_IMAGE=personal-household:26.12.0 npm test
//                                                the job in its built image
//   HOUSEHOLD_TEST_UP_FETCH_IMAGE=personal-up-fetch:<tag> npm test
//                                                up-fetch in its built image

import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import api from '@actual-app/api';
import { quietConsole } from '../src/log.js';
import { ENGINE, OWN_IDS, startServer, stopServers } from './server.mjs';

// Where the household lives, for the harness's days as for the job's:
// Sydney, whose offset moves with daylight saving, so each time Up gives
// carries the offset in force on its day, and a purchase just after midnight
// is on another day in UTC.
const TZ = 'Australia/Sydney';
process.env.TZ = TZ;

const here = path.dirname(fileURLToPath(import.meta.url));
const MAIN = path.join(here, '..', 'src', 'main.js');
const FETCH = process.env.HOUSEHOLD_TEST_UP_FETCH || path.resolve(here, '..', '..', 'up-fetch', 'target', 'release', 'up-fetch');
const FETCH_IMAGE = process.env.HOUSEHOLD_TEST_UP_FETCH_IMAGE || '';
const CONFIG = path.resolve(here, '..', '..', '..', 'config', 'static', 'household');
const IMAGE = process.env.HOUSEHOLD_TEST_IMAGE || '';
const PREFIX = process.env.HOUSEHOLD_TEST_PREFIX || 'household-up-test';
const A = 'Up test A';
const B = 'Up test B';
const TOKEN = { A: 'up:yeah:alice-test-token', B: 'up:yeah:bob-test-token' };

/** n days ago, local time, as Actual writes dates. */
function day(n) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

// --- the fake of Up's API -----------------------------------------------------

// Each partner's accounts, every transaction by its ID, which tokens it
// takes, how it misbehaves when told to, and every request it was sent.
const up = {
  tokens: { ...TOKEN },
  accounts: {
    A: [{ id: 'a-spend', name: 'Spending', opening: 100000 }, { id: 'a-save', name: 'Saver', opening: 500000 }, { id: 'a-joint', name: '2Up Spending', opening: 0 }],
    B: [{ id: 'b-spend', name: 'Spending', opening: 50000 }],
  },
  transactions: new Map(),
  mode: {},
  requests: [],
};

/** A transaction as the fake keeps it, amounts in cents and the day as days ago. */
function add(id, account, fields) {
  up.transactions.set(id, { id, account, status: 'SETTLED', time: '12:00:00', rawText: null, message: null, note: null, category: null, transfer: null, cashback: null, foreign: null, ...fields });
}

add('a-old', 'a-spend', { day: 45, amount: -2000, description: 'Coles', rawText: 'COLES 0423' });
add('a-ikea', 'a-spend', { day: 20, amount: -6000, description: 'IKEA Tempe', rawText: 'IKEA TEMPE NSW', category: 'homeware' });
add('a-woolies', 'a-spend', { day: 10, amount: -5000, description: 'Woolworths', rawText: 'WOOLWORTHS 1234 SYDNEY', category: 'groceries' });
add('a-round', 'a-spend', { day: 10, amount: -40, description: 'Round Up', transfer: 'a-save' });
add('a-round-s', 'a-save', { day: 10, amount: 40, description: 'Round Up', transfer: 'a-spend' });
add('a-xfer', 'a-spend', { day: 8, amount: -50000, description: 'Transfer to Saver', transfer: 'a-save' });
add('a-xfer-s', 'a-save', { day: 8, amount: 50000, description: 'Transfer from Spending', transfer: 'a-spend' });
add('a-cash', 'a-spend', { day: 7, amount: -1000, description: "Domino's", rawText: 'DOMINOS PIZZA 123', category: 'takeaway', cashback: { description: 'Perk-up', amount: 100 } });
add('a-usd', 'a-spend', { day: 6, amount: -1523, description: 'Steam', rawText: 'STEAM PURCHASE SEATTLE', category: 'games-and-software', foreign: { code: 'USD', cents: -1000 }, note: 'gift for Sam' });
add('a-settle', 'a-spend', { day: 5, amount: 6600, description: 'Bob Smith', message: 'household settle 3' });
add('a-midnight', 'a-spend', { day: 4, time: '00:30:00', amount: -1234, description: 'Night Owl', rawText: 'NIGHT OWL FORTITUDE V' });
add('a-hotel', 'a-spend', { day: 3, amount: -20000, description: 'Hotel', status: 'HELD' });
add('a-coffee', 'a-spend', { day: 1, amount: -450, description: 'Coffee Shop', status: 'HELD' });
add('b-sushi', 'b-spend', { day: 9, amount: -8500, description: 'Sushi Train', rawText: 'SUSHI TRAIN BRISBANE', category: 'restaurants-and-cafes' });
add('b-settle', 'b-spend', { day: 5, amount: -6600, description: 'Alice Smith', message: 'household settle 3' });
add('b-servo', 'b-spend', { day: 1, amount: -999, description: 'Ampol', status: 'HELD' });

/** A wall-clock time in TZ on a YYYY-MM-DD date, with the offset Up gives it then. */
function upTime(date, time) {
  const offset = -new Date(`${date}T${time}`).getTimezoneOffset();
  const abs = Math.abs(offset);
  return `${date}T${time}${offset < 0 ? '-' : '+'}${String(Math.floor(abs / 60)).padStart(2, '0')}:${String(abs % 60).padStart(2, '0')}`;
}
const createdAt = (t) => upTime(day(t.day), t.time);
const money = (cents, code = 'AUD') => ({ currencyCode: code, value: (cents / 100).toFixed(2), valueInBaseUnits: cents });
const owned = (accountId) => [...up.transactions.values()].filter((t) => t.account === accountId);
/** Up's balance: everything, held included, and the cashback paid in. */
const upBalance = (accountId) => [...up.accounts.A, ...up.accounts.B].find((a) => a.id === accountId).opening
  + owned(accountId).reduce((sum, t) => sum + t.amount + (t.cashback?.amount ?? 0), 0);
const held = (accountId) => owned(accountId).filter((t) => t.status === 'HELD').reduce((sum, t) => sum + t.amount, 0);

function accountResource(a, base) {
  return {
    type: 'accounts',
    id: a.id,
    attributes: { displayName: a.name, accountType: 'TRANSACTIONAL', ownershipType: 'INDIVIDUAL', balance: money(upBalance(a.id)), createdAt: upTime('2024-01-01', '09:00:00') },
    relationships: { transactions: { links: { related: `${base}/api/v1/accounts/${a.id}/transactions` } } },
    links: { self: `${base}/api/v1/accounts/${a.id}` },
  };
}

function transactionResource(t, base) {
  const ref = (type, id) => ({ data: id ? { type, id } : null });
  return {
    type: 'transactions',
    id: t.id,
    attributes: {
      status: t.status,
      rawText: t.rawText,
      description: t.description,
      message: t.message,
      isCategorizable: !t.transfer,
      holdInfo: null,
      roundUp: null,
      cashback: t.cashback && { description: t.cashback.description, amount: money(t.cashback.amount) },
      amount: money(t.amount),
      foreignAmount: t.foreign && money(t.foreign.cents, t.foreign.code),
      cardPurchaseMethod: null,
      settledAt: t.status === 'SETTLED' ? createdAt(t) : null,
      createdAt: createdAt(t),
      transactionType: null,
      note: t.note && { text: t.note },
      performingCustomer: { displayName: 'Test' },
      deepLinkURL: `up://transaction/${t.id}`,
    },
    relationships: {
      account: ref('accounts', t.account),
      transferAccount: ref('accounts', t.transfer),
      category: ref('categories', t.category),
      parentCategory: ref('categories', null),
      tags: { data: [] },
      attachment: ref('attachments', null),
    },
    links: { self: `${base}/api/v1/transactions/${t.id}` },
  };
}

function serveUp(req, res) {
  const base = `http://${req.headers.host}`;
  const url = new URL(req.url, base);
  up.requests.push({ path: url.pathname, query: Object.fromEntries(url.searchParams), auth: req.headers.authorization });
  const send = (status, body, headers = {}) => {
    res.writeHead(status, { 'content-type': 'application/json', ...headers });
    res.end(typeof body === 'string' ? body : JSON.stringify(body));
  };
  const who = Object.keys(up.tokens).find((k) => req.headers.authorization === `Bearer ${up.tokens[k]}`);
  if (!who) return send(401, { errors: [{ status: '401', title: 'Not Authorized', detail: 'The request was not authenticated.' }] });
  const mode = up.mode[who];
  if (mode === 'down') return send(503, { errors: [{ status: '503', title: 'Service Unavailable' }] }, { 'retry-after': '1' });
  if (mode === 'not-json') return send(200, '<html>maintenance</html>');

  let items;
  const listing = url.pathname.match(/^\/api\/v1\/accounts\/([^/]+)\/transactions$/);
  if (url.pathname === '/api/v1/accounts') {
    items = up.accounts[who].map((a) => accountResource(a, base));
  } else if (listing && up.accounts[who].some((a) => a.id === listing[1])) {
    const status = url.searchParams.get('filter[status]');
    const since = url.searchParams.get('filter[since]');
    items = owned(listing[1])
      .filter((t) => (!status || t.status === status) && (!since || Date.parse(createdAt(t)) >= Date.parse(since)))
      .sort((x, y) => Date.parse(createdAt(y)) - Date.parse(createdAt(x)))
      .map((t) => transactionResource(t, base));
    if (mode === 'malformed' && items.length) items[0].attributes.amount.valueInBaseUnits = String(items[0].attributes.amount.valueInBaseUnits);
  } else {
    return send(404, { errors: [{ status: '404', title: 'Not Found' }] });
  }
  // Two to a page, whatever size was asked, so every listing longer than
  // that is followed by its next link.
  const from = Number(url.searchParams.get('page[after]') || 0);
  let next = null;
  if (from + 2 < items.length) {
    const link = new URL(url);
    link.searchParams.set('page[after]', String(from + 2));
    next = mode === 'off-host' ? link.href.replace(url.host, `up.example:${url.port}`) : link.href;
  }
  return send(200, { data: items.slice(from, from + 2), links: { prev: null, next } });
}

// --- the harness --------------------------------------------------------------

let server;
let upServer;
let upURL;
let work;
let feeds;
let lib;
const syncId = {};
let env;
let fetchEnv;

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

before(async () => {
  if (!FETCH_IMAGE && !fs.existsSync(FETCH)) {
    throw new Error(`${FETCH} is missing: run cargo build --release in tools/up-fetch, or name a build with HOUSEHOLD_TEST_UP_FETCH`);
  }
  quietConsole(false);
  server = await startServer(PREFIX);
  upServer = http.createServer(serveUp);
  await new Promise((resolve) => upServer.listen(0, '127.0.0.1', resolve));
  upURL = `http://127.0.0.1:${upServer.address().port}`;
  work = fs.mkdtempSync(path.join(os.tmpdir(), 'household-up-test-'));
  fs.mkdirSync(path.join(work, 'job'));
  fs.mkdirSync(path.join(work, 'harness'));
  // As host-prep.sh makes it, before Docker could make it as root.
  feeds = path.join(work, 'job', 'feeds');
  fs.mkdirSync(feeds, { mode: 0o750 });
  const fed = { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,Saver=Up Saver', HOUSEHOLD_A_UP_SINCE: day(40), HOUSEHOLD_B_UP_ACCOUNTS: 'Spending=B Up', HOUSEHOLD_B_UP_SINCE: day(40) };
  env = {
    TZ,
    ACTUAL_SERVER_URL: server.url,
    HOUSEHOLD_TOKEN: server.token,
    HOUSEHOLD_DATA_DIR: path.join(work, 'job'),
    HOUSEHOLD_CONFIG_DIR: CONFIG,
    HOUSEHOLD_SINCE: day(60),
    HOUSEHOLD_SPLIT: '60',
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_BUDGET: A,
    HOUSEHOLD_A_ACCOUNTS: 'Up Spending',
    HOUSEHOLD_A_SETTLE_MATCH: 'HOUSEHOLD SETTLE',
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_BUDGET: B,
    HOUSEHOLD_B_ACCOUNTS: 'B Up',
    HOUSEHOLD_B_SETTLE_MATCH: 'HOUSEHOLD SETTLE',
    HOUSEHOLD_UP: 'true',
    ...fed,
  };
  // What the stack gives up-fetch, and nothing of Actual's.
  fetchEnv = {
    TZ,
    HOUSEHOLD_UP_API_URL: `${upURL}/api/v1`,
    HOUSEHOLD_FEEDS_DIR: feeds,
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_UP_TOKEN: TOKEN.A,
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_UP_TOKEN: TOKEN.B,
    ...fed,
  };
  lib = await api.init({ serverURL: server.url, dataDir: path.join(work, 'harness'), sessionToken: server.token });
  // Each account as the household had it at the cut-over, imported by hand
  // from its statements: what the account held, and the last purchase before.
  for (const [name, accounts] of [
    [A, { 'Up Spending': [['open-spend', 50, 100000], ['a-old', 45, -2000]], 'Up Saver': [['open-save', 50, 500000]] }],
    [B, { 'B Up': [['open-b', 50, 50000]] }],
  ]) {
    await lib.send('create-budget', { budgetName: name });
    for (const [account, rows] of Object.entries(accounts)) {
      const id = await api.createAccount({ name: account, offbudget: false }, 0);
      await api.importTransactions(id, rows.map(([importedId, n, amount]) => ({ date: day(n), amount, payee_name: 'Statement', imported_id: `csv-${importedId}` })));
    }
    await api.sync();
    await lib.send('close-budget');
  }
  for (const b of await api.getBudgets()) if (b.state === 'remote') syncId[b.name] = b.groupId;
  assert.ok(syncId[A] && syncId[B], 'both test budgets reached the server');
});

after(async () => {
  let timer;
  try {
    await Promise.race([api.shutdown(), new Promise((resolve) => { timer = setTimeout(resolve, 60_000); })]);
  } finally {
    clearTimeout(timer);
    upServer?.closeAllConnections();
    upServer?.close();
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
 * Runs up-fetch with what the stack gives it alone: no Actual URL, token or
 * password reaches it. From its build, its environment is that and PATH. In
 * the image, it is the values named with -e.
 */
function fetchUp(extra = {}) {
  const vars = { ...fetchEnv, ...extra };
  if (!FETCH_IMAGE) return run(FETCH, [], { PATH: process.env.PATH, ...vars });
  // On the host's network, where the fake listens, for personal_direct.
  vars.HOUSEHOLD_FEEDS_DIR = '/feeds';
  return run(ENGINE, ['run', '--rm', ...OWN_IDS, '--network', 'host', ...contained, '-v', `${feeds}:/feeds`,
    ...Object.keys(vars).flatMap((k) => ['-e', k]), FETCH_IMAGE], { ...process.env, ...vars });
}

const feedFiles = (key) => {
  try {
    return fs.readdirSync(path.join(feeds, key)).filter((f) => /^up-.*\.json$/.test(f)).sort();
  } catch {
    return [];
  }
};
const readFeed = (key) => JSON.parse(fs.readFileSync(path.join(feeds, key, feedFiles(key).at(-1)), 'utf8'));
const statePath = (key) => path.join(feeds, key, '.state.json');
const readState = (key) => JSON.parse(fs.readFileSync(statePath(key), 'utf8'));

/** Opens a budget in the harness's own copy, synced with what the job wrote. */
async function open(name) {
  await api.downloadBudget(syncId[name]);
  const accounts = await api.getAccounts();
  const categories = await api.getCategories();
  const payees = await api.getPayees();
  const id = (n) => accounts.find((x) => x.name === n)?.id;
  const rows = (n) => api.getTransactions(id(n), '2000-01-01', '2999-12-31');
  return {
    id,
    category: (n) => categories.find((c) => c.name === n)?.id,
    categoryName: (cid) => categories.find((c) => c.id === cid)?.name ?? null,
    payeeName: (pid) => payees.find((p) => p.id === pid)?.name ?? null,
    rows,
    up: async (n, upId) => (await rows(n)).find((t) => t.imported_id === `up:${upId}`),
    balance: (n) => api.getAccountBalance(id(n)),
    batch: (b) => lib.send('transactions-batch-update', { added: [], updated: [], deleted: [], ...b }),
  };
}

/** Every row of a budget's accounts, split lines included, field by field. */
async function snapshot(name, accounts) {
  const b = await open(name);
  const out = {};
  for (const n of accounts) {
    out[n] = (await b.rows(n)).map((t) => ({
      id: t.id, date: t.date, amount: t.amount, payee: t.payee, category: t.category, notes: t.notes, imported_id: t.imported_id,
      imported_payee: t.imported_payee, cleared: t.cleared, transfer_id: t.transfer_id,
      lines: t.subtransactions.map((s) => ({ id: s.id, amount: s.amount, category: s.category, notes: s.notes, imported_id: s.imported_id, transfer_id: s.transfer_id })),
    }));
  }
  return out;
}

/** As household.test.mjs: waits, if need be, for the server's rate limit. */
async function headroom(requests) {
  const r = await fetch(`${server.url}/health`);
  await r.arrayBuffer();
  if (Number(r.headers.get('ratelimit-remaining')) < requests) await sleep((Number(r.headers.get('ratelimit-reset')) + 1) * 1000);
}

// No line either prints may carry an amount or a merchant.
const quiet = (out) => {
  assert.doesNotMatch(out, /\d+\.\d\d/, 'printed an amount');
  assert.doesNotMatch(out, /COLES|IKEA|WOOLWORTHS|DOMINO|STEAM|NIGHT OWL|HOTEL|COFFEE|SUSHI|AMPOL|PERK-UP|BAKERY|SAM\b/i, 'printed a payee or a note');
};

/** What the job's balance check compares: Up's balance without its holds. */
const settled = (accountId) => upBalance(accountId) - held(accountId);

// --- the steps ----------------------------------------------------------------

test('a configuration that cannot work is refused before anything connects', async () => {
  let r = await fetchUp({ HOUSEHOLD_A_UP_TOKEN: '', HOUSEHOLD_A_UP_ACCOUNTS: '', HOUSEHOLD_B_UP_TOKEN: '', HOUSEHOLD_B_UP_ACCOUNTS: '' });
  assert.equal(r.code, 2, r.out);
  assert.match(r.out, /HOUSEHOLD_A_UP_TOKEN and HOUSEHOLD_B_UP_TOKEN are both empty/);
  r = await fetchUp({ HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,Spending=Up Saver', HOUSEHOLD_B_UP_TOKEN: 'two words',
    HOUSEHOLD_B_UP_SINCE: '2026-02-30', HOUSEHOLD_UP_API_URL: 'http://api.up.com.au/api/v1' });
  assert.equal(r.code, 2, r.out);
  assert.match(r.out, /HOUSEHOLD_A_UP_ACCOUNTS names the Up account Spending twice/);
  assert.match(r.out, /HOUSEHOLD_B_UP_TOKEN holds a space/);
  assert.match(r.out, /HOUSEHOLD_B_UP_SINCE=2026-02-30 is not a date/);
  assert.match(r.out, /HOUSEHOLD_UP_API_URL=http:\/\/api\.up\.com\.au\/api\/v1 is neither https nor this machine's loopback/);
  r = await fetchUp({ HOUSEHOLD_A_UP_ACCOUNTS: '', HOUSEHOLD_B_UP_ACCOUNTS: 'Spending' });
  assert.equal(r.code, 2, r.out);
  assert.match(r.out, /HOUSEHOLD_A_UP_ACCOUNTS is empty, and HOUSEHOLD_A_UP_TOKEN is set/);
  assert.match(r.out, /HOUSEHOLD_B_UP_ACCOUNTS has "Spending", not "Up name=Actual name"/);
  assert.equal(up.requests.length, 0, 'nothing reached Up');
  assert.equal(feedFiles('A').length, 0);

  r = await job(['feeds'], { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=IOU Bob', HOUSEHOLD_B_UP_SINCE: '' });
  assert.equal(r.code, 2, r.out);
  assert.match(r.out, /HOUSEHOLD_A_UP_ACCOUNTS feeds into IOU Bob, the IOU account itself/);
  assert.match(r.out, /HOUSEHOLD_B_UP_SINCE is empty, and HOUSEHOLD_B_UP_ACCOUNTS is set/);
  r = await job(['feeds'], { HOUSEHOLD_A_UP_ACCOUNTS: '', HOUSEHOLD_B_UP_ACCOUNTS: '' });
  assert.equal(r.code, 2, r.out);
  assert.match(r.out, /HOUSEHOLD_A_UP_ACCOUNTS, HOUSEHOLD_B_UP_ACCOUNTS and HOUSEHOLD_JOINT_UP_ACCOUNTS are all empty, so there is no Up feed to import/);
  r = await job(['mirror'], { HOUSEHOLD_UP: 'yes', HOUSEHOLD_UP_TAGS: 'no' });
  assert.equal(r.code, 2, r.out);
  assert.match(r.out, /HOUSEHOLD_UP=yes is not true or false/);
  assert.match(r.out, /HOUSEHOLD_UP_TAGS=no is not true or false/);
  r = await job(['feeds', '--check']);
  assert.equal(r.code, 2, r.out);
});

test('converge gives both budgets the model, and each partner a rule of their own', async () => {
  const r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  // A rule of the household's, as most budgets have, which categorises a
  // merchant on import: rule S then splits what it puts in Shared.
  for (const [name, text, category] of [[A, 'woolworths', 'Groceries'], [B, 'sushi', 'Dining out']]) {
    const b = await open(name);
    await api.createRule({ stage: null, conditionsOp: 'and', conditions: [{ field: 'imported_payee', op: 'contains', value: text }],
      actions: [{ op: 'set', field: 'category', value: b.category(category) }] });
    await api.sync();
  }
});

test('up-fetch writes each partner a feed of their settled transactions, from the cut-over on', async () => {
  const r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`^OK {4}Alice's Up: 2 accounts read, 10 settled transactions from ${day(40)} \\(the daily long read\\), 2 still held for a later run$`, 'm'));
  assert.match(r.out, new RegExp(`^OK {4}Bob's Up: 1 account read, 2 settled transactions from ${day(40)} \\(the daily long read\\), 1 still held for a later run$`, 'm'));
  quiet(r.out);

  for (const key of ['A', 'B']) {
    const dir = path.join(feeds, key);
    assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
    const files = feedFiles(key);
    assert.equal(files.length, 1);
    assert.match(files[0], /^up-\d{8}T\d{6}Z-[0-9a-f]{8}\.json$/);
    assert.equal(fs.statSync(path.join(dir, files[0])).mode & 0o777, 0o600, 'readable by the stack alone');
    assert.deepEqual(fs.readdirSync(dir).filter((f) => f.endsWith('.part')), [], 'no part-written file left');
    const state = readState(key);
    assert.ok(Date.parse(state.lastOk) > Date.now() - 120_000);
    assert.equal(state.lastLong, state.lastOk);
  }

  const feed = readFeed('A');
  assert.equal(feed.version, 1);
  assert.equal(feed.partner, 'A');
  assert.equal(feed.from, day(40));
  assert.deepEqual(feed.accounts.map((a) => [a.up, a.upId]), [['Spending', 'a-spend'], ['Saver', 'a-save']], 'in the order .env lists them');
  assert.equal(feed.accounts[0].settledBalance, settled('a-spend'), "Up's balance, less what it holds");
  assert.deepEqual(feed.accounts[0].transactions.map((t) => t.id).sort(),
    ['a-cash', 'a-ikea', 'a-midnight', 'a-round', 'a-settle', 'a-usd', 'a-woolies', 'a-xfer'], 'settled, from the cut-over on');
  const usd = feed.accounts[0].transactions.find((t) => t.id === 'a-usd');
  assert.deepEqual([usd.amount, usd.foreign, usd.note, usd.category], [-1523, { currencyCode: 'USD', value: '-10.00' }, 'gift for Sam', 'games-and-software']);
  assert.deepEqual(feed.accounts[0].transactions.find((t) => t.id === 'a-cash').cashback, { description: 'Perk-up', amount: 100 });
  assert.equal(feed.accounts[0].transactions.find((t) => t.id === 'a-xfer').transferAccount, 'a-save');

  // What Up was asked: every request with the partner's own token, settled
  // transactions from the local midnight of the cut-over, every hold, and
  // each listing to its last page.
  const asked = up.requests.filter((q) => q.path === '/api/v1/accounts/a-spend/transactions');
  const since = new Date(`${day(40)}T00:00:00`).toISOString();
  assert.ok(asked.some((q) => q.query['filter[status]'] === 'SETTLED' && q.query['filter[since]'] === since));
  assert.ok(asked.some((q) => q.query['filter[status]'] === 'HELD' && !('filter[since]' in q.query)));
  assert.equal(asked.filter((q) => q.query['filter[status]'] === 'SETTLED').length, 4, 'eight settled, two to a page');
  assert.ok(up.requests.filter((q) => q.path.includes('a-')).every((q) => q.auth === `Bearer ${TOKEN.A}`));
  assert.ok(up.requests.filter((q) => q.path.includes('b-')).every((q) => q.auth === `Bearer ${TOKEN.B}`));
  assert.ok(!up.requests.some((q) => q.path.includes('a-joint')), 'an account not fed is not read');
});

test('feeds --dry-run says what it would import, and imports nothing', async () => {
  const r = await job(['feeds', '--dry-run']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note  Alice's Up Spending: would add 9, and match 0 to rows already there$/m);
  // A dry run makes no transfer, so the other sides are not there to match.
  assert.match(r.out, /^note  Alice's Up Saver: would add 2, and match 0 to rows already there$/m);
  assert.match(r.out, /^note  Bob's B Up: would add 2, and match 0 to rows already there$/m);
  assert.doesNotMatch(r.out, /hold Up's balances|differs/, 'no balance is checked against rows not there');
  quiet(r.out);
  assert.equal(feedFiles('A').length, 1, 'the files are left for the run');
  assert.equal(feedFiles('B').length, 1);
  const b = await open(A);
  assert.ok(!(await b.rows('Up Spending')).some((t) => t.imported_id?.startsWith('up:')));
});

test('feeds imports each settled transaction once, as Up has it, and the balances agree', async () => {
  const r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's Up Spending: 9 transactions added from Up, 0 matched to rows already there$/m);
  // Both sides of a transfer, made by the first and matched by the second.
  assert.match(r.out, /^SET {3}Alice's Up Saver: 0 transactions added from Up, 2 matched to rows already there$/m);
  assert.match(r.out, /^SET {3}Bob's B Up: 2 transactions added from Up, 0 matched to rows already there$/m);
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances, without its holds$/m);
  assert.match(r.out, /^OK {4}Bob's fed accounts hold Up's balances, without its holds$/m);
  quiet(r.out);
  assert.deepEqual([feedFiles('A'), feedFiles('B')], [[], []], 'imported, so deleted');

  let b = await open(A);
  // A purchase: the day paid, Up's amount, the merchant as Up writes it,
  // Up's own text for the rules, its category as a tag, and no category.
  const ikea = await b.up('Up Spending', 'a-ikea');
  assert.deepEqual([ikea.date, ikea.amount, b.payeeName(ikea.payee), ikea.imported_payee, ikea.notes, ikea.category, ikea.cleared],
    [day(20), -6000, 'IKEA Tempe', 'IKEA TEMPE NSW', '#up-homeware', null, true]);
  // Paid half an hour after midnight where the household lives, the evening
  // before in UTC: dated the local day.
  assert.equal((await b.up('Up Spending', 'a-midnight')).date, day(4));
  // Categorised by the household's rule, and split by rule S, on import.
  const woolies = await b.up('Up Spending', 'a-woolies');
  assert.deepEqual(woolies.subtransactions.map((s) => [s.amount, !!s.transfer_id, b.categoryName(s.category)]),
    [[-3000, false, 'Groceries'], [-2000, true, null]]);
  // Cashback, paid in as a row of its own. A foreign purchase, at what Up
  // charged, with the foreign amount and the owner's note in its notes.
  const cashback = (await b.rows('Up Spending')).find((t) => t.imported_id === 'up:a-cash:cashback');
  assert.deepEqual([cashback.date, cashback.amount, b.payeeName(cashback.payee)], [day(7), 100, 'Perk-up']);
  assert.equal((await b.up('Up Spending', 'a-cash')).notes, '#up-takeaway');
  assert.equal((await b.up('Up Spending', 'a-usd')).notes, 'gift for Sam · USD 10.00 · #up-games-and-software');
  // Rule T found the settlement text in the payment's message.
  const settle = await b.up('Up Spending', 'a-settle');
  assert.ok(settle.transfer_id, 'made a transfer with the IOU account');
  assert.equal((await b.rows('IOU Bob')).find((t) => t.id === settle.transfer_id).amount, -6600);
  assert.equal(settle.imported_payee, 'Bob Smith household settle 3');
  // A transfer and a Round Up into the Saver: one transfer each, each side
  // with Up's ID for it.
  for (const [out, into] of [['a-xfer', 'a-xfer-s'], ['a-round', 'a-round-s']]) {
    const from = await b.up('Up Spending', out);
    const to = await b.up('Up Saver', into);
    assert.ok(from && to, `${out} and ${into} are both there`);
    assert.equal(from.transfer_id, to.id);
    assert.equal(to.transfer_id, from.id);
    assert.equal(from.amount, -to.amount);
  }
  assert.equal((await b.rows('Up Saver')).length, 3, 'nothing doubled');
  // Held: not yet. Before the cut-over: the statement's rows alone.
  assert.equal(await b.up('Up Spending', 'a-hotel'), undefined);
  assert.equal(await b.up('Up Spending', 'a-coffee'), undefined);
  assert.deepEqual((await b.rows('Up Spending')).filter((t) => t.date < day(40)).map((t) => t.imported_id).sort(), ['csv-a-old', 'csv-open-spend']);
  assert.equal(await b.balance('Up Spending'), settled('a-spend'));
  assert.equal(await b.balance('Up Saver'), settled('a-save'));

  b = await open(B);
  const sushi = await b.up('B Up', 'b-sushi');
  assert.deepEqual(sushi.subtransactions.map((s) => [s.amount, !!s.transfer_id]), [[-3400, false], [-5100, true]]);
  assert.ok((await b.up('B Up', 'b-settle')).transfer_id);
  assert.equal(await b.balance('B Up'), settled('b-spend'));
});

test('a second fetch and import change nothing, a split purchase included (P3)', async () => {
  await headroom(150);
  const before = { A: await snapshot(A, ['Up Spending', 'Up Saver', 'IOU Bob']), B: await snapshot(B, ['B Up', 'IOU Alice']) };
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /long read/, 'the long read is once a day');
  assert.match(r.out, new RegExp(`Alice's Up: 2 accounts read, 10 settled transactions from ${day(30)}, 2 still held`));
  // Every row is there already, by Up's ID: none is imported again, so
  // nothing is written, the split purchases' hidden category included.
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^OK {4}Alice's Up Spending: nothing new from Up$/m);
  assert.match(r.out, /^OK {4}Alice's Up Saver: nothing new from Up$/m);
  assert.match(r.out, /^OK {4}Bob's B Up: nothing new from Up$/m);
  assert.doesNotMatch(r.out, /^SET/m);
  assert.deepEqual({ A: await snapshot(A, ['Up Spending', 'Up Saver', 'IOU Bob']), B: await snapshot(B, ['B Up', 'IOU Alice']) }, before);
});

test('a hold is imported once it settles, at the amount it settled at', async () => {
  await headroom(100);
  Object.assign(up.transactions.get('a-hotel'), { status: 'SETTLED', amount: -18750 });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's Up: .* 1 still held for a later run/);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  // The lines rule S made on import, which no mirror has stamped, are
  // stamped before the new row could merge into one.
  assert.match(r.out, /^SET {3}Alice's Up Spending: gave 2 split lines an import ID, so that no row of Up's merges into them$/m);
  assert.match(r.out, /^SET {3}Alice's Up Spending: 1 transaction added from Up, 0 matched to rows already there$/m);
  assert.match(r.out, /^OK {4}Bob's B Up: nothing new from Up$/m);
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
  const b = await open(A);
  const hotel = await b.up('Up Spending', 'a-hotel');
  assert.deepEqual([hotel.date, hotel.amount], [day(3), -18750]);
  assert.deepEqual((await b.up('Up Spending', 'a-woolies')).subtransactions.map((s) => s.imported_id), ['up:a-woolies#1', 'up:a-woolies#2']);
});

test('a purchase typed by hand before Up settles it is matched to it, not doubled', async () => {
  await headroom(100);
  let b = await open(A);
  const id = crypto.randomUUID();
  await b.batch({ added: [{ id, account: b.id('Up Spending'), date: day(1), amount: -450, notes: 'with Sam', cleared: false }] });
  await api.sync();
  up.transactions.get('a-coffee').status = 'SETTLED';
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's Up Spending: 0 transactions added from Up, 1 matched to rows already there$/m);
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
  b = await open(A);
  const row = (await b.rows('Up Spending')).find((t) => t.id === id);
  assert.deepEqual([row.imported_id, row.cleared, row.notes, row.amount], ['up:a-coffee', true, 'with Sam', -450], "Up's ID and cleared, the notes as typed");
});

test("a split made by hand is stamped before an import could merge a purchase into its line (actualbudget/actual#4805)", async () => {
  await headroom(150);
  let b = await open(A);
  const ikea = await b.up('Up Spending', 'a-ikea');
  const line = (amount, sort) => ({ id: crypto.randomUUID(), account: ikea.account, date: ikea.date, amount, cleared: true, is_child: true, parent_id: ikea.id, sort_order: sort });
  await b.batch({ added: [line(-3000, 0), line(-3000, -1)], updated: [{ id: ikea.id, is_parent: true, category: null }] });
  await api.sync();
  // A second visit two days later, for the same as each line.
  add('a-ikea2', 'a-spend', { day: 18, amount: -3000, description: 'IKEA Tempe', rawText: 'IKEA TEMPE NSW', category: 'homeware' });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds', '--dry-run']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note  Alice's Up Spending: would give 2 split lines an import ID, so that no row of Up's merges into them$/m);
  assert.match(r.out, /^note  Alice's Up Spending: would add 1, and match 0 to rows already there$/m);
  b = await open(A);
  const unstamped = await api.importTransactions(b.id('Up Spending'), [{ date: day(18), amount: -3000, payee_name: 'IKEA Tempe', imported_id: 'up:a-ikea2' }], { dryRun: true });
  assert.equal(unstamped.updatedPreview.length, 1, 'unstamped, a line would swallow the purchase: the hazard is real on this version');
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's Up Spending: gave 2 split lines an import ID/m);
  assert.match(r.out, /^SET {3}Alice's Up Spending: 1 transaction added from Up, 0 matched to rows already there$/m);
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
  b = await open(A);
  assert.deepEqual((await b.up('Up Spending', 'a-ikea')).subtransactions.map((s) => [s.amount, s.imported_id]), [[-3000, 'up:a-ikea#1'], [-3000, 'up:a-ikea#2']]);
  assert.equal((await b.up('Up Spending', 'a-ikea2')).amount, -3000);
});

test('a row deleted in Actual stays deleted, and one typed in its place is left as typed', async () => {
  await headroom(150);
  let b = await open(A);
  const night = await b.up('Up Spending', 'a-midnight');
  await b.batch({ deleted: [{ id: night.id }] });
  await api.sync();
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out, 'a balance that differs is a note');
  assert.match(r.out, /^OK {4}Alice's Up Spending: nothing new from Up$/m);
  assert.match(r.out, /^note  Alice's Up Spending: the balance in Actual differs from Up's without its holds, so a transaction is missing, doubled, or from before HOUSEHOLD_A_UP_SINCE and never entered/m);
  b = await open(A);
  assert.equal(await b.up('Up Spending', 'a-midnight'), undefined);

  const id = crypto.randomUUID();
  await b.batch({ added: [{ id, account: b.id('Up Spending'), date: day(4), amount: -1234, notes: 'typed again', cleared: true }] });
  await api.sync();
  r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^OK {4}Alice's Up Spending: nothing new from Up$/m, "Up's ID still names the deleted row");
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
  b = await open(A);
  assert.equal((await b.rows('Up Spending')).find((t) => t.id === id).imported_id, null);
});

test('with HOUSEHOLD_UP_TAGS false, no category is written as a tag', async () => {
  await headroom(100);
  add('a-bakery', 'a-spend', { day: 1, amount: -700, description: 'Bakery', category: 'groceries' });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds'], { HOUSEHOLD_UP_TAGS: 'false' });
  assert.equal(r.code, 0, r.out);
  const b = await open(A);
  assert.equal((await b.up('Up Spending', 'a-bakery')).notes, null);
});

test('an account dropped from HOUSEHOLD_A_UP_ACCOUNTS is left out, and comes back when listed again', async () => {
  await headroom(150);
  add('a-interest', 'a-save', { day: 1, amount: 123, description: 'Interest' });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds'], { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending' });
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note  Alice's Up feed holds Saver, no longer in HOUSEHOLD_A_UP_ACCOUNTS: left out$/m);
  let b = await open(A);
  assert.equal(await b.up('Up Saver', 'a-interest'), undefined);
  r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's Up Saver: 1 transaction added from Up/m);
  b = await open(A);
  assert.equal((await b.up('Up Saver', 'a-interest')).amount, 123);
});

test('a row moved to another account in Actual is not imported again', async () => {
  await headroom(150);
  let b = await open(A);
  const { id } = await b.up('Up Spending', 'a-usd');
  const moved = async (to) => {
    await b.batch({ updated: [{ id, account: b.id(to) }] });
    await api.sync();
  };
  await moved('Up Saver');
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^OK {4}Alice's Up Spending: nothing new from Up$/m);
  assert.match(r.out, /^note {2}Alice's Up Spending, Up Saver: the balance in Actual differs from Up's/m);
  b = await open(A);
  assert.equal(await b.up('Up Spending', 'a-usd'), undefined);
  assert.equal((await b.up('Up Saver', 'a-usd')).id, id);
  await moved('Up Spending');
});

test('a budget without the account a partner names, or a file that is no feed, fails that partner alone and keeps its file', async () => {
  await headroom(150);
  add('b-bread', 'b-spend', { day: 1, amount: -550, description: 'Bakery' });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  // Up Saver holds the Saver's rows: the name is wrong, and an account made
  // in it would be given them a second time.
  r = await job(['feeds'], { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,Saver=Up Savings' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL {2}Alice's Up feed: Up's Saver is already in the account Up Saver, not Up Savings: correct HOUSEHOLD_A_UP_ACCOUNTS, or the account's name in Actual/m);
  assert.match(r.out, /^SET {3}Bob's B Up: 1 transaction added from Up/m, "Bob's import goes on");
  assert.deepEqual([feedFiles('A').length, feedFiles('B').length], [1, 0]);

  const bad = path.join(feeds, 'A', 'up-20260101T000000Z-0badfeed.json');
  fs.writeFileSync(bad, JSON.stringify({ version: 2 }), { mode: 0o600 });
  r = await job(['feeds']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  Alice's Up feed: up-20260101T000000Z-0badfeed\.json is not a feed this job reads, at version$/m);
  assert.equal(feedFiles('A').length, 2, 'both kept');
  fs.rmSync(bad);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
  assert.equal(feedFiles('A').length, 0);
});

test('up-fetch: a refused token fails that partner alone', async () => {
  up.tokens.B = 'up:yeah:a-revoked-token';
  try {
    const before = feedFiles('B').length;
    const r = await fetchUp();
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Up refused HOUSEHOLD_B_UP_TOKEN, Bob's: make a new token in the Up app and put it in \.env \(docs\/06-household\.md, section 11\)$/m);
    assert.match(r.out, /^OK {4}Alice's Up: /m);
    assert.equal(feedFiles('B').length, before, 'nothing written for Bob');
    assert.equal(feedFiles('A').length, 1);
    quiet(r.out);
  } finally {
    up.tokens.B = TOKEN.B;
  }
});

test('up-fetch: Up out of reach is a note while the last read is recent, and a failure after two hours', async () => {
  const alone = { HOUSEHOLD_B_UP_TOKEN: '', HOUSEHOLD_B_UP_ACCOUNTS: '', HOUSEHOLD_B_UP_SINCE: '' };
  const files = feedFiles('A').length;
  const { lastOk } = readState('A');
  up.mode.A = 'down';
  try {
    let r = await fetchUp(alone);
    assert.equal(r.code, 0, r.out);
    assert.match(r.out, /^note  Up did not answer for Alice \(Up answered 503\): the next run tries again$/m);
    assert.equal(readState('A').lastOk, lastOk);
    const stale = new Date(Date.now() - 3 * 3_600_000).toISOString();
    fs.writeFileSync(statePath('A'), JSON.stringify({ ...readState('A'), lastOk: stale }));
    r = await fetchUp(alone);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, new RegExp(`^FAIL  Up has not answered for Alice since ${stale} \\(Up answered 503\\)$`, 'm'));
    // A port nothing listens on is the same.
    const closed = http.createServer();
    await new Promise((resolve) => closed.listen(0, '127.0.0.1', resolve));
    const port = closed.address().port;
    await new Promise((resolve) => closed.close(resolve));
    r = await fetchUp({ ...alone, HOUSEHOLD_UP_API_URL: `http://127.0.0.1:${port}/api/v1` });
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Up has not answered for Alice since .* \(Up did not answer \(ECONNREFUSED\)\)$/m);
    assert.equal(feedFiles('A').length, files);
  } finally {
    delete up.mode.A;
  }
  const r = await fetchUp(alone);
  assert.equal(r.code, 0, r.out);
  assert.ok(Date.parse(readState('A').lastOk) > Date.now() - 120_000);
});

test("up-fetch: an answer unlike Up's published API, or a link off its host, fails and is never written", async () => {
  const alone = { HOUSEHOLD_B_UP_TOKEN: '', HOUSEHOLD_B_UP_ACCOUNTS: '', HOUSEHOLD_B_UP_SINCE: '' };
  const files = feedFiles('A').length;
  try {
    up.mode.A = 'malformed';
    let r = await fetchUp(alone);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Alice's Up feed: Up's answer differs from its published API at transactions: data\[0\]\.attributes\.amount$/m);
    up.mode.A = 'not-json';
    r = await fetchUp(alone);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Alice's Up feed: Up's answer to \/api\/v1\/accounts was not JSON$/m);
    up.mode.A = 'off-host';
    const sent = up.requests.length;
    r = await fetchUp(alone);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Alice's Up feed: Up's answer pointed at another host, up\.example:\d+, so nothing was sent there$/m);
    assert.equal(up.requests.length, sent + 1, 'the first page alone was asked for');
    assert.equal(feedFiles('A').length, files);
  } finally {
    delete up.mode.A;
  }
});

test('up-fetch: an account Up does not have, or has twice, is named with the ones it has', async () => {
  const alone = { HOUSEHOLD_B_UP_TOKEN: '', HOUSEHOLD_B_UP_ACCOUNTS: '', HOUSEHOLD_B_UP_SINCE: '' };
  let r = await fetchUp({ ...alone, HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,Holiday=Up Saver' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  Alice's Up has no account named Holiday: its accounts are Spending, Saver, 2Up Spending \(HOUSEHOLD_A_UP_ACCOUNTS\)$/m);
  up.accounts.A[2].name = 'Saver';
  try {
    r = await fetchUp(alone);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Alice's Up has two accounts named Saver, so rename one in the Up app: its accounts are Spending, Saver \(HOUSEHOLD_A_UP_ACCOUNTS\)$/m);
  } finally {
    up.accounts.A[2].name = '2Up Spending';
  }
});

test('the long read comes round again once a day', async () => {
  fs.writeFileSync(statePath('A'), JSON.stringify({ ...readState('A'), lastLong: new Date(Date.now() - 25 * 3_600_000).toISOString() }));
  const r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`Alice's Up: .* from ${day(40)} \\(the daily long read\\)`));
  assert.match(r.out, new RegExp(`Bob's Up: .* from ${day(30)}, `));
});

test('mirror imports the feed first, then splits and copies what it brought, and the IOU accounts agree', async () => {
  await headroom(200);
  add('b-sushi2', 'b-spend', { day: 2, amount: -2000, description: 'Sushi Train', rawText: 'SUSHI TRAIN BRISBANE', category: 'restaurants-and-cafes' });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Bob's B Up: 1 transaction added from Up, 0 matched to rows already there$/m);
  assert.ok(r.out.indexOf("Bob's B Up: 1 transaction added") < r.out.indexOf('shares in'), 'the feed before the mirror');
  assert.match(r.out, /^SET {3}Alice's shares in Bob's IOU Alice: 1 added, 0 changed, 0 deleted$/m);
  assert.match(r.out, /^SET {3}Bob's shares in Alice's IOU Bob: 2 added, 0 changed, 0 deleted$/m);
  assert.match(r.out, /^OK {4}IOU Bob and IOU Alice agree$/m);
  quiet(r.out);
  const b = await open(A);
  assert.deepEqual((await b.rows('IOU Bob')).filter((t) => t.imported_id?.startsWith('mirror:')).map((t) => t.amount).sort(), [-5100, -1200].sort());
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m, 'a second run changes nothing');
  r = await job(['balance']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /IOU Bob and IOU Alice agree/);
});

/** Alice's accounts and Bob's, row by row, her Up Spending under the name it has now. */
const ledgers = async (spending) => {
  const { [spending]: rows, ...others } = await snapshot(A, [spending, 'Up Saver', 'IOU Bob']);
  return { spending: rows, ...others, ...await snapshot(B, ['B Up', 'IOU Alice']) };
};

test('a fed account renamed in Actual is refused by name, and nothing comes in or is charged a second time', async () => {
  await headroom(200);
  const before = await ledgers('Up Spending');
  assert.ok(before['IOU Bob'].length > 1, 'Bob owes Alice for purchases her rule files in Shared');
  await open(A);
  const spending = (await api.getAccounts()).find((x) => x.name === 'Up Spending').id;
  await api.updateAccount(spending, { name: 'Everyday' });
  await api.sync();
  const long = { ...readState('A'), lastLong: new Date(Date.now() - 25 * 3_600_000).toISOString() };
  fs.writeFileSync(statePath('A'), JSON.stringify(long));
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);

  const refused = /^FAIL {2}Alice's Up feed: Up's Spending is already in the account Everyday, not Up Spending: correct HOUSEHOLD_A_UP_ACCOUNTS, or the account's name in Actual \(docs\/06-household\.md, section 11\)$/m;
  r = await job(['feeds']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, refused);
  // The remedy for a missing account would make an empty one in its name.
  for (const args of [['converge', '--check'], ['converge']]) {
    r = await job(args);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL {2}Alice's budget has no account named Up Spending, and HOUSEHOLD_A_UP_ACCOUNTS leaves out Everyday, which Up's feed filled: correct that value, or the account's name in Actual/m);
    assert.doesNotMatch(r.out, /^SET/m);
  }
  // Made by hand all the same, it is not filled.
  await open(A);
  const twin = await api.createAccount({ name: 'Up Spending', offbudget: false }, 0);
  await api.sync();
  r = await job(['mirror']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, refused);
  assert.match(r.out, /^OK {4}IOU Bob and IOU Alice agree$/m);
  assert.deepEqual(await ledgers('Everyday'), before, 'no row more, less or other, and Bob owes what he owed');
  assert.equal((await snapshot(A, ['Up Spending']))['Up Spending'].length, 0);

  // Either remedy: the new name in .env, or the old one given back.
  const renamed = { HOUSEHOLD_A_ACCOUNTS: 'Everyday', HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Everyday,Saver=Up Saver' };
  for (const args of [['converge'], ['feeds', '--dry-run']]) {
    r = await job(args, renamed);
    assert.equal(r.code, 0, r.out);
  }
  assert.match(r.out, /^OK {4}Alice's Everyday: nothing new from Up$/m);
  await open(A);
  await api.closeAccount(twin);
  await api.updateAccount(spending, { name: 'Up Spending' });
  await api.sync();
  for (const args of [['converge'], ['mirror']]) {
    r = await job(args);
    assert.equal(r.code, 0, r.out);
  }
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
  assert.deepEqual(await ledgers('Up Spending'), before);
});

test('an account the map gains is made and filled, and filled again once it is deleted in Actual', async () => {
  await headroom(200);
  const longRead = () => fs.writeFileSync(statePath('A'), JSON.stringify({ ...readState('A'), lastLong: new Date(Date.now() - 25 * 3_600_000).toISOString() }));
  up.accounts.A[2].opening = 70000;
  add('a-two', 'a-joint', { day: 2, amount: -300, description: 'Bakery' });
  // The Saver taken out as the third is added: which of the two it is, the
  // job cannot tell, so a person makes it.
  let r = await job(['converge'], { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,2Up Spending=Up Two' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /has no account named Up Two, and HOUSEHOLD_A_UP_ACCOUNTS leaves out Up Saver, which Up's feed filled: .* If they are two accounts, make Up Two in Actual, on budget$/m);
  const fed = { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,Saver=Up Saver,2Up Spending=Up Two' };
  longRead();
  r = await fetchUp(fed);
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds'], fed);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  Alice's Up feed: the budget "${A}" has no account Up Two for Up's 2Up Spending \\(HOUSEHOLD_A_UP_ACCOUNTS\\): make household makes it$`, 'm'));
  for (const again of [false, true]) {
    r = await job(['converge'], fed);
    assert.equal(r.code, 0, r.out);
    assert.match(r.out, /^SET {3}Alice's budget: created the account Up Two, on budget, empty$/m);
    longRead();
    r = await fetchUp(fed);
    assert.equal(r.code, 0, r.out);
    r = await job(['feeds'], fed);
    assert.equal(r.code, 0, r.out);
    assert.match(r.out, /^SET {3}Alice's Up Two: a starting balance on .*$/m);
    assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);
    const b = await open(A);
    assert.deepEqual((await b.rows('Up Two')).map((t) => [t.imported_id, t.amount]).sort(), [['up:a-two', -300], ['up:opening:a-joint', 70000]]);
    if (!again) {
      await api.deleteAccount(b.id('Up Two'));
      await api.sync();
    }
  }
});

test('an account fed later joins the transfers the first already holds, and doubles none', async () => {
  await headroom(250);
  // Alice's Bills, in Up all along and not fed until now. What she moved
  // into it has come into Up Spending as ordinary rows.
  up.accounts.A.push({ id: 'a-bills', name: 'Bills', opening: 20000 });
  const moved = (id, fields, cents) => {
    add(`a-${id}`, 'a-spend', { ...fields, amount: -cents, description: 'Transfer to Bills', transfer: 'a-bills' });
    add(`a-${id}-b`, 'a-bills', { ...fields, amount: cents, description: 'Transfer from Spending', transfer: 'a-spend' });
  };
  moved('morning', { day: 6, time: '08:00:00' }, 10000);
  moved('evening', { day: 6, time: '19:00:00' }, 10000);
  moved('back', { day: 5 }, -700);
  moved('typed', { day: 3 }, 2500);
  moved('split', { day: 3, time: '15:00:00' }, 3300);
  moved('gone', { day: 2 }, 4100);
  add('a-power', 'a-bills', { day: 2, amount: -4200, description: 'Power Co', rawText: 'POWER CO' });
  let r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's Up Spending: 6 transactions added from Up, 0 matched/m);

  // What she did in Actual since: a category, a split and a deletion. Up
  // Bills she made by hand, with its balance at the cut-over, and typed one
  // side of a transfer in it.
  let b = await open(A);
  const line = (row, amount, sort) => ({ id: crypto.randomUUID(), account: row.account, date: row.date, amount, cleared: true, is_child: true, parent_id: row.id, sort_order: sort });
  const split = await b.up('Up Spending', 'a-split');
  await b.batch({
    added: [line(split, -3000, 0), line(split, -300, -1)],
    updated: [{ id: (await b.up('Up Spending', 'a-morning')).id, category: b.category('General') }, { id: split.id, is_parent: true, category: null }],
    deleted: [{ id: (await b.up('Up Spending', 'a-gone')).id }],
  });
  const bills = await api.createAccount({ name: 'Up Bills', offbudget: false }, 20000);
  const typed = crypto.randomUUID();
  await b.batch({ added: [{ id: typed, account: bills, date: day(4), amount: 2500, notes: 'towards the power', cleared: false }] });
  await api.sync();
  const before = (await snapshot(A, ['Up Spending', 'Up Saver', 'IOU Bob']));
  b = await open(A);
  const held = await b.balance('Up Spending');

  const fed = { HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending,Saver=Up Saver,Bills=Up Bills' };
  r = await fetchUp(fed);
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds', '--dry-run'], fed);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note {2}Alice's Up Bills: would add 6, and match 1 to rows already there$/m);
  assert.match(r.out, /^note {2}Alice's Up feed: would join 4 transfers to the side of each that was here before$/m);
  assert.deepEqual(await snapshot(A, ['Up Spending', 'Up Saver', 'IOU Bob']), before);
  r = await job(['feeds'], fed);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^OK {4}Alice's Up Spending: nothing new from Up$/m);
  assert.match(r.out, /^SET {3}Alice's Up Bills: 6 transactions added from Up, 1 matched to rows already there$/m);
  assert.match(r.out, /^SET {3}Alice's Up feed: joined 4 transfers to the side of each that was here before$/m);

  // Up Spending holds the rows it held, at the same amounts, four of them now
  // one side of a transfer whose other is in Up Bills. The split and the
  // deleted are as she left them, and Up Bills holds the other side of each.
  b = await open(A);
  const after = await snapshot(A, ['Up Spending', 'Up Saver', 'IOU Bob', 'Up Bills']);
  const unmade = (t) => ({ ...t, payee: null, category: null, transfer_id: null });
  assert.deepEqual(after['Up Spending'].map(unmade), before['Up Spending'].map(unmade), 'no row more or fewer, and none at another amount');
  assert.equal(await b.balance('Up Spending'), held);
  assert.deepEqual([after['Up Saver'], after['IOU Bob']], [before['Up Saver'], before['IOU Bob']]);
  for (const id of ['morning', 'evening', 'back', 'typed']) {
    const [from, to] = [await b.up('Up Spending', `a-${id}`), await b.up('Up Bills', `a-${id}-b`)];
    assert.deepEqual([from.transfer_id, to.transfer_id, from.amount, from.category, to.category], [to.id, from.id, -to.amount, null, null], id);
    assert.deepEqual([b.payeeName(from.payee), b.payeeName(to.payee)], ['Up Bills', 'Up Spending']);
  }
  assert.equal((await b.up('Up Bills', 'a-typed-b')).id, typed);
  assert.equal((await b.up('Up Bills', 'a-typed-b')).notes, 'towards the power');
  const same = (id) => [before, after].map((x) => x['Up Spending'].find((t) => t.imported_id === `up:${id}`));
  assert.deepEqual(...same('a-split'));
  assert.equal(await b.up('Up Spending', 'a-gone'), undefined);
  for (const [id, amount] of [['a-split-b', 3300], ['a-gone-b', 4100], ['a-power', -4200]]) {
    const row = await b.up('Up Bills', id);
    assert.deepEqual([row.amount, row.transfer_id], [amount, null]);
  }
  assert.equal((await b.rows('Up Bills')).length, 8, 'the starting balance and seven of Up\'s');
  assert.equal(await b.balance('Up Bills'), settled('a-bills'));

  r = await fetchUp(fed);
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds'], fed);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m, 'a second run changes nothing');
});

test("a statement's rows from before the cut-over take none of Up's purchases after it, and a typed one still does", async () => {
  await headroom(200);
  up.accounts.A.push({ id: 'a-trip', name: 'Holiday', opening: 90000 });
  const trip = (id, n, amount, description) => add(id, 'a-trip', { day: n, amount, description, rawText: description.toUpperCase() });
  // Two purchases before the cut-over, ten days ago, and one of each amount after.
  trip('a-t1', 12, -500, 'Corner Cafe');
  trip('a-t2', 11, -2500, 'Chemist');
  trip('a-t3', 10, -500, 'Corner Cafe');
  trip('a-t4', 9, -2500, 'Bookshop');
  trip('a-t5', 10, -1700, 'Lunch Bar');
  const fed = { HOUSEHOLD_A_UP_ACCOUNTS: 'Holiday=Up Holiday', HOUSEHOLD_A_UP_SINCE: day(10) };
  let r = await fetchUp(fed);
  assert.equal(r.code, 0, r.out);
  // The statement as the interface imports a CSV file, which gives its rows
  // no import ID, and one purchase typed by hand, dated the day before Up's.
  let b = await open(A);
  const account = await api.createAccount({ name: 'Up Holiday', offbudget: false }, 0);
  await api.importTransactions(account, [[30, 90000, 'Opening'], [12, -500, 'CORNER CAFE'], [11, -2500, 'CHEMIST']]
    .map(([n, amount, payee]) => ({ date: day(n), amount, payee_name: payee })));
  const typed = crypto.randomUUID();
  await b.batch({ added: [{ id: typed, account, date: day(11), amount: -1700, notes: 'lunch', cleared: false }] });
  await api.sync();
  const before = (await snapshot(A, ['Up Holiday']))['Up Holiday'];
  assert.deepEqual(before.map((t) => t.imported_id), [null, null, null, null]);

  r = await job(['feeds', '--dry-run'], fed);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note {2}Alice's Up Holiday: would give 2 statement rows an import ID, so that no row of Up's merges into them$/m);
  assert.match(r.out, /^note {2}Alice's Up Holiday: would add 2, and match 1 to rows already there$/m);
  assert.deepEqual((await snapshot(A, ['Up Holiday']))['Up Holiday'], before);
  r = await job(['feeds'], fed);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's Up Holiday: gave 2 statement rows an import ID, so that no row of Up's merges into them$/m);
  assert.match(r.out, /^SET {3}Alice's Up Holiday: 2 transactions added from Up, 1 matched to rows already there$/m);
  assert.match(r.out, /^OK {4}Alice's fed accounts hold Up's balances/m);

  b = await open(A);
  const rows = await b.rows('Up Holiday');
  assert.deepEqual(rows.map((t) => [t.date, t.amount, b.payeeName(t.payee)]).sort(), [
    [day(30), 90000, 'Opening'], [day(12), -500, 'Corner Cafe'], [day(11), -2500, 'Chemist'], [day(11), -1700, 'Lunch Bar'],
    [day(10), -500, 'Corner Cafe'], [day(9), -2500, 'Bookshop'],
  ].sort());
  const after = (await snapshot(A, ['Up Holiday']))['Up Holiday'];
  for (const was of before) {
    const now = after.find((t) => t.id === was.id);
    const id = was.id === typed ? 'up:a-t5' : was.date === day(30) ? null : `statement:${was.id}`;
    assert.deepEqual([now.date, now.amount, now.payee, now.notes, now.imported_id], [was.date, was.amount, was.payee ?? now.payee, was.notes, id]);
  }
  assert.equal(await b.balance('Up Holiday'), settled('a-trip'));
});
