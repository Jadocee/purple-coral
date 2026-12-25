// The household's setup, end to end, against a real actual-server at the
// pinned version whose /data is a directory here, as CONFIG_ROOT/actual is on
// the VM. The job's own account, actual-bot, is made in Actual's account
// database by the identity step's own code, read out of scripts/household.sh
// and run as it stands. Then the budgets the job makes for each partner and
// hands over, the joint budget shared between them, and the accounts the
// configuration names. Then the joint accounts' Up feed, 2Up's, through the
// stand-in for Up's API (up-api.mjs), where both partners' tokens see it:
// money each moves in from an account of their own, purchases by either, and
// the starting balances. The partners' own accounts in Actual are made as
// its OpenID sign-in makes them (accounts/openid.ts at 26.12.0), there being
// no Authentik here. The steps run in order and build on each other. Each
// check that guards something is also made to fail here, on purpose. up-fetch
// is the Rust build in ../up-fetch, made there first with cargo build
// --release.

import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import api from '@actual-app/api';
import { begin, day, feedFiles, finish, needUpFetch, openApi, run, runJob, runUpFetch, server, work } from './harness.mjs';
import { add, serveUp, settled, up } from './up-api.mjs';

const TZ = 'Australia/Sydney';
process.env.TZ = TZ;

const SCRIPT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'scripts', 'household.sh');
const A = 'Setup test A';
const B = 'Setup test B';
const J = 'Setup test joint';
const UP = { A: 'up:yeah:alice-setup-token', B: 'up:yeah:bob-setup-token' };

// 2Up is one account that both tokens list, as JOINT, by one ID. Each
// partner's own Spending is INDIVIDUAL and seen by their token alone.
up.tokens = { ...UP };
Object.assign(up.accounts, {
  'a-spend': { name: 'Spending', opening: 80000, seen: ['A'] },
  'b-spend': { name: 'Spending', opening: 60000, seen: ['B'] },
  'j-2up': { name: '2Up Spending', opening: 3000, seen: ['A', 'B'], joint: true },
});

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

// --- the harness --------------------------------------------------------------

let feeds;
let accountDb;
let env;
let fetchEnv;
const users = {};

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

const job = (args, extra = {}) => runJob(args, { ...env, ...extra });
const fetchUp = (extra = {}) => runUpFetch({ ...fetchEnv, ...extra });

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
  needUpFetch();
  const given = await begin('household-setup-test', { ownData: true });
  feeds = path.join(work, 'job', 'feeds');
  accountDb = path.join(work, 'actual', 'server-files', 'account.sqlite');
  const since = day(30);
  env = {
    ...given,
    TZ,
    // What household.sh generates into .env, before the session exists.
    HOUSEHOLD_TOKEN: randomUUID(),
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
    HOUSEHOLD_UP_API_URL: await serveUp(),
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

after(finish);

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
  await openApi(env.HOUSEHOLD_TOKEN);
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
  // Alice moves money in meanwhile, from an account Bob's token does not list.
  add('a-in-later', 'a-spend', { day: 0, amount: -2500, description: 'Transfer to 2Up Spending', transfer: 'j-2up' });
  add('j-from-a-later', 'j-2up', { day: 0, amount: 2500, description: 'Transfer from Spending', transfer: 'a-spend', by: 'Alice Example' });
  up.tokens.A = 'up:yeah:revoked';
  try {
    let r = await fetchUp();
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL  Up refused HOUSEHOLD_A_UP_TOKEN, Alice's/m);
    assert.match(r.out, /^OK    The joint accounts, read with Bob's token: 1 account, /m);
    // Alice's account as her token last listed it.
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(feeds, 'J', feedFiles('J').at(-1)), 'utf8')).partners, { A: ['a-spend'], B: ['b-spend'] });
    r = await job(['feeds']);
    assert.equal(r.code, 0, r.out);
    const j = await open(J);
    const rows = await j.rows('2Up');
    assert.ok(rows.some((t) => t.imported_id === 'up:j-later'));
    const hers = rows.find((t) => t.imported_id === 'up:j-from-a-later');
    assert.deepEqual([j.payeeName(hers.payee), hers.category], ['Alice', j.category('Contributions').id]);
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

test("a token that has yet to list its accounts holds 2Up's feed back while Up does not answer it, and not once refused", async () => {
  // The job imports a contribution once, so one that came in before the feed
  // knew whose it was would stay without a category.
  const fresh = path.join(work, 'fresh');
  fs.mkdirSync(fresh);
  const joint = () => fs.readdirSync(path.join(fresh, 'J')).filter((f) => f.startsWith('up-'));
  up.mode.A = 'down';
  try {
    const r = await fetchUp({ HOUSEHOLD_FEEDS_DIR: fresh });
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^OK    Bob's Up: /m);
    assert.match(r.out, /^FAIL  Up has not answered for the joint accounts since this feed began/m);
    assert.deepEqual(joint(), []);
  } finally {
    delete up.mode.A;
  }
  up.tokens.A = 'up:yeah:revoked';
  try {
    const r = await fetchUp({ HOUSEHOLD_FEEDS_DIR: fresh });
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^OK    The joint accounts, read with Bob's token: 1 account, /m);
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(fresh, 'J', joint()[0]), 'utf8')).partners, { B: ['b-spend'] });
  } finally {
    up.tokens = { ...UP };
  }
});
