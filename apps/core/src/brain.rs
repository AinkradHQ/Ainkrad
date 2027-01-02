//! The Brain: what Core keeps of AI Sessions to learn from. The record is the search over
//! everything said in them, by its words and (with the local model, `meaning`) by what was meant.
//! The memories are the sentences the person saved, which every new session is told; `recheck`
//! marks the ones an agent's change may have made stale. The suggestions are lessons Core
//! proposes from what the person typed: a writer model words them, and the person keeps or
//! skips each.
//!
//! Privacy rule: the record is the owner's own words and their agents' answers. Never log a row's
//! body or a search query; log session ids only.

pub mod brief;
mod lasting;
pub mod meaning;
pub mod memories;
pub mod prompts;
pub mod recheck;
pub mod record;
pub mod remember;
pub mod remind;
pub mod search;
mod signals;
pub mod suggest;
pub mod undo;
pub mod writer;
