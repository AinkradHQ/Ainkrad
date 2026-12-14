use laravel::db::AnyTransaction;

/// Logins become accounts: several per agent, by priority, each with its own id. Every login
/// held so far is its agent's first account (see `logins::make_accounts`, which a test runs on
/// old rows).
pub async fn migrate(_tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    crate::logins::make_accounts().await
}
