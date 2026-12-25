// What an IOU account holds, and the mirror's copy of one partner's shares in
// the other's.
//
// In a partner's IOU account, rule S or G leaves a transfer for each shared
// purchase: the other end of it is a line of the purchase's split. That is a
// share, and the mirror copies it into the other partner's IOU account,
// negated, as a row of its own with no transfer. A settlement leaves a
// transfer too, but its other end is a whole bank transaction: each partner
// imports their own side of it, so it is never copied. Nor is a mirrored row,
// which is no transfer at all, so nothing is ever copied back.
//
// The mirror writes only rows whose imported_id starts with mirror:, in the
// IOU account, dated on or after HOUSEHOLD_SINCE. Each names the share it
// copies, mirror:<the source budget's sync ID>:<the share's transaction ID>.
// It finds its rows again by the share's ID alone: a budget's sync ID changes
// when its owner encrypts it or resets its sync, and its transactions keep
// their IDs.

import { randomUUID } from 'node:crypto';
import { SHARED_GROUP, iouName } from './config.js';
import { api, query, writeTransactions } from './actual.js';
import { classify, transferAccounts } from './model.js';

export const PREFIX = 'mirror:';

/**
 * The accounts that hold the open budget's ledger while the IOU account does
 * not: the IOU account under another name, renamed in Actual or left behind
 * by a partner renamed in .env. Another in its place holds no share, so the
 * mirror would delete every copy of them, and both budgets would agree on
 * what is left. Rule G names the account it sends what is the other's to.
 * With no G to ask, only the mirror writes rows whose import ID starts
 * mirror:.
 * @param {object[]} accounts the open budget's
 * @param {object|undefined} iou the account with the IOU account's name, if there is one
 * @returns {Promise<object[]>} open, on-budget ones where any is
 */
export async function ledgerElsewhere(accounts, iou) {
  const rules = await api.getRules();
  const transferAccount = transferAccounts(await api.getPayees());
  let held = accounts.filter((x) => classify(rules, transferAccount, x.id).G.length);
  if (!held.length) {
    const rows = new Set((await query({ imported_id: { $like: `${PREFIX}%` } }, ['account'])).map((r) => r.account));
    held = accounts.filter((x) => rows.has(x.id));
  }
  if (held.some((x) => x.id === iou?.id)) return [];
  const usable = held.filter((x) => !x.closed && !x.offbudget);
  return usable.length ? usable : held;
}

/** What to say of an account with the IOU account's name while another holds the ledger. */
export const besideLedger = (p, elsewhere) => `${p.name}'s budget holds its shares in the account ${elsewhere.map((x) => x.name).join(' and ')},`
  + ` and ${iouName(p)} is another beside it: close ${iouName(p)} in Actual, and make household gives the other its name`;

/**
 * Reads an IOU account in the open budget.
 * @param {string} iouId
 * @param {{since?: string|null, recentFrom: string}} window
 *   since: the first day shares are read from. recentFrom: the same for
 *   settlements
 * @returns {Promise<{balance: number, shares: Share[], stamps: object[], settlements: {date: string, amount: number}[]}>}
 *   stamps: unstamped lines of the shares' splits, with the imported_id to give each
 */
export async function readIou(iouId, { since = null, recentFrom }) {
  const from = since && since < recentFrom ? since : recentFrom;
  const legs = await query({ account: iouId, transfer_id: { $ne: null }, date: { $gte: from } }, ['id', 'date', 'amount', 'transfer_id']);
  const ends = legs.length ? await query({ id: { $oneof: legs.map((l) => l.transfer_id) } }, ['id', 'is_child', 'parent_id']) : [];
  const endOf = new Map(ends.map((e) => [e.id, e]));

  const settlements = legs
    .filter((l) => endOf.has(l.transfer_id) && !endOf.get(l.transfer_id).is_child && l.date >= recentFrom)
    .map((l) => ({ date: l.date, amount: l.amount }));
  const shareLegs = legs.filter((l) => endOf.get(l.transfer_id)?.is_child && (!since || l.date >= since));

  const parentIds = [...new Set(shareLegs.map((l) => endOf.get(l.transfer_id).parent_id))];
  const parents = parentIds.length ? await query({ id: { $oneof: parentIds } }, ['id', 'imported_id', 'imported_payee', 'notes']) : [];
  const lines = parentIds.length
    ? await query({ parent_id: { $oneof: parentIds } }, ['id', 'parent_id', 'sort_order', 'imported_id', 'transfer_id', 'category.name', 'payee.name'])
    : [];
  const parentOf = new Map(parents.map((p) => [p.id, p]));
  const linesOf = new Map(parentIds.map((id) => [id, []]));
  for (const line of lines) linesOf.get(line.parent_id)?.push(line);
  // Line 1 first, as Actual shows them.
  for (const list of linesOf.values()) list.sort((x, y) => y.sort_order - x.sort_order);

  const shares = shareLegs.map((leg) => {
    const end = endOf.get(leg.transfer_id);
    const parent = parentOf.get(end.parent_id) ?? {};
    // The line that stays with the payer carries the purchase's category and
    // its merchant. With G it is the 0% line.
    const kept = linesOf.get(end.parent_id)?.find((x) => x.id !== end.id && !x.transfer_id);
    return {
      id: leg.id,
      date: leg.date,
      amount: leg.amount,
      category: kept?.['category.name'] ?? null,
      merchant: kept?.['payee.name'] || parent.imported_payee || '',
      notes: parent.notes || '',
    };
  });

  const stamps = parentIds.flatMap((id) => lineStamps(parentOf.get(id) ?? { id, imported_id: null }, linesOf.get(id)));

  return { balance: await api.getAccountBalance(iouId), shares, stamps, settlements };
}

