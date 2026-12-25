# up-fetch

Up's feed: the service `up-fetch` in `stacks/budget.yaml`. It reads each
fed partner's settled Up transactions, and every hold, with their own token,
and writes them to `CONFIG_ROOT/household/feeds`, where the household job
imports them (`../household`). docs/06-household.md, section 11, is the
whole of it for the people who use it. This file is for changing it.

It is Rust, on Up's client `up-banking` at the commit `Cargo.toml` names. It
runs as one static binary alone in its image, `personal-up-fetch:<the Rust
release it builds with>`, built from this directory. It holds the Up tokens
and nothing of Actual's, on `personal_direct` alone, with
`CONFIG_ROOT/household/feeds` at `/feeds` its only mount (AGENTS.md
section 3, invariant 18).

```
Cargo.toml     up-banking at its commit, jiff with its time zones compiled in, serde
Cargo.lock     every crate, pinned by its checksum
Dockerfile     Rust on Alpine runs the unit tests and builds, and the image is the binary FROM scratch
src/main.rs    the command line: the configuration read and checked, then each feed
src/config.rs  the values the stack gives it, every one checked before anything connects
src/feed.rs    the days read, the accounts found by name, each file written whole and the state after it
src/log.rs     the only output: counts, dates and names the household chose, never an amount
```

## What it reads and writes

Each partner fed has a token, accounts and a cut-over date
(`HOUSEHOLD_<X>_UP_TOKEN`, `_UP_ACCOUNTS` and `_UP_SINCE`). The joint
accounts are read once, with the first partner's token that sees them. For
each, a run reads:

- the settled transactions of the last 30 days, or of the last 90 once a
  day, so a hold that settles late is still read. After a longer silence it
  reads from 30 days before the last read. Nothing is read from before the
  cut-over date
- every hold, whatever its age, and each account's settled balance, which
  is Up's balance less its holds

It writes one file, `<feeds>/<A, B or J>/up-<time>-<random>.json`, mode
0600, whole under another name and then renamed, so the job never reads half
of one. Then `.state.json` beside it says when the last read succeeded and
when the long one last ran. The joint feed's also keeps each partner's own
accounts as their token last listed them, by which the job tells whose money
came in. Up out of reach is a note while the last read is under two hours
old, and a failure after that. The exit status is 0 when every feed was
written, 1 when one was not and 2 when the configuration cannot work.
docs/06-household.md, section 11, says what each message means and what to
do.

## Tests

```bash
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
```

The unit tests cover the configuration's refusals, the days read across
daylight saving, the accounts found by name and the times written. The
image's build runs them too, so a build that fails them makes no image.

The end-to-end tests are the household's, `../household/test/up.test.mjs`
and `setup.test.mjs`. They run `target/release/up-fetch` against a stand-in
for Up's API, then the job's import against a real actual-server, so
`cargo build --release` runs first (`../household/README.md`).

## Up's client

`up-banking` is a crate of its own, in the up-banking-rs repository. It
reads accounts and transactions alone, checks every field it reads against
Up's published API, follows no redirect, sends nothing to a host other than
the one it was given and tries a transient failure again. A change there
reaches this build when `Cargo.toml` names its commit and
`cargo update -p up-banking` moves `Cargo.lock` with it.
