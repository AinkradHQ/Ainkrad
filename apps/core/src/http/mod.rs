pub mod errors;
pub mod guards;
pub mod handlers;
pub mod middleware;

use laravel::validation::Sometimes;

/// A field a request may leave out, as an `Option`: `None` when it was left out.
pub fn present<T>(field: Sometimes<T>) -> Option<T> {
    match field {
        Sometimes::Present(value) => Some(value),
        Sometimes::Missing => None,
    }
}
