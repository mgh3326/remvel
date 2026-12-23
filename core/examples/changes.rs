//! Syncs and prints the changes of real repositories, with a database of its own:
//!     cargo run --release --example changes -- /tmp/changes.sqlite 3 ~/work
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use remvel_core::{ChangeRules, Remvel};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [db, days, folders @ ..] = &args[..] else { panic!("DATABASE DAYS FOLDER…") };
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as i64;
    let since = now - days.parse::<i64>().expect("days") * 86_400_000;
    let store = Remvel::open(db.clone()).unwrap();
    let start = Instant::now();
    let sync = store.sync_changes(folders.to_vec(), since, now).unwrap();
    println!("{} repositories in {:?}, failed: {:?}", sync.repos, start.elapsed(), sync.failed);
    for bot in sync.bots {
        println!("{} {}: {} commits", bot.repo, bot.author, bot.count);
    }
    let rules = ChangeRules { phrases: vec![], paths: vec!["db/migrate/".into(), ".github/workflows/".into()] };
    for listed in store.changes(String::new(), rules, since).unwrap() {
        let c = listed.change;
        let id = c.number.map_or("push".into(), |n| format!("#{n}"));
        println!(
            "{:<28} {:?} {id:<6} {:<16} {} +{} -{} {:?}",
            c.repo, c.state, c.author, c.title, c.added, c.deleted, listed.reasons
        );
        for p in c.pointers {
            println!(
                "      ↳ {} known={} +{} commits, -{} commits, {} files +{} -{}",
                p.path,
                p.known,
                p.gained.len(),
                p.lost,
                p.files,
                p.added,
                p.deleted
            );
        }
    }
}
