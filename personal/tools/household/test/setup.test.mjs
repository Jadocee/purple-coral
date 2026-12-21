// The household's setup, end to end, against a real actual-server at the
// pinned version whose /data is a directory here, as CONFIG_ROOT/actual is on
// the VM. The job's own account, actual-bot, is made in Actual's account
// database by the identity step's own code, read out of scripts/household.sh
// and run as it stands. Then the budgets the job makes for each partner and
// hands over, the joint budget shared between them, and the accounts the
// configuration names. Then the joint accounts' Up feed, 2Up's, through a
// fake of Up's API that both partners' tokens see it in: money each moves in
// from an account of their own, purchases by either, and the starting
// balances. The partners' own accounts in Actual are made as its OpenID
// sign-in makes them (accounts/openid.ts at 26.12.0), there being no
// Authentik here. The steps run in order and build on each other. Each check
// that guards something is also made to fail here, on purpose. up-fetch is
// the Rust build in ../up-fetch, made there first with cargo build --release.
//
//   npm test                                     the job from src/, with node
//   HOUSEHOLD_TEST_IMAGE=personal-household:26.12.0 npm test
//                                                the job in its built image
//   HOUSEHOLD_TEST_UP_FETCH_IMAGE=personal-up-fetch:<tag> npm test
//                                                up-fetch in its built image

import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import api from '@actual-app/api';
import { quietConsole } from '../src/log.js';
import { ENGINE, OWN_IDS, startServer, stopServers } from './server.mjs';

const TZ = 'Australia/Sydney';
process.env.TZ = TZ;

const here = path.dirname(fileURLToPath(import.meta.url));
const MAIN = path.join(here, '..', 'src', 'main.js');
const FETCH = process.env.HOUSEHOLD_TEST_UP_FETCH || path.resolve(here, '..', '..', 'up-fetch', 'target', 'release', 'up-fetch');
const FETCH_IMAGE = process.env.HOUSEHOLD_TEST_UP_FETCH_IMAGE || '';
const CONFIG = path.resolve(here, '..', '..', '..', 'config', 'static', 'household');
const SCRIPT = path.resolve(here, '..', '..', '..', 'scripts', 'household.sh');
const IMAGE = process.env.HOUSEHOLD_TEST_IMAGE || '';
const PREFIX = process.env.HOUSEHOLD_TEST_PREFIX || 'household-setup-test';
const A = 'Setup test A';
const B = 'Setup test B';
const J = 'Setup test joint';
const UP = { A: 'up:yeah:alice-setup-token', B: 'up:yeah:bob-setup-token' };

/** n days ago, local time, as Actual writes dates. */
function day(n) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

// --- the fake of Up's API -----------------------------------------------------

// 2Up is one account that both tokens list, as JOINT, by one ID. Each
// partner's own Spending is INDIVIDUAL and seen by their token alone.
const up = {
  tokens: { ...UP },
  accounts: {
    'a-spend': { name: 'Spending', joint: false, opening: 80000, seen: ['A'] },
    'b-spend': { name: 'Spending', joint: false, opening: 60000, seen: ['B'] },
    'j-2up': { name: '2Up Spending', joint: true, opening: 3000, seen: ['A', 'B'] },
  },
  transactions: [],
  requests: [],
};

function add(id, account, fields) {
  up.transactions.push({ id, account, status: 'SETTLED', rawText: null, message: null, by: null, transfer: null, ...fields });
}

// Before the cut-over, which the starting balances must count.
add('a-old', 'a-spend', { day: 40, amount: -1500, description: 'Bakery' });
add('j-old', 'j-2up', { day: 40, amount: -700, description: 'Bakery', by: 'Alice Example' });
// Each moves money in from Spending: a transfer whose two sides are in two
// accounts, the joint one's naming the partner's own as transferAccount.
add('a-in', 'a-spend', { day: 9, amount: -10000, description: 'Transfer to 2Up Spending', transfer: 'j-2up' });
add('j-from-a', 'j-2up', { day: 9, amount: 10000, description: 'Transfer from Spending', transfer: 'a-spend', by: 'Alice Example' });
add('b-in', 'b-spend', { day: 8, amount: -8000, description: 'Transfer to 2Up Spending', transfer: 'j-2up' });
add('j-from-b', 'j-2up', { day: 8, amount: 8000, description: 'Transfer from Spending', transfer: 'b-spend', by: 'Bob Example' });
// What each spends from 2Up, and from their own.
add('j-groceries', 'j-2up', { day: 5, amount: -6500, description: 'Woolworths', rawText: 'WOOLWORTHS 1234', by: 'Alice Example' });
add('j-dinner', 'j-2up', { day: 4, amount: -4200, description: 'Sushi Train', by: 'Bob Example' });
add('a-coffee', 'a-spend', { day: 3, amount: -450, description: 'Coffee Shop' });
add('j-held', 'j-2up', { day: 1, amount: -999, description: 'Ampol', by: 'Bob Example', status: 'HELD' });

