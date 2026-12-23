//! What landed on the main branch of the user's repositories, and what is about to: pull requests and
//! direct pushes alike, for the changes list. The checkouts under chosen folders only say which
//! repositories to follow; everything else is read from GitHub through the `gh` command, which holds
//! the sign-in. Nothing is fetched into a checkout or written to GitHub.
//! A moved submodule pointer is one changed line in git; here it carries the commits it stands for.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use rusqlite::{OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::github::{Account, Gh};
use crate::{Result, Store};

/// Merged and pushed changes are kept this long after they landed.
const MAX_AGE_MS: i64 = 60 * 24 * 60 * 60 * 1000;
/// Requests to GitHub at a time.
const JOBS: usize = 6;
/// More changed lines than this is worth a look for its size alone.
const LARGE: i64 = 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum ChangeState {
    /// A pull request not merged yet.
    Open,
    Merged,
    /// Pushed to the main branch without a pull request.
    Pushed,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Change {
    /// "owner/name#12" for a pull request, "owner/name@sha" for a push.
    pub id: String,
    /// "owner/name".
    pub repo: String,
    /// The signed-in GitHub account that can read it.
    pub account: String,
    pub number: Option<i64>,
    pub state: ChangeState,
    pub draft: bool,
    /// The commit it ends in. A new one makes a seen pull request unseen.
    pub head: String,
    pub author: String,
    /// By one of the signed-in accounts.
    pub mine: bool,
    /// By an automation, such as one that updates dependencies.
    pub bot: bool,
    /// When it landed, or an open one was last updated. Unix ms.
    pub at: i64,
    pub title: String,
    pub body: String,
    pub url: String,
    pub files: i64,
    pub added: i64,
    pub deleted: i64,
    /// The first 100.
    pub paths: Vec<String>,
    pub pointers: Vec<PointerMove>,
    pub checks_failed: bool,
}

/// A submodule moved from one commit to another.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct PointerMove {
    pub path: String,
    /// The comparison on GitHub; empty when the submodule is not on GitHub.
    pub url: String,
    /// False when GitHub could not compare the two commits.
    pub known: bool,
    /// Titles of the commits it gained, newest first.
    pub gained: Vec<String>,
    /// Commits it lost: the pointer went back, or over to another branch.
    pub lost: i64,
    pub files: i64,
    pub added: i64,
    pub deleted: i64,
}

/// A change as the list shows it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ListedChange {
    pub change: Change,
    pub seen: bool,
    /// Why it deserves a look: "1,204 lines", "db/migrate/". Empty for the rest.
    pub reasons: Vec<String>,
    /// Whether to point it out. The user knows the size of their own work, and an automation's is routine.
    pub attention: bool,
}

/// What the user wants pointed out.
#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct ChangeRules {
    /// Text in a description, such as a risk label the team writes there.
    pub phrases: Vec<String>,
    /// Parts of a changed file's path.
    pub paths: Vec<String>,
}

/// Commits by an automation, which are only worth a count.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BotCommits {
    pub repo: String,
    pub author: String,
    pub count: i64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ChangeSync {
    /// Repositories read.
    pub repos: i64,
    /// Those that could not be read this time; their changes stay as they were.
    pub failed: Vec<String>,
    pub bots: Vec<BotCommits>,
}

/// Something said on a pull request: a review, a comment on a line, or a comment on the whole.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Remark {
    pub author: String,
    pub text: String,
    /// The file it is about; empty for the whole pull request.
    pub path: String,
    /// Its thread was marked resolved.
    pub resolved: bool,
}

/// What one sync read, before it is stored.
#[derive(Debug, Default)]
pub(crate) struct Fetched {
    pub changes: Vec<Change>,
    pub read: Vec<String>,
    pub failed: Vec<String>,
    pub bots: Vec<BotCommits>,
}

// MARK: Which repositories

/// GitHub repositories ("owner/name") checked out directly inside `folders`.
/// Worktrees of one repository, and clones of one remote, count once.
pub fn find_repos(folders: &[PathBuf]) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut names: Vec<String> = folders
        .iter()
        .filter_map(|folder| std::fs::read_dir(folder).ok())
        .flat_map(|entries| entries.filter_map(|e| origin(&e.ok()?.path())))
        .filter(|name| seen.insert(name.to_lowercase()))
        .collect();
    names.sort();
    names
}

