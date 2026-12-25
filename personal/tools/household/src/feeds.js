// feeds [--dry-run]: each fed partner's Up transactions, as up-fetch wrote
// them, imported into that partner's own budget (docs/06-household.md,
// section 11). The mirror runs this first while HOUSEHOLD_UP is true.
//
// Settled transactions alone, each once: a row whose Up ID the budget holds
// already, deleted or not, is never imported again. Actual's import would
// match it by that ID and keep its amount and date (reconcileTransactions
// at @actual-app/api 26.10.0), so a hold imported at one amount would keep
// it after settling at another, and a shared purchase's lines would no
// longer add up (P3), and it would fill in what the row lacks, as a split
// purchase's category, which Actual shows on its lines and never on the
// purchase, written again on every run.
//
// Each side of a transfer between two of the partner's fed accounts carries
// the other account's transfer payee: the first side imported makes the
// other, and the second is matched to it by Actual's own import, which
// gives it its ID. A side whose other came in before its own account was
// fed comes in as a row of its own, and the two are joined, as the
// interface's Make transfer joins them.
//
// A row typed by hand is matched by that import too, by amount within a
// week. So would be a split's line, and a row that a CSV statement imported
// by hand left without an ID. Each of those it could meet is given an
// import ID first, as the mirror gives the lines of shares (ledger.js).
//
// The joint accounts, such as 2Up, come in once, into the joint budget, from
// FEEDS/J (tools/up-fetch). There, money a partner moved in from an account of
// their own is that partner's contribution: an income row with their name as
// payee, in Contributions. In each partner's own budget, money they moved
// into a joint account their budget does not hold is spending, in the joint
// category, 2Up unless HOUSEHOLD_JOINT_CATEGORY says otherwise, so neither
// budget counts the joint account's money as its own. A joint purchase
// carries who made it in its notes, as Up names the customer.
//
// An account the feed fills from its cut-over date, holding nothing yet, is
// given a starting balance the day before, so that its balance agrees with
// Up's from the first import: Up's settled balance less what the feed holds
// since, when a file reaches back to that date. One that does not is left
// for a person to give one.
//
// A file is deleted once its transactions are in and synced, and kept,
// failing the run, while they are not. A file is a trust boundary, read here
// as strictly as up-fetch read Up. Every line printed is a count, a date or
// a name the household chose.

import fs from 'node:fs';
import path from 'node:path';
import * as log from './log.js';
import { CONTRIBUTIONS, JOINT_GROUP, upAccountsVariable } from './config.js';
import { accountNamed, api, openBudget, query, sync, writeTransactions } from './actual.js';
import { DAY_MS, addDays, localDay } from './day.js';
import { closest, lineStamps } from './ledger.js';
import { transferAccounts } from './model.js';
import { plural } from './words.js';

/**
 * One transaction as up-fetch writes it to a feed (tools/up-fetch/src/feed.rs).
 * @typedef {object} Transaction
 * @property {string} id
 * @property {'HELD'|'SETTLED'} status
 * @property {string} createdAt when it was made: the day it was paid
 * @property {string|null} settledAt
 * @property {number} amount cents, negative for money out
 * @property {string} description Up's cleaned name for the merchant or person
 * @property {string|null} rawText the merchant's own text
 * @property {string|null} by the customer who made it, whose card it was on a joint account
 * @property {string|null} message a payment's or transfer's message, its reference included
 * @property {{currencyCode: string, value: string}|null} foreign
 * @property {{description: string, amount: number}|null} cashback paid back instantly, in cents
 * @property {string|null} note the owner's own note, for Up High subscribers
 * @property {string|null} category Up's category ID
 * @property {string|null} transferAccount the other of the owner's accounts, for a transfer between them
 */

const FILE = /^up-\d{8}T\d{6}Z-[0-9a-f]{8}\.json$/;
// Actual's import matches a row to one a week either side of it
// (matchTransactions, @actual-app/api 26.12.0).
const MATCH_DAYS = 7;

const isString = (v) => typeof v === 'string';
const stringOrNull = (v) => v === null || typeof v === 'string';

