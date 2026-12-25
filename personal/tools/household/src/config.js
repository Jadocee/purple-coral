// The job's configuration, from the environment Compose gives it out of .env
// (stacks/budget.yaml). Every value is checked before anything connects, and
// every problem is named at once, so one look at .env fixes them all.

import fs from 'node:fs';
import path from 'node:path';
import { centsOf, weekdayNamed } from './rentbook.js';

/** The category group whose purchases are split between the two. */
export const SHARED_GROUP = 'Shared';
/** The tag that makes a purchase wholly the partner's. Lower case: rules match tags in any case. */
export const THEIRS_TAG = '#theirs';
/** The group in each partner's budget that holds what they move into the joint account. */
export const JOINT_GROUP = 'Joint';
/** The joint budget's income category, for what each partner moves in. */
export const CONTRIBUTIONS = 'Contributions';
/** The Actual account name the household job signs in as, which household.sh makes. */
export const BOT_USER = 'actual-bot';

/** The variable that says what a partner's Up feed fills, or the joint budget's, by its key. */
export const upAccountsVariable = (key) => `HOUSEHOLD_${key === 'J' ? 'JOINT' : key}_UP_ACCOUNTS`;

/** A configuration that cannot work, which main.js prints before it exits 2. */
export class ConfigError extends Error {}

// A real day as YYYY-MM-DD: Date.parse takes 2026-02-30 as 2 March.
const isDate = (s) => /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(s)) && new Date(s).toISOString().startsWith(s);

/**
 * Today in the job's time zone (TZ, from .env), as Actual writes dates.
 * @returns {string} YYYY-MM-DD
 */
