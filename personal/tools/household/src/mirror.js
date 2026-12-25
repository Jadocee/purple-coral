// mirror [--dry-run]: splits the shared purchases the rules left whole,
// copies each partner's shares into the other's IOU account, then checks the
// two accounts agree.
//
// A share is entered once, by whoever paid, and split by their own budget's
// rule, or by this run when it was categorised after its import (split.js).
// Without the mirror, the other would have to type their half of it into
// their IOU account by hand. One way at a time, A's shares into B and B's
// into A, then the check: the two balances sum to zero, but for a
// settlement only one of them has imported yet (ledger.js, compare). Any
// other difference fails the run, which personal-household.service reports
// to ALERT_URL. Every line printed is a count or a date.

import * as log from './log.js';
import { iouName, today } from './config.js';
import { api, openBudget, sync, writeTransactions } from './actual.js';
import { besideLedger, compare, ledgerElsewhere, readIou, reconcile } from './ledger.js';
import { splitLeftovers } from './split.js';

/** A settlement one partner has imported waits this long for the other's. */
export const GRACE_DAYS = 14;
/** How far apart the two sides' dates of one bank transfer may be. */
export const MATCH_DAYS = 7;

/**
 * The first day settlements are read from. One is judged until it is
 * GRACE_DAYS + MATCH_DAYS old (ledger.js, compare), and the other bank may
 * date its side MATCH_DAYS earlier still, so both sides of every settlement
 * judged are read: read from the first day judged alone, a transfer dated
 * apart by the two banks lost its older side first and failed as unmatched.
 */
export function recentFrom(day) {
  return new Date(Date.parse(`${day}T00:00:00Z`) - (GRACE_DAYS + 2 * MATCH_DAYS) * 86_400_000).toISOString().slice(0, 10);
}

/**
 * Opens a partner's budget and finds its IOU account: open and on budget, as
 * converge holds it, so nothing is read from or written to one the household
 * closed or took off budget, or to one made beside it in its name.
 * @returns {Promise<{syncId: string, iouId: string}>}
 */
export async function openIou(p) {
  const { syncId } = await openBudget(p.budget, p.e2ePassword);
  const accounts = await api.getAccounts();
  const iou = accounts.find((x) => x.name === iouName(p) && !x.offbudget && !x.closed);
  if (!iou) throw new Error(`${p.name}'s budget has no open, on-budget account ${iouName(p)}: make household`);
  const elsewhere = await ledgerElsewhere(accounts, iou);
  if (elsewhere.length) throw new Error(besideLedger(p, elsewhere));
  return { syncId, iouId: iou.id };
}

/**
 * One mirror run, both ways, then the check.
 * @param {{since: string, partners: import('./config.js').Partner[]}} config
 * @param {{dryRun: boolean}} options
 */
export async function mirror(config, { dryRun }) {
  const [a, b] = config.partners;
  const day = today();
  const window = { since: config.since, recentFrom: recentFrom(day) };

  // A: split what the rules left whole, read its shares, and stamp the lines
  // of their splits. A dry run splits nothing, and counts the shares its
  // splits would leave as if they were there.
  let open = await openIou(a);
  const splitA = await splitLeftovers(a, open.iouId, { since: config.since, dryRun });
  const fromA = await readIou(open.iouId, window);
  fromA.shares.push(...splitA.shares);
  const sourceA = open.syncId;
  await stamp(a, fromA.stamps, dryRun);

  // B: the same for its own, then take in A's.
  open = await openIou(b);
  const splitB = await splitLeftovers(b, open.iouId, { since: config.since, dryRun });
  const fromB = await readIou(open.iouId, window);
  fromB.shares.push(...splitB.shares);
  const sourceB = open.syncId;
  await stamp(b, fromB.stamps, dryRun);
  const intoB = await reconcile(open.iouId, fromA.shares, { sourceSyncId: sourceA, payer: a.name, since: config.since, dryRun });
  report(`${a.name}'s shares in ${b.name}'s ${iouName(b)}`, intoB, dryRun);
  if (!dryRun) await sync();
  const stateB = await readIou(open.iouId, window);
  if (dryRun) stateB.balance += splitB.delta + intoB.delta;

  // A again: take in B's, then read it as it now stands.
  open = await openIou(a);
  const intoA = await reconcile(open.iouId, fromB.shares, { sourceSyncId: sourceB, payer: b.name, since: config.since, dryRun });
  report(`${b.name}'s shares in ${a.name}'s ${iouName(a)}`, intoA, dryRun);
  if (!dryRun) await sync();
  const stateA = await readIou(open.iouId, window);
  if (dryRun) stateA.balance += splitA.delta + intoA.delta;

  // Someone who changed A's shares while the run was in B leaves B a step
  // behind until the next run. That is no drift, and is not called one.
  if (!dryRun && !sameShares(fromA.shares, stateA.shares)) {
    log.note(`${a.name}'s shares changed during this run; the next run copies them and checks the two accounts`);
    return;
  }
  check(a, b, stateA, stateB, day);
}

async function stamp(p, stamps, dryRun) {
  if (!stamps.length) return;
  if (!dryRun) {
    await writeTransactions({ updated: stamps });
    await sync();
  }
  const lines = `${stamps.length} split ${stamps.length === 1 ? 'line' : 'lines'} an import ID, so a later import cannot merge into ${stamps.length === 1 ? 'it' : 'them'}`;
  if (dryRun) log.note(`${p.name}'s budget: would give ${lines}`);
  else log.set(`${p.name}'s budget: gave ${lines}`);
}

function report(where, r, dryRun) {
  if (dryRun) log.note(`${where}: would add ${r.added}, change ${r.updated}, delete ${r.deleted}`);
  else if (r.added + r.updated + r.deleted) log.set(`${where}: ${r.added} added, ${r.updated} changed, ${r.deleted} deleted`);
  else log.ok(`${where}: nothing to copy`);
}

function sameShares(x, y) {
  const key = (list) => list.map((s) => `${s.id}:${s.date}:${s.amount}:${s.category}`).sort().join('|');
  return key(x) === key(y);
}

/** Reports whether the two IOU accounts agree, counts and dates only. */
function check(a, b, stateA, stateB, day) {
  const r = compare(stateA, stateB, { today: day, graceDays: GRACE_DAYS, matchDays: MATCH_DAYS });
  const who = { a, b };
  for (const p of r.pending) {
    log.note(`${who[p.side].name}'s budget holds a settlement from ${p.date} that ${who[p.side].other.name}'s has not imported yet`);
  }
  for (const p of r.stale) {
    log.fail(`${who[p.side].name}'s budget holds a settlement from ${p.date} that ${who[p.side].other.name}'s has not matched in ${GRACE_DAYS} days`);
  }
  if (r.agree) log.ok(`${iouName(a)} and ${iouName(b)} agree${r.pending.length ? ', once the settlements above are imported' : ''}`);
  else log.fail(`${iouName(a)} and ${iouName(b)} disagree by more than any pending settlement explains: make settle shows both, and docs/06-household.md, section 8, how to find the difference`);
}
