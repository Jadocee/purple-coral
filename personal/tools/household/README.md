# household

The household ledger's job: it converges both partners' Actual budgets on
the shared model, imports Up's feed, splits the shared purchases the rules
never saw, mirrors each partner's shares into the other's IOU account, says
who owes whom, keeps the rent book and tells of the bills to come.
docs/06-household.md is the whole of it for the people who use it. This file
is for changing it.

On the VM it runs only through `scripts/household.sh`, as the service
`household` in `stacks/budget.yaml`, image `personal-household:<version>`,
built from this directory. Up's feed is fetched by the service `up-fetch`,
a Rust binary in an image of its own, built from `../up-fetch`
([its README](../up-fetch/README.md)). It reads Up's API on
`personal_direct` and never loads the budget engine. The service `bills`, in
the same stack, runs the job's image for `src/calendar.js` alone.

```
Dockerfile          node:26.15.1-alpine, npm ci from the lock file, src/
package.json        @actual-app/api, pinned to the server's exact version
package-lock.json   every package beneath it, pinned
.npmrc              no package's install script runs, here or in the image
src/main.js         the command line: converge [--check], mirror [--dry-run], feeds [--dry-run], balance, rent and bills [--show] [--dry-run]
src/config.js       the HOUSEHOLD_* values, every one checked before anything connects
src/feeds.js        the feeds phase: up-fetch's files imported, each Up transaction once
src/day.js          a moment as the local day Actual writes, and sums over days
src/words.js        an amount and a count as every notice, card and line writes them
src/files.js        a file for a script or a service beside the job, written whole
src/actual.js       the connection, budgets opened by name and made, the awaited batch write
src/model.js        rules S, G and T, how they are recognised, how drift is put in words
src/converge.js     converge and its --check, the budgets and accounts .env names made first
src/ledger.js       an IOU account's shares and settlements, the mirror's reconcile, the zero-sum check
src/split.js        the split S or G would have made, for a purchase categorised or tagged after its import
src/mirror.js       one mirror run: the missing splits, then the copies both ways, then the check
src/balance.js      who owes whom
src/rentbook.js     the rent book's arithmetic, cards and notices, pure
src/rent.js         the rent book's payments, schedule, page and rent.json
src/billbook.js     the bills' notices, shortfalls and calendar, pure
src/bills.js        the bills read from Actual's schedules, bills.json and the calendar's file
src/calendar.js     the server of that file, at its secret path
src/lock.js         one run at a time
src/log.js          the only output: never an amount or a payee, but balance's answer and what --show prints
test/               a suite for each part, below, and what they share: harness.mjs, server.mjs and up-api.mjs
```

## Tests

A suite that needs Actual starts a throwaway `actual-server` at the version
`package.json` pins (`docker.io/actualbudget/actual-server:<version>`), signs
in by password, makes its budgets through the API and runs the job's command
line against them, step by step. `test/harness.mjs` holds what those suites
share, `test/server.mjs` the server's start and end, and `test/up-api.mjs` a
stand-in for Up's API.