const money = (cents) => ({ currencyCode: 'AUD', value: (cents / 100).toFixed(2), valueInBaseUnits: cents });
const owned = (id) => up.transactions.filter((t) => t.account === id);
const balance = (id) => up.accounts[id].opening + owned(id).reduce((sum, t) => sum + t.amount, 0);
const settled = (id) => balance(id) - owned(id).filter((t) => t.status === 'HELD').reduce((sum, t) => sum + t.amount, 0);
const createdAt = (t) => {
  const date = day(t.day);
  const offset = -new Date(`${date}T12:00:00`).getTimezoneOffset();
  return `${date}T12:00:00+${String(Math.floor(offset / 60)).padStart(2, '0')}:${String(offset % 60).padStart(2, '0')}`;
};

function serveUp(req, res) {
  const base = `http://${req.headers.host}`;
  const url = new URL(req.url, base);
  up.requests.push({ path: url.pathname, auth: req.headers.authorization });
  const send = (status, body) => {
    res.writeHead(status, { 'content-type': 'application/json' });
    res.end(JSON.stringify(body));
  };
  const who = Object.keys(up.tokens).find((k) => req.headers.authorization === `Bearer ${up.tokens[k]}`);
  if (!who) return send(401, { errors: [{ status: '401', title: 'Not Authorized' }] });
  const mine = Object.entries(up.accounts).filter(([, a]) => a.seen.includes(who));
  const listing = url.pathname.match(/^\/api\/v1\/accounts\/([^/]+)\/transactions$/);
  let items;
  if (url.pathname === '/api/v1/accounts') {
    items = mine.map(([id, a]) => ({
      type: 'accounts',
      id,
      attributes: { displayName: a.name, accountType: 'TRANSACTIONAL', ownershipType: a.joint ? 'JOINT' : 'INDIVIDUAL',
        balance: money(balance(id)), createdAt: '2024-01-01T09:00:00+11:00' },
    }));
  } else if (listing && mine.some(([id]) => id === listing[1])) {
    const status = url.searchParams.get('filter[status]');
    const since = url.searchParams.get('filter[since]');
    items = owned(listing[1])
      .filter((t) => t.status === status && (!since || Date.parse(createdAt(t)) >= Date.parse(since)))
      .map((t) => ({
        type: 'transactions',
        id: t.id,
        attributes: {
          status: t.status, rawText: t.rawText, description: t.description, message: t.message, isCategorizable: !t.transfer,
          holdInfo: null, roundUp: null, cashback: null, amount: money(t.amount), foreignAmount: null, cardPurchaseMethod: null,
          settledAt: t.status === 'SETTLED' ? createdAt(t) : null, createdAt: createdAt(t), transactionType: null, note: null,
          performingCustomer: t.by ? { displayName: t.by } : null, deepLinkURL: `up://transaction/${t.id}`,
        },
        relationships: {
          account: { data: { type: 'accounts', id: t.account } },
          transferAccount: { data: t.transfer ? { type: 'accounts', id: t.transfer } : null },
          category: { data: null },
          parentCategory: { data: null },
          tags: { data: [] },
          attachment: { data: null },
        },
      }));
  } else {
    return send(404, { errors: [{ status: '404', title: 'Not Found' }] });
  }
  return send(200, { data: items, links: { prev: null, next: null } });
}

// --- the harness --------------------------------------------------------------

let server;
let upServer;
let work;
let feeds;
let accountDb;
let env;
let fetchEnv;
const users = {};

