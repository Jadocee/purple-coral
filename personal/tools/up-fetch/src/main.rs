//! up-fetch: each fed partner's settled Up transactions, read with their
//! own token and written where the household job imports them
//! (docs/06-household.md, section 11). Run by scripts/household.sh before
//! the job, on personal_direct alone, it holds the Up tokens and never
//! Actual's. Up's API is read through the up-banking crate.
//!
//! Each run reads the last 30 days, and once a day the last 90, further
//! after a longer silence and never before the partner's cut-over date, and
//! writes one feed file per partner: FEEDS/<A|B>/up-<time>-<random>.json,
//! mode 0600, made whole under another name and then renamed. Reading the
//! same days again costs nothing, since the job imports each transaction by
//! Up's ID. Each partner's file also names which of the accounts their token
//! sees are joint, as 2Up is, and which are their own, so the job tells
//! money moved into a joint account from money spent.
//!
//! The joint accounts HOUSEHOLD_JOINT_UP_ACCOUNTS names are read once, with
//! the first partner's token that sees them, into FEEDS/J, for the joint
//! budget, with each partner's own account IDs as their token last listed
//! them.
//!
//! Exit 0 when every feed was read, or when Up has been out of reach for
//! less than two hours since the last read, 1 on any other failure, 2 when
//! the configuration cannot work.

mod config;
mod feed;
mod log;

use std::process::ExitCode;

fn main() -> ExitCode {
    let mut log = log::Log::default();
    let env = |name: &str| std::env::var_os(name).map(|v| v.to_string_lossy().into_owned());
    let config = match config::Config::read(env) {
        Ok(config) => config,
        Err(problems) => {
            for problem in problems {
                log.fail(&problem);
            }
            return ExitCode::from(2);
        }
    };
    feed::run(&config, &mut log);
    if log.failed() {
        ExitCode::from(1)
    } else {
        ExitCode::SUCCESS
    }
}
