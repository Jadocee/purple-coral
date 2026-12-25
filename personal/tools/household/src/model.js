// The three rules each partner's budget carries (docs/06-household.md,
// section 1), how converge recognises its own among the household's, and how
// it says what differs.
//
//   S  post stage: a purchase in the Shared group, on one of my real
//      accounts, without #theirs -> split: my percentage stays in its
//      category, the rest becomes a transfer into the IOU account
//   G  post stage: #theirs on one of my real accounts -> split: 0% stays,
//      the whole amount goes to the IOU account, its category kept on line 1
//   T  default stage: the settlement text in the bank's description, on one
//      of my real accounts -> the whole transaction becomes a transfer with
//      the IOU account
//
// Each condition earns its place: the account test keeps the IOU account out,
// where a share entered there would be split into a transfer to itself
// (`transfer is false` would not: it never matches a new transaction). The
// #theirs test keeps S and G apart, as two split rules matching one purchase
// corrupt its lines (both run on 26.9.0, and again on 26.10.0).
//
// Actual's rules have no name or note to mark them, and their IDs differ in
// each budget and are lost with a re-created rule, so converge knows its own
// by what they do. A rule that splits into the IOU account and tests the
// Shared group is S. One that splits into it and tests #theirs is G. One
// whose only action makes the whole transaction a transfer with it, and that
// tests both the bank's description and the account, is T. Nothing else in
// a budget does those things unless someone copied one of these, and that is
// reported, never guessed at. So is a rule that makes whole transactions
// transfers with the IOU account and is not T as the model has it: T with a
// condition deleted or its stage moved, or a rule of the household's own.
// Taken for T, the household's own would be rewritten. Left unnamed, a T
// changed past recognising would go on working beside the T converge made
// again.

import { SHARED_GROUP, THEIRS_TAG } from './config.js';

export const KINDS = {
  S: 'the split rule (S)',
  G: `the ${THEIRS_TAG} rule (G)`,
  T: 'the settlement rule (T)',
};

/**
 * The rules a partner's budget should hold, with this budget's IDs.
 * @param {{groupId: string, accountIds: string[], iouPayeeId: string, share: number,
 *   otherName: string, settleMatch: string}} p
 * @returns {Record<'S'|'G'|'T', object>}
 */
export function desiredRules({ groupId, accountIds, iouPayeeId, share, otherName, settleMatch }) {
  const mine = { field: 'account', op: 'oneOf', value: [...accountIds] };
  const split = (percent) => [
    { op: 'set-split-amount', value: percent, options: { splitIndex: 1, method: 'fixed-percent' } },
    { op: 'set-split-amount', value: null, options: { splitIndex: 2, method: 'remainder' } },
    { op: 'set', field: 'payee', value: iouPayeeId, options: { splitIndex: 2 } },
    // set, not append-notes: appending to a line with no notes leaves a
    // leading space.
    { op: 'set', field: 'notes', value: `${otherName}'s share`, options: { splitIndex: 2 } },
  ];
  return {
    S: {
      stage: 'post',
      conditionsOp: 'and',
      conditions: [
        { field: 'category_group', op: 'is', value: groupId },
        mine,
        { field: 'notes', op: 'doesNotContain', value: THEIRS_TAG },
      ],
      actions: split(share),
    },
    G: {
      stage: 'post',
      conditionsOp: 'and',
      conditions: [mine, { field: 'notes', op: 'hasTags', value: THEIRS_TAG }],
      actions: split(0),
    },
    T: {
      stage: null,
      conditionsOp: 'and',
      conditions: [{ field: 'imported_payee', op: 'contains', value: settleMatch }, mine],
      actions: [{ op: 'set', field: 'payee', value: iouPayeeId }],
    },
  };
}

/** The account each transfer payee among a budget's payees transfers to, by the payee's ID. */
export const transferAccounts = (payees) => new Map(payees.filter((p) => p.transfer_acct).map((p) => [p.id, p.transfer_acct]));

