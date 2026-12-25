// The household job, run as its command line, against a real actual-server
// at the pinned version with two budgets made through the API. The steps run
// in order and build on each other, as the household's own use would: the
// model converged, purchases imported and split by its rules, the mirror run
// over adds, edits, deletions, hand edits, drift, settlements and the
// cut-over date, the balance read, and purchases categorised after their
// import split by the job as the rules split their twins. Each check that
// guards something is also made to fail here, on purpose.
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
import { ENGINE, OWN_IDS, startServer, stopServers } from './server.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const MAIN = path.join(here, '..', 'src', 'main.js');
const CONFIG = path.resolve(here, '..', '..', '..', 'config', 'static', 'household');
const IMAGE = process.env.HOUSEHOLD_TEST_IMAGE || '';
const PREFIX = process.env.HOUSEHOLD_TEST_PREFIX || 'household-test';
const A = 'Household test A';
const B = 'Household test B';

/** n days ago, local time, as Actual writes dates. */
function day(n) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

let server;
let work;
let lib;
const syncId = {};
const password = {};
let env;

// Ctrl-C reaches every process of the run, and this file's own, unlike
// node --test's, has no handler for it: it would end where it stood, after()
// never run and its server left running. On SIGINT or SIGTERM the server and
// the work directory go first, and the process then ends by that signal. Set
// before before(), whose server starts while this file is still loading, and
// kept until then: node --test answers the same signal by sending this
// process SIGTERM, which would otherwise end it halfway through. node --test
// also exits at once, and the next report this process writes it fails on a
// pipe no one reads. Unheeded, that failure ends the process first.
function onSignal(signal) {
  stopServers();
  if (work) fs.rmSync(work, { recursive: true, force: true });
  process.off('SIGINT', onSignal).off('SIGTERM', onSignal);
  process.kill(process.pid, signal);
}
process.on('SIGINT', onSignal).on('SIGTERM', onSignal);
for (const stream of [process.stdout, process.stderr]) stream.on('error', () => {});

before(async () => {
  quietConsole(false);
  server = await startServer(PREFIX);
  work = fs.mkdtempSync(path.join(os.tmpdir(), 'household-test-'));
  fs.mkdirSync(path.join(work, 'job'));
  fs.mkdirSync(path.join(work, 'harness'));
  env = {
    ACTUAL_SERVER_URL: server.url,
    HOUSEHOLD_TOKEN: server.token,
    HOUSEHOLD_DATA_DIR: path.join(work, 'job'),
    HOUSEHOLD_CONFIG_DIR: CONFIG,
    HOUSEHOLD_SINCE: day(60),
    HOUSEHOLD_SPLIT: '60',
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_BUDGET: A,
    HOUSEHOLD_A_ACCOUNTS: 'A Everyday,A Credit',
    HOUSEHOLD_A_SETTLE_MATCH: 'BOB SMITH',
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_BUDGET: B,
    HOUSEHOLD_B_ACCOUNTS: 'B Everyday',
    HOUSEHOLD_B_SETTLE_MATCH: 'ALICE SMITH',
  };
  lib = await api.init({ serverURL: server.url, dataDir: path.join(work, 'harness'), sessionToken: server.token });
  for (const [name, accounts] of [[A, ['A Everyday', 'A Credit', 'A Other']], [B, ['B Everyday']]]) {
    await lib.send('create-budget', { budgetName: name });
    for (const account of accounts) await api.createAccount({ name: account, offbudget: false }, 0);
    // One rule of the household's own, which converge must leave alone.
    if (name === A) {
      await api.createRule({ stage: null, conditionsOp: 'and', conditions: [{ field: 'imported_payee', op: 'contains', value: 'steam' }], actions: [{ op: 'set', field: 'notes', value: 'games' }] });
    }
    await api.sync();
    await lib.send('close-budget');
  }
  for (const b of await api.getBudgets()) if (b.state === 'remote') syncId[b.name] = b.groupId;
  assert.ok(syncId[A] && syncId[B], 'both test budgets reached the server');
});

after(async () => {
  // The server goes whatever became of before() and of the API: a shutdown
  // that never settles is given up after a minute, and stopServers() also
  // reaches a server whose startServer() never returned.
  let timer;
  try {
    await Promise.race([api.shutdown(), new Promise((resolve) => { timer = setTimeout(resolve, 60_000); })]);
  } finally {
    clearTimeout(timer);
    stopServers();
    if (work) fs.rmSync(work, { recursive: true, force: true });
  }
});

/** Runs the job and resolves to its exit code and everything it printed. */
function job(args, extra = {}) {
  const vars = { ...env, ...extra };
  let command = process.execPath;
  let argv = [MAIN, ...args];
  if (IMAGE) {
    // As the stack runs it, sharing the server's network namespace instead
    // of personal_apps. Values reach the engine through its environment, not
    // argv.
    vars.ACTUAL_SERVER_URL = 'http://127.0.0.1:5006';
    vars.HOUSEHOLD_DATA_DIR = '/data';
    vars.HOUSEHOLD_CONFIG_DIR = '/config';
    command = ENGINE;
    argv = ['run', '--rm', ...OWN_IDS, '--network', `container:${server.name}`, '--user', `${process.getuid()}:${process.getgid()}`,
      '--read-only', '--tmpfs', '/tmp', '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges:true', '--init',
      '-v', `${path.join(work, 'job')}:/data`, '-v', `${CONFIG}:/config:ro`,
      ...Object.keys(vars).flatMap((k) => ['-e', k]), IMAGE, ...args];
  }
  return new Promise((resolve, reject) => {
    const child = spawn(command, argv, { env: { ...process.env, ...vars } });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    child.on('error', reject);
    child.on('close', (code) => resolve({ code, out }));
  });
}

/** Opens a budget in the harness's own copy, synced with what the job wrote. */
async function open(name) {
  await api.downloadBudget(syncId[name], password[name] ? { password: password[name] } : undefined);
  const accounts = await api.getAccounts();
  const categories = await api.getCategories();
  const id = (n) => accounts.find((x) => x.name === n)?.id;
  return {
    id,
    category: (n) => categories.find((c) => c.name === n)?.id,
    categoryName: (cid) => categories.find((c) => c.id === cid)?.name ?? null,
    rows: (n) => api.getTransactions(id(n), '2000-01-01', '2999-12-31'),
    copies: async (n) => (await api.getTransactions(id(n), '2000-01-01', '2999-12-31')).filter((t) => t.imported_id?.startsWith('mirror:')),
    balance: (n) => api.getAccountBalance(id(n)),
    import: (n, rows, opts) => api.importTransactions(id(n), rows.map((r) => ({ ...r, category: r.category ? categories.find((c) => c.name === r.category).id : undefined })), opts),
    batch: (b) => lib.send('transactions-batch-update', { added: [], updated: [], deleted: [], ...b }),
  };
}

const parentOf = (rows, importedId) => rows.find((t) => t.imported_id === importedId);

/** Both sides of the ledger as they stand: each IOU account's balance, and its copies by import ID and amount. */
async function ledger(iouA = 'IOU Bob', iouB = 'IOU Alice') {
  const sides = [];
  for (const [name, iou] of [[A, iouA], [B, iouB]]) {
    const b = await open(name);
    sides.push({ balance: await b.balance(iou), copies: (await b.copies(iou)).map((t) => `${t.imported_id} ${t.amount}`).sort() });
  }
  return sides;
}