function onSignal(signal) {
  stopServers();
  if (work) fs.rmSync(work, { recursive: true, force: true });
  process.off('SIGINT', onSignal).off('SIGTERM', onSignal);
  process.kill(process.pid, signal);
}
process.on('SIGINT', onSignal).on('SIGTERM', onSignal);
for (const stream of [process.stdout, process.stderr]) stream.on('error', () => {});

function run(command, argv, vars, input) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, argv, { env: vars });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    child.on('error', reject);
    child.on('close', (code) => resolve({ code, out }));
    child.stdin.end(input ?? '');
  });
}

/** SQL against the account database, as root or the stack's account would run it: each statement with its values. */
async function sql(statements) {
  const program = `
import json, sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
out = []
for text, values in json.load(sys.stdin):
    out.append([list(r) for r in db.execute(text, values).fetchall()])
db.commit()
print(json.dumps(out))
`;
  const r = await run('python3', ['-I', '-c', program, accountDb], { PATH: process.env.PATH }, JSON.stringify(statements));
  assert.equal(r.code, 0, r.out);
  return JSON.parse(r.out);
}
const one = async (text, values = []) => (await sql([[text, values]]))[0];

/** household.sh's identity step, its Python as the script holds it, run as the script runs it. */
const IDENTITY = (() => {
  const m = fs.readFileSync(SCRIPT, 'utf8').match(/python3 -I - "\$\{db\}" "\$\{mode\}" <<'PY' \|\| rc=\$\?\n([\s\S]*?)\nPY\n/);
  assert.ok(m, 'scripts/household.sh holds the identity step');
  return `${m[1]}\n`;
})();
async function identity(mode, extra = {}) {
  const vars = { PATH: process.env.PATH, ...env, ...extra };
  const r = await run('python3', ['-I', '-', accountDb, mode], vars, IDENTITY);
  // 4 tells household.sh that the account and its session hold and a
  // budget does not, which it then exits 1 for, as for any failure.
  return { ...r, code: r.code === 4 ? 1 : r.code };
}

const contained = ['--user', `${process.getuid()}:${process.getgid()}`, '--read-only', '--tmpfs', '/tmp', '--cap-drop', 'ALL',
  '--security-opt', 'no-new-privileges:true', '--init'];

/** Runs the job and resolves to its exit code and everything it printed. */
function job(args, extra = {}) {
  const vars = { ...env, ...extra };
  if (!IMAGE) return run(process.execPath, [MAIN, ...args], { ...process.env, ...vars });
  vars.ACTUAL_SERVER_URL = 'http://127.0.0.1:5006';
  vars.HOUSEHOLD_DATA_DIR = '/data';
  vars.HOUSEHOLD_CONFIG_DIR = '/config';
  return run(ENGINE, ['run', '--rm', ...OWN_IDS, '--network', `container:${server.name}`, ...contained,
    '-v', `${path.join(work, 'job')}:/data`, '-v', `${CONFIG}:/config:ro`,
    ...Object.keys(vars).flatMap((k) => ['-e', k]), IMAGE, ...args], { ...process.env, ...vars });
}