function isTransaction(t) {
  return Boolean(t) && isString(t.id) && t.id !== '' && (t.status === 'SETTLED' || t.status === 'HELD')
    && isString(t.createdAt) && !Number.isNaN(Date.parse(t.createdAt)) && Number.isSafeInteger(t.amount)
    && isString(t.description) && stringOrNull(t.rawText) && stringOrNull(t.message) && stringOrNull(t.note)
    && stringOrNull(t.category) && stringOrNull(t.transferAccount) && (t.by === undefined || stringOrNull(t.by))
    && (t.foreign === null || (Boolean(t.foreign) && isString(t.foreign.currencyCode) && isString(t.foreign.value)))
    && (t.cashback === null || (Boolean(t.cashback) && isString(t.cashback.description) && Number.isSafeInteger(t.cashback.amount)));
}

/**
 * One feed file, checked.
 * @param {string} file
 * @param {string} key the partner's, A or B
 */
export function readFeed(file, key) {
  const name = path.basename(file);
  let feed;
  try {
    feed = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    throw new Error(`${name} cannot be read as a feed (${e.code || 'not JSON'})`);
  }
  const bad = (what) => new Error(`${name} is not a feed this job reads, at ${what}`);
  if (feed?.version !== 1) throw bad('version');
  if (feed.partner !== key) throw bad('partner');
  if (!Array.isArray(feed.accounts)) throw bad('accounts');
  if (!isString(feed.from)) throw bad('from');
  const ids = (v) => Array.isArray(v) && v.every((x) => isString(x) && x !== '');
  if (key === 'J') {
    if (!feed.partners || typeof feed.partners !== 'object' || !Object.values(feed.partners).every(ids)) throw bad('partners');
  } else {
    for (const field of ['joint', 'own']) if (feed[field] !== undefined && !ids(feed[field])) throw bad(field);
  }
  feed.accounts.forEach((a, i) => {
    if (!a || !isString(a.up) || !isString(a.upId) || !Number.isSafeInteger(a.settledBalance) || !Array.isArray(a.transactions)) {
      throw bad(`accounts[${i}]`);
    }
    a.transactions.forEach((t, j) => {
      if (!isTransaction(t)) throw bad(`accounts[${i}].transactions[${j}]`);
    });
  });
  return feed;
}

/**
 * The rows one Up transaction becomes: itself, and a cashback paid back
 * against it, which Up reports inside the purchase and pays in as money of
 * its own.
 * @param {Transaction} t
 * @param {{date: string, payee: string|null, tags: boolean, payeeName?: string|null,
 *   category?: string|null, by?: boolean}} options
 *   payee: the transfer payee of the partner's other fed account, for a transfer between them.
 *   payeeName: the payee to name instead of Up's, a partner's for a contribution.
 *   category: the category it lands in, the joint category or Contributions.
 *   by: whether its notes say who made it, as on a joint account.
 */
export function rowsOf(t, { date, payee, tags, payeeName = null, category = null, by = false }) {
  const foreign = t.foreign ? `${t.foreign.currencyCode} ${t.foreign.value.replace(/^-/, '')}` : null;
  const notes = [t.note, t.message, foreign, by && t.by ? `by ${t.by}` : null,
    tags && t.category ? `#up-${t.category}` : null].filter(Boolean).join(' · ');
  const row = {
    date,
    amount: t.amount,
    imported_id: `up:${t.id}`,
    // Rule T looks here for the settlement reference, which Up keeps in a
    // payment's or a transfer's message.
    imported_payee: [t.rawText || t.description, t.message].filter(Boolean).join(' '),
    cleared: true,
  };
  if (payee) row.payee = payee;
  else row.payee_name = payeeName || t.description || t.rawText || 'Up';
  if (category && !payee) row.category = category;
  if (notes) row.notes = notes;
  const rows = [row];
  if (t.cashback) {
    rows.push({
      date,
      amount: t.cashback.amount,
      imported_id: `up:${t.id}:cashback`,
      payee_name: t.cashback.description || 'Up cashback',
      imported_payee: t.cashback.description,
      cleared: true,
    });
  }
  return rows;
}

/**
 * The rows that hold an ID of Up's, the deleted ones too, and split
 * purchases, which the query leaves out unless asked for all. Not those of a
 * deleted account: one deleted to start again is filled again.
 * @param {object[]} accounts the open budget's
 * @returns {Promise<object[]>}
 */
async function upRows(accounts) {
  const { data } = await api.aqlQuery(api.q('transactions').filter({ imported_id: { $like: 'up:%' } })
    .select(['id', 'account', 'date', 'imported_id', 'payee', 'transfer_id', 'is_parent', 'parent_id', 'tombstone'])
    .options({ splits: 'all' }).withDead());
  const there = new Set(accounts.map((x) => x.id));
  return data.filter((t) => there.has(t.account));
}

