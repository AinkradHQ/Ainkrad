//! `ainkrad brain`: the record of what was said in AI Sessions.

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
    /// How many messages the record holds, whether search goes by meaning, and how often a
    /// prompt said again what an earlier session's did, week by week.
    Status,
}