/// The GitHub repository a checkout or worktree came from, read from its config file.
fn origin(dir: &Path) -> Option<String> {
    let mut git = dir.join(".git");
    if git.is_file() {
        // A worktree's `.git` is a file naming "<repository>/.git/worktrees/<name>".
        let link = std::fs::read_to_string(&git).ok()?;
        git = dir.join(link.strip_prefix("gitdir:")?.trim()).parent()?.parent()?.to_owned();
    }
    let config = std::fs::read_to_string(git.join("config")).ok()?;
    let section = config.split("[remote \"origin\"]").nth(1)?.split("\n[").next()?;
    github_name(ini_value(section, "url")?)
}

fn ini_value<'a>(section: &'a str, key: &str) -> Option<&'a str> {
    section.lines().find_map(|line| {
        let (name, value) = line.split_once('=')?;
        (name.trim() == key).then_some(value.trim())
    })
}

/// "owner/name" from a GitHub address, over HTTPS or SSH.
fn github_name(url: &str) -> Option<String> {
    let (_, name) = url.split_once("github.com")?;
    let name = name.trim_start_matches([':', '/']).trim_end_matches('/').trim_end_matches(".git");
    let plain = |c: char| c.is_ascii_alphanumeric() || "-_./".contains(c);
    (name.split('/').count() == 2 && name.chars().all(plain)).then(|| name.to_owned())
}

/// Submodule path → "owner/name", from a `.gitmodules` file. "../name.git" is relative to `repo`'s owner.
fn submodules(repo: &str, gitmodules: &str) -> HashMap<String, String> {
    let owner = repo.split('/').next().unwrap_or_default();
    gitmodules
        .split("[submodule ")
        .skip(1)
        .filter_map(|section| {
            let url = ini_value(section, "url")?;
            let name = match url.strip_prefix("../") {
                Some(name) => format!("{owner}/{}", name.trim_end_matches(".git")),
                None => github_name(url).unwrap_or_default(),
            };
            Some((ini_value(section, "path")?.to_owned(), name))
        })
        .collect()
}

// MARK: Reading GitHub

/// Reads what landed since `since` (Unix ms) and what is open in the repositories the user can push to.
/// `known` holds changes read before: a landed one never changes, so its details are not read again.
pub(crate) fn fetch(gh: &Gh, folders: &[PathBuf], since: i64, known: &HashMap<String, Change>) -> Result<Fetched> {
    let names = find_repos(folders);
    let accounts = gh.accounts()?;
    let mut owned: Vec<(String, &Account)> = vec![];
    let mut left = names;
    for account in &accounts {
        if left.is_empty() {
            break;
        }
        let writable = writable(gh, account, &left)?;
        let (mine, rest) = left.into_iter().partition(|name| writable.contains(name));
        owned.extend(Vec::into_iter(mine).map(|name| (name, account)));
        left = rest;
    }
    let logins: HashSet<&str> = accounts.iter().map(|a| a.login.as_str()).collect();
    let results = parallel(&owned, |(name, account)| fetch_repo(gh, account, name, since, known, &logins));
    let mut all = Fetched::default();
    for ((name, _), result) in owned.iter().zip(results) {
        match result {
            Ok((changes, bots)) => {
                all.changes.extend(changes);
                all.bots.extend(bots);
                all.read.push(name.clone());
            }
            Err(_) => all.failed.push(name.clone()),
        }
    }
    Ok(all)
}

/// Those of `names` the account can push to: a clone of someone else's project is not the user's to follow.
fn writable(gh: &Gh, account: &Account, names: &[String]) -> Result<HashSet<String>> {
    let mut found = HashSet::new();
    for chunk in names.chunks(50) {
        let fields: String = chunk
            .iter()
            .enumerate()
            .filter_map(|(i, name)| {
                let (owner, name) = name.split_once('/')?;
                Some(format!("r{i}: repository(owner: \"{owner}\", name: \"{name}\") {{ viewerPermission }} "))
            })
            .collect();
        let data = gh.graphql(account, &format!("query {{ {fields} }}"))?;
        for (i, name) in chunk.iter().enumerate() {
            if matches!(data[format!("r{i}")]["viewerPermission"].as_str(), Some("ADMIN" | "MAINTAIN" | "WRITE")) {
                found.insert(name.clone());
            }
        }
    }
    Ok(found)
}