/**
 * The import IDs for a split's unstamped lines: line n of a purchase whose
 * bank ID is X becomes X#n, counted as Actual shows the lines.
 *
 * An import matches a new row to an existing one by account, amount and a
 * week either side, among rows with no imported_id, and a split's lines
 * never have one (actualbudget/actual#4805). A later purchase of the same
 * amount as a line then vanishes into it. A line with an imported_id is
 * never a candidate. Re-importing the purchase itself still matches its
 * parent by the bank's own ID.
 * @param {{id: string, imported_id: string|null}} parent
 * @param {{id: string, sort_order: number, imported_id: string|null}[]} lines
 * @returns {{id: string, imported_id: string}[]}
 */
export function lineStamps(parent, lines) {
  const base = parent.imported_id || parent.id;
  return [...lines]
    .sort((x, y) => y.sort_order - x.sort_order)
    .flatMap((line, n) => (line.imported_id ? [] : [{ id: line.id, imported_id: `${base}#${n + 1}` }]));
}

/**
 * Brings the open budget's IOU account into line with the other partner's
 * shares: adds the missing copies, corrects the changed ones and deletes the
 * ones whose share is gone, in one awaited batch.
 * @param {string} iouId the open budget's IOU account
 * @param {Share[]} shares the other partner's, from readIou
 * @param {{sourceSyncId: string, payer: string, since: string, dryRun: boolean}} o
 * @returns {Promise<{added: number, updated: number, deleted: number, delta: number}>}
 *   delta: what the changes add to the account's balance
 */
export async function reconcile(iouId, shares, { sourceSyncId, payer, since, dryRun }) {
  const rows = (await query({ account: iouId, date: { $gte: since } }, ['id', 'date', 'amount', 'category', 'payee', 'notes', 'imported_id']))
    .filter((r) => r.imported_id?.startsWith(PREFIX));
  // By name, as the two budgets share no IDs. Actual keeps a name unique only
  // within its group, so a name may be in Shared and in another group too: a
  // share is the household's, and its copy goes to Shared's of that name, put
  // in the map last so it is the one kept, else to any of that name.
  const sharedId = (await api.getCategoryGroups()).find((g) => g.name === SHARED_GROUP && !g.is_income)?.id;
  const categories = await api.getCategories();
  const categoryId = new Map([...categories.filter((c) => c.group_id !== sharedId), ...categories.filter((c) => c.group_id === sharedId)]
    .map((c) => [c.name, c.id]));
  const payeeId = new Map();
  for (const p of await api.getPayees()) if (!p.transfer_acct && !payeeId.has(p.name)) payeeId.set(p.name, p.id);

  const byShare = new Map();
  const deleted = [];
  for (const row of rows) {
    const shareId = row.imported_id.slice(row.imported_id.lastIndexOf(':') + 1);
    if (byShare.has(shareId)) deleted.push(row); // a duplicate: keep one copy
    else byShare.set(shareId, row);
  }

  const added = [];
  const updated = [];
  let delta = 0;
  for (const s of shares) {
    let payee = s.merchant ? payeeId.get(s.merchant) : null;
    if (payee === undefined && !dryRun) {
      payee = await api.createPayee({ name: s.merchant });
      payeeId.set(s.merchant, payee);
    }
    const want = {
      date: s.date,
      amount: -s.amount,
      payee: payee ?? null,
      notes: `${payer} paid: ${s.merchant || 'a shared purchase'}${s.notes ? ` - ${s.notes}` : ''}`,
      imported_id: `${PREFIX}${sourceSyncId}:${s.id}`,
    };
    // A category of the same name, else none. A copy whose category the
    // owner set by hand, because this budget has none of that name, keeps it.
    const category = (s.category && categoryId.get(s.category)) || null;
    const row = byShare.get(s.id);
    byShare.delete(s.id);
    if (!row) {
      added.push({ id: randomUUID(), account: iouId, category, cleared: true, ...want });
      delta += want.amount;
      continue;
    }
    const change = Object.fromEntries(Object.entries(want).filter(([k, v]) => row[k] !== v));
    if (category && row.category !== category) change.category = category;
    if (Object.keys(change).length) {
      updated.push({ id: row.id, ...change });
      delta += want.amount - row.amount;
    }
  }
  for (const row of byShare.values()) deleted.push(row);
  delta -= deleted.reduce((sum, r) => sum + r.amount, 0);

  if (!dryRun) await writeTransactions({ added, updated, deleted: deleted.map((r) => ({ id: r.id })) });
  return { added: added.length, updated: updated.length, deleted: deleted.length, delta };
}

