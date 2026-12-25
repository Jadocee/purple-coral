// The split rule S or G would have made, for a shared purchase they never
// saw.
//
// Actual runs rules when a transaction is created or imported, and on no
// edit after it (26.9.0 and 26.10.0: the interface runs them only for a row
// not yet saved, on the web and the phone, and the batch an edit is saved
// through runs none). An Australian bank's OFX or CSV arrives uncategorised,
// so a purchase given a Shared category, or #theirs, after its import was
// never split, never reached the IOU account, and was never shared. Before
// the mirror reads a budget's shares, this splits each such purchase as the
// rules would have, from HOUSEHOLD_SPLIT, which converge writes into rule S,
// and the same conditions S and G test (model.js).
//
// It touches only a whole purchase: one that is neither split nor a split's
// line, nor a transfer, on an account HOUSEHOLD_<X>_ACCOUNTS lists, dated on
// or after HOUSEHOLD_SINCE. A purchase the rules split, or this did, is a
// split, and is left alone: a split rule run again over one corrupts its
// lines (pitfall P3, docs/06-household.md).

import { randomUUID } from 'node:crypto';
import * as log from './log.js';
import { SHARED_GROUP, THEIRS_TAG } from './config.js';
import { accountNamed, api, query, sync, writeTransactions } from './actual.js';

/**
 * Whether notes carry a tag: in any case, not part of a longer tag, anywhere
 * in the notes. Rule G's hasTags wants a space, a # or the end after it, so
 * no rule splits a purchase tagged `#theirs.` or `(#theirs)`, and this does.
 * @param {string} notes already in lower case
 * @param {string} tag in lower case, with its #
 */
export function hasTag(notes, tag) {
  return new RegExp(`(?<!#)${tag.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?![\\p{L}\\p{N}_-])`, 'u').test(notes);
}

/**
 * The percentage of a purchase that stays with the payer, as S or G would
 * keep it, or null when neither would split it.
 * @param {{category: string|null, notes: string|null}} row
 * @param {Set<string>} shared the Shared group's category IDs
 * @param {number} share the payer's percentage
 */
export function keptPercent(row, shared, share) {
  const notes = (row.notes ?? '').toLowerCase();
  // G first: S tests that the notes do not contain #theirs at all, so a
  // purchase G takes is never S's too.
  if (hasTag(notes, THEIRS_TAG)) return 0;
  if (row.category && shared.has(row.category) && !notes.includes(THEIRS_TAG)) return share;
  return null;
}

/**
 * Splits, in the open budget, every shared purchase the rules left whole.
 * In a dry run it writes nothing, and returns the shares the splits would
 * leave in the IOU account, for the mirror to count as if they were there.
 * @param {import('./config.js').Partner} p the budget's owner
 * @param {string} iouId the budget's IOU account
 * @param {{since: string, dryRun: boolean}} o
 * @returns {Promise<{shares: import('./ledger.js').Share[], delta: number}>}
 *   shares and delta: in a dry run only, what the splits would add to the IOU account
 */
export async function splitLeftovers(p, iouId, { since, dryRun }) {
  const where = `${p.name}'s budget`;
  const none = { shares: [], delta: 0 };
  const accounts = await api.getAccounts();
  const accountIds = [];
  for (const name of p.accounts) {
    const real = accountNamed(accounts, name);
    if (real) accountIds.push(real.id);
    else log.fail(`${where} has no account named ${name}, which HOUSEHOLD_${p.key}_ACCOUNTS lists: its purchases were not checked for a missing split (make household-check)`);
  }
  const group = (await api.getCategoryGroups()).find((g) => g.name === SHARED_GROUP && !g.is_income);
  if (!group) {
    log.fail(`${where} has no category group ${SHARED_GROUP}, so no purchase was checked for a missing split: make household`);
    return none;
  }
  const shared = new Set((await api.getCategories()).filter((c) => c.group_id === group.id).map((c) => c.id));
  const iouPayee = (await api.getPayees()).find((x) => x.transfer_acct === iouId);
  // The IOU account is never one of them (config.js refuses it). Nor is it
  // here, as a share split there would be split into a transfer to itself.
  const mine = accountIds.filter((id) => id !== iouId);
  if (!mine.length || !iouPayee) return none;

  const rows = await query(
    { account: { $oneof: mine }, date: { $gte: since }, is_parent: false, is_child: false, transfer_id: null },
    ['id', 'account', 'date', 'amount', 'category', 'payee', 'notes', 'cleared', 'reconciled', 'imported_id', 'imported_payee',
      'starting_balance_flag', 'category.name', 'payee.name'],
  );
  const added = [];
  const updated = [];
  const shares = [];
  let delta = 0;
  for (const row of rows) {
    // A starting balance is no purchase, nor is a row of nothing.
    if (row.starting_balance_flag || !row.amount) continue;
    const percent = keptPercent(row, shared, p.share);
    if (percent === null) continue;
    // As Actual's fixed-percent line takes it (rules/rule.ts, execSplitActions,
    // which rounds with Math.round too), and the remainder line the rest, so
    // the two add up to the purchase to the cent.
    const kept = Math.round(row.amount * (percent / 100)) || 0;
    const rest = row.amount - kept;
    // Line 1 sorts first, as a rule's split numbers its lines. Each line
    // carries an import ID from the start, as the mirror stamps a rule's
    // (ledger.js): a split's line has none otherwise, and a later import of
    // the same amount would merge into it (actualbudget/actual#4805).
    const base = row.imported_id || row.id;
    const line = (n, fields) => ({
      id: randomUUID(),
      account: row.account,
      date: row.date,
      cleared: row.cleared,
      reconciled: row.reconciled,
      is_child: true,
      parent_id: row.id,
      sort_order: 1 - n,
      imported_id: `${base}#${n}`,
      ...fields,
    });
    added.push(line(1, { amount: kept, category: row.category, payee: row.payee, notes: null }));
    added.push(line(2, { amount: rest, category: null, payee: iouPayee.id, notes: `${p.other.name}'s share` }));
    // The purchase keeps its payee, as one split in the interface does. A
    // split's own category is its lines'.
    updated.push({ id: row.id, is_parent: true, category: null });
    shares.push({
      id: randomUUID(),
      date: row.date,
      amount: -rest,
      category: row['category.name'] ?? null,
      merchant: row['payee.name'] || row.imported_payee || '',
      notes: row.notes || '',
    });
    delta -= rest;
  }
  if (!updated.length) return none;

  const what = `${updated.length} shared ${updated.length === 1 ? 'purchase' : 'purchases'} the rules left whole`;
  if (dryRun) {
    log.note(`${where}: would split ${what}`);
    return { shares, delta };
  }
  // The awaited batch the interface saves a split through: its transfer
  // line gets its other end in the IOU account, as a rule's does.
  await writeTransactions({ added, updated });
  await sync();
  log.set(`${where}: split ${what}`);
  return none;
}