const PULL_REQUEST: &str = "number title body url isDraft merged updatedAt headRefOid additions deletions changedFiles
    author { __typename login } files(first: 100) { nodes { path } }
    commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }";

type RepoChanges = (Vec<Change>, Vec<BotCommits>);

fn fetch_repo(
    gh: &Gh,
    account: &Account,
    repo: &str,
    since: i64,
    known: &HashMap<String, Change>,
    logins: &HashSet<&str>,
) -> Result<RepoChanges> {
    let (owner, name) = repo.split_once('/').unwrap_or_default();
    let head = format!("repository(owner: \"{owner}\", name: \"{name}\")");
    let since = iso(since);
    let mut commits: Vec<Value> = vec![];
    let mut first = Value::Null;
    let mut after = String::new();
    loop {
        // The first page also brings the open pull requests and the submodules' addresses.
        let extra = if commits.is_empty() {
            format!(
                "object(expression: \"HEAD:.gitmodules\") {{ ... on Blob {{ text }} }}
                 pullRequests(states: [OPEN], first: 30, orderBy: {{field: UPDATED_AT, direction: DESC}}) {{
                     nodes {{ {PULL_REQUEST} }} }}"
            )
        } else {
            String::new()
        };
        let data = gh.graphql(
            account,
            &format!(
                "query {{ {head} {{ {extra} defaultBranchRef {{ name target {{ ... on Commit {{
                     history(first: 100, since: \"{since}\"{after}) {{ pageInfo {{ hasNextPage endCursor }} nodes {{
                         oid messageHeadline messageBody committedDate parents {{ totalCount }}
                         author {{ name user {{ login }} }}
                         associatedPullRequests(first: 5) {{ nodes {{ number merged baseRefName }} }}
                     }} }} }} }} }} }} }}"
            ),
        )?;
        let page = data["repository"].clone();
        let history = page["defaultBranchRef"]["target"]["history"].clone();
        commits.extend(list(&history["nodes"]).iter().cloned());
        if first.is_null() {
            first = page;
        }
        if history["pageInfo"]["hasNextPage"] != true {
            break;
        }
        after = format!(", after: \"{}\"", text(&history["pageInfo"]["endCursor"]));
    }

    let branch = text(&first["defaultBranchRef"]["name"]);
    let reader = Reader { gh, account, repo, logins, modules: submodules(repo, &text(&first["object"]["text"])) };
    let mut changes = vec![];
    for pr in list(&first["pullRequests"]["nodes"]) {
        let mut change = reader.pull_request(pr, millis(&pr["updatedAt"]));
        reader.follow_pointers(&mut change, known)?;
        changes.push(change);
    }

    // A pull request lands as one or many commits; it is one change, landed with its last commit.
    let mut landed: BTreeMap<i64, i64> = BTreeMap::new();
    let mut bots: BTreeMap<String, i64> = BTreeMap::new();
    for commit in &commits {
        let author = reader.author(commit);
        if is_bot(&author) {
            *bots.entry(author).or_default() += 1;
            continue;
        }
        let at = millis(&commit["committedDate"]);
        let pr = list(&commit["associatedPullRequests"]["nodes"])
            .iter()
            .find(|pr| pr["merged"] == true && pr["baseRefName"] == branch.as_str());
        if let Some(number) = pr.and_then(|pr| pr["number"].as_i64()) {
            let last = landed.entry(number).or_default();
            *last = at.max(*last);
        } else if commit["parents"]["totalCount"].as_i64() < Some(2) {
            // A merge made while pushing says nothing its commits do not.
            changes.push(match known.get(&format!("{repo}@{}", text(&commit["oid"]))) {
                Some(change) => change.clone(),
                None => reader.push(commit, author, at)?,
            });
        }
    }
    let unread: Vec<i64> = landed
        .iter()
        .filter_map(|(number, at)| match known.get(&format!("{repo}#{number}")) {
            Some(change) if change.state == ChangeState::Merged => {
                changes.push(Change { at: *at, ..change.clone() });
                None
            }
            _ => Some(*number),
        })
        .collect();
    for chunk in unread.chunks(10) {
        let fields: String =
            chunk.iter().map(|n| format!("p{n}: pullRequest(number: {n}) {{ {PULL_REQUEST} }} ")).collect();
        let data = gh.graphql(account, &format!("query {{ {head} {{ {fields} }} }}"))?;
        for number in chunk {
            let mut change = reader.pull_request(&data["repository"][format!("p{number}")], landed[number]);
            reader.follow_pointers(&mut change, known)?;
            changes.push(change);
        }
    }
    let bots = bots.into_iter().map(|(author, count)| BotCommits { repo: repo.to_owned(), author, count }).collect();
    Ok((changes, bots))
}

