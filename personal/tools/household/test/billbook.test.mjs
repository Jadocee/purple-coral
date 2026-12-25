// The bills, in-process and quick: which dates are still to pay, what an
// account will hold on the days ahead, the notices for the household's phones
// and the calendar. Every name and figure here is made up. Today is Tuesday
// 10 March 2026.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  AHEAD_DAYS, LATE_DAYS, PAST_DAYS, amountText, bothBodies, calendar, counts, fold, notices, projected, shortfalls,
  skipsMonths, table, titled, unpaid,
} from '../src/billbook.js';
import { dateOf, dayOf } from '../src/day.js';

const TODAY = '2026-03-10';
const EVERYDAY = { id: 'acct-everyday', name: 'Everyday' };
const SAVER = { id: 'acct-saver', name: 'Saver' };
const CARD = { id: 'acct-card', name: 'Card' };
const bill = (id, label, next, extra = {}) => ({
  id, label, budget: 'Test budget', account: EVERYDAY, low: -8000, high: -8000, transfer: null, rent: false,
  next, paid: false, dates: [next], ...extra,
});
const held = (...rows) => new Map(rows.map(([a, balance, credit = false]) => [a.id, { name: a.name, balance, credit }]));

// Due tomorrow, and monthly: the month before was paid, as Actual moved past it.
const POWER = bill('s-power', 'Power', '2026-03-11', { dates: ['2026-02-11', '2026-03-11', '2026-04-11'] });
// Due in two days, between 90.00 and 120.00.
const WATER = bill('s-water', 'Water', '2026-03-12', { low: -12000, high: -9000 });
// Due in three days, past a reminder of two.
const PHONE = bill('s-phone', 'Phone', '2026-03-13', { low: -4500, high: -4500 });
const INTERNET = bill('s-internet', 'Internet', '2026-03-05', { low: -7500, high: -7500 });
const GYM = bill('s-gym', 'Gym', '2026-03-08', { low: -2000, high: -2000 });
const INSURANCE = bill('s-insurance', 'Insurance', TODAY, { paid: true, low: -15000, high: -15000 });
const SALARY = bill('s-salary', 'Salary', '2026-03-11', { low: 300000, high: 300000 });
const TOP_UP = bill('s-top-up', 'Saver top up', '2026-03-11', { low: -20000, high: -20000, transfer: SAVER.id });
const RENT = bill('s-rent', 'Rent due', '2026-03-11', { low: -91000, high: -91000, rent: true });
const ALL = [POWER, WATER, PHONE, INTERNET, GYM, INSURANCE, SALARY, TOP_UP, RENT];

test('the dates still to pay are the next, unless paid, and every one after it', () => {
  assert.deepEqual(unpaid(POWER), ['2026-03-11', '2026-04-11']);
  assert.deepEqual(unpaid({ ...POWER, paid: true }), ['2026-04-11']);
  assert.deepEqual(unpaid(INSURANCE), []);
  assert.deepEqual(unpaid(INTERNET), ['2026-03-05']);
});

test('a schedule on a day some months lack is known by how it repeats', () => {
  const every = (frequency, start, patterns) => ({ start, frequency, interval: 1, patterns, endMode: 'never' });
  const on = (...values) => values.map((value) => ({ type: 'day', value }));
  for (const date of [every('monthly', '2026-01-31', []), every('monthly', '2026-01-29'), every('yearly', '2028-02-29'),
    every('monthly', '2026-01-15', on(15, 30))]) assert.equal(skipsMonths(date), true, JSON.stringify(date));
  for (const date of [every('monthly', '2026-01-28', []), every('monthly', '2026-01-31', on(-1)), every('monthly', '2026-01-31', on(1)),
    every('monthly', '2026-01-30', [{ type: 'FR', value: -1 }]), every('yearly', '2026-01-31'), every('weekly', '2026-01-31'), '2026-01-31', null]) {
    assert.equal(skipsMonths(date), false, JSON.stringify(date));
  }
});

test('an amount is one figure, or a range from the least to the most', () => {
  assert.equal(amountText(POWER), '$80.00');
  assert.equal(amountText(WATER), '$90.00 to $120.00');
});

