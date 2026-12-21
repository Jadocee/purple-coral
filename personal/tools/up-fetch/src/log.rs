use std::io::Write;

/// The run's only output, in the style of the repository's scripts: a tag
/// of five characters, then the line. Each line is a count, a date or a
/// name the household chose, never an amount or a payee, since the
/// journal of personal-household.service keeps it for months.
#[derive(Default)]
pub struct Log {
    failures: usize,
}

impl Log {
    /// What holds.
    pub fn ok(&self, message: &str) {
        say("OK", message);
    }

    /// Worth knowing, and not a failure.
    pub fn note(&self, message: &str) {
        say("note", message);
    }

    /// What is wrong, after which the run exits non-zero.
    pub fn fail(&mut self, message: &str) {
        self.failures += 1;
        say("FAIL", message);
    }

    /// Whether any failure was reported.
    pub fn failed(&self) -> bool {
        self.failures > 0
    }
}

fn say(tag: &str, message: &str) {
    let _ = writeln!(std::io::stdout().lock(), "{tag:<5} {message}");
}
