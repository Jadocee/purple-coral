// converge [--check]: holds both budgets to the model. It creates what a budget
// lacks: the IOU account, on budget, the Shared group and the categories
// config/static/household/categories.txt lists, and rules S, G and T. It puts
// back a rule of its own that someone changed, and the IOU account's name. It
// deletes nothing, and never touches a rule, account or category it did not
// make: anything in the way is reported for a person to settle, a rule of its
// own changed past recognising among it (model.js). --check reports the same
// and changes nothing, exiting non-zero on any difference.
//
// Before that, what a household starts with: a budget a partner has none of
// yet is made, as Actual's own interface makes a new file, once
// HOUSEHOLD_<X>_USER names their account in Actual and they have signed in.
// So is the joint budget, for HOUSEHOLD_JOINT_OWNER's partner and the other.
// scripts/household.sh hands each to its owner as the run ends, the job
// keeping its access: Actual's own routes cannot, as they count an owner as
// having access already (countUserAccess, app-admin.js at 26.12.0), so the
// job's access would go with the file. Each account
// HOUSEHOLD_<X>_ACCOUNTS or an Up map names, missing, is made on budget with
// nothing in it, for Up's feed to give its starting balance. With a joint
// budget, each partner's budget gains the group Joint and its category for
// what they move into the joint account, and the joint budget the income
// category Contributions.

import * as log from './log.js';
import { CONTRIBUTIONS, JOINT_GROUP, SHARED_GROUP, iouName, upAccountsVariable } from './config.js';
import { accountNamed, api, createBudget, openBudget, query, serverCall, sync } from './actual.js';
import { besideLedger, ledgerElsewhere } from './ledger.js';
import { IOU_ACCOUNT, KINDS, classify, desiredRules, differences, transferAccounts } from './model.js';

/**
 * @param {{partners: import('./config.js').Partner[]}} config
 * @param {string[]} categories the Shared group's categories
 * @param {{check: boolean}} options
 */
export async function converge(config, categories, { check }) {
  const absent = await ensureBudgets(config, check);
  const shared = {};
  for (const me of config.partners) {
    if (absent.has(me.budget)) continue;
    await openBudget(me.budget, me.e2ePassword);
    shared[me.key] = await convergeBudget(me, categories, check, config.joint);
    if (!check) await sync();
  }
  if (config.joint && !absent.has(config.joint.budget)) {
    await openBudget(config.joint.budget, config.joint.e2ePassword);
    await convergeJoint(config.joint, check);
    if (!check) await sync();
  }
  if (absent.size) return;
  // The mirror maps a share's category to the other budget's by name, so a
  // share in a category only one budget has arrives uncategorised, for its
  // owner to set.
  const [a, b] = config.partners;
  for (const [p, q] of [[a, b], [b, a]]) {
    const only = shared[p.key].filter((n) => !shared[q.key].includes(n));
    if (only.length) log.note(`${SHARED_GROUP} has ${only.join(', ')} in ${p.name}'s budget only: ${q.name}'s copies of those shares arrive uncategorised`);
  }
}

/**
 * Makes each budget the household names and the bot cannot open, for the
 * partner whose account HOUSEHOLD_<X>_USER names, once that account and any
 * it is to be shared with exist. The job owns it until scripts/household.sh
 * hands it over.
 * @returns {Promise<Set<string>>} the budgets still missing
 */
