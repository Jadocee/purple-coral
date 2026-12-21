// The job's configuration, from the environment Compose gives it out of .env
// (stacks/budget.yaml). Every value is checked before anything connects, and
// every problem is named at once, so one look at .env fixes them all.

import fs from 'node:fs';
import path from 'node:path';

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

/** A configuration that cannot work, which main.js prints before it exits 2. */
export class ConfigError extends Error {}

// A real day as YYYY-MM-DD: Date.parse takes 2026-02-30 as 2 March.
const isDate = (s) => /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(s)) && new Date(s).toISOString().startsWith(s);

// What each command needs. Every command opens both budgets by name with the
// bot's token. Converge also builds the rules, which name the accounts, the
// split and the settlement text. The mirror needs the day it starts from,
// and splits what the rules left whole on those accounts by that split.
// feeds imports what up-fetch wrote, and the mirror does too first while
// HOUSEHOLD_UP is true.
const NEEDS = {
  converge: ['SPLIT', 'ACCOUNTS', 'SETTLE_MATCH', 'MAP'],
  mirror: ['SINCE', 'SPLIT', 'ACCOUNTS'],
  feeds: ['UP'],
  balance: [],
};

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
 * @param {'converge'|'mirror'|'feeds'|'balance'} command
 * @param {NodeJS.ProcessEnv} env
 * @returns {{serverURL: string, dataDir: string, configDir: string, feedsDir: string, token: string,
 *   since: string|null, up: boolean, upTags: boolean, debug: boolean, partners: Array<Partner>}}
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
  if (command === 'mirror' && up === 'true') needs.push('UP');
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
  };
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
