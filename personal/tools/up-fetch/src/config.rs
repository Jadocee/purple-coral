use std::path::PathBuf;

use jiff::civil::Date;
use jiff::tz::TimeZone;
use up_banking::{BaseUrl, Token, UP_API};

/// A partner fed by their own token.
#[derive(Debug)]
pub struct Partner {
    pub key: &'static str,
    pub name: String,
    pub token: Token,
    /// Each Up account by its name in the Up app, with the Actual account
    /// it feeds, in the order the variable lists them. Empty for a token
    /// given only to read the joint accounts.
    pub accounts: Vec<(String, String)>,
    /// The cut-over date: nothing before it is read.
    pub since: String,
}

/// The joint accounts, such as 2Up, which either partner's token sees.
#[derive(Debug)]
pub struct Joint {
    pub accounts: Vec<(String, String)>,
    pub since: String,
}

/// What up-fetch needs, read from the environment Compose gives it.
#[derive(Debug)]
pub struct Config {
    pub feeds_dir: PathBuf,
    pub base: BaseUrl,
    pub tz: TimeZone,
    pub partners: Vec<Partner>,
    pub joint: Option<Joint>,
}

fn is_space(c: char) -> bool {
    c.is_whitespace() || c == '\u{feff}'
}

/// A real day as YYYY-MM-DD.
pub fn is_date(s: &str) -> bool {
    let b = s.as_bytes();
    let digits = |r: std::ops::Range<usize>| b[r].iter().all(u8::is_ascii_digit);
    b.len() == 10
        && b[4] == b'-'
        && b[7] == b'-'
        && digits(0..4)
        && digits(5..7)
        && digits(8..10)
        && s.parse::<Date>().is_ok()
}

/// A partner's Up accounts, as HOUSEHOLD_<X>_UP_ACCOUNTS writes them: `Up
/// name=Actual name`, comma-separated.
pub fn parse_up_accounts(
    raw: &str,
    name: &str,
    problems: &mut Vec<String>,
) -> Vec<(String, String)> {
    let mut accounts: Vec<(String, String)> = Vec::new();
    if raw.is_empty() {
        return accounts;
    }
    for pair in raw.split(',') {
        let parts: Vec<&str> = pair.split('=').map(|s| s.trim_matches(is_space)).collect();
        let [up, actual] = parts[..] else {
            problems.push(format!(
                "{name} has \"{}\", not \"Up name=Actual name\"",
                pair.trim_matches(is_space)
            ));
            continue;
        };
        if up.is_empty() || actual.is_empty() {
            problems.push(format!(
                "{name} has \"{}\", not \"Up name=Actual name\"",
                pair.trim_matches(is_space)
            ));
            continue;
        }
        match accounts.iter_mut().find(|(u, _)| u == up) {
            Some(existing) => {
                problems.push(format!("{name} names the Up account {up} twice"));
                existing.1 = actual.to_owned();
            }
            None => accounts.push((up.to_owned(), actual.to_owned())),
        }
    }
    let mut into: Vec<&str> = accounts.iter().map(|(_, a)| a.as_str()).collect();
    into.sort_unstable();
    if into.windows(2).any(|w| w[0] == w[1]) {
        problems.push(format!(
            "{name} feeds two Up accounts into one Actual account"
        ));
    }
    accounts
}