async function ensureBudgets(config, check) {
  const wanted = config.partners.map((p) => ({ name: p.budget, owner: p, shared: [] }));
  if (config.joint) {
    wanted.push({ name: config.joint.budget, owner: config.joint.owner,
      shared: config.partners.filter((p) => p !== config.joint.owner) });
  }
  const open = new Set((await api.getBudgets()).filter((f) => f.state === 'remote').map((f) => f.name));
  const absent = new Set();
  let users = null;
  for (const w of wanted.filter((x) => !open.has(x.name))) {
    absent.add(w.name);
    const forWhom = w.owner.user ? `${w.owner.name}, as ${w.owner.user}` : w.owner.name;
    if (check) {
      log.fail(`no budget named "${w.name}" is open to the job: make household makes it for ${forWhom}`);
      continue;
    }
    const need = [w.owner, ...w.shared];
    const unnamed = need.filter((p) => !p.user);
    if (unnamed.length) {
      log.fail(`no budget named "${w.name}" is open to the job, and ${unnamed.map((p) => `HOUSEHOLD_${p.key}_USER`).join(' and ')}`
        + ` ${unnamed.length === 1 ? 'is' : 'are'} empty, so it cannot be made for them: make it in Actual, or name`
        + ` ${unnamed.length === 1 ? 'that account' : 'those accounts'} (docs/06-household.md, section 3)`);
      continue;
    }
    users ??= await serverCall('/admin/users/');
    const ids = need.map((p) => users.find((u) => u.userName === p.user && u.enabled));
    const never = need.filter((p, i) => !ids[i]).map((p) => p.user);
    if (never.length) {
      log.fail(`the budget "${w.name}" waits until ${never.join(' and ')} ${never.length === 1 ? 'has' : 'have'} signed in to Actual once,`
        + ' which makes their account there: make household then makes it');
      continue;
    }
    await createBudget(w.name);
    absent.delete(w.name);
    log.set(`made the budget "${w.name}", which scripts/household.sh hands to ${w.owner.user}`
      + `${w.shared.length ? `, and opens to ${w.shared.map((p) => p.user).join(' and ')},` : ''} as the run ends`);
  }
  return absent;
}

/**
 * The accounts a budget's configuration names, made on budget with nothing in
 * them where missing. A closed one is not made again beside itself, nor one
 * Up's feed fills while it has filled another that no map names: that one may
 * be it, renamed, and the feed would bring every transaction in again.
 * @returns {Promise<object[]>} the budget's accounts afterwards
 */
async function ensureAccounts(where, p, check, made) {
  const accounts = await api.getAccounts();
  const fed = new Set(p.upMap.values());
  let left = [];
  if ([...fed].some((name) => !accountNamed(accounts, name))) {
    const filled = new Set((await query({ imported_id: { $like: 'up:%' } }, ['account'])).map((r) => r.account));
    left = accounts.filter((x) => !x.closed && filled.has(x.id) && !fed.has(x.name)).map((x) => x.name);
  }
  let created = 0;
  for (const name of new Set([...(p.accounts ?? []), ...fed])) {
    const account = accountNamed(accounts, name);
    if (account?.closed) {
      log.fail(`${where} has the account ${name} closed: reopen it in Actual, or correct .env`);
    } else if (!account && fed.has(name) && left.length) {
      log.fail(`${where} has no account named ${name}, and ${upAccountsVariable(p.key)} leaves out ${left.join(' and ')}, which Up's feed filled:`
        + ` correct that value, or the account's name in Actual. If they are two accounts, make ${name} in Actual, on budget`);
    } else if (!account && check) {
      log.fail(`${where} has no account named ${name}: make household makes it`);
    } else if (!account) {
      await api.createAccount({ name, offbudget: false }, 0);
      made(`created the account ${name}, on budget, empty`);
      created += 1;
    }
  }
  return created ? api.getAccounts() : accounts;
}

/**
 * The IOU account: on budget, so a transfer to it from a real account needs
 * no category and moves no money out of the budget, and a share the other
 * paid can carry one (docs/06-household.md, section 1). Where it goes by
 * another name it is given its own, and never replaced (ledger.js,
 * ledgerElsewhere).
 * @returns {Promise<object|null>} the account, or null while it cannot be used
 */