/**
 * Waits, if need be, for the server to allow the requests a step makes.
 * actual-server allows one address 500 requests a minute (26.12.0), and says
 * how many are left in every answer. The harness and the job run from source
 * are one address, and the steps above use most of a minute's. The job in its
 * image shares the server's network namespace, so its requests come from that
 * namespace's loopback, another address, asked from inside it: unwatched, it
 * ran out of requests there on 2026-12-02, and three steps failed.
 */
async function headroom(requests) {
  const r = await fetch(`${server.url}/health`);
  await r.arrayBuffer();
  const counts = [[r.headers.get('ratelimit-remaining'), r.headers.get('ratelimit-reset')]];
  if (IMAGE) counts.push(execFileSync(ENGINE, ['exec', server.name, 'node', '-e', ASK_LOOPBACK], { encoding: 'utf8' }).trim().split(' '));
  const wait = Math.max(0, ...counts.filter(([left]) => Number(left) < requests).map(([, reset]) => Number(reset) + 1));
  if (wait) await sleep(wait * 1000);
}

/** What headroom() runs inside the server's container: its loopback's count and reset, in seconds. */
const ASK_LOOPBACK = `fetch('http://127.0.0.1:5006/health').then(async (a) => {
  await a.arrayBuffer();
  console.log(a.headers.get('ratelimit-remaining'), a.headers.get('ratelimit-reset'));
});`;

// No line the job prints may carry an amount or a merchant.
const quiet = (out) => {
  assert.doesNotMatch(out, /\d+\.\d\d/, 'printed an amount');
  assert.doesNotMatch(out, /COLES|TELSTRA|SUSHI|BUNNINGS|OSKO|WOOLWORTHS|KMART|MYER|MURPHY/i, 'printed a payee');
};

test('a configuration that cannot work is refused before anything connects', async () => {
  let r = await job(['mirror'], { HOUSEHOLD_SINCE: '', HOUSEHOLD_TOKEN: 'two words' });
  assert.equal(r.code, 2);
  assert.match(r.out, /HOUSEHOLD_SINCE is empty/);
  assert.match(r.out, /HOUSEHOLD_TOKEN holds a space/);
  r = await job(['converge'], { HOUSEHOLD_SPLIT: '100', HOUSEHOLD_B_ACCOUNTS: 'B Everyday,IOU Alice' });
  assert.equal(r.code, 2);
  assert.match(r.out, /HOUSEHOLD_SPLIT=100 is not a whole percentage/);
  assert.match(r.out, /HOUSEHOLD_B_ACCOUNTS lists IOU Alice, the IOU account itself/);
  r = await job(['mirror', '--check']);
  assert.equal(r.code, 2);
});

test('converge --check fails on budgets without the model', async () => {
  const r = await job(['converge', '--check']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Alice's budget has no account IOU Bob/);
  assert.match(r.out, /Bob's budget has no category group Shared/);
});

test('converge creates the model in both budgets', async () => {
  const r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  for (const [name, iou, accounts, share, other, settle] of [
    [A, 'IOU Bob', ['A Everyday', 'A Credit'], 60, 'Bob', 'BOB SMITH'],
    [B, 'IOU Alice', ['B Everyday'], 40, 'Alice', 'ALICE SMITH'],
  ]) {
    const b = await open(name);
    const account = (await api.getAccounts()).find((x) => x.name === iou);
    assert.equal(account.offbudget, false, `${iou} is on budget`);
    const group = (await api.getCategoryGroups()).find((g) => g.name === 'Shared');
    const listed = fs.readFileSync(path.join(CONFIG, 'categories.txt'), 'utf8').split('\n').filter((l) => l && !l.startsWith('#'));
    assert.deepEqual((await api.getCategories()).filter((c) => c.group_id === group.id).map((c) => c.name).sort(), [...listed].sort());
    const payee = (await api.getPayees()).find((p) => p.transfer_acct === account.id).id;
    const rules = await api.getRules();
    const mine = accounts.map(b.id).sort();
    const cond = (rule, field, op) => rule.conditions.find((c) => c.field === field && c.op === op)?.value;
    const S = rules.filter((x) => cond(x, 'category_group', 'is') === group.id);
    assert.equal(S.length, 1);
    assert.equal(S[0].stage, 'post');
    assert.deepEqual([...cond(S[0], 'account', 'oneOf')].sort(), mine);
    assert.equal(cond(S[0], 'notes', 'doesNotContain'), '#theirs');
    assert.equal(S[0].actions.find((x) => x.options?.method === 'fixed-percent').value, share);
    assert.equal(S[0].actions.find((x) => x.field === 'payee').value, payee);
    assert.equal(S[0].actions.find((x) => x.field === 'notes').value, `${other}'s share`);
    const G = rules.filter((x) => cond(x, 'notes', 'hasTags') === '#theirs');
    assert.equal(G.length, 1);
    assert.equal(G[0].actions.find((x) => x.options?.method === 'fixed-percent').value, 0);
    const T = rules.filter((x) => cond(x, 'imported_payee', 'contains') === settle);
    assert.equal(T.length, 1);
    assert.equal(T[0].stage, null);
    assert.deepEqual(T[0].actions.map((x) => [x.field, x.value]), [['payee', payee]]);
    if (name === A) assert.ok(rules.some((x) => cond(x, 'imported_payee', 'contains') === 'steam'), "the household's own rule is still there");
  }
});

test('a budget the bot cannot open, or a token the server refuses, fails by name', async () => {
  let r = await job(['balance'], { HOUSEHOLD_B_BUDGET: 'No such budget' });
  assert.equal(r.code, 1);
  assert.match(r.out, /no budget named "No such budget" is open to the bot/);
  r = await job(['balance'], { HOUSEHOLD_TOKEN: '00000000-0000-4000-8000-000000000000' });
  assert.equal(r.code, 1);
  assert.match(r.out, /Actual refused HOUSEHOLD_TOKEN \(.*\): make household makes the job's session again/);
});

test('converge is idempotent, and --check then passes', async () => {
  let r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m);
  assert.equal(r.out.match(/^OK/gm).length, 2);
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
});

test('an IOU account deleted in Actual is made again, and the rules that named it name the new one', async () => {
  await open(B);
  const before = (await api.getRules()).map((x) => x.id).sort();
  await api.closeAccount((await api.getAccounts()).find((x) => x.name === 'IOU Alice').id);
  assert.ok(!(await api.getAccounts()).some((x) => x.name === 'IOU Alice'), 'closed with nothing in it, it is deleted');
  await api.sync();
  let r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Bob's budget: created the account IOU Alice, on budget$/m);
  assert.equal(r.out.match(/^SET {3}Bob's budget: put back the .* rule \([SGT]\), which differed in the IOU account$/gm)?.length, 3, r.out);
  await open(B);
  assert.deepEqual((await api.getRules()).map((x) => x.id).sort(), before, 'none was made beside another');
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
});

test('converge --check names drift, and converge puts it back in place', async () => {
  let b = await open(A);
  const S = (await api.getRules()).find((x) => x.stage === 'post' && x.conditions.some((c) => c.field === 'category_group'));
  await api.updateRule({ ...S, actions: S.actions.map((x) => (x.options?.method === 'fixed-percent' ? { ...x, value: 50 } : x)) });
  await api.sync();
  b = await open(B);
  const T = (await api.getRules()).find((x) => x.conditions.some((c) => c.field === 'imported_payee' && c.value === 'ALICE SMITH'));
  await api.deleteRule(T.id);
  await api.sync();

  let r = await job(['converge', '--check']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Alice's budget: the split rule \(S\) differs from the model in the percentage/);
  assert.match(r.out, /Bob's budget lacks the settlement rule \(T\)/);
  r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /put back the split rule \(S\)/);
  assert.match(r.out, /Bob's budget: created the settlement rule \(T\)/);
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
  b = await open(A);
  const after = (await api.getRules()).find((x) => x.id === S.id);
  assert.equal(after.actions.find((x) => x.options?.method === 'fixed-percent').value, 60, 'corrected in place, keeping its ID');
  void b;
});

test('converge reports a split rule of anyone else\'s, and leaves it', async () => {
  await open(A);
  const iou = (await api.getAccounts()).find((x) => x.name === 'IOU Bob');
  const payee = (await api.getPayees()).find((p) => p.transfer_acct === iou.id).id;
  const group = (await api.getCategoryGroups()).find((g) => g.name === 'Shared').id;
  const stray = await api.createRule({ stage: 'post', conditionsOp: 'and',
    conditions: [{ field: 'category_group', op: 'is', value: group }, { field: 'notes', op: 'hasTags', value: '#split70' }],
    actions: [{ op: 'set-split-amount', value: 70, options: { splitIndex: 1, method: 'fixed-percent' } }, { op: 'set-split-amount', value: null, options: { splitIndex: 2, method: 'remainder' } }, { op: 'set', field: 'payee', value: payee, options: { splitIndex: 2 } }] });
  await api.sync();
  let r = await job(['converge']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`rule ${stray.id} splits purchases into a transfer and is not one of the household's`));
  await open(A);
  assert.ok((await api.getRules()).some((x) => x.id === stray.id), 'left in place');
  await api.deleteRule(stray.id);
  await api.sync();
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
});

test('converge names a settlement rule changed past recognising, and makes no T beside it', async () => {
  await open(B);
  const isT = (x) => x.conditions.some((c) => c.field === 'imported_payee' && c.value === 'ALICE SMITH');
  const T = (await api.getRules()).find(isT);
  const iou = (await api.getAccounts()).find((x) => x.name === 'IOU Alice');
  const payee = (await api.getPayees()).find((p) => p.transfer_acct === iou.id).id;
  const toIou = async () => (await api.getRules()).filter((x) => x.actions.some((a) => a.field === 'payee' && !a.options?.splitIndex && a.value === payee));
  // Its bank-text condition deleted: every transaction on the account would
  // now become a settlement.
  await api.updateRule({ ...T, conditions: T.conditions.filter((c) => c.field !== 'imported_payee') });
  await api.sync();
  let r = await job(['converge', '--check']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`Bob's budget: rule ${T.id} makes whole transactions transfers with IOU Alice, and is not the settlement rule \\(T\\)`));
  assert.doesNotMatch(r.out, /lacks the settlement rule/);
  r = await job(['converge']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`rule ${T.id} makes whole transactions transfers with IOU Alice`));
  assert.doesNotMatch(r.out, /created the settlement rule/);
  await open(B);
  assert.equal((await toIou()).length, 1, 'no second T beside the changed one');
  await api.deleteRule(T.id);
  await api.sync();
  r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Bob's budget: created the settlement rule \(T\)/);

  // Beside T, a changed copy of it is named, and fails nothing.
  await open(B);
  const { id, ...made } = (await api.getRules()).find(isT);
  const copy = await api.createRule({ ...made, stage: 'pre' });
  await api.sync();
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`note  Bob's budget: rule ${copy.id} makes whole transactions transfers with IOU Alice`));
  await open(B);
  await api.deleteRule(copy.id);
  await api.sync();
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /makes whole transactions transfers/);
  void id;
});