/**
 * The settled transactions of each Up account the map names, from the
 * cut-over on, by its name in Up.
 * @param {object} p
 * @param {object[]} feeds oldest first: the newest file's copy of a transaction wins
 * @returns {{settled: Map<string, {upId: string|null, transactions: Map<string, Transaction>}>, dropped: Set<string>}}
 *   dropped: the Up accounts the files hold and the map no longer names
 */
function gather(p, feeds) {
  const settled = new Map([...p.up.accounts.keys()].map((upName) => [upName, { upId: null, transactions: new Map() }]));
  const dropped = new Set();
  for (const a of feeds.flatMap((feed) => feed.accounts)) {
    const from = settled.get(a.up);
    if (!from) {
      dropped.add(a.up);
      continue;
    }
    from.upId = a.upId;
    for (const t of a.transactions) {
      if (t.status === 'SETTLED' && localDay(t.createdAt) >= p.up.since) from.transactions.set(t.id, t);
    }
  }
  return { settled, dropped };
}

/**
 * The account each Up account fills, by its name in Up. An Up transaction is
 * in one account. Where the one the map names holds none and another holds
 * this Up account's, that one was renamed, or the map corrected to a name
 * that is not its own, and an import would bring them all in a second time.
 * @param {object} p
 * @param {object[]} accounts the open budget's
 * @param {object[]} stored its rows of Up's (upRows)
 * @param {Map<string, {upId: string|null, transactions: Map<string, Transaction>}>} settled
 * @returns {Map<string, object>}
 * @throws naming the first account that cannot be filled
 */
function fedAccounts(p, accounts, stored, settled) {
  const variable = upAccountsVariable(p.key);
  const rowOf = new Map(stored.map((r) => [r.imported_id, r]));
  const filled = new Set(stored.map((r) => r.account));
  const fed = new Map();
  for (const [upName, actualName] of p.up.accounts) {
    const account = accountNamed(accounts, actualName);
    if (!account || !filled.has(account.id)) {
      const { upId, transactions } = settled.get(upName);
      const opening = rowOf.get(`up:opening:${upId}`);
      const row = [...transactions.keys()].map((id) => rowOf.get(`up:${id}`)).find(Boolean)
        ?? (opening?.date === addDays(p.up.since, -1) ? opening : undefined);
      const holder = accounts.find((x) => x.id === row?.account);
      if (holder) throw new Error(`Up's ${upName} is already in the account ${holder.name}, not ${actualName}: correct ${variable}, or the account's name in Actual (docs/06-household.md, section 11)`);
    }
    if (!account) throw new Error(`the budget "${p.budget}" has no account ${actualName} for Up's ${upName} (${variable}): make household makes it`);
    if (account.closed) throw new Error(`the budget "${p.budget}" has the account ${actualName}, for Up's ${upName}, closed: reopen it in Actual, or correct ${variable}`);
    fed.set(upName, account);
  }
  return fed;
}

/**
 * The other side of each transfer between two of the accounts, by the ID of
 * either. Up gives each side an ID of its own and names the other's account
 * alone, so they are paired by amount and time, the closest first.
 * @param {Map<string, {upId: string|null, transactions: Map<string, Transaction>}>} settled
 * @returns {Map<string, string>}
 */
function otherSides(settled) {
  const sides = [...settled.values()].flatMap(({ upId, transactions }) => [...transactions.values()]
    .filter((t) => t.transferAccount).map((t) => ({ ...t, upId, at: Date.parse(t.createdAt) })));
  const pairs = closest(sides.filter((t) => t.amount < 0), sides.filter((t) => t.amount > 0), (out, into) => {
    const apart = Math.abs(out.at - into.at);
    return out.transferAccount === into.upId && into.transferAccount === out.upId && out.amount === -into.amount && apart <= DAY_MS ? apart : null;
  });
  return new Map(pairs.flatMap(([out, into]) => [[out.id, into.id], [into.id, out.id]]));
}

/** A row that can be one side of a transfer still to be made. */
const joinable = (row) => Boolean(row) && !row.tombstone && !row.transfer_id && !row.is_parent && !row.parent_id;

