// The connection to Actual, and the budgets opened through it by name.
//
// @actual-app/api is not an HTTP client: it runs Actual's own budget engine
// in this process, keeps a copy of each budget it opens in its data
// directory, and syncs that copy with the server. One budget is open at a
// time. Opening another closes the first. The package is pinned to the
// server's exact version (package-lock.json), as one release apart it can
// refuse the server's migrations.

import fs from 'node:fs';
import path from 'node:path';
import api from '@actual-app/api';

let lib = null;
let server = null;

/**
 * Connects with the bot's session token. A token is checked against the
 * server's own sessions alone, so this works on a server that signs people
 * in through OpenID only, where the API's password sign-in cannot.
 * @param {{serverURL: string, dataDir: string, token: string}} config
 */
export async function connect({ serverURL, dataDir, token }) {
  const budgets = path.join(dataDir, 'budgets');
  fs.mkdirSync(budgets, { recursive: true, mode: 0o700 });
  server = { url: serverURL.replace(/\/+$/, ''), token };
  try {
    lib = await api.init({ serverURL, dataDir: budgets, sessionToken: token });
  } catch (e) {
    // The API says "Authentication failed" for both, and names which after it.
    const refused = /token/i.test(e.message) && !/offline|unreachable/i.test(e.message);
    throw new Error(refused
      ? `Actual refused HOUSEHOLD_TOKEN (${e.message}): sign actual-bot in again and put its new token in .env (docs/06-household.md, section 3)`
      : `cannot reach Actual at ${serverURL}: ${e.message}`);
  }
}

/** Closes the open budget, writing what is pending, and the engine. */
export async function disconnect() {
  if (lib) await api.shutdown();
  lib = null;
}

/**
 * Opens a budget by its name, as the server lists the budgets the token may
 * open. By name on every run, because a budget's sync ID changes when its
 * owner turns encryption on or resets its sync.
 * @param {string} name
 * @param {string|undefined} password the budget's end-to-end encryption password, if it has one
 * @returns {Promise<{syncId: string, name: string}>}
 */
export async function openBudget(name, password) {
  const files = await api.getBudgets();
  // getBudgets lists the copies in the data directory too. The server's own
  // list is the one with state remote.
  const ids = [...new Set(files.filter((f) => f.state === 'remote' && f.name === name).map((f) => f.groupId))];
  if (ids.length === 0) {
    const seen = files.filter((f) => f.state === 'remote').length;
    throw new Error(`no budget named "${name}" is open to the bot (it may open ${seen}): check the name in .env, and that its owner gave actual-bot access (docs/06-household.md, section 3)`);
  }
  if (ids.length > 1) throw new Error(`${ids.length} budgets open to the bot are named "${name}": rename all but one in Actual`);
  try {
    await api.downloadBudget(ids[0], password ? { password } : undefined);
  } catch (e) {
    throw new Error(`cannot open the budget "${name}": ${e.message}`);
  }
  return { syncId: ids[0], name };
}

/**
 * The account of a name, the open one where a closed one has the name too.
 * @param {object[]} accounts the open budget's, closed ones among them
 * @param {string} name
 */
export function accountNamed(accounts, name) {
  const named = accounts.filter((x) => x.name === name);
  return named.find((x) => !x.closed) ?? named[0];
}

/** Uploads what this process changed in the open budget. */
export async function sync() {
  await api.sync();
}

/**
 * Reads from the server itself, as the job, by its session token, such as
 * the users there are.
 * @param {string} route such as /admin/users/
 */
export async function serverCall(route) {
  const response = await fetch(`${server.url}${route}`, { headers: { 'x-actual-token': server.token } });
  const text = await response.text();
  let data = null;
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
    // Not JSON: the status says enough.
  }
  if (!response.ok || data?.status === 'error') {
    throw new Error(`Actual answered ${route} with ${response.status}${data?.reason ? `, ${data.reason}` : ''}`);
  }
  return data?.data ?? data;
}

/**
 * Makes a budget, as Actual's own interface makes a new file, with its
 * default categories, and puts it on the server, where its owner is the job
 * until scripts/household.sh hands it over.
 * @param {string} name
 * @returns {Promise<string>} the server's ID for its file
 */
export async function createBudget(name) {
  const made = await lib.send('create-budget', { budgetName: name });
  if (made?.error) throw new Error(`cannot make the budget "${name}": ${made.error}`);
  // create-budget swallows a failed upload, so it is asked for again here,
  // where a failure is seen.
  const sent = await lib.send('upload-budget');
  if (sent?.error) throw new Error(`cannot put the budget "${name}" on the server: ${sent.error.reason || 'refused'}`);
  const file = (await api.getBudgets()).find((f) => f.name === name && f.cloudFileId);
  if (!file?.cloudFileId) throw new Error(`the server does not list the budget "${name}" just made`);
  return file.cloudFileId;
}

/**
 * Applies additions, updates and deletions to transactions in one call that
 * the API awaits, the path Actual's own interface takes. Until 26.12.0,
 * api.updateTransaction and deleteTransaction answered before their work
 * landed (actualbudget/actual#9104), and until 26.11.0 an edit of a split's
 * line lost its transfer to the IOU account. Rules do not run on it, and it
 * never matches a row to another the way an import does.
 * @param {{added?: object[], updated?: object[], deleted?: object[], runTransfers?: boolean}} batch
 *   runTransfers: whether Actual makes the other side of a row given a
 *   transfer payee. Not where the batch joins two rows that are there
 */
export async function writeTransactions({ added = [], updated = [], deleted = [], runTransfers = true }) {
  if (!added.length && !updated.length && !deleted.length) return;
  const result = await lib.send('transactions-batch-update', { added, updated, deleted, runTransfers });
  if (result?.errors?.length) throw new Error(`Actual refused ${result.errors.length} of the changes`);
}

/**
 * Runs an ActualQL query over every transaction, split lines included unless
 * splits says otherwise.
 * @param {Record<string, unknown>} filter
 * @param {string[]} fields
 * @param {'all'|'none'} [splits] none: whole transactions, a split purchase once at its whole amount
 * @returns {Promise<object[]>}
 */
export async function query(filter, fields, splits = 'all') {
  const { data } = await api.aqlQuery(api.q('transactions').filter(filter).select(fields).options({ splits }));
  return data;
}

/**
 * Makes a schedule, or changes one and works its next date out again, through
 * the handlers Actual's own interface calls, which take the conditions as
 * given. The API's createSchedule makes a payee and an account condition of
 * whatever it is passed, one it is not given included.
 * @param {{id?: string, name: string, posts_transaction: boolean, completed?: boolean}} schedule
 * @param {object[]} conditions
 * @returns {Promise<string>} the schedule's ID
 */
export async function saveSchedule(schedule, conditions) {
  const result = schedule.id
    ? await lib.send('schedule/update', { schedule, conditions, resetNextDate: true })
    : await lib.send('schedule/create', { schedule, conditions });
  if (result?.error) throw new Error(`Actual refused the schedule ${schedule.name}: ${result.error.message || result.error}`);
  return result;
}

export { api };