test('the rules split, hand over and leave alone what they should on import', async () => {
  let b = await open(A);
  await b.import('A Everyday', [
    { date: day(10), amount: -15000, payee_name: 'COLES 0423', imported_id: 'a1', category: 'Groceries' },
    { date: day(9), amount: -4500, payee_name: 'TELSTRA', imported_id: 'a2', category: 'Utilities', notes: "Bob's phone #theirs" },
    { date: day(8), amount: -2000, payee_name: 'STEAM GAMES', imported_id: 'a3' },
  ]);
  await b.import('A Credit', [{ date: day(7), amount: -3000, payee_name: 'BUNNINGS', imported_id: 'a4', category: 'Household' }]);
  await b.import('A Other', [{ date: day(7), amount: -1000, payee_name: 'IGA', imported_id: 'a5', category: 'Groceries' }]);
  await api.sync();
  const rows = [...await b.rows('A Everyday'), ...await b.rows('A Credit'), ...await b.rows('A Other')];
  const lines = (id) => parentOf(rows, id).subtransactions.map((s) => [s.amount, !!s.transfer_id, b.categoryName(s.category), s.notes]);
  assert.deepEqual(lines('a1'), [[-9000, false, 'Groceries', null], [-6000, true, null, "Bob's share"]]);
  assert.deepEqual(lines('a2'), [[0, false, 'Utilities', null], [-4500, true, null, "Bob's share"]]);
  assert.deepEqual(lines('a4'), [[-1800, false, 'Household', null], [-1200, true, null, "Bob's share"]]);
  assert.equal(parentOf(rows, 'a3').subtransactions.length, 0, 'uncategorised: not split');
  assert.equal(parentOf(rows, 'a3').notes, 'games', "the household's own rule still runs");
  assert.equal(parentOf(rows, 'a5').subtransactions.length, 0, 'an account not listed: not split');
  assert.equal(await b.balance('IOU Bob'), 6000 + 4500 + 1200);

  b = await open(B);
  await b.import('B Everyday', [{ date: day(6), amount: -8500, payee_name: 'SUSHI TRAIN', imported_id: 'b1', category: 'Dining out', notes: 'anniversary' }]);
  await api.sync();
  const sushi = parentOf(await b.rows('B Everyday'), 'b1');
  assert.deepEqual(sushi.subtransactions.map((s) => [s.amount, !!s.transfer_id]), [[-3400, false], [-5100, true]]);
  assert.equal(await b.balance('IOU Alice'), 5100);
});

test('mirror --dry-run says what it would do and writes nothing', async () => {
  const r = await job(['mirror', '--dry-run']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: would add 3, change 0, delete 0/);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: would add 1, change 0, delete 0/);
  assert.match(r.out, /Alice's budget: would give 6 split lines an import ID/);
  assert.match(r.out, /IOU Bob and IOU Alice agree/, 'checked as the run would leave them');
  quiet(r.out);
  let b = await open(B);
  assert.equal((await b.copies('IOU Alice')).length, 0);
  b = await open(A);
  assert.equal(parentOf(await b.rows('A Everyday'), 'a1').subtransactions[0].imported_id, null);
});