async function ensureIou(me, where, accounts, { check, made }) {
  const name = iouName(me);
  const named = accountNamed(accounts, name);
  const elsewhere = await ledgerElsewhere(accounts, named);
  if (named && elsewhere.length) {
    log.fail(besideLedger(me, elsewhere));
    return null;
  }
  if (elsewhere.length > 1) {
    log.fail(`${where} has no account ${name}, and ${elsewhere.map((x) => x.name).join(' and ')} each hold shares: give the one in use that name in Actual`);
    return null;
  }
  const iou = named ?? elsewhere[0];
  if (!iou && check) {
    log.fail(`${where} has no account ${name}: make household`);
    return null;
  }
  if (iou?.offbudget) {
    log.fail(`${where}: ${iou.name} is off budget, which the model cannot use: if it holds no share yet, rename it in Actual, close it, and make household makes a new one`);
    return null;
  }
  if (iou?.closed) {
    log.fail(`${where}: ${iou.name} is closed: reopen it in Actual`);
    return null;
  }
  if (iou?.name === name) return iou;
  if (check) {
    log.fail(`${where}: the IOU account is named ${iou.name}, not ${name}: make household renames it`);
    return iou;
  }
  if (iou) {
    await api.updateAccount(iou.id, { name });
    made(`renamed the account ${iou.name} to ${name}`);
  } else {
    await api.createAccount({ name, offbudget: false }, 0);
    made(`created the account ${name}, on budget`);
  }
  return accountNamed(await api.getAccounts(), name);
}

/** A category in a group, both made where missing. */
async function ensureCategory(where, groupName, name, { income, check, made }) {
  const groups = await api.getCategoryGroups();
  let group = groups.find((g) => (income ? g.is_income : g.name === groupName && !g.is_income));
  if (!group && (check || income)) {
    log.fail(`${where} has no ${income ? 'income group' : `category group ${groupName}`}: make household`);
    return;
  }
  if (!group) {
    await api.createCategoryGroup({ name: groupName });
    group = (await api.getCategoryGroups()).find((g) => g.name === groupName && !g.is_income);
    made(`created the category group ${groupName}`);
  }
  const all = await api.getCategories();
  if (all.some((c) => c.name === name && c.group_id === group.id)) return;
  if (check) log.fail(`${where}: ${group.name} lacks ${name}: make household`);
  else {
    await api.createCategory({ name, group_id: group.id, is_income: Boolean(income) });
    made(`created ${name} in ${group.name}`);
  }
}

/** The joint budget: its Up accounts and Contributions. */
async function convergeJoint(joint, check) {
  const where = `the joint budget, ${joint.budget},`;
  let changed = 0;
  const made = (what) => {
    changed += 1;
    log.set(`${where} ${what}`);
  };
  const failedBefore = log.failureCount();
  await ensureAccounts(where, joint, check, made);
  await ensureCategory(where, null, CONTRIBUTIONS, { income: true, check, made });
  if (changed === 0 && log.failureCount() === failedBefore) log.ok(`${where} holds its accounts and ${CONTRIBUTIONS}`);
}

/**
 * Converges the open budget, one partner's.
 * @returns {Promise<string[]>} the Shared group's category names afterwards
 */
async function convergeBudget(me, categories, check, joint) {
  const where = `${me.name}'s budget`;
  const failedBefore = log.failureCount();
  let changed = 0;
  const made = (what) => {
    changed += 1;
    log.set(`${where}: ${what}`);
  };

  const accounts = await ensureAccounts(where, me, check, made);
  if (joint) await ensureCategory(where, JOINT_GROUP, joint.category, { income: false, check, made });
  const iou = await ensureIou(me, where, accounts, { check, made });
  const accountIds = me.accounts.flatMap((name) => accountNamed(accounts, name)?.id ?? []);

  // The group and its categories. A listed category that lives in another
  // group is the household's choice to keep it personal, and stays there.
  let group = (await api.getCategoryGroups()).find((g) => g.name === SHARED_GROUP && !g.is_income);
  if (!group && check) {
    log.fail(`${where} has no category group ${SHARED_GROUP}: make household`);
  } else if (!group) {
    await api.createCategoryGroup({ name: SHARED_GROUP });
    group = (await api.getCategoryGroups()).find((g) => g.name === SHARED_GROUP && !g.is_income);
    made(`created the category group ${SHARED_GROUP}`);
  }
  if (group) {
    const all = await api.getCategories();
    const inGroup = new Set(all.filter((c) => c.group_id === group.id).map((c) => c.name));
    const missing = [];
    for (const name of categories.filter((n) => !inGroup.has(n))) {
      const elsewhere = all.find((c) => c.name === name);
      if (elsewhere) log.note(`${where}: ${name} is outside ${SHARED_GROUP}, so purchases in it are not shared; move it in Actual if they should be`);
      else missing.push(name);
    }
    if (missing.length && check) log.fail(`${where}: ${SHARED_GROUP} lacks ${missing.join(', ')}: make household`);
    else if (missing.length) {
      for (const name of missing) await api.createCategory({ name, group_id: group.id });
      made(`created ${missing.length} ${missing.length === 1 ? 'category' : 'categories'} in ${SHARED_GROUP}: ${missing.join(', ')}`);
    }
  }

  if (iou && group && accountIds.length === me.accounts.length) changed += await convergeRules(me, where, { iou, group, accountIds }, check);
  else log.note(`${where}: the rules were not checked, as what they name is missing`);

  if (changed === 0 && log.failureCount() === failedBefore) {
    log.ok(`${where}: ${iouName(me)}, the ${SHARED_GROUP} group and rules S, G and T are as the model has them`);
  }
  return group ? (await api.getCategories()).filter((c) => c.group_id === group.id).map((c) => c.name) : [];
}