test('a title carries printable ASCII alone', () => {
  assert.equal(titled('Power'), 'Power');
  assert.equal(titled('Café  rates\n'), 'Cafe rates');
  assert.equal(titled('電気'), 'A bill');
  assert.equal(titled('x'.repeat(61)), `${'x'.repeat(57)}...`);
  assert.equal(titled('x'.repeat(60)), 'x'.repeat(60));
});

test('an account on the days ahead: money out by the day, money in before it', () => {
  // Rent, Power and the top up leave tomorrow, and the salary arrives then, so it is no help.
  assert.equal(projected(EVERYDAY.id, '2026-03-11', ALL, 100000, TODAY), 100000 - 91000 - 8000 - 20000);
  // The next day, the salary is in, and Water counts at its most.
  assert.equal(projected(EVERYDAY.id, '2026-03-12', ALL, 100000, TODAY), 100000 - 119000 + 300000 - 12000);
  // Today: Insurance is paid, and Internet and Gym are past their date, so none counts.
  assert.equal(projected(EVERYDAY.id, TODAY, ALL, 100000, TODAY), 100000);
  // The top up arrives in the saver, before the day only.
  assert.equal(projected(SAVER.id, '2026-03-11', ALL, 500, TODAY), 500);
  assert.equal(projected(SAVER.id, '2026-03-12', ALL, 500, TODAY), 20500);
  // A transfer of a range arrives at its least.
  const range = { ...TOP_UP, low: -25000, high: -15000 };
  assert.equal(projected(SAVER.id, '2026-03-12', [range], 0, TODAY), 15000);
});

test('an account is short on the first day it cannot cover what leaves it, and once', () => {
  const found = shortfalls(ALL, held([EVERYDAY, 100000], [SAVER, 0]), TODAY, '2026-03-12');
  assert.equal(found.length, 1);
  assert.equal(found[0].id, EVERYDAY.id);
  assert.equal(found[0].day, '2026-03-11');
  assert.equal(found[0].left, -19000);
  assert.deepEqual(found[0].due.map((s) => s.label), ['Power', 'Saver top up', 'Rent due']);
  assert.deepEqual(shortfalls(ALL, held([EVERYDAY, 119000]), TODAY, '2026-03-12'), [], 'enough, to the cent');
  assert.equal(shortfalls(ALL, held([EVERYDAY, 118999]), TODAY, '2026-03-12').length, 1, 'a cent short');
  // Water's day alone, past tomorrow's: a range at its most.
  const water = shortfalls([WATER], held([EVERYDAY, 11999]), TODAY, '2026-03-12');
  assert.deepEqual(water.map((s) => [s.day, s.left]), [['2026-03-12', -1]]);
  assert.deepEqual(shortfalls([WATER], held([EVERYDAY, 11999]), TODAY, '2026-03-11'), [], 'past the last day looked at');
});

test('a transfer scheduled on the account that receives it leaves the one that pays short', () => {
  const into = bill('s-into', 'Bills money', '2026-03-12', { account: SAVER, low: 40000, high: 40000, transfer: EVERYDAY.id });
  const accounts = held([SAVER, 0], [EVERYDAY, 39900]);
  const found = shortfalls([into], accounts, TODAY, '2026-03-12');
  assert.deepEqual(found.map((s) => [s.id, s.day, s.left]), [[EVERYDAY.id, '2026-03-12', -100]]);
  assert.deepEqual(found[0].due.map((s) => s.label), ['Bills money']);
  const out = { ...into, account: EVERYDAY, low: -40000, high: -40000, transfer: SAVER.id };
  assert.deepEqual(shortfalls([out], accounts, TODAY, '2026-03-12').map((s) => [s.id, s.left]), [[EVERYDAY.id, -100]], 'as from the other side');
  const told = notices([into], accounts, { today: TODAY, remind: 2, amounts: true });
  assert.deepEqual(told.map((n) => [n.key, n.title]), [['short:acct-everyday-20260312', 'Funds low for Bills money']], 'a transfer is no bill, and its account is told of');
});