test('mirror copies each share into the other IOU account, and the two agree', async () => {
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 3 added, 0 changed, 0 deleted/);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: 1 added, 0 changed, 0 deleted/);
  assert.match(r.out, /OK {4}IOU Bob and IOU Alice agree/);
  quiet(r.out);

  let b = await open(A);
  const legs = new Map((await b.rows('IOU Bob')).filter((t) => t.transfer_id).map((t) => [t.id, t]));
  const rows = await b.rows('A Everyday');
  assert.deepEqual(parentOf(rows, 'a1').subtransactions.map((s) => s.imported_id), ['a1#1', 'a1#2'], 'split lines stamped');
  const fromB = await b.copies('IOU Bob');
  assert.deepEqual(fromB.map((t) => [t.amount, b.categoryName(t.category)]), [[-5100, 'Dining out']]);
  assert.equal(fromB[0].notes, 'Bob paid: Sushi Train - anniversary');
  assert.equal(fromB[0].transfer_id, null);

  b = await open(B);
  const fromA = (await b.copies('IOU Alice')).sort((x, y) => x.amount - y.amount);
  assert.deepEqual(fromA.map((t) => [t.amount, b.categoryName(t.category)]), [[-6000, 'Groceries'], [-4500, 'Utilities'], [-1200, 'Household']]);
  for (const t of fromA) {
    assert.ok(t.imported_id.startsWith(`mirror:${syncId[A]}:`));
    assert.equal(legs.get(t.imported_id.split(':')[2]).amount, -t.amount, 'each copy names the share it copies');
  }
  assert.equal(fromA.find((t) => t.amount === -4500).notes, "Alice paid: Telstra - Bob's phone #theirs");
  assert.equal(await b.balance('IOU Alice'), 5100 - 11700);
  b = await open(A);
  assert.equal(await b.balance('IOU Bob'), 11700 - 5100);
});

test('a second run changes nothing', async () => {
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: nothing to copy/);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: nothing to copy/);
  assert.doesNotMatch(r.out, /^SET/m);
});

test("a copy goes to Shared's category of its name, though another group has one too", async () => {
  await open(B);
  // A group made after Shared sorts below it, and Actual allows the name again there.
  const own = await api.createCategoryGroup({ name: 'Personal food' });
  const dup = await api.createCategory({ name: 'Groceries', group_id: own });
  await api.sync();
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: nothing to copy/, 'the copies stay where they are');
  const b = await open(B);
  const shared = (await api.getCategoryGroups()).find((g) => g.name === 'Shared').id;
  const inShared = (await api.getCategories()).find((c) => c.name === 'Groceries' && c.group_id === shared).id;
  assert.ok((await b.copies('IOU Alice')).some((t) => t.amount === -6000 && t.category === inShared));
  await api.deleteCategory(dup);
  await api.deleteCategoryGroup(own);
  await api.sync();
});

test('balance says who owes whom, from both budgets', async () => {
  const r = await job(['balance']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^Alice's budget: Bob owes Alice 66\.00$/m);
  assert.match(r.out, /^Bob's budget: Bob owes Alice 66\.00$/m);
  assert.match(r.out, /IOU Bob and IOU Alice agree/);
});

test('stamped split lines stop a later import merging into them (#4805)', async () => {
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(5), amount: -5000, payee_name: 'COLES 0424', imported_id: 'a7', category: 'Groceries' }]);
  await api.sync();
  const probe = [{ date: day(4), amount: -3000, payee_name: 'HARDWARE', imported_id: 'probe-1' }];
  let r = await b.import('A Everyday', probe, { dryRun: true });
  assert.equal(r.added.length, 0, 'unstamped, the -30.00 line would swallow the import: the hazard is real on this version');
  const run = await job(['mirror']);
  assert.equal(run.code, 0, run.out);
  assert.match(run.out, /Alice's budget: gave 2 split lines an import ID/);
  assert.match(run.out, /Alice's shares in Bob's IOU Alice: 1 added/);
  b = await open(A);
  r = await b.import('A Everyday', probe, { dryRun: true });
  assert.equal(r.added.length, 1, 'stamped, the import is a new transaction');
  r = await b.import('A Everyday', [{ date: day(10), amount: -15000, payee_name: 'COLES 0423', imported_id: 'a1', category: 'Groceries' }], { dryRun: true });
  assert.equal(r.added.length, 0, 're-importing the purchase itself still matches it');
});

test('mirror follows a split edited as the interface edits one', async () => {
  let b = await open(A);
  const a1 = parentOf(await b.rows('A Everyday'), 'a1');
  const [mine, theirs] = a1.subtransactions;
  await b.batch({ updated: [{ id: theirs.id, amount: -7500 }] });
  await b.batch({ updated: [{ id: mine.id, amount: -7500 }] });
  await api.sync();
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 0 added, 1 changed, 0 deleted/);
  b = await open(B);
  assert.ok((await b.copies('IOU Alice')).some((t) => t.amount === -7500));
});

test('mirror deletes the copy of a share that is gone', async () => {
  let b = await open(B);
  const b1 = parentOf(await b.rows('B Everyday'), 'b1');
  await b.batch({ deleted: [b1, ...b1.subtransactions].map((t) => ({ id: t.id })) });
  await api.sync();
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: 0 added, 0 changed, 1 deleted/);
  b = await open(A);
  assert.equal((await b.copies('IOU Bob')).length, 0);
});

test('mirror puts back a copy edited by hand, re-keys one, and keeps one of two', async () => {
  let b = await open(B);
  let copies = await b.copies('IOU Alice');
  const [first, second, third] = copies;
  await b.batch({ updated: [{ id: first.id, amount: -100 }] });
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 0 added, 1 changed, 0 deleted/);

  b = await open(B);
  // A budget whose sync ID changed (encryption turned on, sync reset) keeps
  // its transactions' IDs: the copy is found by the share's ID and re-keyed.
  const leg = second.imported_id.split(':')[2];
  await b.batch({
    updated: [{ id: second.id, imported_id: `mirror:an-old-sync-id:${leg}` }],
    added: [{ id: crypto.randomUUID(), account: third.account, date: third.date, amount: third.amount, category: third.category, payee: third.payee, notes: third.notes, imported_id: third.imported_id, cleared: true }],
  });
  await api.sync();
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 0 added, 1 changed, 1 deleted/);
  b = await open(B);
  copies = await b.copies('IOU Alice');
  assert.equal(copies.length, 4);
  assert.ok(copies.every((t) => t.imported_id.startsWith(`mirror:${syncId[A]}:`)));
  assert.ok(copies.some((t) => t.id === first.id && t.amount === first.amount), 'the hand edit is undone, in the same row');
});

test('drift the mirror did not make fails the run, and nothing else is touched', async () => {
  let b = await open(B);
  const id = crypto.randomUUID();
  await b.batch({ added: [{ id, account: b.id('IOU Alice'), date: day(3), amount: -500, notes: 'typed by hand', cleared: true }] });
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /FAIL {2}IOU Bob and IOU Alice disagree/);
  quiet(r.out);
  r = await job(['balance']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /differ by 5\.00 that no pending settlement explains/);
  b = await open(B);
  const row = (await b.rows('IOU Alice')).find((t) => t.id === id);
  assert.equal(row.amount, -500, 'left exactly as it was');
  assert.equal(row.imported_id, null);
  await b.batch({ deleted: [{ id }] });
  await api.sync();
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
});

test('a settlement waits for the other side, then both accounts are at zero', async () => {
  let b = await open(A);
  const owed = await b.balance('IOU Bob');
  assert.ok(owed > 0);
  await b.import('A Everyday', [{ date: day(1), amount: owed, payee_name: 'OSKO FROM BOB SMITH', imported_id: 'a9' }]);
  await api.sync();
  assert.equal(await b.balance('IOU Bob'), 0, 'rule T made it a transfer from the IOU account');

  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`Alice's budget holds a settlement from ${day(1)} that Bob's has not imported yet`));
  assert.match(r.out, /agree, once the settlements above are imported/);
  r = await job(['balance']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^Alice's budget: neither owes the other$/m);
  assert.match(r.out, new RegExp(`^Bob's budget: Bob owes Alice ${(owed / 100).toFixed(2)}$`, 'm'));

  b = await open(B);
  await b.import('B Everyday', [{ date: day(1), amount: -owed, payee_name: 'OSKO TO ALICE SMITH', imported_id: 'b9' }]);
  await api.sync();
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /not imported yet/);
  assert.match(r.out, /nothing to copy[\s\S]*nothing to copy/, 'a settlement is never copied');
  r = await job(['balance']);
  assert.match(r.out, /^Alice's budget: neither owes the other$/m);
  assert.match(r.out, /^Bob's budget: neither owes the other$/m);
});

