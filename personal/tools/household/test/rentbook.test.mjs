// The rent book, in-process and quick: where rent stands from a statement and
// the payments since, the notices for the household's phones and the cards
// for Actual's dashboard. Every figure here is made up: rent of 455.00 a
// week, charged on Mondays, is 65.00 a day.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  HISTORY, HISTORY_ROWS, OVERVIEW, bothBodies, catchUp, centsOf, historyCard, longDate,
  notices, overview, paidOver, rentBook, weekdayNamed, weekdayOf, weeksOf,
} from '../src/rentbook.js';
import { dateOf, dayOf } from '../src/day.js';
import { money } from '../src/words.js';

const terms = (extra = {}) => ({ statement: '2026-03-09', owing: 110500, weekly: 45500, chargeDay: 1, every: 14, ...extra });
const paid = (date, amount, id = date, account = 'Everyday') => ({ id, date, amount, account });
// Three payments a fortnight apart, each 5.00 short of two weeks' rent.
const SHORT = [paid('2026-03-12', 90500, 'p1'), paid('2026-03-26', 90500, 'p2'), paid('2026-04-09', 90500, 'p3')];

test('days, dates and weekdays agree with the calendar', () => {
  assert.equal(dateOf(dayOf('2026-02-28') + 1), '2026-03-01');
  assert.equal(dateOf(dayOf('2028-02-28') + 1), '2028-02-29');
  assert.equal(weekdayOf(dayOf('2026-03-09')), 1);
  assert.equal(weekdayOf(dayOf('1969-12-28')), 0);
  assert.equal(longDate('2026-02-26'), 'Thu 26 Feb 2026');
  assert.equal(weekdayNamed('Monday'), 1);
  assert.equal(weekdayNamed('mon'), 1);
  assert.equal(weekdayNamed(' SUNDAY '), 0);
  assert.equal(weekdayNamed('Mo'), -1);
  assert.equal(weekdayNamed('Mond'), -1);
  assert.equal(weekdayNamed('Funday'), -1);
});

test('amounts are read as .env writes them and written as a person reads them', () => {
  assert.equal(centsOf('455'), 45500);
  assert.equal(centsOf('455.5'), 45550);
  assert.equal(centsOf('455.05'), 45505);
  assert.equal(centsOf('-12.30', { signed: true }), -1230);
  assert.equal(centsOf('-0.00', { signed: true }), 0);
  assert.equal(centsOf('-12.30'), null, 'a minus sign where none is allowed');
  for (const bad of ['', '1,000.00', '12.345', '$12', '12.', 'twelve', '12345678']) assert.equal(centsOf(bad, { signed: true }), null, bad);
  assert.equal(money(136500), '$1,365.00');
  assert.equal(money(-90500), '-$905.00');
  assert.equal(money(5), '$0.05');
  assert.equal(money(123456789), '$1,234,567.89');
});

test('on the statement\'s day, the balance alone says how far rent is paid', () => {
  const book = rentBook(terms(), [], '2026-03-09');
  assert.equal(book.balance, 110500);
  assert.equal(book.paidTo, '2026-02-26', '17 days of 65.00 unpaid before the next Monday');
  assert.equal(book.ahead, -11);
  assert.equal(book.due, '2026-02-27');
  assert.equal(book.accrued, 71500, 'the 11 days to today, without the 6 charged ahead');
  assert.equal(book.weekEnds, '2026-03-15');
  assert.equal(book.lastCharge, '2026-03-09');
  assert.equal(book.usual, 91000);
  assert.deepEqual(book.rows, [{ date: '2026-03-09', kind: 'statement', amount: 110500, balance: 110500, paidTo: '2026-02-26', account: null }]);
});

test('a day part paid counts as paid, owed or in credit', () => {
  assert.equal(rentBook(terms({ owing: 110000 }), [], '2026-03-09').paidTo, '2026-02-27', '16.92 days owed');
  assert.equal(rentBook(terms({ owing: -13000 }), [], '2026-03-09').paidTo, '2026-03-17', 'two whole days in credit');
  assert.equal(rentBook(terms({ owing: -12000 }), [], '2026-03-09').paidTo, '2026-03-17', '1.85 days in credit');
  assert.equal(rentBook(terms({ owing: 0 }), [], '2026-03-09').paidTo, '2026-03-15', 'nothing owed is paid to the week\'s end');
  assert.equal(rentBook(terms({ owing: -13000 }), [], '2026-03-09').accrued, -52000);
});