struct Reader<'a> {
    gh: &'a Gh,
    account: &'a Account,
    repo: &'a str,
    logins: &'a HashSet<&'a str>,
    /// Submodule path → "owner/name".
    modules: HashMap<String, String>,
}

impl Reader<'_> {
    /// The GitHub account behind a commit, or the name git recorded.
    fn author(&self, commit: &Value) -> String {
        let login = text(&commit["author"]["user"]["login"]);
        if login.is_empty() { text(&commit["author"]["name"]) } else { login }
    }

    fn pull_request(&self, pr: &Value, at: i64) -> Change {
        let number = pr["number"].as_i64().unwrap_or_default();
        let author = text(&pr["author"]["login"]);
        let merged = pr["merged"] == true;
        let checks = &list(&pr["commits"]["nodes"]).first().map(|c| c["commit"]["statusCheckRollup"]["state"].clone());
        Change {
            id: format!("{}#{number}", self.repo),
            repo: self.repo.to_owned(),
            account: self.account.login.clone(),
            number: Some(number),
            state: if merged { ChangeState::Merged } else { ChangeState::Open },
            draft: pr["isDraft"] == true,
            head: text(&pr["headRefOid"]),
            mine: self.logins.contains(author.as_str()),
            bot: pr["author"]["__typename"] == "Bot" || is_bot(&author),
            author,
            at,
            title: text(&pr["title"]),
            body: text(&pr["body"]),
            url: text(&pr["url"]),
            files: pr["changedFiles"].as_i64().unwrap_or_default(),
            added: pr["additions"].as_i64().unwrap_or_default(),
            deleted: pr["deletions"].as_i64().unwrap_or_default(),
            paths: list(&pr["files"]["nodes"]).iter().map(|f| text(&f["path"])).collect(),
            pointers: vec![],
            checks_failed: !merged && checks.as_ref().is_some_and(|s| s == "FAILURE" || s == "ERROR"),
        }
    }

    fn push(&self, commit: &Value, author: String, at: i64) -> Result<Change> {
        let sha = text(&commit["oid"]);
        let detail = self.gh.get(self.account, &format!("repos/{}/commits/{sha}", self.repo))?;
        let files = list(&detail["files"]);
        Ok(Change {
            id: format!("{}@{sha}", self.repo),
            repo: self.repo.to_owned(),
            account: self.account.login.clone(),
            number: None,
            state: ChangeState::Pushed,
            draft: false,
            head: sha,
            mine: self.logins.contains(author.as_str()),
            bot: false,
            author,
            at,
            title: text(&commit["messageHeadline"]),
            body: text(&commit["messageBody"]),
            url: text(&detail["html_url"]),
            files: files.len() as i64,
            added: detail["stats"]["additions"].as_i64().unwrap_or_default(),
            deleted: detail["stats"]["deletions"].as_i64().unwrap_or_default(),
            paths: files.iter().take(100).map(|f| text(&f["filename"])).collect(),
            pointers: self.pointers(files),
            checks_failed: false,
        })
    }

    /// Fills in the pointers a pull request moves, unless they were read at the same commit before.
    fn follow_pointers(&self, change: &mut Change, known: &HashMap<String, Change>) -> Result<()> {
        if let Some(before) = known.get(&change.id).filter(|k| k.head == change.head) {
            change.pointers = before.pointers.clone();
        } else if change.paths.iter().any(|path| self.modules.contains_key(path)) {
            let path = format!("repos/{}/pulls/{}/files?per_page=100", self.repo, change.number.unwrap_or_default());
            change.pointers = self.pointers(list(&self.gh.get(self.account, &path)?));
        }
        Ok(())
    }

    fn pointers(&self, files: &[Value]) -> Vec<PointerMove> {
        files
            .iter()
            .filter_map(|file| {
                let (old, new) = pointer(file["patch"].as_str()?)?;
                let path = text(&file["filename"]);
                let module = self.modules.get(&path).map(String::as_str).unwrap_or_default();
                Some(self.pointer_move(path, module, &old, &new))
            })
            .collect()
    }

    fn pointer_move(&self, path: String, module: &str, old: &str, new: &str) -> PointerMove {
        let mut moved = PointerMove {
            path,
            url: String::new(),
            known: false,
            gained: vec![],
            lost: 0,
            files: 0,
            added: 0,
            deleted: 0,
        };
        if module.is_empty() {
            return moved;
        }
        moved.url = format!("https://github.com/{module}/compare/{old}...{new}");
        // A commit since rewritten away cannot be compared; the move itself still shows.
        if let Ok(diff) = self.gh.get(self.account, &format!("repos/{module}/compare/{old}...{new}")) {
            let files = list(&diff["files"]);
            let sum = |key: &str| files.iter().filter_map(|f| f[key].as_i64()).sum();
            moved.known = true;
            moved.gained = list(&diff["commits"])
                .iter()
                .rev()
                .map(|c| text(&c["commit"]["message"]).lines().next().unwrap_or_default().to_owned())
                .collect();
            moved.lost = diff["behind_by"].as_i64().unwrap_or_default();
            (moved.files, moved.added, moved.deleted) = (files.len() as i64, sum("additions"), sum("deletions"));
        }
        moved
    }
}