test('a settlement unmatched past the grace period fails the run', async () => {
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(20), amount: 1000, payee_name: 'BOB SMITH', imported_id: 'a10' }]);
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, new RegExp(`settlement from ${day(20)} that Bob's has not matched in 14 days`));
  b = await open(B);
  await b.import('B Everyday', [{ date: day(18), amount: -1000, payee_name: 'TO ALICE SMITH', imported_id: 'b10' }]);
  await api.sync();
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
});

test('a settlement the two banks dated apart matches across the edge of the window', async () => {
  // Read from 21 days back alone, the older side, Bob's, was gone while
  // Alice's was still judged, and failed as unmatched for two days.
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(20), amount: 2500, payee_name: 'OSKO BOB SMITH', imported_id: 'a12' }]);
  await api.sync();
  b = await open(B);
  await b.import('B Everyday', [{ date: day(22), amount: -2500, payee_name: 'OSKO TO ALICE SMITH', imported_id: 'b12' }]);
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /settlement from/);
  r = await job(['balance']);
  assert.equal(r.code, 0, r.out);
});

test('nothing dated before HOUSEHOLD_SINCE is copied, or touched', async () => {
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(70), amount: -2000, payee_name: 'COLES 0001', imported_id: 'a11', category: 'Groceries' }]);
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 1, 'the share before the cut-over is drift the two budgets must settle by hand');
  assert.match(r.out, /nothing to copy[\s\S]*nothing to copy/);
  r = await job(['mirror'], { HOUSEHOLD_SINCE: day(80) });
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 1 added/);
  b = await open(B);
  const before = (await b.copies('IOU Alice')).length;
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: nothing to copy/);
  b = await open(B);
  assert.equal((await b.copies('IOU Alice')).length, before, 'the earlier copy is left as it is');
  // A cut-over more recent than the settlements' window: every share and copy
  // is older, so nothing is copied, changed or deleted.
  r = await job(['mirror'], { HOUSEHOLD_SINCE: day(2) });
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: nothing to copy[\s\S]*Bob's shares in Alice's IOU Bob: nothing to copy/);
});

test('an encrypted budget opens with its password, and its new sync ID re-keys the copies', async () => {
  await open(A);
  const before = syncId[A];
  await lib.send('key-make', { password: 'a test passphrase' });
  password[A] = 'a test passphrase';
  const listed = (await api.getBudgets()).filter((x) => x.state === 'remote' && x.name === A);
  assert.equal(listed.length, 1);
  syncId[A] = listed[0].groupId;
  assert.notEqual(syncId[A], before, 'encrypting gave the budget a new sync ID');

  let r = await job(['mirror']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /cannot open the budget "Household test A"/);
  env.HOUSEHOLD_A_E2E_PASSWORD = password[A];
  const b = await open(B);
  // The copy dated before the cut-over is left with the old ID, as it is
  // left in every other way.
  const current = (rows) => rows.filter((t) => t.date >= env.HOUSEHOLD_SINCE);
  const copies = current(await b.copies('IOU Alice')).length;
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`Alice's shares in Bob's IOU Alice: 0 added, ${copies} changed, 0 deleted`));
  await open(B);
  assert.ok(current(await b.copies('IOU Alice')).every((t) => t.imported_id.startsWith(`mirror:${syncId[A]}:`)));
});

// Actual runs rules on a transaction as it is created or imported, and on
// no edit saved after it. An Australian bank's statement arrives
// uncategorised, so the household categorises its purchases, or tags one
// #theirs, after the import. Each case below has a twin given the same
// category or notes at import, which rule S or G splits, for the split the
// job's must equal. And no rule takes #theirs with a comma, a full stop or a
// bracket after it, even at import.
test('purchases categorised or tagged after their import: the edit runs no rule', async () => {
  await headroom(150);
  let b = await open(A);
  await b.import('A Everyday', [
    { date: day(3), amount: -3333, payee_name: 'WOOLWORTHS 1234', imported_id: 'a20' },
    // Before the cut-over: categorised later, and never split.
    { date: day(65), amount: -2500, payee_name: 'WOOLWORTHS 0001', imported_id: 'a22' },
  ]);
  await b.import('A Credit', [{ date: day(3), amount: -3333, payee_name: 'WOOLWORTHS 1235', imported_id: 'a21', category: 'Groceries' }]);
  await api.sync();
  b = await open(A);
  let rows = await b.rows('A Everyday');
  // As the interface saves an edit: the awaited batch, which runs no rule.
  // A settlement given #theirs is a transfer, and is never split.
  await b.batch({ updated: [
    { id: parentOf(rows, 'a20').id, category: b.category('Groceries') },
    { id: parentOf(rows, 'a22').id, category: b.category('Groceries') },
    { id: parentOf(rows, 'a9').id, notes: 'settled #theirs' },
  ] });
  await api.sync();

  b = await open(B);
  await b.import('B Everyday', [
    { date: day(3), amount: -3333, payee_name: 'KMART 0100', imported_id: 'b20' },
    { date: day(12), amount: -3333, payee_name: 'KMART 0101', imported_id: 'b21', category: 'Dining out' },
    { date: day(3), amount: -1234, payee_name: 'MYER 0200', imported_id: 'b22' },
    { date: day(12), amount: -1234, payee_name: 'MYER 0201', imported_id: 'b23', notes: 'birthday #Theirs' },
    { date: day(4), amount: -6000, payee_name: 'TARGET 0300', imported_id: 'b24', category: 'Dining out', notes: 'birthday #theirs, wrapped' },
    { date: day(4), amount: -7000, payee_name: 'TARGET 0301', imported_id: 'b25', category: 'Dining out', notes: 'card (#theirs)' },
    { date: day(4), amount: -8000, payee_name: 'TARGET 0302', imported_id: 'b26', notes: 'a jumper, #theirs.' },
    { date: day(4), amount: -900, payee_name: 'TARGET 0303', imported_id: 'b27', notes: 'a tag of its own, #theirs-too' },
  ]);
  await api.sync();
  b = await open(B);
  rows = await b.rows('B Everyday');
  // The API's own edit, on a whole row, which waits for its write from
  // 26.11.0 (#9104).
  const b20 = parentOf(rows, 'b20').id;
  await api.updateTransaction(b20, { category: b.category('Dining out') });
  assert.equal((await b.rows('B Everyday')).find((t) => t.id === b20).category, b.category('Dining out'), 'landed before it answered');
  await b.batch({ updated: [{ id: parentOf(rows, 'b22').id, notes: 'birthday #Theirs' }] });
  await api.sync();

  b = await open(A);
  rows = [...await b.rows('A Everyday'), ...await b.rows('A Credit')];
  assert.equal(parentOf(rows, 'a21').subtransactions.length, 2, 'categorised at import: rule S split it');
  assert.equal(parentOf(rows, 'a20').subtransactions.length, 0, 'categorised after: no rule ran');
  assert.equal(parentOf(rows, 'a20').category, b.category('Groceries'));
  b = await open(B);
  rows = await b.rows('B Everyday');
  assert.equal(parentOf(rows, 'b21').subtransactions.length, 2);
  assert.equal(parentOf(rows, 'b23').subtransactions.length, 2, 'tagged at import: rule G split it');
  assert.equal(parentOf(rows, 'b20').subtransactions.length, 0);
  assert.equal(parentOf(rows, 'b22').subtransactions.length, 0, 'tagged after: no rule ran');
  assert.equal(parentOf(rows, 'b22').notes, 'birthday #Theirs');
  for (const id of ['b24', 'b25', 'b26', 'b27']) assert.equal(parentOf(rows, id).subtransactions.length, 0, `${id}: no rule took its tag`);
});

