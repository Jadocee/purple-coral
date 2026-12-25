use std::collections::{BTreeMap, HashMap};
use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::Path;

use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;
use serde::Serialize;
use serde_json::Value;
use up_banking::{Account, Client, Token, Transaction, TransactionFilter, TransactionStatus};

use crate::config::{Config, Joint, Partner};
use crate::log::Log;

const HOUR: i64 = 3_600_000;
const DAY: i64 = 24 * HOUR;
/// Days read on every run, and before the last read after a silence: a hold
/// settling late is still within them.
const WINDOW_DAYS: i64 = 30;
/// Days read once a day, for a transaction settling later still.
const LONG_WINDOW_DAYS: i64 = 90;
/// Up out of reach for longer than this fails the run, which then alerts.
const STALE_HOURS: i64 = 2;

/// Why a feed was not written.
enum Failure {
    Up(up_banking::Error),
    Other(String),
}

impl From<up_banking::Error> for Failure {
    fn from(e: up_banking::Error) -> Self {
        Failure::Up(e)
    }
}

impl Failure {
    fn message(&self) -> String {
        match self {
            Failure::Up(e) => e.to_string(),
            Failure::Other(m) => m.clone(),
        }
    }
}

/// The last read, as `.state.json` holds it.
#[derive(Default)]
struct State {
    last_ok: Option<Value>,
    last_long: Option<Value>,
    /// Each partner's own accounts by ID, as their token last listed them.
    /// The joint feed's alone.
    partners: BTreeMap<String, Vec<String>>,
}

fn read_state(dir: &Path) -> State {
    let Ok(text) = fs::read_to_string(dir.join(".state.json")) else {
        return State::default();
    };
    match serde_json::from_str(&text) {
        Ok(Value::Object(state)) => State {
            last_ok: state.get("lastOk").cloned(),
            last_long: state.get("lastLong").cloned(),
            partners: state
                .get("partners")
                .and_then(|p| serde_json::from_value(p.clone()).ok())
                .unwrap_or_default(),
        },
        _ => State::default(),
    }
}

/// A time a state file holds, in milliseconds since the epoch.
fn time(v: Option<&Value>) -> Option<i64> {
    v?.as_str()?
        .parse::<Timestamp>()
        .ok()
        .map(Timestamp::as_millisecond)
}

fn now() -> i64 {
    Timestamp::now().as_millisecond()
}

/// A time as JavaScript's `toISOString` writes it, in UTC to the
/// millisecond.
fn iso(ms: i64) -> String {
    let t = Timestamp::from_millisecond(ms)
        .expect("a time within jiff's range")
        .to_zoned_datetime(TimeZone::UTC)
        .datetime();
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
        t.year(),
        t.month(),
        t.day(),
        t.hour(),
        t.minute(),
        t.second(),
        t.subsec_nanosecond() / 1_000_000
    )
}

/// The days a run reads, from the last read's state and the cut-over date.
struct Window {
    long: bool,
    from: String,
    since: String,
}

fn window(state: &State, cut_over: &str, now: i64, tz: &TimeZone) -> Window {
    let long = !time(state.last_long.as_ref()).is_some_and(|t| t > now - DAY);
    let days = if long { LONG_WINDOW_DAYS } else { WINDOW_DAYS };
    let last = time(state.last_ok.as_ref()).unwrap_or(now);
    let start = Timestamp::from_millisecond((now - days * DAY).min(last - WINDOW_DAYS * DAY))
        .expect("a time within jiff's range")
        .to_zoned_datetime(tz.clone())
        .date()
        .to_string();
    let from = if start.as_str() > cut_over {
        start
    } else {
        cut_over.to_owned()
    };
    let midnight = from
        .parse::<Date>()
        .and_then(|d| d.to_zoned_datetime(tz.clone()))
        .expect("a day the configuration checked");
    Window {
        long,
        since: iso(midnight.timestamp().as_millisecond()),
        from,
    }
}

/// The accounts a feed names, found in a token's list by their names.
/// `joint` says whether each must be a joint account: a partner's own map
/// may name one too, which then feeds their budget alone.
fn pick<'a>(
    list: &'a [Account],
    names: &[(String, String)],
    joint: bool,
) -> (HashMap<&'a str, Option<&'a Account>>, Vec<String>) {
    let mut named: HashMap<&str, Option<&Account>> = HashMap::new();
    for a in list.iter().filter(|a| !joint || a.is_joint()) {
        named
            .entry(a.display_name.as_str())
            .and_modify(|seen| *seen = None)
            .or_insert(Some(a));
    }
    let mut wrong = Vec::new();
    for (name, _) in names {
        match named.get(name.as_str()) {
            None if list.iter().any(|a| &a.display_name == name) => {
                wrong.push(format!("has {name}, but not as a joint account"));
            }
            None => wrong.push(format!("has no account named {name}")),
            Some(None) => wrong.push(format!(
                "has two accounts named {name}, so rename one in the Up app"
            )),
            Some(Some(_)) => {}
        }
    }
    (named, wrong)
}