/// What was said on a pull request: open line threads, then reviews and comments, then resolved threads.
pub(crate) fn remarks(gh: &Gh, change: &Change) -> Result<Vec<Remark>> {
    let (Some(number), Some((owner, name))) = (change.number, change.repo.split_once('/')) else { return Ok(vec![]) };
    let account = gh.account(&change.account)?;
    let data = gh.graphql(
        &account,
        &format!(
            "query {{ repository(owner: \"{owner}\", name: \"{name}\") {{ pullRequest(number: {number}) {{
                 reviews(last: 20) {{ nodes {{ body createdAt author {{ login }} }} }}
                 comments(last: 20) {{ nodes {{ body createdAt author {{ login }} }} }}
                 reviewThreads(first: 50) {{ nodes {{ isResolved path
                     comments(first: 5) {{ nodes {{ body author {{ login }} }} }} }} }} }} }} }}"
        ),
    )?;
    let pr = &data["repository"]["pullRequest"];
    let remark = |node: &Value, path: &str, resolved: bool| Remark {
        author: text(&node["author"]["login"]),
        text: text(&node["body"]),
        path: path.to_owned(),
        resolved,
    };
    let (mut open, mut resolved) = (vec![], vec![]);
    for thread in list(&pr["reviewThreads"]["nodes"]) {
        let done = thread["isResolved"] == true;
        let into = if done { &mut resolved } else { &mut open };
        let comments = list(&thread["comments"]["nodes"]);
        into.extend(comments.iter().map(|c| remark(c, &text(&thread["path"]), done)));
    }
    let mut whole: Vec<&Value> = list(&pr["reviews"]["nodes"]).iter().chain(list(&pr["comments"]["nodes"])).collect();
    whole.retain(|node| !text(&node["body"]).trim().is_empty());
    whole.sort_by_key(|node| millis(&node["createdAt"]));
    open.extend(whole.into_iter().map(|node| remark(node, "", false)));
    open.extend(resolved);
    Ok(open)
}

/// The two commits of a submodule's one-line diff.
fn pointer(patch: &str) -> Option<(String, String)> {
    let line = |sign: &str| {
        let prefix = format!("{sign}Subproject commit ");
        patch.lines().find_map(|l| l.strip_prefix(prefix.as_str()).map(str::to_owned))
    };
    Some((line("-")?, line("+")?))
}

fn is_bot(author: &str) -> bool {
    let author = author.to_lowercase();
    author.ends_with("[bot]") || author.ends_with("-bot") || author == "github-actions" || author.contains("cicd")
}

fn text(value: &Value) -> String {
    value.as_str().unwrap_or_default().to_owned()
}

fn list(value: &Value) -> &[Value] {
    value.as_array().map(Vec::as_slice).unwrap_or_default()
}