/**
 * Makes one transfer of each two sides, as the interface's Make transfer
 * does. A side that was split, deleted or made a transfer is left as it is,
 * and so is the other.
 * @param {[string, string][]} sides the import IDs of the two
 * @param {object[]} accounts the open budget's
 * @param {Map<string, string>} transferPayee each account's, by its ID
 * @returns {Promise<number>} how many it made
 */
async function joinSides(sides, accounts, transferPayee) {
  if (!sides.length) return 0;
  const rowOf = new Map((await upRows(accounts)).map((r) => [r.imported_id, r]));
  const offBudget = new Map(accounts.map((x) => [x.id, x.offbudget]));
  const pairs = sides.map((ids) => ids.map((id) => rowOf.get(id))).filter(([x, y]) => joinable(x) && joinable(y) && x.account !== y.account);
  await writeTransactions({ runTransfers: false, updated: pairs.flatMap(([x, y]) => [[x, y], [y, x]].map(([row, other]) => ({
    id: row.id,
    payee: transferPayee.get(other.account),
    transfer_id: other.id,
    // Money moved between two accounts on the same side of the budget is
    // spent on nothing, so Actual gives it no category.
    ...(offBudget.get(row.account) === offBudget.get(other.account) ? { category: null } : {}),
  }))) });
  return pairs.length;
}

/**
 * The unstamped lines of an account's splits that an import of rows dated
 * from `first` on could match, each with its import ID (ledger.js,
 * lineStamps): a split made by hand, or one rule S made since the mirror
 * last stamped them, or with the mirror off.
 * @param {string} accountId
 * @param {string} first the earliest row's date
 */
async function looseLines(accountId, first) {
  const loose = await query({ account: accountId, parent_id: { $ne: null }, imported_id: null, date: { $gte: addDays(first, -MATCH_DAYS) } }, ['parent_id']);
  const ids = [...new Set(loose.map((l) => l.parent_id))];
  if (!ids.length) return [];
  const parents = await query({ id: { $oneof: ids } }, ['id', 'imported_id']);
  const lines = await query({ parent_id: { $oneof: ids } }, ['id', 'parent_id', 'sort_order', 'imported_id']);
  return parents.flatMap((parent) => lineStamps(parent, lines.filter((l) => l.parent_id === parent.id)));
}

/**
 * The rows of a statement imported by hand that an import of rows dated from
 * `first` on could match, each with an import ID of its own. They are from
 * before the cut-over, where nothing of Up's is imported, so none is a
 * purchase the feed brings. One typed by hand has no imported payee, and is
 * left for the import to match.
 * @param {string} accountId
 * @param {string} first the earliest row's date
 * @param {string} since the cut-over
 */
async function statementRows(accountId, first, since) {
  const from = addDays(first, -MATCH_DAYS);
  if (from >= since) return [];
  const rows = await query({ account: accountId, imported_id: null, imported_payee: { $ne: null }, date: [{ $gte: from }, { $lt: since }] }, ['id'], 'none');
  return rows.map((r) => ({ id: r.id, imported_id: `statement:${r.id}` }));
}

/**
 * Imports every fed partner's waiting files. One partner's failure is
 * reported and the other's import goes on.
 * @param {{feedsDir: string, upTags: boolean, partners: import('./config.js').Partner[]}} config
 * @param {{dryRun: boolean}} options
 */
export async function importFeeds(config, { dryRun }) {
  for (const p of config.partners) {
    if (!p.up) continue;
    try {
      await importPartner(config, p, { dryRun });
    } catch (e) {
      log.fail(`${p.name}'s Up feed: ${e?.message || e}`);
    }
  }
  if (config.joint?.up) {
    try {
      await importPartner(config, config.joint, { dryRun });
    } catch (e) {
      log.fail(`The joint accounts' Up feed: ${e?.message || e}`);
    }
  }
}

/**
 * How a transaction lands in this budget beyond Up's own fields: a
 * contribution into the joint budget, or one into a joint account from a
 * partner's own.
 */
