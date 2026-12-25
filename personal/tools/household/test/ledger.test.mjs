// Whether the two IOU accounts agree (src/ledger.js, compare), alone: what
// each settlement is paired with, and what is said of one that is not. No
// server and no container.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { closest, compare } from '../src/ledger.js';
import { dateOf, dayOf } from '../src/rentbook.js';

const TODAY = '2026-03-20';
const ago = (n) => dateOf(dayOf(TODAY) - n);

/** Alice's side of each settlement, days ago, and Bob's, 50.00 each unless said, both accounts at 0 otherwise. */
function settled(alice, bob, amount = 5000) {
  const side = (list, sign) => {
    // Newest first, as Actual gives them.
    const settlements = [...list].sort((x, y) => x - y).map((n) => ({ date: ago(n), amount: sign * amount }));
    return { balance: settlements.filter((s) => s.date <= TODAY).reduce((sum, s) => sum + s.amount, 0), settlements };
  };
  return compare(side(alice, -1), side(bob, 1), { today: TODAY, graceDays: 14, matchDays: 7 });
}

test('each pair is the closest there is, and nothing is in two', () => {
  const apart = (x, y) => (Math.abs(x - y) <= 7 ? Math.abs(x - y) : null);
  assert.deepEqual(closest([1, 8, 15], [8, 15], apart), [[8, 8], [15, 15]]);
  assert.deepEqual(closest([1, 8], [2, 20], apart), [[1, 2]]);
  assert.deepEqual(closest([], [1], apart), []);
});

test('the same amount settled every week agrees while the newest is on one side alone, and that one is named', () => {
  let r = settled([1, 8, 15, 22], [8, 15, 22]);
  assert.deepEqual(r, { agree: true, drift: -5000, pending: [{ side: 'a', date: ago(1), amount: -5000 }], stale: [] });
  // The other's bank first, and dates the two banks give a day or two apart.
  r = settled([9, 17, 22], [1, 8, 15, 22]);
  assert.deepEqual([r.agree, r.pending, r.stale], [true, [{ side: 'b', date: ago(1), amount: 5000 }], []]);
});

test('one of the weekly settlements never imported is named, a note for 14 days and a failure after', () => {
  let r = settled([6, 13, 20, 27], [6, 20, 27]);
  assert.deepEqual([r.agree, r.pending, r.stale], [true, [{ side: 'a', date: ago(13), amount: -5000 }], []]);
  r = settled([6, 13, 20, 27], [6, 13, 27]);
  assert.deepEqual([r.agree, r.pending, r.stale], [false, [], [{ side: 'a', date: ago(20), amount: -5000 }]]);
});

test('a settlement dated after today is left out, as the balance leaves it out', () => {
  assert.deepEqual(settled([-1, 6], [6]), { agree: true, drift: 0, pending: [], stale: [] });
  // Dated tomorrow by one bank and today by the other.
  assert.deepEqual(settled([-1], [0]), { agree: true, drift: 5000, pending: [{ side: 'b', date: TODAY, amount: 5000 }], stale: [] });
});
