mod backup;
mod devices;
mod inspire;

use laravel::schedule::{self, Schedule};

#[schedule::tasks]
fn schedule(schedule: &mut Schedule) {
    schedule.command("inspire").hourly();
    schedule.call(crate::event_log::prune).hourly();
    schedule.call(crate::terminals::sweep).every_minute();
}
