use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

/// One row of the event log. Written only by [`crate::event_log::append`].
#[model]
pub struct Event {
    #[key]
    pub seq: i64,
    pub at: Timestamp,
    pub kind: String,
    pub subject: String,
    pub data: serde_json::Value,
}

impl Event {
    /// The event as the API shows it.
    pub fn to_api(&self) -> api::Event {
        api::Event {
            seq: self.seq,
            at: self.at,
            kind: self.kind.clone(),
            subject: self.subject.clone(),
            data: self.data.clone(),
        }
    }
}