export function today() {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

// What each command needs. Every command opens both budgets by name with the
// bot's token. Converge also builds the rules, which name the accounts, the
// split and the settlement text. The mirror needs the day it starts from,
// and splits what the rules left whole on those accounts by that split.
// feeds imports what up-fetch wrote, and the mirror, the rent book and the
// bills do too first while HOUSEHOLD_UP is true. The rent book needs its
// statement.
const NEEDS = {
  converge: ['SPLIT', 'ACCOUNTS', 'SETTLE_MATCH', 'MAP'],
  mirror: ['SINCE', 'SPLIT', 'ACCOUNTS'],
  feeds: ['UP'],
  balance: [],
  rent: ['RENT'],
  bills: ['BILLS'],
};

/** How many days apart the usual rent payment may come. */
export const RENT_EVERY = [7, 14, 21, 28];

/**
 * A partner's Up accounts, as HOUSEHOLD_<X>_UP_ACCOUNTS writes them: `Up
 * name=Actual name`, comma-separated, each Up account by the name its owner
 * gave it in the Up app.
 * @param {string} raw
 * @param {string} name the variable, for the problems it names
 * @param {string[]} problems
 * @returns {Map<string, string>} Up name to Actual name
 */
export function parseUpAccounts(raw, name, problems) {
  const accounts = new Map();
  if (!raw) return accounts;
  for (const pair of raw.split(',')) {
    const parts = pair.split('=').map((s) => s.trim());
    if (parts.length !== 2 || !parts[0] || !parts[1]) {
      problems.push(`${name} has "${pair.trim()}", not "Up name=Actual name"`);
      continue;
    }
    if (accounts.has(parts[0])) problems.push(`${name} names the Up account ${parts[0]} twice`);
    accounts.set(parts[0], parts[1]);
  }
  const into = [...accounts.values()];
  if (new Set(into).size !== into.length) problems.push(`${name} feeds two Up accounts into one Actual account`);
  return accounts;
}

/**
 * Reads and checks the configuration a command needs.
 * @param {'converge'|'mirror'|'feeds'|'balance'|'rent'|'bills'} command
 * @param {NodeJS.ProcessEnv} env
 * @returns {{serverURL: string, dataDir: string, configDir: string, feedsDir: string, token: string,
 *   since: string|null, up: boolean, upTags: boolean, debug: boolean, partners: Array<Partner>,
 *   rent: Rent|null, bills: Bills|null}}
 * @throws {ConfigError} naming every missing or malformed value
 */
export function readConfig(command, env = process.env) {
  const problems = [];
  const needs = [...NEEDS[command]];
  const get = (name) => (env[name] ?? '').trim();
  const need = (name) => {
    const value = get(name);
    if (!value) problems.push(`${name} is empty`);
    return value;
  };

  const serverURL = need('ACTUAL_SERVER_URL');
  if (serverURL && !/^https?:\/\/[^\s/]+/.test(serverURL)) problems.push(`ACTUAL_SERVER_URL=${serverURL} is not an http(s) URL`);
  const token = need('HOUSEHOLD_TOKEN');
  if (/\s/.test(token)) problems.push('HOUSEHOLD_TOKEN holds a space: copy the token alone');

  const up = get('HOUSEHOLD_UP') || 'false';
  if (!['true', 'false'].includes(up)) problems.push(`HOUSEHOLD_UP=${up} is not true or false`);
  if (['mirror', 'rent', 'bills'].includes(command) && up === 'true') needs.push('UP');
  const upTags = get('HOUSEHOLD_UP_TAGS') || 'true';
  if (!['true', 'false'].includes(upTags)) problems.push(`HOUSEHOLD_UP_TAGS=${upTags} is not true or false`);

  let since = null;
  if (needs.includes('SINCE')) {
    since = need('HOUSEHOLD_SINCE');
    if (since && !isDate(since)) problems.push(`HOUSEHOLD_SINCE=${since} is not a date as YYYY-MM-DD`);
  }

  let split = null;
  if (needs.includes('SPLIT')) {
    const raw = need('HOUSEHOLD_SPLIT');
    split = Number(raw);
    if (raw && !(/^\d{1,2}$/.test(raw) && split >= 1 && split <= 99)) {
      problems.push(`HOUSEHOLD_SPLIT=${raw} is not a whole percentage from 1 to 99`);
    }
  }

  const partners = ['A', 'B'].map((key) => {
    const p = { key, name: need(`HOUSEHOLD_${key}_NAME`), budget: need(`HOUSEHOLD_${key}_BUDGET`) };
    p.e2ePassword = env[`HOUSEHOLD_${key}_E2E_PASSWORD`] || undefined;
    // Their own account in Actual, the name they sign in with: optional,
    // and what the job makes their budget for when they have none yet.
    p.user = get(`HOUSEHOLD_${key}_USER`) || null;
    if (p.user && /\s/.test(p.user)) problems.push(`HOUSEHOLD_${key}_USER holds a space`);
    // The Actual accounts Up feeds, which converge makes where they are missing.
    p.upMap = needs.includes('MAP')
      ? parseUpAccounts(get(`HOUSEHOLD_${key}_UP_ACCOUNTS`), `HOUSEHOLD_${key}_UP_ACCOUNTS`, problems)
      : new Map();
    if (p.name.length > 40) problems.push(`HOUSEHOLD_${key}_NAME is longer than 40 characters`);
    if (needs.includes('ACCOUNTS')) {
      const raw = need(`HOUSEHOLD_${key}_ACCOUNTS`);
      p.accounts = raw ? raw.split(',').map((s) => s.trim()) : [];
      if (p.accounts.some((s) => !s)) problems.push(`HOUSEHOLD_${key}_ACCOUNTS has an empty name between commas`);
      if (new Set(p.accounts).size !== p.accounts.length) problems.push(`HOUSEHOLD_${key}_ACCOUNTS names an account twice`);
    }
    if (needs.includes('SETTLE_MATCH')) {
      p.settleMatch = need(`HOUSEHOLD_${key}_SETTLE_MATCH`);
      // Matched anywhere in the bank's description, in any case: two letters
      // would turn ordinary purchases into settlements.
      if (p.settleMatch && p.settleMatch.length < 4) problems.push(`HOUSEHOLD_${key}_SETTLE_MATCH is shorter than 4 characters, which would match ordinary purchases`);
    }
    // A partner with no Up accounts is not fed. One with them starts at a
    // cut-over date, so the feed never meets the statements imported before.
    p.up = null;
    if (needs.includes('UP')) {
      const accounts = parseUpAccounts(get(`HOUSEHOLD_${key}_UP_ACCOUNTS`), `HOUSEHOLD_${key}_UP_ACCOUNTS`, problems);
      if (accounts.size) {
        const upSince = get(`HOUSEHOLD_${key}_UP_SINCE`);
        if (!upSince) problems.push(`HOUSEHOLD_${key}_UP_SINCE is empty, and HOUSEHOLD_${key}_UP_ACCOUNTS is set`);
        else if (!isDate(upSince)) problems.push(`HOUSEHOLD_${key}_UP_SINCE=${upSince} is not a date as YYYY-MM-DD`);
        p.up = { accounts, since: upSince };
      }
    }
    return p;
  });
  const [a, b] = partners;
  a.share = split;
  b.share = split === null ? null : 100 - split;
  a.other = b;
  b.other = a;
  if (a.name && b.name && a.name.toLowerCase() === b.name.toLowerCase()) problems.push('HOUSEHOLD_A_NAME and HOUSEHOLD_B_NAME are the same name');
  if (a.budget && a.budget === b.budget) problems.push('HOUSEHOLD_A_BUDGET and HOUSEHOLD_B_BUDGET name the same budget');
  for (const p of partners) {
    if (p.accounts?.includes(iouName(p))) problems.push(`HOUSEHOLD_${p.key}_ACCOUNTS lists ${iouName(p)}, the IOU account itself: shares would be split into it again`);
    if (p.up && [...p.up.accounts.values()].includes(iouName(p))) problems.push(`HOUSEHOLD_${p.key}_UP_ACCOUNTS feeds into ${iouName(p)}, the IOU account itself`);
  }
  // The joint budget, where a joint account in Up such as 2Up is fed once
  // for both of them, owned by one partner and open to the other and the job.
  let joint = null;
  const jointBudget = get('HOUSEHOLD_JOINT_BUDGET');
  if (jointBudget) {
    const ownerKey = get('HOUSEHOLD_JOINT_OWNER') || 'A';
    if (!['A', 'B'].includes(ownerKey)) problems.push(`HOUSEHOLD_JOINT_OWNER=${ownerKey} is not A or B`);
    const category = get('HOUSEHOLD_JOINT_CATEGORY') || '2Up';
    joint = {
      key: 'J',
      name: 'the joint budget',
      budget: jointBudget,
      e2ePassword: env.HOUSEHOLD_JOINT_E2E_PASSWORD || undefined,
      owner: ownerKey === 'B' ? b : a,
      category,
      up: null,
      upMap: needs.includes('MAP') || needs.includes('UP')
        ? parseUpAccounts(get('HOUSEHOLD_JOINT_UP_ACCOUNTS'), 'HOUSEHOLD_JOINT_UP_ACCOUNTS', problems)
        : new Map(),
    };
    if ([a.budget, b.budget].includes(jointBudget)) problems.push('HOUSEHOLD_JOINT_BUDGET names a partner\'s own budget');
    if (needs.includes('UP') && joint.upMap.size) {
      const upSince = get('HOUSEHOLD_JOINT_UP_SINCE');
      if (!upSince) problems.push('HOUSEHOLD_JOINT_UP_SINCE is empty, and HOUSEHOLD_JOINT_UP_ACCOUNTS is set');
      else if (!isDate(upSince)) problems.push(`HOUSEHOLD_JOINT_UP_SINCE=${upSince} is not a date as YYYY-MM-DD`);
      joint.up = { accounts: joint.upMap, since: upSince };
    }
  }
  const rent = needs.includes('RENT') ? readRent(get, need, problems, { A: a, B: b, JOINT: joint }) : null;
  const bills = needs.includes('BILLS') ? readBills(get, problems, { A: a, B: b, JOINT: joint }) : null;
  if (needs.includes('UP') && !partners.some((p) => p.up) && !joint?.up) {
    problems.push('HOUSEHOLD_A_UP_ACCOUNTS, HOUSEHOLD_B_UP_ACCOUNTS and HOUSEHOLD_JOINT_UP_ACCOUNTS are all empty, so there is no Up feed to import');
  }

  if (problems.length) throw new ConfigError(problems.join('\n'));
  const dataDir = get('HOUSEHOLD_DATA_DIR') || '/data';
  return {
    serverURL,
    token,
    since,
    up: up === 'true',
    upTags: upTags === 'true',
    dataDir,
    configDir: get('HOUSEHOLD_CONFIG_DIR') || '/config',
    feedsDir: path.join(dataDir, 'feeds'),
    debug: get('HOUSEHOLD_DEBUG') === '1',
    partners,
    joint,
    rent,
    bills,
  };
}

/**
 * The rent book's settings (docs/06-household.md, section 13): the budget
 * rent is paid from, the reference on every payment, the last statement and
 * the rhythm of payments. A non-rent account beside it has a reference, a
 * balance on the same statement and a weekly charge of its own.
 * @param {(name: string) => string} get
 * @param {(name: string) => string} need
 * @param {string[]} problems
 * @param {{A: Partner, B: Partner, JOINT: object|null}} budgets
 * @returns {Rent}
 */
function readRent(get, need, problems, budgets) {
  const key = get('HOUSEHOLD_RENT_BUDGET') || 'A';
  if (!['A', 'B', 'JOINT'].includes(key)) problems.push(`HOUSEHOLD_RENT_BUDGET=${key} is not A, B or JOINT`);
  else if (!budgets[key]) problems.push('HOUSEHOLD_RENT_BUDGET is JOINT, and HOUSEHOLD_JOINT_BUDGET is empty');

  // Matched anywhere in a payment's imported payee or notes, in any case.
  const reference = (name) => {
    const value = need(name);
    if (value && value.length < 4) problems.push(`${name} is shorter than 4 characters, which would match ordinary payments`);
    return value;
  };
  const amount = (name, value, { signed = false, positive = false } = {}) => {
    const cents = value ? centsOf(value, { signed }) : null;
    if (value && (cents === null || (positive && cents === 0))) {
      problems.push(`${name}=${value} is not ${signed ? 'an amount, such as 1234.50 or -80.00 in credit' : 'an amount, such as 455.00'}`);
    }
    return cents ?? 0;
  };
  const statement = need('HOUSEHOLD_RENT_STATEMENT');
  if (statement && !isDate(statement)) problems.push(`HOUSEHOLD_RENT_STATEMENT=${statement} is not a date as YYYY-MM-DD`);
  else if (statement > today()) problems.push(`HOUSEHOLD_RENT_STATEMENT=${statement} is after today, ${today()}`);
  const dayName = get('HOUSEHOLD_RENT_CHARGE_DAY') || 'Monday';
  const chargeDay = weekdayNamed(dayName);
  if (chargeDay < 0) problems.push(`HOUSEHOLD_RENT_CHARGE_DAY=${dayName} is not a weekday, such as Monday`);
  const everyRaw = get('HOUSEHOLD_RENT_EVERY') || '14';
  const every = Number(everyRaw);
  if (!RENT_EVERY.includes(every) || !/^\d+$/.test(everyRaw)) problems.push(`HOUSEHOLD_RENT_EVERY=${everyRaw} is not 7, 14, 21 or 28 days`);
  const remindRaw = get('HOUSEHOLD_RENT_REMIND') || '2';
  const remind = Number(remindRaw);
  if (!/^\d{1,2}$/.test(remindRaw) || remind >= (RENT_EVERY.includes(every) ? every : 7)) {
    problems.push(`HOUSEHOLD_RENT_REMIND=${remindRaw} is not a whole number of days fewer than HOUSEHOLD_RENT_EVERY`);
  }
  const fundsRaw = get('HOUSEHOLD_RENT_FUNDS');
  const funds = fundsRaw ? fundsRaw.split(',').map((s) => s.trim()) : [];
  if (funds.some((s) => !s)) problems.push('HOUSEHOLD_RENT_FUNDS has an empty name between commas');
  if (new Set(funds).size !== funds.length) problems.push('HOUSEHOLD_RENT_FUNDS names an account twice');

  const rent = {
    budget: budgets[key] ?? null,
    reference: reference('HOUSEHOLD_RENT_REFERENCE'),
    terms: {
      statement,
      owing: amount('HOUSEHOLD_RENT_OWING', need('HOUSEHOLD_RENT_OWING'), { signed: true }),
      weekly: amount('HOUSEHOLD_RENT_WEEKLY', need('HOUSEHOLD_RENT_WEEKLY'), { positive: true }),
      chargeDay,
      every,
    },
    remind,
    funds,
    other: null,
  };
  // The non-rent account, such as parking, beside the rent account at the
  // same landlord: a reference of its own, charged on the same day.
  const others = ['REFERENCE', 'OWING', 'WEEKLY'].filter((k) => get(`HOUSEHOLD_RENT_OTHER_${k}`));
  if (others.length && !others.includes('REFERENCE')) {
    problems.push('HOUSEHOLD_RENT_OTHER_OWING and HOUSEHOLD_RENT_OTHER_WEEKLY need HOUSEHOLD_RENT_OTHER_REFERENCE, the non-rent account\'s own reference');
  } else if (others.length) {
    const otherRef = reference('HOUSEHOLD_RENT_OTHER_REFERENCE');
    if (otherRef && rent.reference && otherRef.toLowerCase() === rent.reference.toLowerCase()) {
      problems.push('HOUSEHOLD_RENT_OTHER_REFERENCE is HOUSEHOLD_RENT_REFERENCE, so no payment could tell the two accounts apart');
    }
    rent.other = {
      reference: otherRef,
      terms: {
        statement,
        owing: amount('HOUSEHOLD_RENT_OTHER_OWING', need('HOUSEHOLD_RENT_OTHER_OWING'), { signed: true }),
        weekly: amount('HOUSEHOLD_RENT_OTHER_WEEKLY', get('HOUSEHOLD_RENT_OTHER_WEEKLY') || '0'),
        chargeDay,
        every,
      },
    };
  }
  return rent;
}

/**
 * The bills' settings (docs/06-household.md, section 14): the budgets whose
 * schedules are the household's bills, the joint budget's or else A's, how
 * many days ahead to tell of each, and the accounts a credit limit covers.
 * @param {(name: string) => string} get
 * @param {string[]} problems
 * @param {{A: Partner, B: Partner, JOINT: object|null}} budgets
 * @returns {Bills}
 */
function readBills(get, problems, budgets) {
  const keys = (get('HOUSEHOLD_BILLS_BUDGETS') || (budgets.JOINT ? 'JOINT' : 'A')).split(',').map((k) => k.trim());
  for (const key of keys) {
    if (!['A', 'B', 'JOINT'].includes(key)) problems.push(`HOUSEHOLD_BILLS_BUDGETS names ${key ? `${key}, which is not A, B or JOINT` : 'nothing between two commas'}`);
    else if (!budgets[key]) problems.push('HOUSEHOLD_BILLS_BUDGETS names JOINT, and HOUSEHOLD_JOINT_BUDGET is empty');
  }
  if (new Set(keys).size !== keys.length) problems.push('HOUSEHOLD_BILLS_BUDGETS names a budget twice');
  const remindRaw = get('HOUSEHOLD_BILLS_REMIND') || '2';
  if (!/^\d{1,2}$/.test(remindRaw) || Number(remindRaw) > 14) {
    problems.push(`HOUSEHOLD_BILLS_REMIND=${remindRaw} is not a whole number of days from 0 to 14`);
  }
  const creditRaw = get('HOUSEHOLD_BILLS_CREDIT');
  const credit = creditRaw ? creditRaw.split(',').map((s) => s.trim()) : [];
  if (credit.some((s) => !s)) problems.push('HOUSEHOLD_BILLS_CREDIT has an empty name between commas');
  if (new Set(credit).size !== credit.length) problems.push('HOUSEHOLD_BILLS_CREDIT names an account twice');
  return { budgets: keys.map((k) => budgets[k]).filter(Boolean), remind: Number(remindRaw), credit };
}

/**
 * The account in a partner's budget that holds what the other owes them.
 * @param {Partner} p
 */
export function iouName(p) {
  return `IOU ${p.other.name}`;
}

/**
 * The Shared group's categories, one per line in categories.txt beside the
 * model (config/static/household in the repository).
 * @param {string} configDir
 * @returns {string[]}
 * @throws {ConfigError} when the file is missing, empty or repeats a name
 */
export function readCategories(configDir) {
  const file = path.join(configDir, 'categories.txt');
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (e) {
    throw new ConfigError(`cannot read ${file}: ${e.code ?? e.message}`);
  }
  const names = text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
  if (!names.length) throw new ConfigError(`${file} lists no category`);
  const twice = names.filter((n, i) => names.indexOf(n) !== i);
  if (twice.length) throw new ConfigError(`${file} lists ${twice[0]} twice`);
  return names;
}

/**
 * @typedef {object} Partner
 * @property {'A'|'B'} key
 * @property {string} name the name the notes and the other's IOU account use
 * @property {string} budget the budget's name in Actual
 * @property {string[]} [accounts] the real accounts shared purchases are paid from
 * @property {string} [settleMatch] text in a bank description that marks a settlement
 * @property {string|undefined} e2ePassword
 * @property {number|null} share this partner's percentage of a shared purchase
 * @property {{accounts: Map<string, string>, since: string}|null} up Up accounts by
 *   name to Actual accounts by name, and the first day the feed imports, or null when not fed
 * @property {Partner} other
 */

/**
 * @typedef {object} Rent
 * @property {Partner|object} budget the partner's or the joint budget rent is paid from and kept in
 * @property {string} reference text on every rent payment, such as the landlord's payment reference
 * @property {import('./rentbook.js').Terms} terms
 * @property {number} remind days before a payment is due to begin reminding
 * @property {string[]} funds the accounts rent is paid from, by name, or none for the account of the latest payment
 * @property {{reference: string, terms: import('./rentbook.js').Terms}|null} other the non-rent account
 */

/**
 * @typedef {object} Bills
 * @property {Array<Partner|object>} budgets the partners' or the joint budget, whose schedules are read
 * @property {number} remind days ahead to tell of a bill, 0 for the day itself
 * @property {string[]} credit the accounts, by name, whose bills a credit limit covers, never told of as short
 */
