//! The types Core, machines and clients exchange. Source of truth for the machine link;
//! the REST shapes mirror `contracts/openapi.yaml` (a test keeps the two in step).
//! No framework or runtime dependencies.
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod api;
pub mod ids;
pub mod link;

pub use jiff::Timestamp;

/// Bumped only for a breaking change. Returned by `GET /api/health`.
pub const API: u32 = 1;