/** Runs up-fetch with what the stack gives it alone. */
function fetchUp(extra = {}) {
  const vars = { ...fetchEnv, ...extra };
  if (!FETCH_IMAGE) return run(FETCH, [], { PATH: process.env.PATH, ...vars });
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

/** Asks Actual with a session token, as the web app does. */
async function ask(route, token) {
  const r = await fetch(`${server.url}${route}`, { headers: { 'x-actual-token': token } });
  return r.json();
}

/** The budgets a session sees, by name, each with its owner's name and who else may open it. */
async function visible(token) {
  const names = Object.fromEntries(Object.entries(users).map(([n, u]) => [u.id, n]));
  const body = await ask('/sync/list-user-files', token);
  assert.equal(body.status, 'ok', JSON.stringify(body));
  return Object.fromEntries(body.data.filter((f) => !f.deleted).map((f) => [f.name, {
    owner: names[f.owner] ?? f.owner,
    access: f.usersWithAccess.filter((u) => !u.owner).map((u) => names[u.userId] ?? u.userName).sort(),
  }]));
}

/** Opens a budget in the harness's own copy, as the job's account. */
async function open(name) {
  const file = (await api.getBudgets()).find((b) => b.name === name && b.groupId);
  assert.ok(file, `the job can open ${name}`);
  await api.downloadBudget(file.groupId);
  const accounts = await api.getAccounts();
  const groups = await api.getCategoryGroups();
  const categories = (await api.getCategories()).map((c) => ({ ...c, group: groups.find((g) => g.id === c.group_id)?.name }));
  const payees = await api.getPayees();
  const id = (n) => accounts.find((x) => x.name === n)?.id;
  return {
    accounts: accounts.map((x) => x.name).sort(),
    category: (n, group) => categories.find((c) => c.name === n && (!group || c.group === group)),
    categoryName: (cid) => categories.find((c) => c.id === cid)?.name ?? null,
    payeeName: (pid) => payees.find((p) => p.id === pid)?.name ?? null,
    rows: (n) => api.getTransactions(id(n), '2000-01-01', '2999-12-31'),
    balance: (n) => api.getAccountBalance(id(n)),
  };
}

const lines = (out, level) => out.split('\n').filter((l) => l.startsWith(level));
// No line either prints may carry an amount, a merchant or a token.
const quiet = (out) => {
  assert.doesNotMatch(out, /\d+\.\d\d/, 'printed an amount');
  assert.doesNotMatch(out, /WOOLWORTHS|SUSHI|COFFEE|BAKERY|AMPOL/i, 'printed a payee');
  assert.ok(!out.includes(env.HOUSEHOLD_TOKEN), 'printed the token');
};

before(async () => {
  if (!FETCH_IMAGE && !fs.existsSync(FETCH)) {
    throw new Error(`${FETCH} is missing: run cargo build --release in tools/up-fetch, or name a build with HOUSEHOLD_TEST_UP_FETCH`);
  }
  quietConsole(false);
  work = fs.mkdtempSync(path.join(os.tmpdir(), 'household-setup-test-'));
  for (const d of ['actual', 'job', 'harness']) fs.mkdirSync(path.join(work, d));
  feeds = path.join(work, 'job', 'feeds');
  fs.mkdirSync(feeds, { mode: 0o750 });
  server = await startServer(PREFIX, { dataDir: path.join(work, 'actual') });
  accountDb = path.join(work, 'actual', 'server-files', 'account.sqlite');
  upServer = http.createServer(serveUp);
  await new Promise((resolve) => upServer.listen(0, '127.0.0.1', resolve));
  const since = day(30);
  env = {
    TZ,
    ACTUAL_SERVER_URL: server.url,
    // What household.sh generates into .env, before the session exists.
    HOUSEHOLD_TOKEN: randomUUID(),
    HOUSEHOLD_DATA_DIR: path.join(work, 'job'),
    HOUSEHOLD_CONFIG_DIR: CONFIG,
    HOUSEHOLD_SINCE: since,
    HOUSEHOLD_SPLIT: '50',
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_USER: 'alice',
    HOUSEHOLD_A_BUDGET: A,
    HOUSEHOLD_A_ACCOUNTS: 'Up Spending',
    HOUSEHOLD_A_SETTLE_MATCH: 'HOUSEHOLD SETTLE',
    HOUSEHOLD_A_UP_ACCOUNTS: 'Spending=Up Spending',
    HOUSEHOLD_A_UP_SINCE: since,
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_USER: 'bob',
    HOUSEHOLD_B_BUDGET: B,
    HOUSEHOLD_B_ACCOUNTS: 'B Up',
    HOUSEHOLD_B_SETTLE_MATCH: 'HOUSEHOLD SETTLE',
    HOUSEHOLD_B_UP_ACCOUNTS: 'Spending=B Up',
    HOUSEHOLD_B_UP_SINCE: since,
    HOUSEHOLD_JOINT_BUDGET: J,
    HOUSEHOLD_JOINT_UP_ACCOUNTS: '2Up Spending=2Up',
    HOUSEHOLD_JOINT_UP_SINCE: since,
    HOUSEHOLD_UP: 'true',
  };
  fetchEnv = {
    TZ,
    HOUSEHOLD_UP_API_URL: `http://127.0.0.1:${upServer.address().port}/api/v1`,
    HOUSEHOLD_FEEDS_DIR: feeds,
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_UP_TOKEN: UP.A,
    HOUSEHOLD_A_UP_ACCOUNTS: env.HOUSEHOLD_A_UP_ACCOUNTS,
    HOUSEHOLD_A_UP_SINCE: since,
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_UP_TOKEN: UP.B,
    HOUSEHOLD_B_UP_ACCOUNTS: env.HOUSEHOLD_B_UP_ACCOUNTS,
    HOUSEHOLD_B_UP_SINCE: since,
    HOUSEHOLD_JOINT_UP_ACCOUNTS: env.HOUSEHOLD_JOINT_UP_ACCOUNTS,
    HOUSEHOLD_JOINT_UP_SINCE: since,
  };
});

after(async () => {
  let timer;
  try {
    await Promise.race([api.shutdown(), new Promise((resolve) => { timer = setTimeout(resolve, 60_000); })]);
  } catch {
    // Never initialised: a step failed first.
  } finally {
    clearTimeout(timer);
    upServer?.closeAllConnections();
    upServer?.close();
    stopServers();
    if (work) fs.rmSync(work, { recursive: true, force: true });
  }
});

// --- the steps ----------------------------------------------------------------

test('before anyone has signed in, Actual has no owner, and the job makes no account', async () => {
  const r = await identity('converge');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  Actual has no owner yet, and the first account to sign in/m);
  assert.deepEqual(await one("SELECT count(*) FROM users WHERE user_name = 'actual-bot'"), [[0]]);
});