test('an account a credit limit covers is never short', () => {
  const streaming = bill('s-stream', 'Streaming', '2026-03-11', { account: CARD, low: -1500, high: -1500 });
  assert.equal(shortfalls([streaming], held([CARD, 0]), TODAY, '2026-03-12').length, 1);
  assert.deepEqual(shortfalls([streaming], held([CARD, 0, true]), TODAY, '2026-03-12'), []);
});

test('the notices: due, late and short, with and without amounts', () => {
  const accounts = held([EVERYDAY, 100000], [SAVER, 0]);
  const plain = notices(ALL, accounts, { today: TODAY, remind: 2, amounts: false });
  assert.deepEqual(plain.map((n) => n.key), [
    'last:s-power-20260311', 'due:s-water-20260312', 'late:s-internet-20260305', 'short:acct-everyday-20260311',
  ]);
  const [power, water, late, short] = plain;
  assert.equal(power.title, 'Power due tomorrow');
  assert.equal(power.body, 'Power is due tomorrow, Wed 11 Mar 2026.');
  assert.equal(water.title, 'Water due Thu 12 Mar');
  assert.equal(water.body, 'Water is due in 2 days, Thu 12 Mar 2026.');
  assert.equal(late.title, 'Internet not paid');
  assert.equal(late.body, 'Internet was due on Thu 5 Mar 2026, 5 days ago, and no payment in Actual is linked to it. If it was paid, link the payment to its schedule there.');
  assert.equal(short.title, 'Funds low for 3 payments');
  assert.equal(short.body, 'The account Power, Saver top up and Rent due are paid from may be short on Wed 11 Mar 2026, counting what is due in and out of it by then.');
  for (const n of plain) {
    assert.doesNotMatch(`${n.title} ${n.body}`, /\$|Everyday|Saver holds/, `${n.key} carries no amount and no account`);
    assert.match(n.title, /^[ -~]+$/);
  }

  const full = notices(ALL, accounts, { today: TODAY, remind: 2, amounts: true });
  assert.equal(full[0].body, 'Power is due tomorrow, Wed 11 Mar 2026. It is $80.00, from Everyday.');
  assert.equal(full[1].body, 'Water is due in 2 days, Thu 12 Mar 2026. It is $90.00 to $120.00, from Everyday.');
  assert.equal(full[3].body, 'Everyday holds $1,000.00 and may be $190.00 short on Wed 11 Mar 2026, when Power, Saver top up and Rent due are due, counting what is due in and out of it by then.');
});

test('no notice for money in, a transfer, the rent book, a bill paid or one not yet late', () => {
  const keys = notices(ALL, held([EVERYDAY, 10_000_000]), { today: TODAY, remind: 2, amounts: true }).map((n) => n.key);
  for (const id of ['s-salary', 's-top-up', 's-rent', 's-insurance', 's-gym', 's-phone']) {
    assert.ok(!keys.some((k) => k.includes(id)), id);
  }
  assert.equal(LATE_DAYS, 3);
  const gym = notices([{ ...GYM, next: dateOf(dayOf(TODAY) - LATE_DAYS) }], new Map(), { today: TODAY, remind: 2, amounts: false });
  assert.deepEqual(gym.map((n) => n.key), ['late:s-gym-20260307']);
  const lastDay = notices([{ ...GYM, next: dateOf(dayOf(TODAY) - PAST_DAYS) }], new Map(), { today: TODAY, remind: 2, amounts: false });
  assert.deepEqual(lastDay.map((n) => n.key), ['late:s-gym-20260207']);
  const old = notices([{ ...GYM, next: dateOf(dayOf(TODAY) - PAST_DAYS - 1) }], new Map(), { today: TODAY, remind: 2, amounts: false });
  assert.deepEqual(old, [], 'a bill long forgotten');
});

test('a bill is told of days ahead, the day before and on the day, and each once', () => {
  // What scripts/notices.py sends, over the mornings from four days before
  // Power's date to the day after it: each key it has not sent.
  const told = (remind) => {
    const sent = new Set();
    return ['2026-03-07', '2026-03-08', '2026-03-09', TODAY, '2026-03-11', '2026-03-12'].map((today) => {
      const fresh = notices([POWER], new Map(), { today, remind, amounts: false }).filter((n) => !sent.has(n.key));
      for (const n of fresh) sent.add(n.key);
      return fresh.map((n) => n.title).join();
    });
  };
  assert.deepEqual(told(3), ['', 'Power due Wed 11 Mar', '', 'Power due tomorrow', 'Power due today', '']);
  assert.deepEqual(told(1), ['', '', '', 'Power due tomorrow', 'Power due today', '']);
  assert.deepEqual(told(0), ['', '', '', '', 'Power due today', '']);
});