test('mirror --dry-run counts the splits it would make, and writes nothing', async () => {
  await headroom(150);
  const r = await job(['mirror', '--dry-run']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /note  Alice's budget: would split 1 shared purchase the rules left whole/);
  assert.match(r.out, /note  Bob's budget: would split 5 shared purchases the rules left whole/);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: would add 2, change 0, delete 0/);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: would add 7, change 0, delete 0/);
  assert.match(r.out, /IOU Bob and IOU Alice agree/, 'checked as the run would leave them');
  quiet(r.out);
  let b = await open(A);
  assert.equal(parentOf(await b.rows('A Everyday'), 'a20').subtransactions.length, 0);
  b = await open(B);
  assert.equal(parentOf(await b.rows('B Everyday'), 'b22').subtransactions.length, 0);
});

test('mirror splits them as S and G split their twins, and shares them both ways', async () => {
  await headroom(150);
  // Every split already made, the rules' and the interface's, by its lines.
  const before = {};
  for (const [name, accounts] of [[A, ['A Everyday', 'A Credit']], [B, ['B Everyday']]]) {
    const b = await open(name);
    for (const n of accounts) for (const t of await b.rows(n)) if (t.is_parent) before[t.id] = t.subtransactions.map((s) => `${s.id}:${s.amount}`).join();
  }
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /SET   Alice's budget: split 1 shared purchase the rules left whole/);
  assert.match(r.out, /SET   Bob's budget: split 5 shared purchases the rules left whole/);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 2 added, 0 changed, 0 deleted/);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: 7 added, 0 changed, 0 deleted/);
  assert.match(r.out, /OK {4}IOU Bob and IOU Alice agree/);
  quiet(r.out);

  const lines = (b, rows, id) => parentOf(rows, id).subtransactions.map((s) => [s.amount, !!s.transfer_id, b.categoryName(s.category), s.notes]);
  let b = await open(A);
  let rows = [...await b.rows('A Everyday'), ...await b.rows('A Credit'), ...await b.rows('A Other')];
  // 60% of -33.33 is -19.998: -20.00 stays, -13.33 is Bob's, as fixed-percent rounds it.
  assert.deepEqual(lines(b, rows, 'a20'), [[-2000, false, 'Groceries', null], [-1333, true, null, "Bob's share"]]);
  assert.deepEqual(lines(b, rows, 'a20'), lines(b, rows, 'a21'), 'the split rule S made of its twin');
  assert.deepEqual(parentOf(rows, 'a20').subtransactions.map((s) => s.imported_id), ['a20#1', 'a20#2'], 'its lines stamped (#4805)');
  const iou = await b.rows('IOU Bob');
  assert.equal(iou.find((t) => t.id === parentOf(rows, 'a20').subtransactions[1].transfer_id).amount, 1333, 'the transfer has its other end');
  assert.equal(parentOf(rows, 'a22').subtransactions.length, 0, 'before HOUSEHOLD_SINCE: left whole');
  assert.equal(parentOf(rows, 'a5').subtransactions.length, 0, 'on an account not listed: left whole');
  assert.equal(parentOf(rows, 'a3').subtransactions.length, 0, 'in no Shared category: left whole');
  assert.ok(parentOf(rows, 'a9').transfer_id && !parentOf(rows, 'a9').is_parent, 'a settlement tagged #theirs: left a transfer');
  assert.ok(iou.every((t) => !t.is_parent), 'nothing in the IOU account is split, the copies in Shared categories included');
  const fromB = (await b.copies('IOU Bob')).filter((t) => /Kmart|Myer|Target/.test(t.notes)).map((t) => [t.amount, b.categoryName(t.category), t.notes]).sort();
  assert.deepEqual(fromB, [
    [-2000, 'Dining out', 'Bob paid: Kmart 0100'],
    [-2000, 'Dining out', 'Bob paid: Kmart 0101'],
    [-1234, null, 'Bob paid: Myer 0200 - birthday #Theirs'],
    [-1234, null, 'Bob paid: Myer 0201 - birthday #Theirs'],
    [-6000, 'Dining out', 'Bob paid: Target 0300 - birthday #theirs, wrapped'],
    [-7000, 'Dining out', 'Bob paid: Target 0301 - card (#theirs)'],
    [-8000, null, 'Bob paid: Target 0302 - a jumper, #theirs.'],
  ].sort());

  b = await open(B);
  rows = await b.rows('B Everyday');
  // 40% of -33.33 is -13.332: -13.33 stays, -20.00 is Alice's.
  assert.deepEqual(lines(b, rows, 'b20'), [[-1333, false, 'Dining out', null], [-2000, true, null, "Alice's share"]]);
  assert.deepEqual(lines(b, rows, 'b20'), lines(b, rows, 'b21'), 'categorised by the API\'s own edit, split as S split its twin');
  assert.deepEqual(lines(b, rows, 'b22'), [[0, false, null, null], [-1234, true, null, "Alice's share"]]);
  assert.deepEqual(lines(b, rows, 'b22'), lines(b, rows, 'b23'), 'tagged in another case, split as G split its twin');
  for (const [id, amount, category] of [['b24', -6000, 'Dining out'], ['b25', -7000, 'Dining out'], ['b26', -8000, null]]) {
    assert.deepEqual(lines(b, rows, id), [[0, false, category, null], [amount, true, null, "Alice's share"]], 'split as G would have');
  }
  assert.equal(parentOf(rows, 'b27').subtransactions.length, 0, 'a longer tag is another tag');
  assert.ok((await b.rows('IOU Alice')).every((t) => !t.is_parent));
  const fromA = (await b.copies('IOU Alice')).filter((t) => /Woolworths 123/.test(t.notes)).map((t) => [t.amount, b.categoryName(t.category), t.notes]).sort();
  assert.deepEqual(fromA, [[-1333, 'Groceries', 'Alice paid: Woolworths 1234'], [-1333, 'Groceries', 'Alice paid: Woolworths 1235']]);

  // The splits that were there are as they were.
  for (const [name, accounts] of [[A, ['A Everyday', 'A Credit']], [B, ['B Everyday']]]) {
    b = await open(name);
    for (const n of accounts) {
      for (const t of await b.rows(n)) if (before[t.id]) assert.equal(t.subtransactions.map((s) => `${s.id}:${s.amount}`).join(), before[t.id]);
    }
  }
});

test('a second run splits nothing more, and copies nothing', async () => {
  await headroom(150);
  const r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: nothing to copy/);
  assert.match(r.out, /Bob's shares in Alice's IOU Bob: nothing to copy/);
});

test('a split made by hand, with a line into the IOU account, is copied as a rule\'s is', async () => {
  await headroom(150);
  // Another ratio for one purchase, 70/30, split as the interface saves a
  // split: the purchase becomes the parent, and its lines are added.
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(2), amount: -10000, payee_name: 'DAN MURPHYS', imported_id: 'a30' }]);
  await api.sync();
  b = await open(A);
  const a30 = parentOf(await b.rows('A Everyday'), 'a30');
  const transfer = (await api.getPayees()).find((p) => p.transfer_acct === b.id('IOU Bob')).id;
  const line = (fields) => ({ id: crypto.randomUUID(), account: a30.account, date: a30.date, cleared: true, is_child: true, parent_id: a30.id, ...fields });
  await b.batch({
    added: [line({ amount: -7000, category: b.category('Dining out'), payee: a30.payee, sort_order: 0 }), line({ amount: -3000, payee: transfer, notes: "Bob's share", sort_order: -1 })],
    updated: [{ id: a30.id, is_parent: true, category: null }],
  });
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /split \d+ shared/, 'a split already: the job does not split it again');
  assert.match(r.out, /Alice's budget: gave 2 split lines an import ID/);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 1 added, 0 changed, 0 deleted/);
  assert.match(r.out, /OK {4}IOU Bob and IOU Alice agree/);
  b = await open(B);
  assert.deepEqual((await b.copies('IOU Alice')).filter((t) => /Dan Murphys/.test(t.notes)).map((t) => [t.amount, b.categoryName(t.category), t.notes]),
    [[-3000, 'Dining out', 'Alice paid: Dan Murphys']]);
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m);
});