test('the job makes its own account and session once Actual has an owner, and names the budgets not made yet', async () => {
  // Alice signs in first and owns the server, Bob after her, as Actual's
  // OpenID sign-in makes them, each with a session of their own.
  for (const [name, owner] of [['alice', 1], ['bob', 0]]) {
    users[name] = { id: randomUUID(), token: randomUUID() };
    await sql([
      ['INSERT INTO users (id, user_name, display_name, enabled, owner, role) VALUES (?, ?, ?, 1, ?, ?)',
        [users[name].id, name, name, owner, owner ? 'ADMIN' : 'BASIC']],
      ["INSERT INTO sessions (token, expires_at, user_id, auth_method) VALUES (?, -1, ?, 'openid')", [users[name].token, users[name].id]],
    ]);
  }
  let r = await identity('check');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  Actual has no account actual-bot for the job: make household makes it$/m);

  r = await identity('converge');
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, /^SET   made actual-bot, the job's own account in Actual, an ordinary user$/m);
  assert.match(r.out, /^SET   made the job's session in Actual, which never expires$/m);
  for (const name of [A, B, J]) assert.match(r.out, new RegExp(`^note  no budget named ${name} exists yet: converge makes it`, 'm'));
  const [[id, enabled, owner, role]] = await one("SELECT id, enabled, owner, role FROM users WHERE user_name = 'actual-bot'");
  users['actual-bot'] = { id, token: env.HOUSEHOLD_TOKEN };
  assert.deepEqual([enabled, owner, role], [1, 0, 'BASIC']);
  // Actual takes the token as the bot's, an ordinary user's.
  const me = await ask('/account/validate', env.HOUSEHOLD_TOKEN);
  assert.equal(me.status, 'ok', JSON.stringify(me));
  assert.deepEqual([me.data.userName, me.data.permission], ['actual-bot', 'BASIC']);

  r = await identity('converge');
  assert.equal(r.code, 0, r.out);
  assert.equal(lines(r.out, 'SET').length, 0, r.out);
  assert.match(r.out, /^OK    actual-bot is the job's account in Actual, an ordinary user, and HOUSEHOLD_TOKEN its session$/m);
  r = await identity('check');
  assert.equal(r.code, 0, r.out);
});

test('converge makes each partner a budget, and the joint budget for both, and the identity step hands them over', async () => {
  // Bob's account named wrongly first: nothing is made for an account
  // Actual has never seen, and the run fails, naming it.
  let r = await job(['converge'], { HOUSEHOLD_B_USER: 'robert' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  the budget "${B}" waits until robert has signed in to Actual once`, 'm'));
  assert.match(r.out, new RegExp(`^FAIL  the budget "${J}" waits until robert has signed in to Actual once`, 'm'));
  assert.match(r.out, new RegExp(`^SET   made the budget "${A}", which scripts/household.sh hands to alice as the run ends$`, 'm'));
  // Until it is handed over, the job owns it, which the check names.
  r = await identity('check');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  the job still owns ${A}: make household hands it to alice$`, 'm'));
  r = await identity('handover', { HOUSEHOLD_A_USER: '' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  the job made ${A}, and holds it until HOUSEHOLD_A_USER names an account`, 'm'));
  r = await identity('handover');
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`^SET   handed ${A} to alice, who owns it now, as Actual's transfer of ownership would$`, 'm'));
  assert.match(r.out, new RegExp(`^SET   gave the job access to ${A}, as its owner's User Access Management would$`, 'm'));
  assert.doesNotMatch(r.out, /^OK {4}actual-bot is the job's account/m, 'the second pass says the account once');

  r = await job(['converge'], { HOUSEHOLD_B_USER: '' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  no budget named "${B}" is open to the job, and HOUSEHOLD_B_USER is empty`, 'm'));

  r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, new RegExp(`^SET   made the budget "${B}", which scripts/household.sh hands to bob as the run ends$`, 'm'));
  assert.match(r.out, new RegExp(`^SET   made the budget "${J}", which scripts/household.sh hands to alice, and opens to bob, as the run ends$`, 'm'));
  assert.doesNotMatch(r.out, new RegExp(`made the budget "${A}"`));
  r = await identity('handover');
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  for (const [name, who] of [[B, 'bob'], [J, 'alice']]) {
    assert.match(r.out, new RegExp(`^SET   handed ${name} to ${who}, who owns it now`, 'm'));
  }
  assert.match(r.out, new RegExp(`^SET   gave bob access to ${J}, as its owner's User Access Management would$`, 'm'));

  // Each partner sees their own and the joint budget, owned as asked, and
  // Bob, an ordinary user, never Alice's.
  const bob = await visible(users.bob.token);
  assert.deepEqual(Object.keys(bob).sort(), [B, J].sort());
  assert.deepEqual(bob[B], { owner: 'bob', access: ['actual-bot'] });
  assert.deepEqual(bob[J], { owner: 'alice', access: ['actual-bot', 'bob'] });
  const bot = await visible(env.HOUSEHOLD_TOKEN);
  assert.deepEqual(Object.keys(bot).sort(), [A, B, J].sort());
  assert.deepEqual(bot[A], { owner: 'alice', access: ['actual-bot'] });

  // What the configuration names is in each: the accounts, on budget and
  // empty, the joint category in each partner's, and Contributions in the
  // joint budget's income.
  await api.init({ serverURL: server.url, dataDir: path.join(work, 'harness'), sessionToken: env.HOUSEHOLD_TOKEN });
  const a = await open(A);
  assert.deepEqual(a.accounts, ['IOU Bob', 'Up Spending']);
  assert.ok(a.category('2Up', 'Joint'), 'Alice has the joint category');
  assert.equal(await a.balance('Up Spending'), 0);
  const b = await open(B);
  assert.deepEqual(b.accounts, ['B Up', 'IOU Alice']);
  assert.ok(b.category('2Up', 'Joint'), 'Bob has the joint category');
  const j = await open(J);
  assert.deepEqual(j.accounts, ['2Up']);
  assert.ok(j.category('Contributions')?.is_income, 'the joint budget has Contributions as income');
  assert.ok(!j.category('2Up', 'Joint'), 'the joint budget has no category for moving money into itself');

  // Then the identity step and the check find nothing to do.
  r = await identity('check');
  assert.equal(r.code, 0, r.out);
  for (const name of [A, B, J]) assert.match(r.out, new RegExp(`^OK    the job may open ${name}$`, 'm'));
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
  r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.equal(lines(r.out, 'SET').length, 0, r.out);
});

test('the identity step gives the job access to a budget a partner made themselves, and refuses what would give it more', async () => {
  // A budget Bob made, and the job's access to it taken away, as Bob's
  // User Access Management can.
  const [[fileId]] = await one('SELECT id FROM files WHERE name = ?', [B]);
  await one('DELETE FROM user_access WHERE user_id = ? AND file_id = ?', [users['actual-bot'].id, fileId]);
  let r = await identity('check');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  the job may not open ${B}: make household gives it access`, 'm'));
  r = await job(['converge', '--check']);
  assert.equal(r.code, 1, r.out);
  r = await identity('converge');
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`^SET   gave the job access to ${B}, as its owner's User Access Management would$`, 'm'));

  // Two budgets of one name: the owner's is chosen when .env names them,
  // and otherwise neither.
  const twin = randomUUID();
  await one('INSERT INTO files (id, group_id, name, owner, deleted) VALUES (?, ?, ?, ?, 0)', [twin, randomUUID(), B, users.alice.id]);
  r = await identity('check');
  assert.equal(r.code, 0, r.out);
  r = await identity('check', { HOUSEHOLD_B_USER: '' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`^FAIL  2 budgets are named ${B} in Actual: rename all but one, or name its owner in .env$`, 'm'));
  await one('DELETE FROM files WHERE id = ?', [twin]);

  // The job's account disabled, as Actual's User Directory does, and made
  // an administrator: each refused, and nothing changed.
  const bot = users['actual-bot'].id;
  for (const [change, undo, why] of [
    ['UPDATE users SET enabled = 0 WHERE id = ?', 'UPDATE users SET enabled = 1 WHERE id = ?', /is disabled in Actual's User Directory/],
    ["UPDATE users SET role = 'ADMIN' WHERE id = ?", "UPDATE users SET role = 'BASIC' WHERE id = ?", /is an administrator in Actual, where the job must be an ordinary user/],
    ['UPDATE users SET owner = 1 WHERE id = ?', 'UPDATE users SET owner = 0 WHERE id = ?', /is the owner in Actual, where the job must be an ordinary user/],
  ]) {
    await one(change, [bot]);
    r = await identity('converge');
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, why);
    assert.equal(lines(r.out, 'SET').length, 0, r.out);
    await one(undo, [bot]);
  }

  // A token of someone else's in .env is refused, never taken over.
  r = await identity('converge', { HOUSEHOLD_TOKEN: users.bob.token });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  HOUSEHOLD_TOKEN is the session of another account in Actual, not actual-bot's/m);
  assert.deepEqual(await one('SELECT user_id FROM sessions WHERE token = ?', [users.bob.token]), [[users.bob.id]]);

  // The session gone, as after account.sqlite came back from an older
  // backup, or expired: the check fails, and converge makes it again under
  // the same token, so .env needs no change.
  await one('DELETE FROM sessions WHERE token = ?', [env.HOUSEHOLD_TOKEN]);
  r = await identity('check');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  Actual has no session for HOUSEHOLD_TOKEN: make household makes it$/m);
  r = await identity('converge');
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET   made the job's session in Actual, which never expires$/m);
  await one('UPDATE sessions SET expires_at = ? WHERE token = ?', [Math.floor(Date.now() / 1000) - 60, env.HOUSEHOLD_TOKEN]);
  r = await identity('check');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  the job's session in Actual has expired: make household renews it$/m);
  r = await identity('converge');
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET   renewed the job's session in Actual, which now never expires$/m);
  assert.equal((await ask('/account/validate', env.HOUSEHOLD_TOKEN)).data.userName, 'actual-bot');
});

test("up-fetch reads 2Up once, with the first token that sees it, and each partner's own accounts", async () => {
  const r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, /^OK    The joint accounts, read with Alice's token: 1 account, /m);
  const files = feedFiles('J');
  assert.equal(files.length, 1);
  const feed = JSON.parse(fs.readFileSync(path.join(feeds, 'J', files[0]), 'utf8'));
  assert.deepEqual(feed.partners, { A: ['a-spend'], B: ['b-spend'] });
  assert.deepEqual(feed.accounts.map((a) => [a.up, a.upId, a.settledBalance]), [['2Up Spending', 'j-2up', settled('j-2up')]]);
  // Each partner's own feed names which of their accounts are joint.
  const fa = JSON.parse(fs.readFileSync(path.join(feeds, 'A', feedFiles('A')[0]), 'utf8'));
  assert.deepEqual([fa.joint, fa.own], [['j-2up'], ['a-spend']]);
  // 2Up's transactions were asked for once, with Alice's token alone.
  const asked = up.requests.filter((q) => q.path.includes('/j-2up/'));
  assert.ok(asked.length && asked.every((q) => q.auth === `Bearer ${UP.A}`), JSON.stringify(asked));
});

test('feeds puts each contribution in Contributions under its partner, each joint purchase with who made it, and the starting balances', async () => {
  let r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  quiet(r.out);
  assert.match(r.out, /^SET   the joint budget's 2Up: a starting balance on /m);
  assert.match(r.out, /^OK    the joint budget's fed accounts hold Up's balances, without its holds$/m);
  assert.match(r.out, /^OK    Alice's fed accounts hold Up's balances, without its holds$/m);
  assert.match(r.out, /^OK    Bob's fed accounts hold Up's balances, without its holds$/m);

  const j = await open(J);
  const rows = await j.rows('2Up');
  const by = (upId) => rows.find((t) => t.imported_id === `up:${upId}`);
  const contributions = j.category('Contributions').id;
  assert.deepEqual([j.payeeName(by('j-from-a').payee), by('j-from-a').category, by('j-from-a').amount], ['Alice', contributions, 10000]);
  assert.deepEqual([j.payeeName(by('j-from-b').payee), by('j-from-b').category, by('j-from-b').amount], ['Bob', contributions, 8000]);
  assert.match(by('j-groceries').notes, /by Alice Example/);
  assert.match(by('j-dinner').notes, /by Bob Example/);
  assert.equal(by('j-held'), undefined, 'a hold waits until it settles');
  assert.equal(by('j-old'), undefined, 'nothing from before the cut-over');
  // The starting balance: what 2Up held the day before the cut-over.
  const opening = by('opening:j-2up');
  assert.deepEqual([opening.date, opening.amount, j.payeeName(opening.payee), j.categoryName(opening.category)],
    [day(31), up.accounts['j-2up'].opening - 700, 'Starting Balance', 'Starting Balances']);
  assert.equal(await j.balance('2Up'), settled('j-2up'));

  // In Alice's own budget, what she moved into 2Up is spending in the
  // joint category, and her account starts where Up's did.
  const a = await open(A);
  const aRows = await a.rows('Up Spending');
  const moved = aRows.find((t) => t.imported_id === 'up:a-in');
  assert.deepEqual([moved.amount, moved.category, moved.transfer_id], [-10000, a.category('2Up', 'Joint').id, null]);
  assert.equal(aRows.find((t) => t.imported_id === 'up:opening:a-spend').amount, up.accounts['a-spend'].opening - 1500);
  assert.equal(await a.balance('Up Spending'), settled('a-spend'));
  const b = await open(B);
  assert.equal((await b.rows('B Up')).find((t) => t.imported_id === 'up:b-in').category, b.category('2Up', 'Joint').id);

  // Fetched and imported again, nothing changes, and no second opening.
  r = await fetchUp();
  assert.equal(r.code, 0, r.out);
  r = await job(['feeds']);
  assert.equal(r.code, 0, r.out);
  assert.equal(lines(r.out, 'SET').length, 0, r.out);
  assert.equal((await (await open(J)).rows('2Up')).length, rows.length);
});

test("one partner's token refused, 2Up comes in with the other's, and that partner alone fails", async () => {
  add('j-later', 'j-2up', { day: 0, amount: -1200, description: 'Bakery', by: 'Bob Example' });
  up.tokens.A = 'up:yeah:revoked';
  try {
    let r = await fetchUp();
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Up refused HOUSEHOLD_A_UP_TOKEN, Alice's/m);
    assert.match(r.out, /^OK    The joint accounts, read with Bob's token: 1 account, /m);
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(feeds, 'J', feedFiles('J').at(-1)), 'utf8')).partners, { B: ['b-spend'] });
    r = await job(['feeds']);
    assert.equal(r.code, 0, r.out);
    const j = await open(J);
    assert.ok((await j.rows('2Up')).some((t) => t.imported_id === 'up:j-later'));
    assert.equal(await j.balance('2Up'), settled('j-2up'));

    // Neither token sees 2Up, by name: the joint feed fails, naming both.
    up.tokens.B = 'up:yeah:revoked-too';
    r = await fetchUp();
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  No Up token read the joint accounts \(HOUSEHOLD_JOINT_UP_ACCOUNTS\)/m);
  } finally {
    up.tokens = { ...UP };
  }
  // 2Up listed by a token as an individual account is not taken for it.
  up.accounts['j-2up'].joint = false;
  try {
    const r = await fetchUp();
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /Alice's Up has 2Up Spending, but not as a joint account/);
  } finally {
    up.accounts['j-2up'].joint = true;
  }
});
