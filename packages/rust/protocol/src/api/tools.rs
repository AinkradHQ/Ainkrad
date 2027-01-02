//! The command-line tools a machine looks for and a project can need.

/// Every tool, by the command an AI Session runs. A fixed list for now: a machine reports the
/// ones on its agents' `PATH`, and a project needs some of them.
pub const TOOLS: [&str; 10] = [
    "git", "gh", "go", "node", "pnpm", "cargo", "python3", "swift", "docker", "make",
];

/// The tool code in `language` (GitHub's name for it) needs to build and test; none for a
/// language that needs no tool of the list.
#[must_use]
pub fn for_language(language: &str) -> Option<&'static str> {
    Some(match language {
        "Go" => "go",
        "TypeScript" | "JavaScript" => "node",
        "Rust" => "cargo",
        "Python" => "python3",
        "Swift" => "swift",
        "Dockerfile" => "docker",
        "Makefile" => "make",
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_language_names_a_tool_of_the_list() {
        for language in [
            "Go",
            "TypeScript",
            "JavaScript",
            "Rust",
            "Python",
            "Swift",
            "Dockerfile",
            "Makefile",
        ] {
            assert!(
                TOOLS.contains(&for_language(language).unwrap()),
                "{language}"
            );
        }
        assert_eq!(for_language("HTML"), None);
    }
}