fn ids(list: &[Account], joint: bool) -> Vec<&str> {
    list.iter()
        .filter(|a| a.is_joint() == joint)
        .map(|a| a.id.as_str())
        .collect()
}

fn plural(n: usize, word: &str) -> String {
    format!("{n} {word}{}", if n == 1 { "" } else { "s" })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Foreign {
    currency_code: String,
    value: String,
}

#[derive(Serialize)]
struct Cashback {
    description: String,
    amount: i64,
}

/// One transaction as the feed keeps it: amounts in cents, the foreign
/// amount as Up prints it, related resources by ID.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FedTransaction {
    id: String,
    status: &'static str,
    created_at: String,
    settled_at: Option<String>,
    amount: i64,
    description: String,
    raw_text: Option<String>,
    message: Option<String>,
    foreign: Option<Foreign>,
    cashback: Option<Cashback>,
    note: Option<String>,
    by: Option<String>,
    category: Option<String>,
    transfer_account: Option<String>,
}

impl From<Transaction> for FedTransaction {
    fn from(t: Transaction) -> Self {
        FedTransaction {
            id: t.id,
            status: t.status.as_str(),
            created_at: t.created_at,
            settled_at: t.settled_at,
            amount: t.amount,
            description: t.description,
            raw_text: t.raw_text,
            message: t.message,
            foreign: t.foreign_amount.map(|m| Foreign {
                currency_code: m.currency_code,
                value: m.value,
            }),
            cashback: t.cashback.map(|c| Cashback {
                description: c.description,
                amount: c.amount,
            }),
            note: t.note,
            by: t.performing_customer,
            category: t.category,
            transfer_account: t.transfer_account,
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FedAccount {
    up: String,
    up_id: String,
    settled_balance: i64,
    transactions: Vec<FedTransaction>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PartnerFeed<'a> {
    version: u32,
    partner: &'a str,
    fetched_at: &'a str,
    from: &'a str,
    accounts: Vec<FedAccount>,
    joint: Vec<&'a str>,
    own: Vec<&'a str>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct JointFeed<'a> {
    version: u32,
    partner: &'a str,
    fetched_at: &'a str,
    from: &'a str,
    accounts: Vec<FedAccount>,
    partners: &'a BTreeMap<&'a str, Vec<&'a str>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct NewState<'a> {
    last_ok: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_long: Option<&'a Value>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    partners: &'a BTreeMap<&'a str, Vec<&'a str>>,
}

/// What the named accounts hold: each one's settled transactions from
/// `since`, and every hold, whatever its age, since Up's balance counts them
/// and the job compares a balance without them with Actual's.
fn read_accounts(
    up: &Client,
    names: &[(String, String)],
    named: &HashMap<&str, Option<&Account>>,
    since: &str,
) -> Result<(Vec<FedAccount>, usize, usize), up_banking::Error> {
    let settled_only = TransactionFilter::new()
        .status(TransactionStatus::Settled)
        .since(since);
    let held_only = TransactionFilter::new().status(TransactionStatus::Held);
    let (mut accounts, mut settled, mut held) = (Vec::new(), 0, 0);
    for (name, _) in names {
        let account = named[name.as_str()].expect("each name was picked");
        let transactions = up.transactions(&account.id, &settled_only)?;
        let holds = up.transactions(&account.id, &held_only)?;
        settled += transactions.len();
        held += holds.len();
        accounts.push(FedAccount {
            up: name.clone(),
            up_id: account.id.clone(),
            settled_balance: account.balance - holds.iter().map(|t| t.amount).sum::<i64>(),
            transactions: transactions.into_iter().map(FedTransaction::from).collect(),
        });
    }
    Ok((accounts, settled, held))
}

fn random_hex() -> Result<String, Failure> {
    let mut bytes = [0u8; 4];
    getrandom::fill(&mut bytes)
        .map_err(|e| Failure::Other(format!("no random bytes for a file name: {e}")))?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

/// Writes a file whole under another name, then renames it, so the job
/// never reads half of one. A full disk, say, leaves no part behind.
fn write_whole(file: &Path, value: &impl Serialize) -> Result<(), Failure> {
    let bytes = serde_json::to_vec(value).expect("a feed is JSON");
    let name = file.file_name().expect("a file name").to_string_lossy();
    let part = file.with_file_name(format!(".{name}.{}.part", random_hex()?));
    let written = (|| -> io::Result<()> {
        let mut out = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&part)?;
        out.write_all(&bytes)?;
        out.sync_all()?;
        fs::rename(&part, file)
    })();
    written.map_err(|e| {
        let _ = fs::remove_file(&part);
        Failure::Other(format!("cannot write {}: {e}", file.display()))
    })
}

/// One feed file, named for when it was read, and the state after it.
fn write_feed(
    dir: &Path,
    fetched_at: &str,
    long: bool,
    state: &State,
    partners: &BTreeMap<&str, Vec<&str>>,
    feed: &impl Serialize,
) -> Result<(), Failure> {
    let stamp = format!("{}Z", &fetched_at[..19]).replace(['-', ':'], "");
    write_whole(
        &dir.join(format!("up-{stamp}-{}.json", random_hex()?)),
        feed,
    )?;
    let now = Value::String(fetched_at.to_owned());
    let last_long = if long {
        Some(&now)
    } else {
        state.last_long.as_ref()
    };
    write_whole(
        &dir.join(".state.json"),
        &NewState {
            last_ok: fetched_at,
            last_long,
            partners,
        },
    )
}

fn client(config: &Config, token: &Token) -> Client {
    Client::builder(token.clone())
        .base_url(config.base.clone())
        .build()
}

fn long_note(long: bool) -> &'static str {
    if long { " (the daily long read)" } else { "" }
}

fn fetch_partner(
    config: &Config,
    p: &Partner,
    dir: &Path,
    state: &State,
    lists: &mut BTreeMap<&'static str, Vec<Account>>,
    log: &Log,
) -> Result<(), Failure> {
    let up = client(config, &p.token);
    lists.insert(p.key, up.accounts()?);
    let list = &lists[p.key];
    if p.accounts.is_empty() {
        return Ok(());
    }
    let now = now();
    let w = window(state, &p.since, now, &config.tz);
    let (named, wrong) = pick(list, &p.accounts, false);
    if !wrong.is_empty() {
        let mut names: Vec<&str> = Vec::new();
        for a in list {
            if !names.contains(&a.display_name.as_str()) {
                names.push(&a.display_name);
            }
        }
        return Err(Failure::Other(format!(
            "{}'s Up {}: its accounts are {} (HOUSEHOLD_{}_UP_ACCOUNTS)",
            p.name,
            wrong.join(", and "),
            names.join(", "),
            p.key
        )));
    }
    let fetched_at = iso(now);
    let (accounts, settled, held) = read_accounts(&up, &p.accounts, &named, &w.since)?;
    let count = accounts.len();
    let feed = PartnerFeed {
        version: 1,
        partner: p.key,
        fetched_at: &fetched_at,
        from: &w.from,
        accounts,
        joint: ids(list, true),
        own: ids(list, false),
    };
    write_feed(dir, &fetched_at, w.long, state, &BTreeMap::new(), &feed)?;
    log.ok(&format!(
        "{}'s Up: {} read, {} from {}{}, {held} still held for a later run",
        p.name,
        plural(count, "account"),
        plural(settled, "settled transaction"),
        w.from,
        long_note(w.long)
    ));
    Ok(())
}

/// Each partner's own accounts by ID, by which the job tells whose money
/// came into a joint one: as their token lists them now, or last did.
fn owners<'a>(
    state: &'a State,
    lists: &'a BTreeMap<&'static str, Vec<Account>>,
) -> BTreeMap<&'a str, Vec<&'a str>> {
    let last = state.partners.iter().map(|(key, own)| {
        let own = own.iter().map(String::as_str).collect();
        (key.as_str(), own)
    });
    let now = lists.iter().map(|(key, list)| (*key, ids(list, false)));
    last.chain(now).collect()
}

/// The joint accounts, read once, with the first partner's token that sees
/// them, A's before B's. Either token is enough, so one revoked holds the
/// joint feed up for nobody. One that does not answer does, while it has
/// never listed that partner's accounts: the job imports a transaction once,
/// and would leave their contributions without a name for good.
fn fetch_joint(
    config: &Config,
    joint: &Joint,
    dir: &Path,
    state: &State,
    lists: &mut BTreeMap<&'static str, Vec<Account>>,
    log: &Log,
) -> Result<(), Failure> {
    let now = now();
    let w = window(state, &joint.since, now, &config.tz);
    let mut refusals = Vec::new();
    for p in &config.partners {
        if lists.contains_key(p.key) {
            continue;
        }
        match client(config, &p.token).accounts() {
            Ok(list) => {
                lists.insert(p.key, list);
            }
            Err(e) if e.is_transient() && !state.partners.contains_key(p.key) => {
                return Err(e.into());
            }
            Err(e) => refusals.push(Failure::Up(e)),
        }
    }
    let owners = owners(state, lists);
    for p in &config.partners {
        let Some(list) = lists.get(p.key) else {
            continue;
        };
        let up = client(config, &p.token);
        let (named, wrong) = pick(list, &joint.accounts, true);
        if !wrong.is_empty() {
            refusals.push(Failure::Other(format!(
                "{}'s Up {}",
                p.name,
                wrong.join(", and ")
            )));
            continue;
        }
        let (accounts, settled, held) = match read_accounts(&up, &joint.accounts, &named, &w.since)
        {
            Ok(read) => read,
            Err(e) => {
                refusals.push(Failure::Up(e));
                continue;
            }
        };
        let fetched_at = iso(now);
        let count = accounts.len();
        let feed = JointFeed {
            version: 1,
            partner: "J",
            fetched_at: &fetched_at,
            from: &w.from,
            accounts,
            partners: &owners,
        };
        write_feed(dir, &fetched_at, w.long, state, &owners, &feed)?;
        log.ok(&format!(
            "The joint accounts, read with {}'s token: {}, {} from {}{}, {held} still held for a later run",
            p.name,
            plural(count, "account"),
            plural(settled, "settled transaction"),
            w.from,
            long_note(w.long)
        ));
        return Ok(());
    }
    if !refusals.is_empty()
        && refusals
            .iter()
            .all(|f| matches!(f, Failure::Up(e) if e.is_transient()))
    {
        return Err(refusals.swap_remove(0));
    }
    let why: Vec<String> = refusals.iter().map(Failure::message).collect();
    Err(Failure::Other(format!(
        "No Up token read the joint accounts (HOUSEHOLD_JOINT_UP_ACCOUNTS): {}",
        if why.is_empty() {
            "none is set".to_owned()
        } else {
            why.join(". ")
        }
    )))
}

fn report(key: &str, name: &str, failure: Failure, state: &State, log: &mut Log) {
    match failure {
        Failure::Up(e) if e.status() == Some(401) && key != "J" => log.fail(&format!(
            "Up refused HOUSEHOLD_{key}_UP_TOKEN, {name}'s: make a new token in the Up app and put it in .env (docs/06-household.md, section 11)"
        )),
        Failure::Up(e) if e.is_transient() => {
            let last_ok = time(state.last_ok.as_ref());
            if last_ok.is_some_and(|t| t > now() - STALE_HOURS * HOUR) {
                log.note(&format!("Up did not answer for {name} ({e}): the next run tries again"));
            } else {
                let since = match (last_ok, &state.last_ok) {
                    (Some(_), Some(Value::String(s))) => s.as_str(),
                    _ => "this feed began",
                };
                log.fail(&format!("Up has not answered for {name} since {since} ({e})"));
            }
        }
        Failure::Up(e) => log.fail(&format!("{name}'s Up feed: {e}")),
        Failure::Other(message) => log.fail(&message),
    }
}

fn make_dir(dir: &Path) -> Result<State, Failure> {
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir)
        .map_err(|e| Failure::Other(format!("cannot make {}: {e}", dir.display())))?;
    Ok(read_state(dir))
}

/// Each partner's feed, then the joint accounts'. A failure is reported and
/// the run goes on to the next.
pub fn run(config: &Config, log: &mut Log) {
    let mut lists = BTreeMap::new();
    for p in &config.partners {
        let dir = config.feeds_dir.join(p.key);
        match make_dir(&dir) {
            Ok(state) => {
                if let Err(f) = fetch_partner(config, p, &dir, &state, &mut lists, log) {
                    report(p.key, &p.name, f, &state, log);
                }
            }
            Err(f) => report(p.key, &p.name, f, &State::default(), log),
        }
    }
    if let Some(joint) = &config.joint {
        let dir = config.feeds_dir.join("J");
        match make_dir(&dir) {
            Ok(state) => {
                if let Err(f) = fetch_joint(config, joint, &dir, &state, &mut lists, log) {
                    report("J", "the joint accounts", f, &state, log);
                }
            }
            Err(f) => report("J", "the joint accounts", f, &State::default(), log),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use up_banking::Ownership;

    fn account(id: &str, name: &str, ownership: Ownership) -> Account {
        Account {
            id: id.into(),
            display_name: name.into(),
            balance: 0,
            ownership,
        }
    }

    fn names(list: &[&str]) -> Vec<(String, String)> {
        list.iter()
            .map(|n| (n.to_string(), format!("Up {n}")))
            .collect()
    }

    #[test]
    fn accounts_are_picked_by_name_and_each_fault_is_named() {
        let list = [
            account("a-1", "Spending", Ownership::Individual),
            account("a-2", "Saver", Ownership::Individual),
            account("a-3", "Saver", Ownership::Individual),
            account("a-4", "2Up Spending", Ownership::Joint),
        ];
        let (named, wrong) = pick(&list, &names(&["Spending", "2Up Spending"]), false);
        assert!(wrong.is_empty());
        assert_eq!(named["2Up Spending"].unwrap().id, "a-4");
        let (_, wrong) = pick(&list, &names(&["Holiday", "Saver"]), false);
        assert_eq!(
            wrong,
            [
                "has no account named Holiday",
                "has two accounts named Saver, so rename one in the Up app"
            ]
        );
        let (named, wrong) = pick(&list, &names(&["Spending", "2Up Spending"]), true);
        assert_eq!(wrong, ["has Spending, but not as a joint account"]);
        assert_eq!(named["2Up Spending"].unwrap().id, "a-4");
    }

    #[test]
    fn times_are_written_as_javascript_writes_them() {
        assert_eq!(iso(0), "1970-01-01T00:00:00.000Z");
        assert_eq!(iso(1_797_823_512_345), "2026-12-21T03:25:12.345Z");
    }

    fn state(last_ok: &str, last_long: &str) -> State {
        State {
            last_ok: Some(last_ok.into()),
            last_long: Some(last_long.into()),
            ..State::default()
        }
    }

    #[test]
    fn the_window_reads_from_local_midnight_and_long_once_a_day() {
        let tz = TimeZone::get("Australia/Sydney").unwrap();
        let now = "2026-12-21T03:00:00Z"
            .parse::<Timestamp>()
            .unwrap()
            .as_millisecond();

        let w = window(&State::default(), "2026-01-01", now, &tz);
        assert!(w.long);
        assert_eq!(w.from, "2026-09-22");
        assert_eq!(
            w.since, "2026-09-21T14:00:00.000Z",
            "midnight in Sydney, before daylight saving"
        );

        let last_ok = "2026-12-21T02:45:00.000Z";
        let w = window(
            &state(last_ok, "2026-12-20T05:00:00.000Z"),
            "2026-01-01",
            now,
            &tz,
        );
        assert!(!w.long);
        assert_eq!(w.from, "2026-11-21");
        assert_eq!(
            w.since, "2026-11-20T13:00:00.000Z",
            "midnight in Sydney, in daylight saving"
        );

        let w = window(
            &state(last_ok, "2026-12-20T02:59:59.999Z"),
            "2026-12-01",
            now,
            &tz,
        );
        assert!(w.long, "a long read more than a day old comes round again");
        assert_eq!(w.from, "2026-12-01", "never before the cut-over");

        let w = window(&state(last_ok, "not a time"), "2026-12-01", now, &tz);
        assert!(w.long);

        let silent = state("2026-08-23T03:00:00.000Z", "2026-08-23T03:00:00.000Z");
        let w = window(&silent, "2026-01-01", now, &tz);
        assert!(w.long);
        assert_eq!(
            w.from, "2026-07-24",
            "silent for 120 days, from 30 before the last read"
        );
        let w = window(&silent, "2026-08-01", now, &tz);
        assert_eq!(w.from, "2026-08-01", "never before the cut-over");
    }

    #[test]
    fn a_partner_whose_token_did_not_answer_keeps_the_accounts_it_last_listed() {
        let state = State {
            partners: BTreeMap::from([
                ("A".into(), vec!["a-1".into(), "a-2".into()]),
                ("B".into(), vec!["b-1".into()]),
            ]),
            ..State::default()
        };
        let lists = BTreeMap::from([(
            "B",
            vec![
                account("b-1", "Spending", Ownership::Individual),
                account("b-2", "Saver", Ownership::Individual),
                account("j-1", "2Up Spending", Ownership::Joint),
            ],
        )]);
        assert_eq!(
            owners(&state, &lists),
            BTreeMap::from([("A", vec!["a-1", "a-2"]), ("B", vec!["b-1", "b-2"])])
        );
    }

    #[test]
    fn counts_are_plural_unless_one() {
        assert_eq!(plural(1, "account"), "1 account");
        assert_eq!(plural(0, "settled transaction"), "0 settled transactions");
    }
}