test('a split with a third line added by hand is copied by its IOU line alone', async () => {
  await headroom(150);
  // 50% kept, 30% the partner's, and 20% put by hand into a category of its
  // own: one share, whatever else the split holds, carrying line 1's
  // category, and every line stamped.
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(2), amount: -10000, payee_name: 'KMART', imported_id: 'a40' }]);
  await api.sync();
  b = await open(A);
  const a40 = parentOf(await b.rows('A Everyday'), 'a40');
  const transfer = (await api.getPayees()).find((p) => p.transfer_acct === b.id('IOU Bob')).id;
  const line = (fields) => ({ id: crypto.randomUUID(), account: a40.account, date: a40.date, cleared: true, is_child: true, parent_id: a40.id, ...fields });
  await b.batch({
    added: [line({ amount: -5000, category: b.category('Household'), payee: a40.payee, sort_order: 0 }),
      line({ amount: -3000, payee: transfer, notes: "Bob's share", sort_order: -1 }),
      line({ amount: -2000, category: b.category('Groceries'), payee: a40.payee, sort_order: -2 })],
    updated: [{ id: a40.id, is_parent: true, category: null }],
  });
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's budget: gave 3 split lines an import ID/);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 1 added, 0 changed, 0 deleted/);
  assert.match(r.out, /OK {4}IOU Bob and IOU Alice agree/);
  quiet(r.out);
  b = await open(A);
  assert.deepEqual(parentOf(await b.rows('A Everyday'), 'a40').subtransactions.map((t) => t.imported_id), ['a40#1', 'a40#2', 'a40#3']);
  b = await open(B);
  assert.deepEqual((await b.copies('IOU Alice')).filter((t) => t.notes === 'Alice paid: Kmart').map((t) => [t.amount, b.categoryName(t.category), t.notes]),
    [[-3000, 'Household', 'Alice paid: Kmart']]);
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m);
});

test('two IOU legs in one purchase are copied as two shares', async () => {
  await headroom(150);
  let b = await open(A);
  await b.import('A Everyday', [{ date: day(2), amount: -9000, payee_name: 'WOOLWORTHS METRO', imported_id: 'a50' }]);
  await api.sync();
  b = await open(A);
  const a50 = parentOf(await b.rows('A Everyday'), 'a50');
  const transfer = (await api.getPayees()).find((p) => p.transfer_acct === b.id('IOU Bob')).id;
  const line = (fields) => ({ id: crypto.randomUUID(), account: a50.account, date: a50.date, cleared: true, is_child: true, parent_id: a50.id, ...fields });
  await b.batch({
    added: [line({ amount: -3000, category: b.category('Household'), payee: a50.payee, sort_order: 0 }),
      line({ amount: -4000, payee: transfer, notes: "Bob's share", sort_order: -1 }),
      line({ amount: -2000, payee: transfer, notes: "Bob's share", sort_order: -2 })],
    updated: [{ id: a50.id, is_parent: true, category: null }],
  });
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 2 added, 0 changed, 0 deleted/);
  assert.match(r.out, /OK {4}IOU Bob and IOU Alice agree/);
  quiet(r.out);
  b = await open(A);
  const legs = (await b.rows('IOU Bob')).filter((t) => t.transfer_id);
  b = await open(B);
  const copies = (await b.copies('IOU Alice')).filter((t) => t.notes === 'Alice paid: Woolworths Metro');
  assert.deepEqual(copies.map((t) => [t.amount, b.categoryName(t.category)]).sort((x, y) => x[0] - y[0]), [[-4000, 'Household'], [-2000, 'Household']]);
  for (const t of copies) {
    assert.equal(legs.find((l) => l.id === t.imported_id.split(':')[2])?.amount, -t.amount, 'each copy names its own leg');
  }
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(r.out, /^SET/m);
});

test('an IOU account closed or taken off budget is refused by name, and nothing is copied', async () => {
  await headroom(150);
  for (const [fields, said] of [[{ closed: true }, /IOU Bob is closed: reopen it in Actual/],
    [{ offbudget: true }, /IOU Bob is off budget, which the model cannot use/]]) {
    await open(A);
    const iou = (await api.getAccounts()).find((x) => x.name === 'IOU Bob');
    await api.updateAccount(iou.id, fields);
    await api.sync();
    let r = await job(['converge', '--check']);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, said);
    const before = await (async () => { const b = await open(B); return (await b.copies('IOU Alice')).length; })();
    r = await job(['mirror']);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /Alice's budget has no open, on-budget account IOU Bob: make household/);
    const b = await open(B);
    assert.equal((await b.copies('IOU Alice')).length, before, 'nothing copied while the account is unusable');
    await open(A);
    await api.updateAccount(iou.id, Object.fromEntries(Object.keys(fields).map((k) => [k, false])));
    await api.sync();
    r = await job(['converge', '--check']);
    assert.equal(r.code, 0, r.out);
  }
});

test('an account of the household\'s own that is closed fails converge by name, and its purchases are still shared', async () => {
  await headroom(150);
  let b = await open(A);
  await b.import('A Credit', [{ date: day(2), amount: -2000, payee_name: 'BUNNINGS 0200', imported_id: 'a60' }]);
  b = await open(A);
  await b.batch({ updated: [{ id: parentOf(await b.rows('A Credit'), 'a60').id, category: b.category('Household') }] });
  const credit = b.id('A Credit');
  await api.updateAccount(credit, { closed: true });
  await api.sync();
  for (const args of [['converge', '--check'], ['converge']]) {
    const r = await job(args);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /^FAIL {2}Alice's budget has the account A Credit closed: reopen it in Actual, or correct \.env$/m);
    assert.doesNotMatch(r.out, /^SET/m);
  }
  let r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's budget: split 1 shared purchase the rules left whole/);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 1 added, 0 changed, 0 deleted/);
  await open(A);
  await api.updateAccount(credit, { closed: false });
  await api.sync();
  r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
});

