// The household ledger's job (docs/06-household.md). The image's entrypoint:
//
//   converge             create what either budget lacks of the model, and
//                        put back the rules it owns
//   converge --check     report where either budget differs, change nothing
//   mirror               copy each partner's shares into the other's IOU
//                        account, then check the two agree. First, while
//                        HOUSEHOLD_UP is true, import the Up feed
//   mirror --dry-run     say what the mirror would change, change nothing
//   feeds                import what up-fetch wrote of each partner's Up
//                        transactions, and nothing else
//   feeds --dry-run      say what that would import, import nothing
//   balance              say who owes whom, and whether the two agree
//   rent                 where rent stands, from the last statement and the
//                        payments since, kept in rent.json for
//                        scripts/rent.sh and in the budget rent is paid
//                        from as a schedule and a dashboard page. First, while
//                        HOUSEHOLD_UP is true, import the Up feed
//   rent --show          the same, then print the book, amounts and all
//   rent --dry-run       say what it would change, change nothing
//   bills                every bill scheduled in Actual, kept in bills.json
//                        for scripts/bills.sh and in the calendar the bills
//                        service serves. First, while HOUSEHOLD_UP is true,
//                        import the Up feed
//   bills --show         the same, then print the bills, amounts and all
//   bills --dry-run      say what it would write, write nothing
//
// Exit 0 when all is well, 1 on any failure or difference, 2 when the
// configuration cannot work, 75 when another run holds the lock throughout or
// took it while this one was held up.

import * as log from './log.js';
import { ConfigError, readCategories, readConfig } from './config.js';
import { LockBusy, acquireLock } from './lock.js';
import { connect, disconnect } from './actual.js';
import { converge } from './converge.js';
import { mirror } from './mirror.js';
import { importFeeds } from './feeds.js';
import { balance } from './balance.js';
import { rent } from './rent.js';
import { bills } from './bills.js';

const USAGE = 'usage: household converge [--check] | mirror [--dry-run] | feeds [--dry-run] | balance | rent [--show] [--dry-run] | bills [--show] [--dry-run]';
const FLAGS = { converge: ['--check'], mirror: ['--dry-run'], feeds: ['--dry-run'], balance: [], rent: ['--show', '--dry-run'], bills: ['--show', '--dry-run'] };

async function main(argv) {
  const [command, ...flags] = argv;
  if (!FLAGS[command] || flags.some((f) => !FLAGS[command].includes(f)) || new Set(flags).size !== flags.length) {
    process.stderr.write(`${USAGE}\n`);
    return 2;
  }
  let config;
  let categories;
  try {
    config = readConfig(command);
    if (command === 'converge') categories = readCategories(config.configDir);
  } catch (e) {
    if (!(e instanceof ConfigError)) throw e;
    for (const line of e.message.split('\n')) log.fail(line);
    return 2;
  }
  log.quietConsole(config.debug);

  try {
    await acquireLock(config.dataDir, {
      onWait: (since) => log.note(`another run has held the lock since ${since.toISOString()}; waiting up to five minutes`),
      onLost: () => {
        log.fail('this run was held up, and another has taken its lock: it ends here, so that the two never write one copy of a budget');
        process.exit(75);
      },
    });
  } catch (e) {
    if (!(e instanceof LockBusy)) throw e;
    log.fail(e.message);
    return 75;
  }

  try {
    await connect(config);
    const dryRun = flags.includes('--dry-run');
    if (command === 'converge') await converge(config, categories, { check: flags.includes('--check') });
    // The feed first, so the mirror splits and copies what it brought, the
    // rent book counts each payment Up has settled and the bills see each
    // account's balance as Up has it. A feed that fails is reported, and the
    // rest runs all the same.
    if (command === 'feeds' || (['mirror', 'rent', 'bills'].includes(command) && config.up)) await importFeeds(config, { dryRun });
    if (command === 'mirror') await mirror(config, { dryRun });
    if (command === 'balance') await balance(config);
    if (command === 'rent') await rent(config, { show: flags.includes('--show'), dryRun });
    if (command === 'bills') await bills(config, { show: flags.includes('--show'), dryRun });
  } catch (e) {
    // The message alone: the API's own errors name what failed, and a stack
    // says nothing a person can act on.
    log.fail(e?.message || String(e));
  } finally {
    try {
      await disconnect();
    } catch (e) {
      log.fail(`closing the budget: ${e?.message || e}`);
    }
  }
  return log.failureCount() ? 1 : 0;
}

// Exits explicitly: a handle the engine leaves open must not keep a timer's
// run alive past its work. Output to a pipe or a file is written
// synchronously on Linux, so none is lost.
process.exit(await main(process.argv.slice(2)));