/**
 * Pairs two lists one to one, the closest first.
 * @template X, Y
 * @param {X[]} xs
 * @param {Y[]} ys
 * @param {(x: X, y: Y) => number|null} apart how far apart two are, or null where they are no pair
 * @returns {[X, Y][]}
 */
export function closest(xs, ys, apart) {
  const near = xs.flatMap((x) => ys.map((y) => ({ x, y, by: apart(x, y) }))).filter((p) => p.by !== null);
  const taken = new Set();
  const pairs = [];
  for (const { x, y } of near.sort((p, q) => p.by - q.by)) {
    if (taken.has(x) || taken.has(y)) continue;
    taken.add(x).add(y);
    pairs.push([x, y]);
  }
  return pairs;
}

/**
 * Whether the two IOU accounts agree. A's balance is what B owes A, and B's
 * is what A owes B, so they sum to zero, but for a settlement one partner has
 * imported and the other not yet. The closest dates are paired first: the
 * same amount every week would otherwise pair each with the week before's,
 * and leave the oldest over. One dated after today is in neither balance yet,
 * so it is left out. A settlement still unmatched after the
 * grace period, or a difference no settlement explains, is drift. A side is
 * judged until it is graceDays + matchDays old, while the settlements read
 * (mirror.js, recentFrom) reach matchDays further back: its other side, dated
 * up to a week before it by the other bank, is always among them. One older
 * and unmatched is left to the balances, where a side never imported still
 * shows as a difference.
 * @param {{balance: number, settlements: {date: string, amount: number}[]}} a
 * @param {{balance: number, settlements: {date: string, amount: number}[]}} b
 * @param {{today: string, graceDays: number, matchDays: number}} o
 * @returns {{agree: boolean, drift: number, pending: {side: 'a'|'b', date: string, amount: number}[], stale: {side: 'a'|'b', date: string}[]}}
 */
export function compare(a, b, { today, graceDays, matchDays }) {
  const [ofA, ofB] = [a, b].map((x) => x.settlements.filter((s) => s.date <= today));
  const matched = new Set(closest(ofA, ofB, (s, t) => {
    const apart = Math.abs(days(s.date, t.date));
    return s.amount === -t.amount && apart <= matchDays ? apart : null;
  }).flat());
  const unmatched = [['a', ofA], ['b', ofB]].flatMap(([side, list]) => list.filter((s) => !matched.has(s)).map((s) => ({ side, ...s })));
  const judged = unmatched.filter((u) => days(u.date, today) <= graceDays + matchDays);
  const pending = judged.filter((u) => days(u.date, today) <= graceDays);
  const stale = judged.filter((u) => days(u.date, today) > graceDays);
  const drift = a.balance + b.balance;
  const explained = pending.reduce((sum, u) => sum + u.amount, 0);
  return { agree: drift === explained, drift, pending, stale };
}

/** Days from one YYYY-MM-DD to another. */
export function days(from, to) {
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);
}

/**
 * @typedef {object} Share
 * @property {string} id the IOU account's leg of the split
 * @property {string} date
 * @property {number} amount in cents, as the payer's IOU account holds it
 * @property {string|null} category the name of the payer's category
 * @property {string} merchant
 * @property {string} notes the purchase's own notes
 */
