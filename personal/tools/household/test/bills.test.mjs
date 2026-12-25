// The bills, end to end: the job's bills command against a real actual-server
// at the pinned version, in a joint budget and a partner's, made through the
// API as household.test.mjs makes them. Beside the bills are schedules that
// are none: money in, a transfer between the budget's own accounts, one on a
// closed account and one completed. One bill is paid by a payment Actual's
// own rule links to it, one is past its date with none, one has no name, one
// is a range and one is on a credit card. What the job writes is held to what
// each should be, and the calendar it writes is served by the bills service's
// code, so a schedule read wrongly, or a date missed, fails a step. The steps
// run in order and build on each other.
//
//   npm test                                     the job from src/, with node
//   HOUSEHOLD_TEST_IMAGE=personal-household:26.12.0 npm test
//                                                the job and the server in
//                                                their built image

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
import { NAME, calendarServer } from '../src/calendar.js';
import { ENGINE, OWN_IDS, startServer, stopServers } from './server.mjs';

const TZ = 'Australia/Sydney';
process.env.TZ = TZ;

const here = path.dirname(fileURLToPath(import.meta.url));
const MAIN = path.join(here, '..', 'src', 'main.js');
const CONFIG = path.resolve(here, '..', '..', '..', 'config', 'static', 'household');
const IMAGE = process.env.HOUSEHOLD_TEST_IMAGE || '';
const PREFIX = process.env.HOUSEHOLD_TEST_PREFIX || 'household-bills-test';
const J = 'Bills test joint';
const A = 'Bills test A';
const TOKEN = 'c0ffee'.repeat(10) + 'beef';

/** n days ago, local time, as Actual writes dates. */
function day(n) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}
const compact = (date) => date.replaceAll('-', '');

let server;
let work;
let lib;
let env;
const id = {};
const calendars = [];

function onSignal(signal) {
  stopServers();
  for (const name of calendars) {
    try {
      execFileSync(ENGINE, ['rm', '-f', name]);
    } catch {
    }
  }
  if (work) fs.rmSync(work, { recursive: true, force: true });
  process.off('SIGINT', onSignal).off('SIGTERM', onSignal);
  process.kill(process.pid, signal);
}
process.on('SIGINT', onSignal).on('SIGTERM', onSignal);
for (const stream of [process.stdout, process.stderr]) stream.on('error', () => {});

const row = (importedId, n, amount, payee) => ({ date: day(n), amount, payee_name: payee, imported_id: importedId });
const payeeNamed = async (name) => (await api.getPayees()).find((p) => p.name === name)?.id ?? api.createPayee({ name });
const weekly = (start) => ({ start, frequency: 'weekly', interval: 1, endMode: 'never' });

/** A schedule as the API makes one, and its id. */
async function schedule(key, fields) {
  id[key] = await api.createSchedule({ posts_transaction: false, ...fields });
}