/// Runs `work` on every item, a few at a time, keeping their order.
fn parallel<T: Sync, R: Send>(items: &[T], work: impl Fn(&T) -> R + Sync) -> Vec<R> {
    let next = Mutex::new(0..items.len());
    let done = Mutex::new(Vec::with_capacity(items.len()));
    std::thread::scope(|scope| {
        for _ in 0..JOBS.min(items.len()) {
            scope.spawn(|| {
                loop {
                    let Some(i) = next.lock().unwrap().next() else { break };
                    let result = work(&items[i]);
                    done.lock().unwrap().push((i, result));
                }
            });
        }
    });
    let mut done = done.into_inner().unwrap();
    done.sort_by_key(|(i, _)| *i);
    done.into_iter().map(|(_, result)| result).collect()
}

// MARK: Times. GitHub's are "2026-12-22T10:00:00Z", always UTC.

fn millis(value: &Value) -> i64 {
    let digits: Vec<i64> = value
        .as_str()
        .unwrap_or_default()
        .split(|c: char| !c.is_ascii_digit())
        .filter_map(|n| n.parse().ok())
        .collect();
    let [year, month, day, hour, minute, second] = digits[..] else { return 0 };
    // Days since 1970 with years starting in March, so the leap day comes last.
    let (y, m) = if month > 2 { (year, month - 3) } else { (year - 1, month + 9) };
    let days = y * 365 + y / 4 - y / 100 + y / 400 + (m * 153 + 2) / 5 + day - 1 - 719_468;
    (((days * 24 + hour) * 60 + minute) * 60 + second) * 1000
}

fn iso(ms: i64) -> String {
    let seconds = ms.div_euclid(1000);
    let (days, rest) = (seconds.div_euclid(86_400) + 719_468, seconds.rem_euclid(86_400));
    let era = days / 146_097;
    let doe = days % 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let m = (5 * doy + 2) / 153;
    let (day, month) = (doy - (153 * m + 2) / 5 + 1, if m < 10 { m + 3 } else { m - 9 });
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z", rest / 3600, rest / 60 % 60, rest % 60)
}

// MARK: Storage

impl Store {
    /// Every stored change by id, for `fetch` to skip what it need not read again.
    pub(crate) fn known_changes(&self) -> Result<HashMap<String, Change>> {
        let mut stmt = self.conn.prepare("SELECT detail FROM changes")?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        let mut known = HashMap::new();
        for row in rows {
            // A row an older version wrote in another shape is read from GitHub again.
            if let Ok(change) = serde_json::from_str::<Change>(&row?) {
                known.insert(change.id.clone(), change);
            }
        }
        Ok(known)
    }

    /// Stores what a sync read. In the repositories it read, open pull requests it no longer saw are gone.
    pub(crate) fn save_changes(&mut self, fetched: &Fetched, now: i64) -> Result<()> {
        let tx = self.conn.transaction()?;
        for repo in &fetched.read {
            let ids: Vec<&str> = fetched.changes.iter().filter(|c| &c.repo == repo).map(|c| c.id.as_str()).collect();
            tx.execute(
                "DELETE FROM changes WHERE repo = ?1 AND open AND id NOT IN (SELECT value FROM json_each(?2))",
                params![repo, serde_json::to_string(&ids).unwrap_or_default()],
            )?;
        }
        for c in &fetched.changes {
            let before: Option<String> =
                tx.query_row("SELECT head FROM changes WHERE id = ?1", [&c.id], |r| r.get(0)).optional()?;
            let moved = before.is_some_and(|head| head != c.head);
            tx.execute(
                "INSERT INTO changes (id, repo, at, open, head, detail) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT (id) DO UPDATE SET at = excluded.at, open = excluded.open, head = excluded.head,
                     detail = excluded.detail, seen_at = CASE WHEN ?7 THEN NULL ELSE seen_at END",
                params![
                    c.id,
                    c.repo,
                    c.at,
                    c.state == ChangeState::Open,
                    c.head,
                    serde_json::to_string(c).unwrap_or_default(),
                    moved
                ],
            )?;
        }
        tx.execute("DELETE FROM changes WHERE NOT open AND at < ?1", [now - MAX_AGE_MS])?;
        tx.commit()?;
        Ok(())
    }

