use laravel::prelude::*;

use crate::pairing;

const SCRIPT: &str = include_str!("join.sh");

/// `GET /j/{code}`: the script behind the one-line machine join, with this Core's address and
/// the code filled in. It doesn't look the code up: `machine join` claims it, throttled, and says
/// when it doesn't work. Only code-shaped input reaches the script, so nothing can be injected.
pub async fn show(Params(code): Params<String>) -> laravel::Result<Response> {
    let code = pairing::normalize(&code);
    let shaped = code.len() == 8 && code.bytes().all(|b| b.is_ascii_alphanumeric());
    if !shaped {
        return Err(laravel::abort(404));
    }
    let core = pairing::core_url();
    if core.contains('\'') {
        return Err(laravel::Error::msg("APP_URL can't contain a single quote."));
    }
    let script = SCRIPT
        .replace("{{core}}", &core)
        .replace("{{code}}", &format!("{}-{}", &code[..4], &code[4..]));
    Ok(script.with_header("content-type", "text/x-shellscript; charset=utf-8"))
}