before(async () => {
  quietConsole(false);
  server = await startServer(PREFIX);
  work = fs.mkdtempSync(path.join(os.tmpdir(), 'household-bills-test-'));
  fs.mkdirSync(path.join(work, 'job'));
  fs.mkdirSync(path.join(work, 'harness'));
  env = {
    TZ,
    ACTUAL_SERVER_URL: server.url,
    HOUSEHOLD_TOKEN: server.token,
    HOUSEHOLD_DATA_DIR: path.join(work, 'job'),
    HOUSEHOLD_CONFIG_DIR: CONFIG,
    HOUSEHOLD_A_NAME: 'Alice',
    HOUSEHOLD_A_BUDGET: A,
    HOUSEHOLD_B_NAME: 'Bob',
    HOUSEHOLD_B_BUDGET: 'Bills test B',
    HOUSEHOLD_JOINT_BUDGET: J,
    HOUSEHOLD_BILLS_BUDGETS: 'JOINT,A',
    HOUSEHOLD_BILLS_CREDIT: 'Card',
  };
  lib = await api.init({ serverURL: server.url, dataDir: path.join(work, 'harness'), sessionToken: server.token });

  await lib.send('create-budget', { budgetName: J });
  for (const name of ['Joint Everyday', 'Joint Saver', 'Card', 'Old']) id[name] = await api.createAccount({ name, offbudget: false }, 0);
  const toSaver = (await api.getPayees()).find((p) => p.transfer_acct === id['Joint Saver']).id;
  const everyday = id['Joint Everyday'];
  // 250.00 in, and Insurance's 150.00 out today: 100.00 left.
  await api.importTransactions(everyday, [row('open', 30, 25000, 'Opening')]);
  // Actual deletes an account with no transactions, rather than closing it.
  await api.importTransactions(id.Old, [row('old-in', 30, 1000, 'Opening'), row('old-out', 29, -1000, 'Old Co')]);
  await schedule('power', { name: 'Power', payee: await payeeNamed('Power Co'), account: everyday, amount: -8000, amountOp: 'isapprox', date: weekly(day(-1)) });
  await schedule('water', { name: 'Water', payee: await payeeNamed('Water Co'), account: everyday, amount: { num1: -9000, num2: -12000 }, amountOp: 'isbetween', date: day(-2) });
  await schedule('council', { name: '', payee: await payeeNamed('Council'), account: everyday, amount: -6000, amountOp: 'is', date: day(-1) });
  await schedule('internet', { name: 'Internet', payee: await payeeNamed('Net Co'), account: everyday, amount: -7500, amountOp: 'is', date: day(5) });
  await schedule('insurance', { name: 'Insurance', payee: await payeeNamed('Insure Co'), account: everyday, amount: -15000, amountOp: 'is', date: day(0) });
  await schedule('rent', { name: 'Rent due', payee: await payeeNamed('Housing Co'), account: everyday, amount: -45500, amountOp: 'is', date: day(-2) });
  await schedule('topUp', { name: 'Saver top up', payee: toSaver, account: everyday, amount: -5000, amountOp: 'is', date: day(-1) });
  await schedule('salary', { name: 'Salary', payee: await payeeNamed('Employer'), account: everyday, amount: 50000, amountOp: 'is', date: weekly(day(-2)) });
  await schedule('streaming', { name: 'Streaming', payee: await payeeNamed('Stream Co'), account: id.Card, amount: -1500, amountOp: 'is', date: day(-1) });
  await schedule('old', { name: 'Old bill', payee: await payeeNamed('Old Co'), account: id.Old, amount: -1000, amountOp: 'is', date: day(-1) });
  await schedule('done', { name: 'Done', payee: await payeeNamed('Done Co'), account: everyday, amount: -1000, amountOp: 'is', date: day(-1) });
  await lib.send('schedule/update', { schedule: { id: id.done, completed: true } });
  await api.closeAccount(id.Old);
  // Insurance's payment, which the schedule's own rule links to it.
  await api.importTransactions(everyday, [row('insurance', 0, -15000, 'Insure Co')]);
  const linked = (await api.getTransactions(everyday, day(0), day(0))).find((t) => t.imported_id === 'insurance');
  assert.equal(linked?.schedule, id.insurance, 'Actual linked the payment to its schedule');
  await api.sync();
  await lib.send('close-budget');

  await lib.send('create-budget', { budgetName: A });
  const mine = await api.createAccount({ name: 'A Everyday', offbudget: false }, 0);
  await api.importTransactions(mine, [row('open-a', 30, 50000, 'Opening')]);
  await schedule('phone', { name: 'Phone', payee: await payeeNamed('Phone Co'), account: mine, amount: -4500, amountOp: 'is', date: day(-1) });
  await api.sync();
  await lib.send('close-budget');
  const budgets = await api.getBudgets();
  for (const name of [J, A]) id[name] = budgets.find((b) => b.state === 'remote' && b.name === name)?.groupId;
  assert.ok(id[J] && id[A], 'both test budgets reached the server');
});

