// balance: who owes whom, read from both IOU accounts, and whether the two
// agree. The only command whose output carries an amount: a person runs it
// to read one.

import * as log from './log.js';
import { iouName } from './config.js';
import { compare, readIou } from './ledger.js';
import { today } from './config.js';
import { GRACE_DAYS, MATCH_DAYS, openIou, recentFrom } from './mirror.js';

const money = (cents) => (Math.abs(cents) / 100).toFixed(2);

/**
 * @param {{partners: import('./config.js').Partner[]}} config
 */
export async function balance(config) {
  const [a, b] = config.partners;
  const day = today();
  const window = { recentFrom: recentFrom(day) };
  const stateA = await readIou((await openIou(a)).iouId, window);
  const stateB = await readIou((await openIou(b)).iouId, window);

  // A's balance is what B owes A. B's is what A owes B. Each budget's own
  // answer, then whether they are the same answer.
  const says = (p, cents) => (cents === 0 ? `${p.name}'s budget: neither owes the other` : cents > 0
    ? `${p.name}'s budget: ${p.other.name} owes ${p.name} ${money(cents)}`
    : `${p.name}'s budget: ${p.name} owes ${p.other.name} ${money(cents)}`);
  log.answer(says(a, stateA.balance));
  log.answer(says(b, stateB.balance));

  const r = compare(stateA, stateB, { today: day, graceDays: GRACE_DAYS, matchDays: MATCH_DAYS });
  const who = { a, b };
  for (const p of r.pending) log.note(`${who[p.side].name} imported a settlement of ${money(p.amount)} on ${p.date} that ${who[p.side].other.name} has not yet`);
  for (const p of r.stale) log.fail(`${who[p.side].name}'s settlement of ${p.date} has no match in ${who[p.side].other.name}'s budget after ${GRACE_DAYS} days`);
  if (r.agree) log.ok(`${iouName(a)} and ${iouName(b)} agree${r.pending.length ? ' once that is imported' : ''}`);
  else log.fail(`${iouName(a)} and ${iouName(b)} differ by ${money(r.drift - r.pending.reduce((s, p) => s + p.amount, 0))} that no pending settlement explains (docs/06-household.md, section 8)`);
}
