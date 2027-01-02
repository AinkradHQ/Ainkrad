//! Typed ids. Each is a short prefix plus a ULID, like `ses_01JF…`, so it says what it names and
//! sorts by creation time (to the millisecond). On the wire it is a plain string. Events use their
//! integer `seq` instead.
//!
//! Reading JSON accepts any string, so a future id format never breaks an older reader. Use
//! [`parse`](SessionId::parse) where input comes from outside, such as a path parameter.

macro_rules! id {
    ($(#[$doc:meta])* $name:ident, $prefix:literal) => {
        $(#[$doc])*
        #[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, serde::Serialize, serde::Deserialize)]
        #[serde(transparent)]
        pub struct $name(String);

        impl $name {
            /// The prefix before the `_`.
            pub const PREFIX: &'static str = $prefix;

            /// A new, unique id.
            #[must_use]
            pub fn generate() -> Self {
                Self(format!("{}_{}", $prefix, ulid::Ulid::new()))
            }

            /// `s` if it is a well-formed id of this kind.
            #[must_use]
            pub fn parse(s: &str) -> Option<Self> {
                let body = s.strip_prefix($prefix)?.strip_prefix('_')?;
                ulid::Ulid::from_string(body).ok()?;
                Some(Self(s.to_owned()))
            }

            /// The id as text.
            #[must_use]
            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl std::fmt::Display for $name {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str(&self.0)
            }
        }

        impl AsRef<str> for $name {
            fn as_ref(&self) -> &str {
                &self.0
            }
        }

        /// Wraps a stored id without checking it, as reading JSON does. Use
        /// [`parse`](Self::parse) for input from outside.
        impl From<String> for $name {
            fn from(s: String) -> Self {
                Self(s)
            }
        }

        impl From<$name> for String {
            fn from(id: $name) -> String {
                id.0
            }
        }
    };
}

id!(
    /// A project: `prj_…`.
    ProjectId, "prj"
);
id!(
    /// A decision Core made: `dec_…`.
    DecisionId, "dec"
);
id!(
    /// A decision model in the catalog: `dcd_…`.
    DeciderId, "dcd"
);
id!(
    /// A memory of the Brain: `mem_…`.
    MemoryId, "mem"
);
id!(
    /// A lesson the Brain proposes to keep: `sug_…`.
    SuggestionId, "sug"
);
id!(
    /// A repo of a project: `rep_…`.
    ProjectRepoId, "rep"
);
id!(
    /// An AI session: `ses_…`.
    SessionId, "ses"
);
id!(
    /// An agent account Core holds: `lgn_…`.
    LoginId, "lgn"
);
id!(
    /// An app, a laptop or a machine: `dev_…`. A machine is a device of kind `runner`.
    DeviceId, "dev"
);
id!(
    /// A terminal on a machine: `trm_…`.
    TerminalId, "trm"
);
id!(
    /// A place you SSH into: `hst_…`.
    HostId, "hst"
);
id!(
    /// An SSH key Core holds: `key_…`.
    SshKeyId, "key"
);
id!(
    /// A kind of command the person always allows: `rul_…`.
    PermissionRuleId, "rul"
);
id!(
    /// One time a host was connected to: `hcn_…`.
    HostConnectionId, "hcn"
);
id!(
    /// A Lore note: `not_…`.
    NoteId, "not"
);
id!(
    /// A folder of Lore notes: `nfd_…`.
    NoteFolderId, "nfd"
);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generated_ids_parse_back() {
        let id = SessionId::generate();
        assert!(id.as_str().starts_with("ses_") && id.as_str().len() == 30);
        assert_eq!(SessionId::parse(id.as_str()), Some(id.clone()));
        assert_ne!(id, SessionId::generate());
    }

    #[test]
    fn parse_rejects_other_kinds_and_bad_bodies() {
        let project = ProjectId::generate();
        assert_eq!(SessionId::parse(project.as_str()), None);
        assert_eq!(ProjectId::parse("prj_nope"), None);
        assert_eq!(ProjectId::parse("prj"), None);
        assert_eq!(ProjectId::parse("prjx01JF0000000000000000000"), None);
    }

    #[test]
    fn ids_are_plain_strings_on_the_wire() {
        let id = DeviceId::generate();
        let json = serde_json::to_string(&id).unwrap();
        assert_eq!(json, format!("\"{id}\""));
        assert_eq!(serde_json::from_str::<DeviceId>(&json).unwrap(), id);
    }
}