function landing(config, p, feeds, categories) {
  const jointKey = p.key === 'J';
  const owners = new Map();
  const jointIds = new Set();
  for (const feed of feeds) {
    if (jointKey) {
      for (const [key, list] of Object.entries(feed.partners)) for (const id of list) owners.set(id, key);
    } else {
      for (const id of feed.joint ?? []) jointIds.add(id);
    }
  }
  const byKey = new Map(config.partners.map((x) => [x.key, x]));
  const contributions = categories.find((c) => c.name === CONTRIBUTIONS && c.is_income);
  const jointCategory = config.joint ? categories.find((c) => c.name === config.joint.category && c.group === JOINT_GROUP) : null;
  const missing = new Set();
  return {
    missing,
    of(t, fedHere) {
      if (!t.transferAccount || fedHere) return { by: jointKey };
      if (jointKey && owners.has(t.transferAccount)) {
        const who = byKey.get(owners.get(t.transferAccount));
        if (!contributions) missing.add(CONTRIBUTIONS);
        return { payeeName: who.name, category: contributions?.id ?? null };
      }
      if (!jointKey && config.joint && jointIds.has(t.transferAccount)) {
        if (!jointCategory) missing.add(`${JOINT_GROUP}'s ${config.joint.category}`);
        return { category: jointCategory?.id ?? null };
      }
      return { by: jointKey };
    },
  };
}