async function convergeRules(me, where, { iou, group, accountIds }, check) {
  let changed = 0;
  const payees = await api.getPayees();
  const iouPayee = payees.find((p) => p.transfer_acct === iou.id);
  const want = desiredRules({
    groupId: group.id,
    accountIds,
    iouPayeeId: iouPayee.id,
    share: me.share,
    otherName: me.other.name,
    settleMatch: me.settleMatch,
  });
  const rules = await api.getRules();
  const found = classify(rules, transferAccounts(payees), iou.id);
  // A rule of its own that names an IOU account since deleted names a payee
  // gone with it, and still splits what it matches. Made again beside it, two
  // split rules would meet on one purchase.
  const live = new Set(payees.map((p) => p.id));
  for (const rule of rules.filter((r) => r.actions.some((a) => a.field === 'payee' && !live.has(a.value)))) {
    const kind = Object.keys(want).find((k) => differences(rule, want[k]).join() === IOU_ACCOUNT);
    if (kind) found[kind].push(rule);
  }

  // Another rule that splits into a transfer would fight S or G over the
  // same purchase, and two split rules on one transaction corrupt its lines.
  // Creating S or G beside one would make that certain, so neither is.
  for (const rule of found.stray) {
    log.fail(`${where}: rule ${rule.id} splits purchases into a transfer and is not one of the household's: two split rules on one purchase corrupt it (docs/06-household.md, section 7): delete it in Actual`);
  }
  // A rule that does what T does without being T: T changed past recognising,
  // or one of the household's own. Beside T it is named. With no T, T is not
  // made beside it, as S and G are not beside a stray, since the two would
  // both take every settlement.
  for (const rule of found.nearT) {
    const what = `${where}: rule ${rule.id} makes whole transactions transfers with ${iouName(me)}, and is not ${KINDS.T} as the model has it`;
    if (found.T.length) log.note(`${what}: if it is a copy of T that someone changed, delete it in Actual`);
    else log.fail(`${what}: if it is T, changed, delete it in Actual, and make household makes T again`);
  }
  for (const kind of ['S', 'G', 'T']) {
    const have = found[kind];
    if (found.stray.length && kind !== 'T') continue;
    if (kind === 'T' && !have.length && found.nearT.length) continue;
    if (have.length > 1) {
      log.fail(`${where}: ${have.length} rules each look like ${KINDS[kind]} (${have.map((r) => r.id).join(', ')}): delete all but one in Actual`);
    } else if (have.length === 0 && check) {
      log.fail(`${where} lacks ${KINDS[kind]}: make household`);
    } else if (have.length === 0) {
      await api.createRule(want[kind]);
      changed += 1;
      log.set(`${where}: created ${KINDS[kind]}`);
    } else {
      const differ = differences(have[0], want[kind]);
      if (!differ.length) continue;
      if (check) {
        log.fail(`${where}: ${KINDS[kind]} differs from the model in ${differ.join(', ')}: make household`);
      } else {
        await api.updateRule({ ...want[kind], id: have[0].id });
        changed += 1;
        log.set(`${where}: put back ${KINDS[kind]}, which differed in ${differ.join(', ')}`);
      }
    }
  }
  return changed;
}
