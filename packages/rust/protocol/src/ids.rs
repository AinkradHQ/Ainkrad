//! Ids are a short prefix plus a ULID, like `ses_01JF…`, so they sort by creation time (to the
//! millisecond; ids made in the same millisecond are in random order) and say what they name. Events use their integer `seq` instead.

pub const PROJECT: &str = "prj";
pub const SESSION: &str = "ses";
pub const DEVICE: &str = "dev";
/// A machine is a device of kind `runner`; it keeps the `dev_` prefix.
pub const RUNNER: &str = DEVICE;

/// A new id with `prefix`, e.g. `new(SESSION)`.
#[must_use]
pub fn new(prefix: &str) -> String {
    format!("{prefix}_{}", ulid::Ulid::new())
}

/// Whether `id` is a well-formed id with `prefix`. Use it to reject bad path parameters early.
#[must_use]
pub fn is_valid(prefix: &str, id: &str) -> bool {
    id.strip_prefix(prefix)
        .and_then(|rest| rest.strip_prefix('_'))
        .is_some_and(|ulid| ulid::Ulid::from_string(ulid).is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn new_ids_are_valid_and_unique() {
        let a = new(SESSION);
        let b = new(SESSION);
        assert!(a.starts_with("ses_") && a.len() == 30);
        assert!(is_valid(SESSION, &a));
        assert_ne!(a, b);
    }

    #[test]
    fn rejects_wrong_prefix_or_body() {
        let id = new(PROJECT);
        assert!(!is_valid(SESSION, &id));
        assert!(!is_valid(PROJECT, "prj_nope"));
        assert!(!is_valid(PROJECT, "prj"));
        assert!(!is_valid(PROJECT, "prjx01JF0000000000000000000"));
    }
}
