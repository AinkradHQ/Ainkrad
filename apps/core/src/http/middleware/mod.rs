use laravel::http::{Next, middleware};
use laravel::prelude::*;

#[middleware]
pub async fn example_middleware(request: Request, next: Next) -> Response {
    next.run(request).await
}

/// AI access: a machine's notes call names one of its sessions (`X-Ainkrad-Session`), and the
/// owner allows it (`crate::lore::settings::admit`).
#[middleware]
pub async fn ai_session(
    laravel::auth::Authenticated(machine): laravel::auth::Authenticated<crate::models::Device>,
    request: Request,
    next: Next,
) -> laravel::Result<Response> {
    let id = request
        .header("x-ainkrad-session")
        .unwrap_or_default()
        .to_owned();
    crate::lore::settings::admit(&machine, &id).await?;
    Ok(next.run(request).await)
}
