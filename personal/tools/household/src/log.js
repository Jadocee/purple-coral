// The job's only output, in the style of the repository's scripts: a tag of
// five characters, then the line.
//
// Whatever the job prints lands in the journal of personal-household.service,
// personal-rent.service or personal-bills.service on the VM, which keeps it
// for months. So nothing here carries an amount or a payee: counts, dates,
// rule and account names the household chose, and the partners' names from
// .env. The exceptions are `balance`, `rent --show` and `bills --show`, whose
// answers carry amounts and which a person runs to read them.
//
// The API logs freely to the console, and some of it is the household's data:
// importTransactions prints every row it reconciles, payee and amount
// included. Its console is therefore silenced for the life of the process,
// and this module writes to stdout directly. HOUSEHOLD_DEBUG=1 sends the
// API's lines to stderr instead, for a run by hand that needs them.

const out = process.stdout.write.bind(process.stdout);
const err = process.stderr.write.bind(process.stderr);
let failures = 0;

/**
 * Silences the API's console output, or sends it to stderr when debug is set.
 * @param {boolean} debug
 */
export function quietConsole(debug) {
  const sink = debug
    ? (...args) => err(`${args.map((a) => (typeof a === 'string' ? a : JSON.stringify(a))).join(' ')}\n`)
    : () => {};
  for (const name of ['log', 'info', 'warn', 'error', 'debug', 'trace', 'dir', 'table', 'group', 'groupCollapsed']) {
    console[name] = sink;
  }
}

function say(tag, message) {
  out(`${tag.padEnd(5)} ${message}\n`);
}

/** @param {string} message what holds */
export const ok = (message) => say('OK', message);
/** @param {string} message what was changed */
export const set = (message) => say('SET', message);
/** @param {string} message worth knowing, not a failure */
export const note = (message) => say('note', message);
/** @param {string} message what is wrong, after which the process exits non-zero */
export const fail = (message) => {
  failures += 1;
  say('FAIL', message);
};
/** @param {string} line an answer a person runs the job to read, amounts and all: balance's, or --show's */
export const answer = (line) => out(`${line}\n`);

/** @returns {number} how many failures have been reported */
export const failureCount = () => failures;