test('a statement on another weekday holds the week charged before it', () => {
  const book = rentBook(terms({ statement: '2026-03-11', owing: 97500 }), [], '2026-03-11');
  assert.equal(book.paidTo, '2026-02-28');
  assert.equal(book.weekEnds, '2026-03-15');
  assert.equal(book.accrued, 97500 - 4 * 6500);
});

test('charges and payments since the statement move the balance and the day paid to', () => {
  const book = rentBook(terms(), SHORT, '2026-04-10');
  assert.deepEqual(book.rows.map((r) => [r.date, r.kind, r.balance, r.paidTo]), [
    ['2026-03-09', 'statement', 110500, '2026-02-26'],
    ['2026-03-12', 'payment', 20000, '2026-03-12'],
    ['2026-03-16', 'charge', 65500, '2026-03-12'],
    ['2026-03-23', 'charge', 111000, '2026-03-12'],
    ['2026-03-26', 'payment', 20500, '2026-03-26'],
    ['2026-03-30', 'charge', 66000, '2026-03-26'],
    ['2026-04-06', 'charge', 111500, '2026-03-26'],
    ['2026-04-09', 'payment', 21000, '2026-04-09'],
  ]);
  assert.equal(book.paidTo, '2026-04-09');
  assert.equal(book.ahead, -1);
  assert.equal(book.accrued, 8000);
  assert.equal(book.rows[1].account, 'Everyday');
  assert.equal(book.payments.length, 3);
});

test('a charge falls before a payment the same day, and payments outside the span are left out', () => {
  const book = rentBook(terms(), [paid('2026-03-16', 91000, 'b'), paid('2026-03-09', 99999, 'before'), paid('2026-03-17', 99999, 'after')], '2026-03-16');
  assert.deepEqual(book.rows.map((r) => r.kind), ['statement', 'charge', 'payment']);
  assert.deepEqual(book.payments.map((p) => p.id), ['b'], 'the statement holds its own day, and tomorrow has not happened');
  assert.throws(() => rentBook(terms({ statement: '2026-03-20' }), [], '2026-03-19'), RangeError);
});

test('a weekly rent that is no whole number of cents a day is counted to the cent', () => {
  // 450.00 a week is 64.2857 a day.
  const at = (owing) => rentBook(terms({ weekly: 45000, owing }), [], '2026-03-09');
  assert.equal(at(6428).paidTo, '2026-03-15', 'under a day owed, so its last day is part paid');
  assert.equal(at(6429).paidTo, '2026-03-14', 'over a day');
  assert.equal(at(45000).paidTo, '2026-03-08');
  assert.equal(at(-45000).paidTo, '2026-03-22');
  assert.equal(at(45000).accrued, 6429, 'the first of the week\'s seven days');
  assert.equal(at(45000).usual, 90000);
});

test('a payment sent back is undone by adding it to what the statement owed', () => {
  // As docs/06-household.md, section 13, says to, until the next statement.
  const book = rentBook(terms({ owing: 110500 + 91000 }), [paid('2026-03-12', 91000)], '2026-03-20');
  const never = rentBook(terms(), [], '2026-03-20');
  for (const k of ['balance', 'accrued', 'paidTo', 'ahead', 'due']) assert.equal(book[k], never[k], k);
});

test('an account charged nothing weekly has a balance and no day paid to', () => {
  const book = rentBook(terms({ owing: 31000, weekly: 0 }), [paid('2026-03-20', 1000)], '2026-03-25');
  assert.equal(book.balance, 30000);
  assert.equal(book.accrued, 30000);
  assert.equal(book.paidTo, null);
  assert.equal(book.ahead, null);
  assert.equal(book.lastCharge, '2026-03-23', 'its week still turns on the charge day');
  assert.deepEqual(catchUp(book), []);
});

test('a payment is measured against whole weeks of rent', () => {
  assert.deepEqual(weeksOf(90500, 45500), { weeks: 2, off: -500 });
  assert.deepEqual(weeksOf(91000, 45500), { weeks: 2, off: 0 });
  assert.deepEqual(weeksOf(45500 * 3 + 100, 45500), { weeks: 3, off: 100 });
  assert.deepEqual(weeksOf(10000, 45500), { weeks: 1, off: -35500 });
});

