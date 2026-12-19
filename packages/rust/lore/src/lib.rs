//! Lore's pure note logic, with no I/O: the wikilinks of a note, its word and task counts, its
//! preview, and the 3-way line merge a save from a stale base goes through.
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod merge;
mod text;

pub use merge::{EDIT_BUDGET, Merge, Region, merge, words_changed};
pub use text::{Link, Tasks, links, preview, tasks, utf16_len, word_count};