async function importPartner(config, p, { dryRun }) {
  const dir = path.join(config.feedsDir, p.key);
  let names = [];
  try {
    names = fs.readdirSync(dir).filter((f) => FILE.test(f)).sort();
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
  }
  if (!names.length) {
    log.ok(`${p.name}'s Up feed: nothing new to import`);
    return;
  }
  const feeds = names.map((n) => readFeed(path.join(dir, n), p.key));
  const { settled, dropped } = gather(p, feeds);

  await openBudget(p.budget, p.e2ePassword);
  const accounts = await api.getAccounts();
  const stored = await upRows(accounts);
  const fed = fedAccounts(p, accounts, stored, settled);
  const rowOf = new Map(stored.map((r) => [r.imported_id, r]));
  const goesTo = transferAccounts(await api.getPayees());
  const transferPayee = new Map([...goesTo].map(([payee, account]) => [account, payee]));
  const byUpId = new Map([...settled].map(([upName, { upId }]) => [upId, fed.get(upName)]));
  const groups = await api.getCategoryGroups();
  const categories = (await api.getCategories()).map((c) => ({ ...c, group: groups.find((g) => g.id === c.group_id)?.name }));
  const land = landing(config, p, feeds, categories);

  // Given the other account's transfer payee, a side has Actual make the
  // other. One whose other is here already, and is no transfer with this
  // account, goes without, and is joined to it once it is in.
  const others = otherSides(settled);
  const apart = [];
  const rows = new Map();
  for (const [upName, { transactions }] of settled) {
    const account = fed.get(upName);
    rows.set(account.id, [...transactions.values()].flatMap((t) => {
      const other = t.transferAccount ? byUpId.get(t.transferAccount) : null;
      const side = rowOf.has(`up:${t.id}`) ? undefined : rowOf.get(`up:${others.get(t.id)}`);
      const alone = Boolean(side) && !(side.transfer_id && goesTo.get(side.payee) === account.id);
      if (alone) apart.push([`up:${t.id}`, side.imported_id]);
      const payee = other && other.id !== account.id && !alone ? transferPayee.get(other.id) ?? null : null;
      return rowsOf(t, { date: localDay(t.createdAt), payee, tags: config.upTags, ...land.of(t, Boolean(other)) });
    }));
  }
  if (dropped.size) {
    log.note(`${p.name}'s Up feed holds ${[...dropped].join(', ')}, no longer in ${upAccountsVariable(p.key)}: left out`);
  }
  if (land.missing.size) {
    log.note(`${p.budget} has no ${[...land.missing].join(' or ')} category, so what lands there comes in uncategorised: make household`);
  }

  // A starting balance for an account that holds nothing yet, when a file
  // reaches back to the cut-over: Up's settled balance less what the feed
  // brings since, the day before it.
  const covering = feeds.some((f) => f.from === p.up.since);
  const newest = new Map(feeds[feeds.length - 1].accounts.map((a) => [a.up, a]));
  const startingCategory = categories.find((c) => c.name === 'Starting Balances' && c.is_income);
  const openings = new Map();
  for (const [upName, account] of fed) {
    const { data } = await api.aqlQuery(api.q('transactions').filter({ account: account.id })
      .select(['id']).options({ splits: 'all' }).withDead());
    if (data.length || !newest.has(upName)) continue;
    if (!covering) {
      log.note(`${p.name}'s ${account.name} holds nothing yet, and no file reaches back to ${p.up.since}: give it its starting balance in Actual`);
      continue;
    }
    const brought = rows.get(account.id).reduce((sum, row) => sum + row.amount, 0);
    const amount = newest.get(upName).settledBalance - brought;
    if (!amount) continue;
    const row = { date: addDays(p.up.since, -1), amount, imported_id: `up:opening:${newest.get(upName).upId}`,
      payee_name: 'Starting Balance', cleared: true };
    if (startingCategory) row.category = startingCategory.id;
    openings.set(account.id, row);
  }

  // In the order HOUSEHOLD_<X>_UP_ACCOUNTS lists them, so that a transfer's
  // two sides always meet the same way round. A dry run makes no transfer, so
  // it counts as added a second side the run would match.
  for (const account of fed.values()) {
    const list = rows.get(account.id).filter((row) => !rowOf.has(row.imported_id));
    const opening = openings.get(account.id);
    if (opening) {
      list.unshift(opening);
      if (dryRun) log.note(`${p.name}'s ${account.name}: would give it a starting balance on ${opening.date}`);
      else log.set(`${p.name}'s ${account.name}: a starting balance on ${opening.date}, as Up's balance less what the feed brings since`);
    }
    if (!list.length) {
      log.ok(`${p.name}'s ${account.name}: nothing new from Up`);
      continue;
    }
    const first = list.reduce((min, row) => (row.date < min ? row.date : min), list[0].date);
    const loose = { 'split line': await looseLines(account.id, first), 'statement row': await statementRows(account.id, first, p.up.since) };
    const stamps = Object.values(loose).flat();
    if (stamps.length) {
      const what = Object.entries(loose).filter(([, some]) => some.length).map(([word, some]) => plural(some.length, word)).join(' and ');
      const given = `${what} an import ID, so that no row of Up's merges into ${stamps.length === 1 ? 'it' : 'them'}`;
      if (dryRun) {
        log.note(`${p.name}'s ${account.name}: would give ${given}`);
      } else {
        await writeTransactions({ updated: stamps });
        log.set(`${p.name}'s ${account.name}: gave ${given}`);
      }
    }
    const r = await api.importTransactions(account.id, list, {
      defaultCleared: true,
      reimportDeleted: false,
      dryRun,
      payeeNameNormalization: 'original',
    });
    if (r.errors?.length) throw new Error(`Actual refused ${plural(r.errors.length, 'transaction')} for ${account.name}`);
    // By Up's rows: r.added counts a split's lines as rows of their own.
    // Matched to a reconciled row, one is left out, and tried again. One a
    // dry run matches to a row the run stamps first is one the run adds.
    const stamped = new Set(dryRun ? stamps.map((s) => s.id) : []);
    const met = r.updatedPreview.filter((x) => !stamped.has(x.existing?.id));
    const matched = met.filter((x) => x.existing).length;
    const added = list.length - met.length;
    if (dryRun) log.note(`${p.name}'s ${account.name}: would add ${added}, and match ${matched} to rows already there`);
    else if (added + matched) log.set(`${p.name}'s ${account.name}: ${plural(added, 'transaction')} added from Up, ${matched} matched to rows already there`);
    else log.ok(`${p.name}'s ${account.name}: nothing new from Up`);
  }
  const joined = dryRun ? apart.filter(([, here]) => joinable(rowOf.get(here))).length : await joinSides(apart, accounts, transferPayee);
  if (joined) (dryRun ? log.note : log.set)(`${p.name}'s Up feed: ${dryRun ? 'would join' : 'joined'} ${plural(joined, 'transfer')} to the side of each that was here before`);
  if (dryRun) return;
  await sync();

  // The newest file's balances, without the holds that are not yet in.
  const differ = [];
  for (const a of feeds[feeds.length - 1].accounts) {
    const account = fed.get(a.up);
    if (account && (await api.getAccountBalance(account.id)) !== a.settledBalance) differ.push(account.name);
  }
  if (differ.length) {
    log.note(`${p.name}'s ${differ.join(', ')}: the balance in Actual differs from Up's without its holds, so a transaction is`
      + ` missing, doubled, or from before HOUSEHOLD_${p.key === 'J' ? 'JOINT' : p.key}_UP_SINCE and never entered (docs/06-household.md, section 11)`);
  } else {
    log.ok(`${p.name}'s fed accounts hold Up's balances, without its holds`);
  }
  for (const n of names) {
    try {
      fs.unlinkSync(path.join(dir, n));
    } catch (e) {
      if (e.code !== 'ENOENT') throw e;
    }
  }
}
