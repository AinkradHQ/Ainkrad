//! `ainkrad brain`: what AI Sessions are told, and the record of what was said in them.

use ainkrad_protocol::api::MemoryKind;
use clap::Subcommand;

#[derive(Subcommand)]
pub enum BrainCommand {
    /// Find prompts, agent messages and tool calls of past AI Sessions, best first: by their
    /// words, and by what they mean once Core's local model is ready.
    ///
    /// Example: ainkrad brain search "pnpm install" -p orbit-web
    Search {
        /// Words to find ("a phrase", -word and or work).
        query: String,
        /// Only this project's sessions, by name.
        #[arg(short, long)]
        project: Option<String>,
        /// The most matches to print.
        #[arg(long, default_value_t = 20, value_parser = clap::value_parser!(u8).range(1..=50))]
        limit: u8,
    },
    /// Save one sentence for your AI Sessions: every session started from now on is told it
    /// before its first prompt. In a session, typing "remember: …" does the same.
    ///
    /// Example: ainkrad brain remember "Use pnpm here, never npm" -p orbit-web
    Remember {
        /// The sentence, as you would tell a colleague.
        sentence: String,
        /// Only this project's sessions, by name; every project's without it.
        #[arg(short, long)]
        project: Option<String>,
        /// What it is.
        #[arg(long, default_value = "rule", value_parser = MemoryKind::ALL.map(MemoryKind::as_str))]
        kind: String,
        /// The reason, which sessions are told with it.
        #[arg(long)]
        why: Option<String>,
    },
    /// What your AI Sessions are told: the memories for every project, then each project's.
    Memories,
    /// How many messages the record holds, whether search goes by meaning, and how often a
    /// prompt said again what an earlier session's did, week by week.
    Status,
}
