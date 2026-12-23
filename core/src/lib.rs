//! Clipboard history core: storage, ingest-time preprocessing, search.
//!
//! The UI never touches raw pasteboard blobs except to paste them back.
//! Everything a list row or search needs is computed once at ingest time.

mod changes;
mod ffi;
mod github;
mod history;
mod kind;
mod notes;
mod schema;
mod search;
mod store;
mod tabs;

pub use changes::{
    BotCommits, Change, ChangeRules, ChangeState, ChangeSync, ListedChange, PointerMove, Remark, find_repos,
};
pub use ffi::{Remvel, file_paths_uti};
pub use history::Visit;
pub use kind::Kind;
pub use search::{Filter, SearchHit, SearchMode};
pub use store::{Capture, Facet, Facets, IngestResult, ItemSummary, KindFacet, Rep, Store, UTI_FILE_PATHS, pin_value};
pub use tabs::{ClosedTab, TabActivity, TabKey, TabSeen};

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum Error {
    #[error("sqlite: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("item {0} not found")]
    NotFound(i64),
    #[error("GitHub: {0}")]
    GitHub(String),
}

pub type Result<T> = std::result::Result<T, Error>;

uniffi::setup_scaffolding!();