test('the arrears to today can be cleared at once or spread over the usual payments', () => {
  assert.deepEqual(catchUp(rentBook(terms(), [], '2026-03-09')), [
    { payments: 1, each: 162500, clearedOn: '2026-03-09' },
    { payments: 2, each: 126750, clearedOn: '2026-03-23' },
    { payments: 6, each: 102917, clearedOn: '2026-05-18' },
  ]);
  assert.deepEqual(catchUp(rentBook(terms({ owing: 0 }), [], '2026-03-09')), [], 'nothing to catch up');
});

test('what was paid over the year and how far apart', () => {
  assert.deepEqual(paidOver(SHORT, '2026-04-10'), { total: 271500, count: 3, gaps: [14, 14] });
  assert.deepEqual(paidOver(SHORT, '2027-03-27'), { total: 90500, count: 1, gaps: [] });
});

test('reminders lead up to the day a payment is due, once each', () => {
  const credit = terms({ owing: -13000 });
  const keys = (today, remind = 2) => notices(rentBook(credit, [], today), { remind, amounts: false }).map((n) => n.key);
  assert.deepEqual(keys('2026-03-15'), [], 'due in three days is outside two days\' reminding');
  assert.deepEqual(keys('2026-03-16'), ['remind:2026-03-18'], 'due in two days');
  assert.deepEqual(keys('2026-03-15', 3), ['remind:2026-03-18'], 'three days\' reminding begins a day sooner');
  assert.deepEqual(keys('2026-03-16', 3), ['remind:2026-03-18'], 'the same key, so it is sent once');
  assert.deepEqual(keys('2026-03-17'), ['last:2026-03-18']);
  assert.deepEqual(keys('2026-03-18'), ['today:2026-03-18']);
  assert.deepEqual(keys('2026-03-19'), ['behind:2026-03-19'], 'behind, a notice each day');
  assert.deepEqual(keys('2026-03-16', 1), [], 'one day\'s reminding is the day before\'s notice alone');
  assert.deepEqual(keys('2026-03-17', 0), ['last:2026-03-18'], 'the day before has its notice whatever the reminding');
  const [first] = notices(rentBook(credit, [], '2026-03-16'), { remind: 2, amounts: false });
  assert.equal(first.title, 'Rent due Wed 18 Mar');
  assert.equal(first.body, 'Rent is paid to Tue 17 Mar 2026, so the next payment is due by Wed 18 Mar 2026, in 2 days.');
});

test('days behind raise the priority, and amounts appear only when allowed', () => {
  const [eleven] = notices(rentBook(terms(), [], '2026-03-09'), { remind: 2, amounts: false });
  assert.deepEqual(eleven, { key: 'behind:2026-03-09', title: 'Rent 11 days behind', priority: 4, tags: 'warning',
    body: 'Rent is paid to Thu 26 Feb 2026, 11 days behind.' });
  const [owed] = notices(rentBook(terms(), [], '2026-03-09'), { remind: 2, amounts: true });
  assert.equal(owed.body, 'Rent is paid to Thu 26 Feb 2026, 11 days behind. $715.00 is owed to today.');
  const [fourteen] = notices(rentBook(terms(), [], '2026-03-12'), { remind: 2, amounts: false });
  assert.equal(fourteen.priority, 5);
  assert.equal(fourteen.tags, 'rotating_light');
  const [three] = notices(rentBook(terms({ owing: 13000 + 45500 }), [], '2026-03-09'), { remind: 2, amounts: false });
  assert.equal(three.priority, 3);
});

test('a payment just made is announced once, with how it falls against whole weeks', () => {
  const book = rentBook(terms(), SHORT, '2026-04-10');
  const quiet = notices(book, { remind: 2, amounts: false });
  assert.deepEqual(quiet.map((n) => n.key), ['today:2026-04-10', 'paid:p3'], 'the payment of 15 days ago was announced in its week');
  assert.equal(quiet[1].body, 'A rent payment on Thu 9 Apr 2026 is in. Rent is paid to Thu 9 Apr 2026, still 1 day behind. It is not a whole number of weeks\' rent, so the account drifts.');
  const loud = notices(book, { remind: 2, amounts: true });
  assert.equal(loud[1].body, 'A rent payment on Thu 9 Apr 2026 is in. Rent is paid to Thu 9 Apr 2026, still 1 day behind. It was $905.00. That is $5.00 short of 2 weeks\' rent, so the account drifts.');
  const whole = notices(rentBook(terms(), [paid('2026-03-12', 182000, 'w')], '2026-03-13'), { remind: 2, amounts: false });
  assert.equal(whole.find((n) => n.key === 'paid:w').body, 'A rent payment on Thu 12 Mar 2026 is in. Rent is paid to Thu 26 Mar 2026, 13 days ahead.');
});

