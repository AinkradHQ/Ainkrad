//! The decision record from the Core box: decide it again with today's rules.

use laravel::console::{Console, command};

use crate::decisions::{self, KINDS};

/// Decide every recorded decision again with the rules as they are now, and list those that differ.
#[command("decisions:replay")]
async fn replay(console: &mut Console) -> laravel::Result<()> {
    for kind in KINDS {
        let replay = decisions::replay(kind).await?;
        console.line(format!(
            "{}: {} decided again, {} differ",
            kind.id,
            replay.decided,
            replay.differ.len()
        ));
        for id in &replay.differ {
            console.line(format!("  {id}"));
        }
    }
    Ok(())
}