`test/household.test.mjs` covers converge (creating, idempotent, `--check`
naming drift, a stray split rule, a settlement rule changed past
recognising), the rules on import, the mirror (dry run, adding, a rerun, a
category name in two groups, an edit, a deletion, copies changed by hand,
drift it did not make, settlements pending, stale and dated apart by the two
banks, the cut-over date, an encrypted budget's new sync ID), the balance,
purchases categorised or tagged after their import, which no rule splits,
split by the job exactly as rule S or G split a twin given the same at
import (a dry run, a run, a rerun), and a split made by hand at another
ratio, copied as a rule's is. Last come an account closed, the IOU account
or a partner renamed, and two budgets of one name.

`test/up.test.mjs` runs `up-fetch`, the release build in `../up-fetch`,
against the stand-in for Up's API, which serves what Up publishes two to a
page behind each partner's token, and the job's `feeds` and `mirror` against
a server of its own: the files and their modes, the windows and the long
read, the requests, a refused token, Up out of reach within and past its
grace, an answer unlike the published API, a next link to another host and
account names unknown or doubled. Then every kind of transaction imported
once as Up has it, the local day, a hold settling at another amount, a row
typed by hand matched, split lines stamped before an import, a deleted row
kept deleted, the balance check, a dry run and the feed before the mirror.
Last come a fed account renamed, which is refused, one fed later, whose
transfers join the sides already there, a statement imported by hand up to
the cut-over and a feed silent for months.

`test/setup.test.mjs` runs a server whose `/data` is a directory of the
harness's, as `CONFIG_ROOT/actual` is on the VM, and runs the identity step
of `scripts/household.sh` from its own text, as the script holds it, against
that server's account database. It covers the job's own account and session,
each budget the job makes and the step hands over, the joint budget opened
to both, the accounts made and the access both refused and given back. Then
it reads 2Up once, with either partner's token, into the joint budget, with
each partner's money moved in as their contribution, one's while their token
is refused among it, and the starting balances. It also needs `python3`, as
the VM has.

`test/rentbook.test.mjs` holds the rent book's arithmetic to worked cases.
It covers where rent is paid to across charges, part days and credit, the
ways to catch up, both cards and each notice, with amounts and without.
`test/rent.test.mjs` runs the job's `rent` against a server of its own, a
budget for the rent and one beside it: the configuration refused before
anything connects, payments found by the reference in a statement's row, a
split and Up's feed, and never a refund, a transfer, a deleted row, the
mirror's row, a later day or the other budget. Then the schedule made, kept
and moved, a repeating one of the household's refused, the page and an
edited card put back with the household's own card kept, `rent.json` left as
it is when nothing changed, the funds and their notice with and without
amounts, a dry run, a stale statement and a payment it may not hold.

`test/billbook.test.mjs` holds the bills' dates, notices, shortfalls and
calendar to worked cases, and `test/bills.test.mjs` runs the job's `bills`
against a server of its own, over a joint budget and a partner's: which
schedules are bills, one paid, one late, one with no name, one with a range,
a credit card's, one on a day some months lack, the account that falls
short, and the calendar as the bills service then serves it.
`test/calendar.test.mjs` asks that service for the calendar and for
everything it refuses. `test/ledger.test.mjs` pairs settlements,
`test/lock.test.mjs` keeps to one run at a time and `test/files.test.mjs`
fills a disk.

Each needs Node 22 or later (26 is the image's), and `household.test.mjs`,
`up.test.mjs`, `setup.test.mjs`, `rent.test.mjs` and `bills.test.mjs` need
Podman. `up.test.mjs` and `setup.test.mjs` also need the up-fetch build that
`cargo build --release` makes in `../up-fetch`. They remove their containers
when done, or when Ctrl-C or SIGTERM ends the run. Run rootless, each
container is given the caller's own IDs (`--userns keep-id`), so what the
job writes to the work directory is the caller's.
`HOUSEHOLD_TEST_ENGINE=docker` runs them on Docker instead. All 149 passed
under root's Podman 4.9.3 on 2026-12-25, and fewer on Docker and under
rootless Podman 5.4.2 before (docs/records.md). `.npmrc` keeps `npm ci` from
running node-gyp over better-sqlite3, whose prebuilt binary needs no build,
so no Python or compiler is needed either:

```bash
(cd tools/up-fetch && cargo build --release)
cd tools/household && npm ci && npm test
```

`HOUSEHOLD_TEST_IMAGE=personal-household:<version> npm test` runs each of
the job's steps in its built image instead, read-only, with every capability
dropped, as the stack runs it. `HOUSEHOLD_TEST_UP_FETCH_IMAGE` does the same
for `up-fetch` with `personal-up-fetch:<version>`, on the host's network,
where the stand-in listens, and `HOUSEHOLD_TEST_UP_FETCH` names another
build of it. `HOUSEHOLD_TEST_SERVER_IMAGE` overrides the server's image, and
`HOUSEHOLD_TEST_PREFIX` the test container's name.

actual-server allows one address 500 requests a minute, and a suite can
make more than that: before each of the later steps the harness reads how
many are left from the server's `RateLimit-Remaining` header, and waits out
the minute when they are few, so a run from source takes a minute or so
longer than its steps.