after(async () => {
  let timer;
  try {
    await Promise.race([api.shutdown(), new Promise((resolve) => { timer = setTimeout(resolve, 60_000); })]);
  } finally {
    clearTimeout(timer);
    stopServers();
    for (const name of calendars) {
      try {
        execFileSync(ENGINE, ['rm', '-f', name]);
      } catch {
      }
    }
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
function job(args, extra = {}, dataDir = path.join(work, 'job')) {
  const vars = { ...env, HOUSEHOLD_DATA_DIR: dataDir, ...extra };
  if (!IMAGE) return run(process.execPath, [MAIN, ...args], { ...process.env, ...vars });
  vars.ACTUAL_SERVER_URL = 'http://127.0.0.1:5006';
  vars.HOUSEHOLD_DATA_DIR = '/data';
  vars.HOUSEHOLD_CONFIG_DIR = '/config';
  return run(ENGINE, ['run', '--rm', ...OWN_IDS, '--network', `container:${server.name}`, ...contained,
    '-v', `${dataDir}:/data`, '-v', `${CONFIG}:/config:ro`,
    ...Object.keys(vars).flatMap((k) => ['-e', k]), IMAGE, ...args], { ...process.env, ...vars });
}

const read = (name) => fs.readFileSync(path.join(work, 'job', name), 'utf8');
const written = () => JSON.parse(read('bills.json'));
/** The job's own lines: what it prints before --show's answer, which the journal keeps. */
const ownLines = (out) => out.split('\n\n')[0];
/** Each event's UID in the calendar, unfolded. */
const uids = (ics) => [...ics.replaceAll('\r\n ', '').matchAll(/^UID:(.+)\r$/gm)].map((m) => m[1]);

test('a dry run writes nothing', async () => {
  const dry = path.join(work, 'dry');
  fs.mkdirSync(dry);
  const r = await job(['bills', '--dry-run'], {}, dry);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note  would write bills\.json, with 7 notices for today, and calendar\/bills\.ics, with 60 events$/m);
  for (const name of ['bills.json', 'calendar']) assert.ok(!fs.existsSync(path.join(dry, name)), name);
});

test('the first run tells of each bill due, the late one and the account short, and writes the calendar', async () => {
  const r = await job(['bills', '--show']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, new RegExp(`^OK    8 bills scheduled in 2 budgets, 6 payments of them due by .+$`, 'm'));
  assert.match(r.out, /^note  1 bill 3 or more days past its date with no payment linked: make bills shows which$/m);
  assert.match(r.out, /^note  1 account may not cover what is due out of it by .+: make bills shows which$/m);
  assert.match(r.out, /^SET   wrote bills\.json, with 7 notices for today$/m);
  assert.match(r.out, /^SET   wrote calendar\/bills\.ics, with 60 events$/m);
  assert.doesNotMatch(ownLines(r.out), /\$|Power|Water|Council|Everyday|Insure|Phone/, 'the journal\'s lines name no bill, account or amount');

  const book = written();
  assert.equal(book.today, day(0));
  const keys = book.notices.map((n) => n.key).sort();
  assert.deepEqual(keys, [
    `last:${id.council}-${compact(day(-1))}`, `last:${id.phone}-${compact(day(-1))}`, `last:${id.power}-${compact(day(-1))}`,
    `last:${id.streaming}-${compact(day(-1))}`, `due:${id.water}-${compact(day(-2))}`, `late:${id.internet}-${compact(day(5))}`,
    `short:${id['Joint Everyday']}-${compact(day(-1))}`,
  ].sort());
  const by = Object.fromEntries(book.notices.map((n) => [n.key, n]));
  const council = by[`last:${id.council}-${compact(day(-1))}`];
  assert.equal(council.title, 'Council due tomorrow', 'a schedule with no name is its payee\'s');
  assert.match(council.full, /It is \$60\.00, from Joint Everyday\.$/);
  assert.match(by[`due:${id.water}-${compact(day(-2))}`].full, /It is \$90\.00 to \$120\.00, from Joint Everyday\.$/);
  const short = by[`short:${id['Joint Everyday']}-${compact(day(-1))}`];
  assert.equal(short.title, 'Funds low for 3 payments');
  assert.match(short.full, /^Joint Everyday holds \$100\.00 and may be \$90\.00 short on .+, when Council, Power and Saver top up are due,/);
  for (const n of book.notices) assert.doesNotMatch(`${n.title} ${n.body}`, /\$|Everyday|Card/, n.key);

  const ics = read(path.join('calendar', NAME));
  const events = uids(ics);
  assert.equal(events.length, 60);
  assert.equal(events.filter((u) => u.startsWith(`${id.power}-`)).length, 53, 'Power each week for a year');
  for (const [key, date] of [['council', -1], ['water', -2], ['internet', 5], ['insurance', 0], ['rent', -2], ['streaming', -1], ['phone', -1]]) {
    assert.ok(events.includes(`${id[key]}-${compact(day(date))}@household-bills`), key);
  }
  for (const key of ['topUp', 'salary', 'old', 'done']) assert.ok(!events.some((u) => u.startsWith(`${id[key]}-`)), key);
  assert.equal(fs.statSync(path.join(work, 'job', 'calendar', NAME)).mode & 0o777, 0o600);

  assert.match(r.out, /\n\nBills due by .+:\n/);
  assert.match(r.out, /Past their date, with no payment linked:\n.*Internet .*\$75\.00 {2}from Joint Everyday, 5 days ago/);
  assert.match(r.out, /May be short:\n {2}Joint Everyday holds \$100\.00, and may be \$90\.00 short on /);
  assert.doesNotMatch(r.out, /Card holds/, 'a credit card is never short');
});

test('a second run with nothing new keeps both files as they are', async () => {
  const before = fs.statSync(path.join(work, 'job', 'bills.json')).mtimeMs;
  const r = await job(['bills']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^OK    bills\.json is current, with 7 notices for today$/m);
  assert.match(r.out, /^OK    calendar\/bills\.ics is current, with 60 events$/m);
  assert.equal(fs.statSync(path.join(work, 'job', 'bills.json')).mtimeMs, before);
});

test('the calendar the job wrote is served at its secret path alone', async () => {
  let base;
  let stop;
  if (IMAGE) {
    // As the bills service runs it: the job's image, read only, on the folder alone.
    const name = `${PREFIX}-calendar-${process.pid}`;
    calendars.push(name);
    execFileSync(ENGINE, ['run', '-d', '--name', name, ...OWN_IDS, ...contained, '--entrypoint', '["node", "/app/src/calendar.js"]',
      '-v', `${path.join(work, 'job', 'calendar')}:/calendar:ro`, '-e', 'HOUSEHOLD_BILLS_CALENDAR_TOKEN', '-p', '127.0.0.1::8080', IMAGE],
    { env: { ...process.env, HOUSEHOLD_BILLS_CALENDAR_TOKEN: TOKEN } });
    base = `http://127.0.0.1:${execFileSync(ENGINE, ['port', name, '8080/tcp'], { encoding: 'utf8' }).trim().split('\n')[0].split(':').pop()}`;
    for (let i = 0; i < 60; i += 1) {
      try {
        if ((await fetch(`${base}/health`)).ok) break;
      } catch {
      }
      await sleep(500);
    }
    stop = () => execFileSync(ENGINE, ['rm', '-f', name]);
  } else {
    const server = calendarServer({ token: TOKEN, dir: path.join(work, 'job', 'calendar') });
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    base = `http://127.0.0.1:${server.address().port}`;
    stop = () => new Promise((resolve) => server.close(resolve));
  }
  try {
    const r = await fetch(`${base}/${TOKEN}/${NAME}`);
    assert.equal(r.status, 200);
    assert.equal(r.headers.get('content-type'), 'text/calendar; charset=utf-8');
    assert.equal(await r.text(), read(path.join('calendar', NAME)));
    const miss = await fetch(`${base}/${'0'.repeat(64)}/${NAME}`);
    assert.equal(miss.status, 404);
    await miss.arrayBuffer();
  } finally {
    await stop();
  }
});

test('a payment linked to a bill ends its notice, and a missing credit account fails', async () => {
  await api.downloadBudget(id[J]);
  await api.importTransactions(id['Joint Everyday'], [row('power', 0, -8000, 'Power Co')]);
  const linked = (await api.getTransactions(id['Joint Everyday'], day(0), day(0))).find((t) => t.imported_id === 'power');
  assert.equal(linked?.schedule, id.power, 'Actual linked the payment to Power');
  await api.sync();
  const r = await job(['bills'], { HOUSEHOLD_BILLS_CREDIT: 'Card,Nope' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^FAIL  no budget the bills are read from has an open account named Nope, which HOUSEHOLD_BILLS_CREDIT lists$/m);
  const keys = written().notices.map((n) => n.key);
  assert.ok(!keys.some((k) => k.includes(id.power)), 'Power is paid');
  // Its payment left 20.00, and Council and the top up are still due: 90.00 short as before.
  assert.ok(keys.includes(`short:${id['Joint Everyday']}-${compact(day(-1))}`));
  assert.match(written().notices.find((n) => n.key.startsWith('short:')).full, /holds \$20\.00 and may be \$90\.00 short on .+, when Council and Saver top up are due,/);
});

test('a bill on a day some months lack is named, as Actual gives it no date there, and one on the last day is not', async () => {
  await api.downloadBudget(id[J]);
  const monthly = (patterns) => ({ start: `${Number(day(0).slice(0, 4)) - 1}-01-31`, frequency: 'monthly', interval: 1, patterns, endMode: 'never' });
  const from = { payee: await payeeNamed('Lender'), account: id['Joint Everyday'], amount: -100, amountOp: 'is' };
  await schedule('loan', { ...from, name: 'Home loan', date: monthly([]) });
  await schedule('lease', { ...from, name: 'Car lease', date: monthly([{ type: 'day', value: -1 }]) });
  await schedule('leap', { ...from, name: 'Leap levy', date: { start: '2028-02-29', frequency: 'yearly', interval: 1, endMode: 'never' } });
  await api.sync();
  const r = await job(['bills', '--show']);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^note  2 schedules repeat on a day some months lack and have no date in those: make bills shows which$/m);
  assert.doesNotMatch(ownLines(r.out), /loan|lease|levy/i);
  assert.match(r.out, /\n\nOn a day some months lack, with no date in those:\n {2}(Home loan\n {2}Leap levy|Leap levy\n {2}Home loan)\n/);
  const months = (key) => uids(read(path.join('calendar', NAME))).filter((u) => u.startsWith(`${id[key]}-`)).map((u) => u.split('@')[0].slice(-8));
  assert.ok(months('loan').length <= 8 && months('loan').every((d) => d.endsWith('31')), 'Actual skips each month without a 31st');
  assert.ok(months('lease').length >= 12, 'and has the last day of every one');
});

test('settings the job cannot work with stop it before it connects', async () => {
  const cases = [
    [{ HOUSEHOLD_JOINT_BUDGET: '', HOUSEHOLD_BILLS_BUDGETS: 'JOINT' }, 'HOUSEHOLD_BILLS_BUDGETS names JOINT, and HOUSEHOLD_JOINT_BUDGET is empty'],
    [{ HOUSEHOLD_BILLS_BUDGETS: 'A,C' }, 'HOUSEHOLD_BILLS_BUDGETS names C, which is not A, B or JOINT'],
    [{ HOUSEHOLD_BILLS_BUDGETS: 'A,A' }, 'HOUSEHOLD_BILLS_BUDGETS names a budget twice'],
    [{ HOUSEHOLD_BILLS_REMIND: '15' }, 'HOUSEHOLD_BILLS_REMIND=15 is not a whole number of days from 0 to 14'],
    [{ HOUSEHOLD_BILLS_CREDIT: 'Card,,Old' }, 'HOUSEHOLD_BILLS_CREDIT has an empty name between commas'],
  ];
  for (const [extra, message] of cases) {
    const r = await job(['bills'], { ...extra, ACTUAL_SERVER_URL: 'http://127.0.0.1:9' });
    assert.equal(r.code, 2, `${message}\n${r.out}`);
    assert.ok(r.out.includes(`FAIL  ${message}\n`), r.out);
  }
  for (const args of [['bills', '--show', '--show'], ['bills', '--check'], ['bills', 'now']]) {
    const r = await job(args, { ACTUAL_SERVER_URL: 'http://127.0.0.1:9' });
    assert.equal(r.code, 2, args.join(' '));
    assert.match(r.out, /^usage: household .* \| bills \[--show\] \[--dry-run\]( \|.*)?$/m);
  }
});
