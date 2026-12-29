mod backup;
mod decisions;
mod devices;
mod inspire;
mod key;

use laravel::schedule::{self, Schedule};

#[schedule::tasks]
fn schedule(schedule: &mut Schedule) {
    schedule.command("inspire").hourly();
}