test('a payment that makes up what was behind is no drift, and another is measured to the week', () => {
  // On the statement's day the card says 715.00 is owed to today and 1,105.00
  // to the week's end, and to pay 1,625.00 once or 1,267.50 twice.
  const said = (amount, extra) => {
    const payment = paid('2026-03-10', amount, 'p');
    const book = rentBook(terms(extra), [payment], '2026-03-10');
    const [plain, full] = [false, true].map((amounts) => notices(book, { remind: 2, amounts }).find((n) => n.key === 'paid:p').body);
    const card = overview(book, { history: [payment] }).match(/^- \*\*Last payment:\*\* \S+ on Tue 10 Mar 2026(.*)$/m)[1];
    return [/drifts/.test(plain), full.match(/That is (.*), so the account drifts\.$/)?.[1], card.slice(2) || undefined];
  };
  for (const amount of [162500, 126750, 102917]) assert.deepEqual(said(amount), [false, undefined, undefined], `${amount}, as the card offers`);
  for (const amount of [71500, 78000, 110500]) assert.deepEqual(said(amount), [false, undefined, undefined], `${amount}, as was owed`);
  const drift = (miss) => [true, miss, miss];
  assert.deepEqual(said(90500), drift('$5.00 short of 2 weeks\' rent'), 'behind, and less than the usual payment');
  assert.deepEqual(said(50000), drift('$45.00 over 1 week\'s rent'));
  assert.deepEqual(said(100000, { owing: -13000 }), drift('$90.00 over 2 weeks\' rent'), 'with nothing behind to make up');
});

test('funds short of the usual payment are named near the day it is due, once', () => {
  const book = rentBook(terms(), [], '2026-03-09');
  const funds = { name: 'Everyday', balance: 50000 };
  const quiet = notices(book, { remind: 2, amounts: false, funds });
  assert.equal(quiet.find((n) => n.key === 'funds:2026-02-27').body, 'The account rent is paid from holds less than the usual payment, due by Fri 27 Feb 2026.');
  const loud = notices(book, { remind: 2, amounts: true, funds });
  assert.equal(loud.find((n) => n.key === 'funds:2026-02-27').body, 'Everyday holds $500.00, less than the usual rent payment of $910.00, due by Fri 27 Feb 2026.');
  assert.equal(notices(book, { remind: 2, amounts: false, funds: { name: 'Everyday', balance: 91000 } }).filter((n) => n.key.startsWith('funds:')).length, 0);
  const early = rentBook(terms({ owing: -13000 }), [], '2026-03-09');
  assert.equal(notices(early, { remind: 2, amounts: false, funds }).length, 0, 'eight days ahead, no notice yet');
  const edge = rentBook(terms({ owing: -13000 }), [], '2026-03-15');
  assert.equal(notices(edge, { remind: 2, amounts: false, funds }).length, 0, 'due in three days, outside two days\' reminding');
  assert.deepEqual(notices(rentBook(terms({ owing: -13000 }), [], '2026-03-16'), { remind: 2, amounts: false, funds }).map((n) => n.key),
    ['remind:2026-03-18', 'funds:2026-03-18'], 'from the first reminder on');
});

test('a non-rent account that owes is named weekly', () => {
  const other = rentBook(terms({ owing: 31000, weekly: 2000 }), [], '2026-03-25');
  const book = rentBook(terms({ owing: -13000 }), [], '2026-03-09');
  assert.deepEqual(notices(book, { remind: 2, amounts: false, other }).map((n) => [n.key, n.body]), [['other:2026-03-23', 'The non-rent account owes money.']]);
  assert.equal(notices(book, { remind: 2, amounts: true, other })[0].body, 'The non-rent account owes $350.00.');
  assert.deepEqual(notices(book, { remind: 2, amounts: false, other: rentBook(terms({ owing: -100, weekly: 0 }), [], '2026-03-25') }), []);
});