test('a reminder of 0 days tells of today alone', () => {
  const today = bill('s-today', 'Rates', TODAY);
  const keys = notices([today, POWER], new Map(), { today: TODAY, remind: 0, amounts: false }).map((n) => n.key);
  assert.deepEqual(keys, ['today:s-today-20260310']);
  const [n] = notices([today], new Map(), { today: TODAY, remind: 0, amounts: false });
  assert.equal(n.title, 'Rates due today');
  assert.equal(n.body, 'Rates is due today, Tue 10 Mar 2026.');
});

test('a single bill short names it, and a label outside ASCII is A bill in the title alone', () => {
  const rates = bill('s-rates', 'Café rates', '2026-03-11', { low: -50000, high: -50000 });
  const [due, short] = bothBodies([rates], held([EVERYDAY, 100]), { today: TODAY, remind: 2 });
  assert.equal(due.title, 'Cafe rates due tomorrow');
  assert.equal(short.title, 'Funds low for Cafe rates');
  assert.equal(short.body, 'The account Café rates is paid from may be short on Wed 11 Mar 2026, counting what is due in and out of it by then.');
  assert.equal(short.full, 'Everyday holds $1.00 and may be $499.00 short on Wed 11 Mar 2026, when Café rates is due, counting what is due in and out of it by then.');
  const [other] = notices([{ ...rates, label: '水道' }], new Map(), { today: TODAY, remind: 2, amounts: false });
  assert.equal(other.title, 'A bill due tomorrow');
  assert.equal(other.body, '水道 is due tomorrow, Wed 11 Mar 2026.');
});

test('both bodies are paired by key and title', () => {
  const said = bothBodies(ALL, held([EVERYDAY, 100000], [SAVER, 0]), { today: TODAY, remind: 2 });
  assert.equal(said.length, 4);
  for (const n of said) {
    assert.ok(n.body && n.full, n.key);
    assert.ok([3, 4].includes(n.priority));
    assert.match(n.tags, /^(date|warning|moneybag)$/);
  }
});

/** The calendar's lines, unfolded, and each event's properties by name. */
function parse(ics) {
  assert.ok(ics.endsWith('\r\n'));
  assert.doesNotMatch(ics.replaceAll('\r\n', ''), /[\r\n]/, 'every line ends in CRLF');
  for (const line of ics.split('\r\n')) assert.ok(Buffer.byteLength(line) <= 75, `${line} is longer than 75 octets`);
  const lines = ics.replaceAll('\r\n ', '').split('\r\n').slice(0, -1);
  const events = [];
  let event = null;
  for (const line of lines) {
    if (line === 'BEGIN:VEVENT') event = {};
    else if (line === 'END:VEVENT') events.push(event), (event = null);
    else if (event) {
      const at = line.indexOf(':');
      event[line.slice(0, at)] = line.slice(at + 1);
    }
  }
  return { lines, events };
}

test('the calendar: each bill on each of its days, the rent book\'s too, money in and transfers left out', () => {
  const { lines, events } = parse(calendar(ALL, { today: TODAY }));
  assert.deepEqual(lines.slice(0, 7), ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//household//bills//EN', 'CALSCALE:GREGORIAN',
    'X-WR-CALNAME:Bills', 'REFRESH-INTERVAL;VALUE=DURATION:PT4H', 'X-PUBLISHED-TTL:PT4H']);
  assert.equal(lines.at(-1), 'END:VCALENDAR');
  assert.deepEqual(events.map((e) => e.UID), [
    's-power-20260211@household-bills', 's-internet-20260305@household-bills', 's-gym-20260308@household-bills',
    's-insurance-20260310@household-bills', 's-power-20260311@household-bills', 's-rent-20260311@household-bills',
    's-water-20260312@household-bills', 's-phone-20260313@household-bills', 's-power-20260411@household-bills',
  ]);
  const water = events.find((e) => e.UID.startsWith('s-water'));
  assert.deepEqual(water, {
    UID: 's-water-20260312@household-bills', DTSTAMP: '20260310T000000Z', 'DTSTART;VALUE=DATE': '20260312',
    'DTEND;VALUE=DATE': '20260313', SUMMARY: 'Water $90.00 to $120.00', DESCRIPTION: 'From Everyday\\, in the budget Test budget.',
    TRANSP: 'TRANSPARENT',
  });
  assert.equal(calendar(ALL, { today: TODAY }), calendar([...ALL].reverse(), { today: TODAY }), 'the same, whatever the order read');
});

