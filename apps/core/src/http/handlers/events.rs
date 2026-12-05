use ainkrad_protocol::api;
use futures_util::StreamExt;
use laravel::http::sse::{Event, EventStream};
use laravel::prelude::*;

use crate::event_log;
use crate::http::errors::problem;

#[laravel::query]
pub struct Page {
    #[default = 0]
    #[validate(min_value(0))]
    after: i64,
    #[default = 1000]
    #[validate(min_value(1), max_value(1000))]
    limit: u32,
}

/// `GET /api/events?after&limit`: a page of events after a cursor.
pub async fn index(Query(page): Query<Page>) -> laravel::Result<Json<Vec<api::Event>>> {
    event_log::check_cursor(page.after).await?;
    Ok(Json(event_log::page(page.after, page.limit).await?))
}

/// `GET /api/events/stream`: live events as SSE. `Last-Event-ID` resumes after that seq;
/// without it the stream starts with the next event.
pub async fn stream(request: Request) -> laravel::Result<EventStream> {
    let after = match request.header("last-event-id") {
        Some(id) => {
            let after = id
                .trim()
                .parse()
                .map_err(|_| problem(400, "Last-Event-ID must be an event seq."))?;
            event_log::check_cursor(after).await?;
            after
        }
        None => event_log::newest().await?,
    };
    let stream = EventStream::channel(async move |sender| {
        let mut events = std::pin::pin!(event_log::follow(after));
        while let Some(event) = events.next().await {
            let event = event?;
            let (kind, id) = (event.kind.clone(), event.seq.to_string());
            sender.send(Event::new(kind, Json(event)).id(id)).await?;
        }
        Ok(())
    });
    Ok(stream.without_end_event())
}