// The shares stay in the account they were sent to, whatever it is called.
// An empty one in its place held none, and the mirror then deleted every
// copy of them from the other budget and called the two agreed.
test('an IOU account renamed in Actual is given its name back, and no share is lost', async () => {
  await headroom(150);
  const before = await ledger();
  assert.ok(before[1].copies.length > 5 && before[0].balance === -before[1].balance);
  let b = await open(A);
  const iou = b.id('IOU Bob');
  await api.updateAccount(iou, { name: 'Bob and me' });
  await api.sync();
  let r = await job(['mirror']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL {2}Alice's budget has no open, on-budget account IOU Bob: make household$/m);
  r = await job(['converge', '--check']);
  assert.equal(r.code, 1, r.out);
  assert.equal(r.out.match(/^FAIL.*$/gm).join(), "FAIL  Alice's budget: the IOU account is named Bob and me, not IOU Bob: make household renames it");
  r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.equal(r.out.match(/^SET.*$/gm).join(), "SET   Alice's budget: renamed the account Bob and me to IOU Bob");
  b = await open(A);
  assert.equal(b.id('IOU Bob'), iou, 'the account itself, and none beside it');
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /nothing to copy[\s\S]*nothing to copy/);
  assert.deepEqual(await ledger(), before);
});

test('an account made in the name of the renamed one is refused, and nothing is split, copied or deleted', async () => {
  await headroom(200);
  const before = await ledger();
  let b = await open(A);
  await api.updateAccount(b.id('IOU Bob'), { name: 'Bob and me' });
  await api.createAccount({ name: 'IOU Bob', offbudget: false }, 0);
  await b.import('A Everyday', [{ date: day(1), amount: -4000, payee_name: 'COLES 0600', imported_id: 'a61' }]);
  b = await open(A);
  await b.batch({ updated: [{ id: parentOf(await b.rows('A Everyday'), 'a61').id, category: b.category('Groceries') }] });
  await api.sync();
  const said = /^FAIL {2}Alice's budget holds its shares in the account Bob and me, and IOU Bob is another beside it: close IOU Bob in Actual, and make household gives the other its name$/m;
  for (const args of [['mirror'], ['mirror', '--dry-run'], ['balance'], ['converge', '--check'], ['converge']]) {
    const r = await job(args);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, said);
    assert.doesNotMatch(r.out, /^SET|delete it in Actual/m);
  }
  assert.deepEqual(await ledger('Bob and me'), before);
  b = await open(A);
  assert.equal(parentOf(await b.rows('A Everyday'), 'a61').subtransactions.length, 0, 'not split into the account that is not the ledger');
  await api.closeAccount(b.id('IOU Bob'));
  await api.sync();
  let r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's budget: renamed the account Bob and me to IOU Bob$/m);
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Bob's IOU Alice: 1 added, 0 changed, 0 deleted/);
  const [a, bob] = await ledger();
  assert.deepEqual([a.balance, bob.balance], [before[0].balance + 1600, before[1].balance - 1600]);
});

test('a partner renamed in .env keeps the ledger, under the new name', async () => {
  await headroom(200);
  const before = await ledger();
  const rob = { HOUSEHOLD_B_NAME: 'Rob' };
  let r = await job(['mirror'], rob);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Alice's budget has no open, on-budget account IOU Rob: make household/);
  r = await job(['converge'], rob);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's budget: renamed the account IOU Bob to IOU Rob$/m);
  assert.match(r.out, /put back the split rule \(S\), which differed in the share's note/);
  assert.doesNotMatch(r.out, /created/);
  r = await job(['mirror'], rob);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Rob's IOU Alice: nothing to copy/);
  assert.match(r.out, new RegExp(`Rob's shares in Alice's IOU Rob: 0 added, ${before[0].copies.length} changed, 0 deleted`), 'their notes alone');
  assert.deepEqual(await ledger('IOU Rob'), before);
  // A purchase bought since is shared into the same account.
  const b = await open(A);
  await b.import('A Everyday', [{ date: day(1), amount: -2500, payee_name: 'COLES 0601', imported_id: 'a62', category: 'Groceries' }]);
  await api.sync();
  r = await job(['mirror'], rob);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Alice's shares in Rob's IOU Alice: 1 added, 0 changed, 0 deleted/);
  const [a, bob] = await ledger('IOU Rob');
  assert.deepEqual([a.balance, bob.balance], [before[0].balance + 1000, before[1].balance - 1000]);
  r = await job(['converge']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^SET {3}Alice's budget: renamed the account IOU Rob to IOU Bob$/m);
  r = await job(['mirror']);
  assert.equal(r.code, 0, r.out);
});

test('two budgets of one name are refused by name, and the job opens neither', async () => {
  await headroom(150);
  await lib.send('create-budget', { budgetName: B });
  await api.sync();
  const twin = (await api.getBudgets()).filter((x) => x.state === 'remote' && x.name === B && x.groupId !== syncId[B]);
  assert.equal(twin.length, 1, 'the second budget named as B reached the server');
  await lib.send('close-budget');
  let r = await job(['balance']);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /2 budgets open to the bot are named "Household test B": rename all but one in Actual/);
  r = await job(['mirror']);
  assert.equal(r.code, 1, r.out);
  assert.doesNotMatch(r.out, /added|changed|deleted/);
  await lib.send('delete-budget', { id: twin[0].id, cloudFileId: twin[0].cloudFileId });
  r = await job(['balance']);
  assert.equal(r.code, 0, r.out);
});

// P4 in docs/06-household.md. Until 26.11.0 the API's edit of a split's line
// replaced the line whole, losing its transfer, and until 26.12.0 its edit
// and its deletion each answered before its write landed (#9104). The job
// writes only through the batch the interface awaits all the same.
test("the API's own edit and deletion of a split's line keep its transfer, and land before they answer", async () => {
  await headroom(60);
  const b = await open(A);
  await b.import('A Everyday', [{ date: day(2), amount: -7000, payee_name: 'ALDI 0700', imported_id: 'a70', category: 'Groceries' }]);
  const lines = async () => parentOf(await b.rows('A Everyday'), 'a70')?.subtransactions ?? [];
  const shape = (s) => [s.id, s.amount, s.category, s.transfer_id, s.notes];
  const [own, share] = await lines();
  assert.deepEqual([own.amount, share.amount, !!share.transfer_id], [-4200, -2800, true], 'rule S split it');
  const far = async () => (await b.rows('IOU Bob')).find((t) => t.id === share.transfer_id);
  assert.ok(await far(), "the share's far side is in IOU Bob");

  await api.updateTransaction(share.id, { notes: 'P4' });
  assert.deepEqual((await lines()).map(shape), [shape(own), shape({ ...share, notes: 'P4' })], 'the line it named, and that field alone');
  assert.ok(await far(), 'the transfer kept');
  await api.updateTransaction(own.id, { category: b.category('Household') });
  assert.deepEqual((await lines()).map(shape), [shape({ ...own, category: b.category('Household') }), shape({ ...share, notes: 'P4' })]);
  assert.ok(await far(), 'the transfer kept');

  await api.deleteTransaction(share.id);
  assert.deepEqual((await lines()).map((s) => s.id), [own.id], 'the line gone before it answered');
  assert.equal(await far(), undefined, 'and its far side with it');
  await api.deleteTransaction(parentOf(await b.rows('A Everyday'), 'a70').id);
  assert.equal(parentOf(await b.rows('A Everyday'), 'a70'), undefined);
  await api.sync();
});

test('the model is still whole after all of it', async () => {
  const r = await job(['converge', '--check']);
  assert.equal(r.code, 0, r.out);
});