test('the calendar holds its window alone, and escapes and folds what a person named', () => {
  const first = dateOf(dayOf(TODAY) - PAST_DAYS);
  const last = dateOf(dayOf(TODAY) + AHEAD_DAYS);
  const outside = bill('s-wide', 'Wide', first, { dates: [dateOf(dayOf(first) - 1), first, last, dateOf(dayOf(last) + 1)] });
  assert.deepEqual(parse(calendar([outside], { today: TODAY })).events.map((e) => e['DTSTART;VALUE=DATE']),
    [first.replaceAll('-', ''), last.replaceAll('-', '')]);
  const label = `Rates; water, sewer\\drains ${'é'.repeat(40)}`;
  const odd = bill('s-odd', label, '2026-03-20', { account: null });
  const ics = calendar([odd], { today: TODAY });
  const { events } = parse(ics);
  assert.equal(events[0].SUMMARY, `Rates\\; water\\, sewer\\\\drains ${'é'.repeat(40)} $80.00`);
  assert.equal(events[0].DESCRIPTION, 'In the budget Test budget.');
  assert.ok(ics.includes('\r\n '), 'the long summary is folded');
});

test('a line folds at 75 octets, never inside a character', () => {
  assert.equal(fold('x'.repeat(75)), 'x'.repeat(75));
  assert.equal(fold('x'.repeat(76)), `${'x'.repeat(75)}\r\n x`);
  const wide = `${'x'.repeat(74)}é${'y'.repeat(80)}`;
  const parts = fold(wide).split('\r\n');
  assert.equal(parts[0], 'x'.repeat(74), 'é is two octets, so it moves to the next line whole');
  for (const p of parts) assert.ok(Buffer.byteLength(p) <= 75);
  assert.equal(parts.map((p, i) => (i ? p.slice(1) : p)).join(''), wide);
  assert.equal(fold(''), '');
});

test('the counts name no bill, and --show lists the month ahead, the late and the short', () => {
  const accounts = held([EVERYDAY, 100000], [SAVER, 0]);
  assert.deepEqual(counts(ALL, accounts, { today: TODAY, remind: 2 }),
    { bills: 7, due: 3, late: 1, skips: 0, short: 1, events: 9, last: '2026-03-12' });
  const shown = table(ALL, accounts, { today: TODAY, remind: 2 });
  assert.match(shown, /^Bills due by Fri 10 Apr 2026:\n/);
  for (const label of ['Power', 'Water', 'Phone', 'Rent due']) assert.match(shown, new RegExp(`\\b${label}\\b`));
  assert.doesNotMatch(shown, /Salary|Saver top up/);
  assert.match(shown, /Past their date, with no payment linked:\n.*Internet.*, 5 days ago\n.*Gym.*, 2 days ago\n/);
  assert.match(shown, /May be short:\n {2}Everyday holds \$1,000\.00, and may be \$190\.00 short on Wed 11 Mar 2026$/);
  assert.equal(table([], new Map(), { today: TODAY, remind: 2 }), 'No bill is due by Fri 10 Apr 2026.');
  const loan = bill('s-loan', 'Home loan', '2026-03-31', { skips: true });
  assert.equal(counts([loan], new Map(), { today: TODAY, remind: 2 }).skips, 1);
  assert.match(table([loan], new Map(), { today: TODAY, remind: 2 }), /\n\nOn a day some months lack, with no date in those:\n {2}Home loan$/);
});
