use laravel::testing::prelude::*;

#[laravel::test]
async fn health_is_open_and_names_the_core(app: Application) {
    app.get("/api/health").await.assert_ok().assert_json(
        json!({ "ok": true, "api": 1, "version": env!("CARGO_PKG_VERSION"), "name": "Test Core" }),
    );
}

#[laravel::test]
async fn the_web_starter_is_gone(app: Application) {
    app.get("/").await.assert_not_found();
    app.get("/api/version").await.assert_not_found();
}
