//! GitHub through the `gh` command, which keeps the sign-in in the Keychain. Read-only: GET and GraphQL queries.

use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::{Error, Result};

/// A request that takes longer has lost its connection.
const TIMEOUT: Duration = Duration::from_secs(45);
/// Where `gh` is when the app's own PATH, set by launchd, does not have it.
const PLACES: [&str; 3] = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"];

pub(crate) struct Account {
    pub login: String,
    token: String,
}

pub(crate) struct Gh {
    path: PathBuf,
}

impl Gh {
    pub fn find() -> Result<Gh> {
        PLACES
            .iter()
            .map(PathBuf::from)
            .find(|path| path.exists())
            .map(|path| Gh { path })
            .ok_or_else(|| Error::GitHub("the gh command is not installed (brew install gh)".into()))
    }

    /// Every account signed in to github.com.
    pub fn accounts(&self) -> Result<Vec<Account>> {
        let status = self.run(&["auth", "status", "--json", "hosts"], None, None)?;
        let status: Value = serde_json::from_str(&status).unwrap_or_default();
        let mut logins: Vec<&str> = status["hosts"]["github.com"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|account| account["login"].as_str())
            .collect();
        logins.sort();
        logins.dedup();
        let accounts: Vec<Account> = logins.into_iter().filter_map(|login| self.account(login).ok()).collect();
        if accounts.is_empty() {
            return Err(Error::GitHub("gh is not signed in (gh auth login)".into()));
        }
        Ok(accounts)
    }

    pub fn account(&self, login: &str) -> Result<Account> {
        let token = self.run(&["auth", "token", "--user", login], None, None)?.trim().to_owned();
        Ok(Account { login: login.to_owned(), token })
    }

    pub fn get(&self, account: &Account, path: &str) -> Result<Value> {
        let out = self.run(&["api", path], Some(&account.token), None)?;
        serde_json::from_str(&out).map_err(|e| Error::GitHub(e.to_string()))
    }

    /// The `data` of a query. A repository the account cannot see is null in it, not an error.
    pub fn graphql(&self, account: &Account, query: &str) -> Result<Value> {
        let body = serde_json::json!({ "query": query }).to_string();
        let out = self.run(&["api", "graphql", "--input", "-"], Some(&account.token), Some(&body))?;
        let mut reply: Value = serde_json::from_str(&out).map_err(|e| Error::GitHub(e.to_string()))?;
        let hidden = |e: &Value| e["type"] == "NOT_FOUND" || e["type"] == "FORBIDDEN";
        match reply["errors"].as_array().and_then(|errors| errors.iter().find(|e| !hidden(e))) {
            Some(error) => Err(Error::GitHub(error["message"].as_str().unwrap_or("query failed").to_owned())),
            None if reply["data"].is_object() => Ok(reply["data"].take()),
            None => Err(Error::GitHub("no data".into())),
        }
    }

    fn run(&self, args: &[&str], token: Option<&str>, input: Option<&str>) -> Result<String> {
        let failed = |e: std::io::Error| Error::GitHub(e.to_string());
        let mut command = Command::new(&self.path);
        // A token in the environment would hide the accounts gh has signed in.
        command.args(args).env_remove("GH_TOKEN").env_remove("GITHUB_TOKEN").env("GH_PROMPT_DISABLED", "1");
        if let Some(token) = token {
            command.env("GH_TOKEN", token);
        }
        let mut child =
            command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(failed)?;
        let mut stdin = child.stdin.take().expect("piped");
        stdin.write_all(input.unwrap_or_default().as_bytes()).map_err(failed)?;
        drop(stdin);
        // Read while waiting: a full pipe would stop gh from ever finishing.
        let (mut stdout, mut stderr) = (child.stdout.take().expect("piped"), child.stderr.take().expect("piped"));
        let out = std::thread::spawn(move || {
            let mut bytes = vec![];
            stdout.read_to_end(&mut bytes).map(|_| bytes)
        });
        let err = std::thread::spawn(move || {
            let mut text = String::new();
            stderr.read_to_string(&mut text).map(|_| text)
        });
        let start = Instant::now();
        let status = loop {
            if let Some(status) = child.try_wait().map_err(failed)? {
                break status;
            }
            if start.elapsed() > TIMEOUT {
                let _ = child.kill();
                let _ = child.wait();
                return Err(Error::GitHub("no answer".into()));
            }
            std::thread::sleep(Duration::from_millis(20));
        };
        let out = String::from_utf8_lossy(&out.join().expect("reader").map_err(failed)?).into_owned();
        // A GraphQL reply that is partly errors exits 1 with its data still printed.
        if status.success() || out.starts_with("{\"data\":{") {
            return Ok(out);
        }
        let err = err.join().expect("reader").unwrap_or_default();
        Err(Error::GitHub(err.lines().next().unwrap_or("gh failed").to_owned()))
    }
}