test('no notice without amounts carries an amount', () => {
  const book = rentBook(terms(), SHORT, '2026-04-10');
  const all = notices(book, { remind: 13, amounts: false, funds: { name: 'Everyday', balance: 0 }, other: rentBook(terms({ weekly: 2000 }), [], '2026-04-10') });
  assert.ok(all.length >= 3);
  for (const n of all) assert.doesNotMatch(`${n.title} ${n.body}`, /\$|\d+\.\d\d|Everyday/, n.key);
});

test('rent.json holds each notice\'s body twice, plain and full, under one key and title', () => {
  const book = rentBook(terms(), SHORT, '2026-04-10');
  const options = { remind: 13, funds: { name: 'Everyday', balance: 0 }, other: rentBook(terms({ weekly: 2000 }), [], '2026-04-10') };
  const both = bothBodies(book, options);
  const plain = notices(book, { ...options, amounts: false });
  const full = notices(book, { ...options, amounts: true });
  assert.deepEqual(both.map(({ full: _, ...n }) => n), plain);
  assert.deepEqual(both.map((n) => n.full), full.map((n) => n.body));
  assert.ok(both.some((n) => n.full !== n.body && /\$\d/.test(n.full)), 'a full body carries an amount');
});

test('the overview says where rent stands and how to catch up', () => {
  const history = [paid('2026-02-20', 91000, 'old'), ...SHORT];
  const text = overview(rentBook(terms(), SHORT, '2026-04-10'), { history, funds: { name: 'Everyday', balance: 120000 },
    other: rentBook(terms({ owing: 31000, weekly: 2000 }), [], '2026-04-10') });
  const lines = text.split('\n');
  assert.equal(lines[0], OVERVIEW);
  assert.equal(lines[2], '**1 day behind.** Rent is paid to Thu 9 Apr 2026, and $80.00 is owed to today.');
  for (const want of [
    '- **Owed to today:** $80.00',
    '- **Owed to the end of this week, Sun 12 Apr 2026:** $210.00',
    '- **The usual payment:** $910.00 every 14 days',
    '- **Rent:** $455.00 a week, charged on Mondays',
    '- **Last payment:** $905.00 on Thu 9 Apr 2026, $5.00 short of 2 weeks\' rent',
    '- **Paid in the last 12 months:** $3,625.00 in 4 payments, 14 to 20 days apart, 16 on average',
    '- **Everyday:** $1,200.00, enough for the usual payment',
    '| All at once | $990.00, then $910.00 | Fri 10 Apr 2026 |',
    '| Over 2 payments | $950.00 | Fri 24 Apr 2026 |',
    '$390.00 owed, with $20.00 charged each week.',
  ]) assert.ok(lines.includes(want), want);
  assert.doesNotMatch(text, /[;\u2014]/);
  const ahead = overview(rentBook(terms({ owing: -13000 }), [], '2026-03-09'), { history: [] });
  assert.equal(ahead.split('\n')[2], '**Paid 8 days ahead.** Rent is paid to Tue 17 Mar 2026. The next payment is due by Wed 18 Mar 2026.');
  assert.doesNotMatch(ahead, /To catch up|Last payment|Non-rent/);
  assert.equal(overview(rentBook(terms({ owing: -13000 }), [], '2026-03-17'), { history: [] }).split('\n')[2],
    '**Paid to today.** The next payment is due by tomorrow, Wed 18 Mar 2026.');
});

test('the history card lists the latest rows, newest first', () => {
  const text = historyCard(rentBook(terms(), SHORT, '2026-04-10'));
  const lines = text.split('\n');
  assert.equal(lines[0], HISTORY);
  assert.equal(lines[6], '| Thu 9 Apr 2026 | Paid from Everyday | -$905.00 | $210.00 | Thu 9 Apr |');
  assert.equal(lines[7], '| Mon 6 Apr 2026 | Rent charged | $455.00 | $1,115.00 | Thu 26 Mar |');
  assert.equal(lines.at(-1), '| Mon 9 Mar 2026 | Statement |  | $1,105.00 | Thu 26 Feb |');
  const long = historyCard(rentBook(terms({ owing: -1000000 }), [], '2026-12-28'));
  const shown = long.split('\n').filter((l) => /^\| \w{3} \d/.test(l));
  assert.equal(shown.length, HISTORY_ROWS);
  assert.match(long, /_13 earlier rows not shown\._$/);
  assert.match(historyCard(rentBook(terms({ owing: -13000 }), [], '2026-03-09')), /\$130\.00 in credit/);
});