    /// Changes holding every word of `query` in title, author, repository, number or changed path, latest first.
    pub fn changes(&self, query: &str, rules: &ChangeRules, since: i64) -> Result<Vec<ListedChange>> {
        let words: Vec<String> = query.split_whitespace().map(str::to_lowercase).collect();
        let mut stmt = self
            .conn
            .prepare("SELECT detail, seen_at FROM changes WHERE open OR at >= ?1 ORDER BY at DESC, id DESC")?;
        let rows = stmt.query_map([since], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<i64>>(1)?)))?;
        let mut found = vec![];
        for row in rows {
            let (detail, seen) = row?;
            let Ok(change) = serde_json::from_str::<Change>(&detail) else { continue };
            let text = format!("{}\n{}\n{}\n{}", change.id, change.author, change.title, change.paths.join("\n"));
            let text = text.to_lowercase();
            if words.iter().all(|w| text.contains(w)) {
                let large = is_large(&change);
                let reasons = reasons(&change, rules);
                let attention = !change.bot && reasons.len() > usize::from(large && change.mine);
                found.push(ListedChange { reasons, attention, change, seen: seen.is_some() });
            }
        }
        Ok(found)
    }

    /// Marks changes as looked at, or not when `at` is `None`.
    pub fn set_changes_seen(&mut self, ids: &[String], at: Option<i64>) -> Result<()> {
        let tx = self.conn.transaction()?;
        for id in ids {
            tx.execute("UPDATE changes SET seen_at = ?2 WHERE id = ?1", params![id, at])?;
        }
        tx.commit()?;
        Ok(())
    }
}

fn reasons(change: &Change, rules: &ChangeRules) -> Vec<String> {
    let mut reasons = vec![];
    let filled = |list: &[String]| list.iter().filter(|s| !s.trim().is_empty()).cloned().collect::<Vec<_>>();
    reasons.extend(filled(&rules.phrases).into_iter().filter(|p| change.body.contains(p.trim())));
    if change.pointers.iter().any(|p| p.lost > 0) {
        reasons.push("submodule went back".into());
    }
    if change.checks_failed {
        reasons.push("checks failed".into());
    }
    reasons.extend(filled(&rules.paths).into_iter().filter(|p| change.paths.iter().any(|c| c.contains(p.trim()))));
    if is_large(change) {
        reasons.push(format!("{} lines", lines(change)));
    }
    reasons
}

fn is_large(change: &Change) -> bool {
    lines(change) > LARGE
}

