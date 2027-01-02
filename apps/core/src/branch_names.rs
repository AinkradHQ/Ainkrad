//! Which branch names and prefixes Core takes, by git's own rules
//! (`git check-ref-format --branch`): the one check for every name that reaches it.

use laravel::validation::{Field, RuleError, ValidationRule};

/// What is said of a prefix [`prefix_ok`] refuses.
pub const BAD_PREFIX: &str = "Use a prefix git accepts at the start of a branch name, without quotes or symbols, like ahmed/.";

/// A shell would act on these, and a base branch is put inside a command the agent is told to run.
const SHELL: &str = "$;|&<>(){}!'\"";

/// Longer than any branch name a person types.
const LONGEST: usize = 255;

/// Zero-width and text-direction characters: they make a name read as another one.
fn unseen(c: char) -> bool {
    matches!(
        c,
        '\u{061c}'
            | '\u{180e}'
            | '\u{200b}'..='\u{200f}'
            | '\u{202a}'..='\u{202e}'
            | '\u{2060}'..='\u{2069}'
            | '\u{feff}'
    )
}

/// Whether Core takes a branch name that starts with `prefix`: what git accepts (no spaces,
/// controls, `~^:?*[\`, `..`, `@{` or `//`, no part starting with `.` or ending with `.lock`,
/// not starting with `-` or `/`), and no backticks, shell characters or unseen ones.
pub fn prefix_ok(prefix: &str) -> bool {
    let name = format!("{prefix}x");
    !name.starts_with(['-', '/'])
        && !name.chars().any(|c| {
            c.is_control()
                || c.is_whitespace()
                || unseen(c)
                || "~^:?*[\\`".contains(c)
                || SHELL.contains(c)
        })
        && !["..", "@{", "//", ".lock/"]
            .iter()
            .any(|bad| name.contains(bad))
        && !name.split('/').any(|part| part.starts_with('.'))
}

/// Whether `name` is a whole branch name Core takes.
pub fn ok(name: &str) -> bool {
    !name.is_empty()
        && name.chars().count() <= LONGEST
        && name != "@"
        && !name.ends_with(['/', '.'])
        && !name.ends_with(".lock")
        && prefix_ok(name)
}

/// [`ok`] as a validation rule, for a field that names a branch.
pub struct BranchName;

impl ValidationRule for BranchName {
    async fn validate(&self, field: &Field<'_>) -> Result<(), RuleError> {
        match field.value.and_then(|value| value.as_str()) {
            Some(name) if ok(name) => Ok(()),
            _ => Err(field.reject("The :attribute field must be a branch name git accepts, without quotes or symbols like $ ; | & ( ).")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_branch_prefix_must_start_a_name_git_accepts() {
        for good in ["ahmed/", "ai-", "team/ahmed/", "x.y_z/"] {
            assert!(prefix_ok(good), "{good}");
        }
        for bad in [
            "-x",
            "/x",
            "a b/",
            "a..b",
            "a//",
            ".hidden/",
            "a/.b",
            "x.lock/",
            "a~",
            "a:b",
            "a@{",
            "a`b",
            "a\\b",
            "a$b",
            "a;b",
            "a|b",
            "a&b",
            "a<b",
            "a>b",
            "a(b",
            "a)b",
            "a{b",
            "a}b",
            "a!b",
            "a'b",
            "a\"b",
            "a\u{200b}b",
            "a\u{202e}b",
            "a\u{2066}b",
            "a\u{feff}b",
        ] {
            assert!(!prefix_ok(bad), "{bad}");
        }
    }

    #[test]
    fn a_branch_name_must_be_one_git_accepts() {
        for good in [
            "main",
            "release/2.0",
            "feat/x-y_z",
            "a.b",
            "release#1",
            "feat+x",
            "a\u{f1}b",
        ] {
            assert!(ok(good), "{good}");
        }
        let long = "a".repeat(LONGEST + 1);
        for bad in [
            "",
            "@",
            "-x",
            "a b",
            "a\tb",
            "a..b",
            "a`b",
            "a~1",
            "a^",
            "a:b",
            "a?",
            "a*",
            "a[",
            "a\\b",
            "a@{1}",
            "a/",
            "a.",
            "x.lock",
            "a/x.lock",
            "main$(id)",
            "x;id",
            "a|b",
            "a\u{200d}b",
            long.as_str(),
        ] {
            assert!(!ok(bad), "{bad:?}");
        }
    }
}
