//! argparse-compatible CLI surface.
//!
//! The Python daemon accepts an optional command and an optional JSON payload;
//! anything else is an argparse error. Help text and exit codes are frozen in
//! `cli` of the protocol fixture.

pub const PROG: &str = "end4-kwin-bridge";
pub const USAGE_LINE: &str = "usage: end4-kwin-bridge [-h] [command] [payload]";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    Daemon,
    Client {
        command: String,
        payload: Option<String>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ParseOutcome {
    Run(Action),
    Help,
    Error(String),
}

pub fn help_text() -> String {
    [
        USAGE_LINE,
        "",
        "positional arguments:",
        "  command",
        "  payload",
        "",
        "options:",
        "  -h, --help  show this help message and exit",
        "",
    ]
    .join("\n")
}

pub fn parse(args: &[String]) -> ParseOutcome {
    let mut positionals: Vec<&str> = Vec::new();
    let mut unrecognized: Vec<&str> = Vec::new();
    let mut options_open = true;

    for arg in args {
        if options_open && arg == "--" {
            options_open = false;
            continue;
        }
        if options_open && (arg == "-h" || arg == "--help") {
            return ParseOutcome::Help;
        }
        if options_open && arg.starts_with('-') && arg.len() > 1 {
            unrecognized.push(arg);
            continue;
        }
        positionals.push(arg);
    }

    if positionals.len() > 2 {
        unrecognized.extend(positionals.drain(2..));
    }
    if !unrecognized.is_empty() {
        return ParseOutcome::Error(format!(
            "unrecognized arguments: {}",
            unrecognized.join(" ")
        ));
    }

    match positionals.first() {
        None => ParseOutcome::Run(Action::Daemon),
        Some(command) if *command == "daemon" => ParseOutcome::Run(Action::Daemon),
        Some(command) => ParseOutcome::Run(Action::Client {
            command: command.to_string(),
            payload: positionals.get(1).map(|value| value.to_string()),
        }),
    }
}