/// Changed lines, with those of the submodules it moved.
fn lines(change: &Change) -> i64 {
    change.added + change.deleted + change.pointers.iter().map(|p| p.added + p.deleted).sum::<i64>()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn change(id: &str, state: ChangeState, head: &str, at: i64) -> Change {
        Change {
            id: id.into(),
            repo: "o/app".into(),
            account: "me".into(),
            number: None,
            state,
            draft: false,
            head: head.into(),
            author: "kim".into(),
            mine: false,
            bot: false,
            at,
            title: "결제 수정".into(),
            body: String::new(),
            url: String::new(),
            files: 1,
            added: 1,
            deleted: 1,
            paths: vec!["db/migrate/1.rb".into()],
            pointers: vec![],
            checks_failed: false,
        }
    }

    fn save(store: &mut Store, changes: Vec<Change>, now: i64) {
        store.save_changes(&Fetched { changes, read: vec!["o/app".into()], ..Default::default() }, now).unwrap();
    }

    fn ids(store: &Store, query: &str) -> Vec<(String, bool)> {
        let found = store.changes(query, &ChangeRules::default(), 0).unwrap();
        found.into_iter().map(|c| (c.change.id, c.seen)).collect()
    }

    #[test]
    fn a_seen_change_stays_seen_until_it_moves() {
        let mut store = Store::open_in_memory().unwrap();
        save(
            &mut store,
            vec![change("o/app#1", ChangeState::Open, "a", 1), change("o/app#2", ChangeState::Open, "x", 2)],
            9,
        );
        store.set_changes_seen(&["o/app#1".into()], Some(9)).unwrap();
        save(&mut store, vec![change("o/app#1", ChangeState::Open, "a", 3)], 9);
        assert_eq!(ids(&store, ""), [("o/app#1".into(), true)], "#2 was closed without merging");
        save(&mut store, vec![change("o/app#1", ChangeState::Open, "b", 4)], 9);
        assert_eq!(ids(&store, ""), [("o/app#1".into(), false)], "new commits are unseen");

        // Another repository's sync, or one that failed, leaves it alone.
        store.save_changes(&Fetched { read: vec!["o/other".into()], ..Default::default() }, 9).unwrap();
        assert_eq!(ids(&store, "").len(), 1);
        save(&mut store, vec![change("o/app@old", ChangeState::Pushed, "o", 5)], MAX_AGE_MS + 6);
        assert_eq!(ids(&store, "").len(), 0, "landed changes are dropped after a while");
    }

    #[test]
    fn finds_by_words_and_says_why_to_look() {
        let mut store = Store::open_in_memory().unwrap();
        let mut big = change("o/app#1", ChangeState::Merged, "a", 1);
        big.body = "Risk: high\n".into();
        big.pointers = vec![PointerMove {
            path: "gems/lib".into(),
            url: String::new(),
            known: true,
            gained: vec![],
            lost: 2,
            files: 1,
            added: 900,
            deleted: 200,
        }];
        save(&mut store, vec![big], 2);
        assert_eq!(ids(&store, "KIM 결제 migrate").len(), 1);
        assert_eq!(ids(&store, "kim 환불").len(), 0);
        let rules = ChangeRules {
            phrases: vec!["Risk: high".into(), " ".into()],
            paths: vec!["db/migrate/".into(), "app/".into()],
        };
        assert_eq!(
            store.changes("", &rules, 0).unwrap()[0].reasons,
            ["Risk: high", "submodule went back", "db/migrate/", "1102 lines"]
        );

        let mut own = change("o/app#2", ChangeState::Merged, "b", 2);
        (own.mine, own.added) = (true, 5000);
        save(&mut store, vec![own], 2);
        let attention = |rules: &ChangeRules| store.changes("", rules, 0).unwrap()[0].attention;
        assert!(!attention(&ChangeRules::default()), "the user's own work is not pointed out for its size");
        assert!(attention(&rules));
    }

    #[test]
    fn worktrees_and_clones_count_once() {
        let tmp = tempfile::tempdir().unwrap();
        let config = |name: &str, url: &str| {
            std::fs::create_dir_all(tmp.path().join(name).join(".git/worktrees/w")).unwrap();
            let text =
                format!("[core]\n\tbare = false\n[remote \"origin\"]\n\turl = {url}\n\tfetch = x\n[branch \"main\"]\n");
            std::fs::write(tmp.path().join(name).join(".git/config"), text).unwrap();
        };
        config("app", "https://github.com/o/app.git");
        config("app-again", "git@github.com:o/App.git");
        config("elsewhere", "https://gitlab.com/o/app.git");
        std::fs::create_dir(tmp.path().join("notes")).unwrap();
        std::fs::create_dir(tmp.path().join("worktree")).unwrap();
        let link = format!("gitdir: {}\n", tmp.path().join("app/.git/worktrees/w").display());
        std::fs::write(tmp.path().join("worktree/.git"), link).unwrap();
        assert_eq!(find_repos(&[tmp.path().to_owned()]).len(), 1);
        assert_eq!(origin(&tmp.path().join("worktree")), Some("o/app".into()));
    }

    #[test]
    fn reads_submodules_and_their_moves() {
        let text = "[submodule \"a\"]\n\tpath = gems/a\n\turl = https://github.com/x/a.git\n[submodule \"b\"]\n\turl = ../b.git\n\tpath = gems/b\n";
        let modules = submodules("o/app", text);
        assert_eq!((modules["gems/a"].as_str(), modules["gems/b"].as_str()), ("x/a", "o/b"));
        assert_eq!(
            pointer("@@ -1 +1 @@\n-Subproject commit aa\n+Subproject commit bb"),
            Some(("aa".into(), "bb".into()))
        );
        assert_eq!(pointer("@@ -1 +1 @@\n-one\n+two"), None);
    }

    #[test]
    fn converts_github_times() {
        for (text, ms) in [
            ("1970-01-01T00:00:00Z", 0),
            ("2024-02-29T23:59:59Z", 1_709_251_199_000),
            ("2026-12-22T10:00:00Z", 1_797_933_600_000),
        ] {
            assert_eq!(millis(&Value::from(text)), ms);
            assert_eq!(iso(ms), text);
        }
    }

    #[test]
    fn tells_automations_from_people() {
        assert!(["dependabot[bot]", "x-platform-cicd", "github-actions", "web-team-bot"].iter().all(|a| is_bot(a)));
        assert!(!["kim", "abbott", "robot-lee"].iter().any(|a| is_bot(a)));
    }
}