impl Config {
    /// Reads and checks what up-fetch needs: for each partner fed, a token,
    /// the accounts and the cut-over date. A partner with neither a token
    /// nor accounts is not fed. Every problem is named at once.
    pub fn read(env: impl Fn(&str) -> Option<String>) -> Result<Config, Vec<String>> {
        let get = |name: &str| {
            env(name)
                .map(|v| v.trim_matches(is_space).to_owned())
                .unwrap_or_default()
        };
        let mut problems = Vec::new();

        let joint_raw = get("HOUSEHOLD_JOINT_UP_ACCOUNTS");
        let mut joint = None;
        if !joint_raw.is_empty() {
            let accounts =
                parse_up_accounts(&joint_raw, "HOUSEHOLD_JOINT_UP_ACCOUNTS", &mut problems);
            let since = get("HOUSEHOLD_JOINT_UP_SINCE");
            if since.is_empty() {
                problems.push(
                    "HOUSEHOLD_JOINT_UP_SINCE is empty, and HOUSEHOLD_JOINT_UP_ACCOUNTS is set"
                        .into(),
                );
            } else if !is_date(&since) {
                problems.push(format!(
                    "HOUSEHOLD_JOINT_UP_SINCE={since} is not a date as YYYY-MM-DD"
                ));
            }
            joint = Some(Joint { accounts, since });
        }

        let mut partners = Vec::new();
        for key in ["A", "B"] {
            let token = get(&format!("HOUSEHOLD_{key}_UP_TOKEN"));
            let raw = get(&format!("HOUSEHOLD_{key}_UP_ACCOUNTS"));
            if token.is_empty() && raw.is_empty() {
                continue;
            }
            if token.is_empty() {
                problems.push(format!(
                    "HOUSEHOLD_{key}_UP_TOKEN is empty, and HOUSEHOLD_{key}_UP_ACCOUNTS is set"
                ));
            }
            if token.chars().any(is_space) {
                problems.push(format!(
                    "HOUSEHOLD_{key}_UP_TOKEN holds a space: copy the token alone"
                ));
            } else if !token.is_empty() && Token::new(token.as_str()).is_err() {
                problems.push(format!("HOUSEHOLD_{key}_UP_TOKEN holds a character no Up token has: copy the token alone"));
            }
            let accounts =
                parse_up_accounts(&raw, &format!("HOUSEHOLD_{key}_UP_ACCOUNTS"), &mut problems);
            if raw.is_empty() && joint.is_none() {
                problems.push(format!(
                    "HOUSEHOLD_{key}_UP_ACCOUNTS is empty, and HOUSEHOLD_{key}_UP_TOKEN is set"
                ));
            }
            let since = get(&format!("HOUSEHOLD_{key}_UP_SINCE"));
            if !raw.is_empty() && since.is_empty() {
                problems.push(format!("HOUSEHOLD_{key}_UP_SINCE is empty"));
            } else if !since.is_empty() && !is_date(&since) {
                problems.push(format!(
                    "HOUSEHOLD_{key}_UP_SINCE={since} is not a date as YYYY-MM-DD"
                ));
            }
            let name = get(&format!("HOUSEHOLD_{key}_NAME"));
            let name = if name.is_empty() {
                format!("partner {key}")
            } else {
                name
            };
            partners.push((key, name, Token::new(token).ok(), accounts, since));
        }
        if partners.is_empty() {
            problems.push("HOUSEHOLD_A_UP_TOKEN and HOUSEHOLD_B_UP_TOKEN are both empty, so there is nothing to fetch".into());
        }

        let url = get("HOUSEHOLD_UP_API_URL");
        let url = if url.is_empty() {
            UP_API
        } else {
            url.trim_end_matches('/')
        };
        let base = BaseUrl::parse(url);
        if base.is_err() {
            problems.push(format!(
                "HOUSEHOLD_UP_API_URL={url} is neither https nor this machine's loopback"
            ));
        }

        let zone = get("TZ");
        let tz = if zone.is_empty() {
            problems.push(
                "TZ is empty: set it to the household's time zone, such as Australia/Sydney".into(),
            );
            None
        } else {
            let tz = TimeZone::try_system_with_tz_env(Some(zone.as_bytes())).ok();
            if tz.is_none() {
                problems.push(format!("TZ={zone} is not a time zone"));
            }
            tz
        };

        let (Ok(base), Some(tz), true) = (base, tz, problems.is_empty()) else {
            return Err(problems);
        };
        let feeds_dir = get("HOUSEHOLD_FEEDS_DIR");
        Ok(Config {
            feeds_dir: PathBuf::from(if feeds_dir.is_empty() {
                "/feeds".into()
            } else {
                feeds_dir
            }),
            base,
            tz,
            partners: partners
                .into_iter()
                .map(|(key, name, token, accounts, since)| Partner {
                    key,
                    name,
                    token: token.expect("a partner without a valid token is a problem above"),
                    accounts,
                    since,
                })
                .collect(),
            joint,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn read(vars: &[(&str, &str)]) -> Result<Config, Vec<String>> {
        let env: HashMap<String, String> = vars
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect();
        Config::read(|name| env.get(name).cloned())
    }

    const FED: &[(&str, &str)] = &[
        ("TZ", "Australia/Sydney"),
        ("HOUSEHOLD_A_NAME", "Alice"),
        ("HOUSEHOLD_A_UP_TOKEN", " up:yeah:alice "),
        (
            "HOUSEHOLD_A_UP_ACCOUNTS",
            "Spending = Up Spending, Saver=Up Saver",
        ),
        ("HOUSEHOLD_A_UP_SINCE", "2026-10-01"),
    ];

    #[test]
    fn a_fed_partner_is_read_with_defaults_for_the_rest() {
        let config = read(FED).unwrap();
        assert_eq!(config.feeds_dir, PathBuf::from("/feeds"));
        assert_eq!(config.base.as_str(), UP_API);
        assert_eq!(config.tz.iana_name(), Some("Australia/Sydney"));
        assert!(config.joint.is_none());
        let [a] = &config.partners[..] else {
            panic!("one partner")
        };
        assert_eq!(
            (a.key, a.name.as_str(), a.since.as_str()),
            ("A", "Alice", "2026-10-01")
        );
        assert_eq!(a.token, Token::new("up:yeah:alice").unwrap());
        assert_eq!(
            a.accounts,
            [
                ("Spending".into(), "Up Spending".into()),
                ("Saver".into(), "Up Saver".into())
            ]
        );
    }

    #[test]
    fn every_problem_is_named_at_once() {
        let problems = read(&[
            ("TZ", "Mars/Olympus"),
            ("HOUSEHOLD_A_UP_TOKEN", "up:yeah:é"),
            (
                "HOUSEHOLD_A_UP_ACCOUNTS",
                "Spending=Up Spending,Spending=Up Saver,Saver",
            ),
            ("HOUSEHOLD_B_UP_TOKEN", "two words"),
            ("HOUSEHOLD_B_UP_ACCOUNTS", "Spending=B Up"),
            ("HOUSEHOLD_B_UP_SINCE", "2026-02-30"),
            ("HOUSEHOLD_JOINT_UP_ACCOUNTS", "2Up=Joint Up,Bills=Joint Up"),
            ("HOUSEHOLD_UP_API_URL", "http://api.up.com.au/api/v1/"),
        ])
        .unwrap_err();
        assert_eq!(
            problems,
            [
                "HOUSEHOLD_JOINT_UP_ACCOUNTS feeds two Up accounts into one Actual account",
                "HOUSEHOLD_JOINT_UP_SINCE is empty, and HOUSEHOLD_JOINT_UP_ACCOUNTS is set",
                "HOUSEHOLD_A_UP_TOKEN holds a character no Up token has: copy the token alone",
                "HOUSEHOLD_A_UP_ACCOUNTS names the Up account Spending twice",
                "HOUSEHOLD_A_UP_ACCOUNTS has \"Saver\", not \"Up name=Actual name\"",
                "HOUSEHOLD_A_UP_SINCE is empty",
                "HOUSEHOLD_B_UP_TOKEN holds a space: copy the token alone",
                "HOUSEHOLD_B_UP_SINCE=2026-02-30 is not a date as YYYY-MM-DD",
                "HOUSEHOLD_UP_API_URL=http://api.up.com.au/api/v1 is neither https nor this machine's loopback",
                "TZ=Mars/Olympus is not a time zone",
            ]
        );
    }

    #[test]
    fn a_token_alone_needs_the_joint_accounts() {
        let alone = [
            ("TZ", "UTC"),
            ("HOUSEHOLD_B_UP_TOKEN", "up:yeah:bob"),
            ("HOUSEHOLD_B_UP_ACCOUNTS", ""),
        ];
        assert_eq!(
            read(&alone).unwrap_err(),
            ["HOUSEHOLD_B_UP_ACCOUNTS is empty, and HOUSEHOLD_B_UP_TOKEN is set"]
        );
        let mut joint = alone.to_vec();
        joint.extend([
            ("HOUSEHOLD_JOINT_UP_ACCOUNTS", "2Up Spending=Joint Up"),
            ("HOUSEHOLD_JOINT_UP_SINCE", "2026-10-01"),
        ]);
        let config = read(&joint).unwrap();
        assert_eq!(config.partners[0].name, "partner B");
        assert!(config.partners[0].accounts.is_empty());
        assert_eq!(
            config.joint.unwrap().accounts,
            [("2Up Spending".into(), "Joint Up".into())]
        );
    }

    #[test]
    fn nothing_to_fetch_and_no_time_zone_are_problems() {
        assert_eq!(
            read(&[
                ("HOUSEHOLD_A_UP_TOKEN", ""),
                ("HOUSEHOLD_UP_API_URL", "http://127.0.0.1:8080/api/v1")
            ])
            .unwrap_err(),
            [
                "HOUSEHOLD_A_UP_TOKEN and HOUSEHOLD_B_UP_TOKEN are both empty, so there is nothing to fetch",
                "TZ is empty: set it to the household's time zone, such as Australia/Sydney",
            ]
        );
    }

    #[test]
    fn dates_are_real_days() {
        for good in ["2026-10-01", "2024-02-29", "0000-01-01"] {
            assert!(is_date(good), "{good}");
        }
        for bad in [
            "2026-02-29",
            "2026-13-01",
            "2026-1-01",
            "2026-10-01T00:00",
            "２026-10-01",
            "",
        ] {
            assert!(!is_date(bad), "{bad}");
        }
    }
}