/**
 * Sorts the budget's rules into the household's own and the ones that would
 * fight them.
 * @param {object[]} rules every rule in the budget
 * @param {Map<string, string>} transferAccount payee ID -> the account it transfers to
 * @param {string} iouId the IOU account's ID
 * @returns {{S: object[], G: object[], T: object[], stray: object[], nearT: object[]}}
 *   stray: a rule that splits into a transfer and is neither S nor G
 *   nearT: a rule that makes whole transactions transfers with the IOU account and is not T
 */
export function classify(rules, transferAccount, iouId) {
  const found = { S: [], G: [], T: [], stray: [], nearT: [] };
  for (const rule of rules) {
    const has = (field, op) => rule.conditions.some((c) => c.field === field && c.op === op);
    const splitsTo = rule.actions
      .filter((a) => a.op === 'set' && a.field === 'payee' && a.options?.splitIndex && transferAccount.has(a.value))
      .map((a) => transferAccount.get(a.value));
    if (splitsTo.length) {
      const theirs = rule.conditions.some((c) => c.field === 'notes' && c.op === 'hasTags' && String(c.value).toLowerCase() === THEIRS_TAG);
      if (rule.stage !== 'post' || splitsTo.some((id) => id !== iouId)) found.stray.push(rule);
      else if (theirs) found.G.push(rule);
      else if (has('category_group', 'is') && !has('notes', 'hasTags')) found.S.push(rule);
      else found.stray.push(rule);
      continue;
    }
    const toIou = rule.actions.some((a) => a.op === 'set' && a.field === 'payee' && !a.options?.splitIndex &&
      transferAccount.get(a.value) === iouId);
    if (!toIou) continue;
    if (rule.actions.length === 1 && (rule.stage ?? null) === null && has('imported_payee', 'contains') && has('account', 'oneOf')) {
      found.T.push(rule);
    } else {
      found.nearT.push(rule);
    }
  }
  return found;
}

// A rule as a map of comparable parts, so that two rules compare whatever the
// order of their conditions, of the values in a oneOf, and of the extra
// fields (a condition's type) Actual adds when it stores one.
function parts(rule) {
  const m = new Map([['stage', rule.stage ?? null], ['conditionsOp', rule.conditionsOp]]);
  const norm = (v) => JSON.stringify(Array.isArray(v) ? [...v].sort() : v ?? null);
  for (const c of rule.conditions) m.set(`if ${c.field} ${c.op}`, norm(c.value));
  for (const a of rule.actions) {
    const line = a.options?.splitIndex;
    if (a.op === 'set-split-amount') m.set(`split line ${line}`, norm([a.options?.method, a.value]));
    else m.set(`${a.op} ${a.field ?? ''}${line ? ` on line ${line}` : ''}`, norm(a.value));
  }
  return m;
}

/** What differs, in words, where a rule names another IOU account. */
export const IOU_ACCOUNT = 'the IOU account';

const LABELS = {
  stage: 'its stage',
  conditionsOp: 'all-or-any',
  'if account oneOf': 'the accounts',
  'if category_group is': `the ${SHARED_GROUP} group`,
  'if notes doesNotContain': `the ${THEIRS_TAG} test`,
  'if notes hasTags': `the ${THEIRS_TAG} test`,
  'if imported_payee contains': 'the settlement text',
  'split line 1': 'the percentage',
  'split line 2': 'the remainder',
  'set payee on line 2': IOU_ACCOUNT,
  'set payee': IOU_ACCOUNT,
  'set notes on line 2': "the share's note",
};

/**
 * What differs between a rule and the one the model wants, in words.
 * @param {object} have
 * @param {object} want
 * @returns {string[]} empty when they agree
 */
export function differences(have, want) {
  const a = parts(have);
  const b = parts(want);
  const keys = [...new Set([...a.keys(), ...b.keys()])];
  return keys.filter((k) => a.get(k) !== b.get(k)).map((k) => LABELS[k] ?? (b.has(k) ? `a missing "${k}"` : `an added "${k}"`));
}
