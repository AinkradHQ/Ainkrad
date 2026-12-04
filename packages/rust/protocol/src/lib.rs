//! The types Core, machines and clients exchange. Source of truth for the machine link;
//! the REST shapes mirror `contracts/openapi.yaml`. No framework or runtime dependencies.

pub use jiff::Timestamp;

pub mod api;
pub mod ids;
pub mod link;

/// Bumped only for a breaking change. Returned by `GET /api/health`.
pub const API: u32 = 1;
