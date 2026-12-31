//! How lasting a typed turn reads: how much nearer its vector is to instructions that hold from
//! now on than to requests for the task at hand. The examples are made up, so nothing of the
//! person's is in them; the local model places them once. A loose filter in front of the writer
//! ([`crate::decisions::keep`] holds the line it must pass), never the judge.

use tokio::sync::OnceCell;

use super::meaning::{self, Meaning};

/// What holds from now on.
const LASTING: [&str; 24] = [
    "Always run the tests before you tell me a change is done.",
    "Never commit straight to the main branch, open a pull request instead.",
    "From now on use pnpm for this project, not npm.",
    "I told you before: do not add new dependencies without asking me first.",
    "Every new screen must use the components from our design system, never a local copy.",
    "Keep every file under 500 lines.",
    "When you plan something, ask me one question at a time and wait for my answer.",
    "Do not push or open a pull request until I have tested it myself.",
    "We always write dates as year, month, day in file names.",
    "Stop adding comments that explain what the code does, only explain why.",
    "Whenever you change the API, update the contract file in the same change.",
    "In this project the database is Postgres, we never use SQLite, not even in tests.",
    "Use made-up names in demos and sample data, never my real projects.",
    "Before you say something is fixed, check every place that calls it.",
    "I prefer short answers, no long explanations unless I ask.",
    "Remember that deployments here only happen on Fridays after the review.",
    "Make sure every button shows its keyboard shortcut.",
    "Don't use rounded pills or circles in the UI, only rounded rectangles.",
    "Each time you finish a task, write what you could not verify.",
    "Our branch names are type slash short name, like fix/login-redirect.",
    "No animation that follows the mouse, I don't like it.",
    "The staging server is only for the payments team, do not deploy anything else there.",
    "Keep the work local until the whole milestone is tested.",
    "Any table we build needs sorting, filters and a created date column.",
];

/// What is for now only.
const ORDINARY: [&str; 24] = [
    "Add a logout button to the settings page.",
    "Why is the build failing on this branch?",
    "go ahead",
    "ok continue with the next step",
    "Fix the crash when I open the second window.",
    "Can you show me the plan again?",
    "Run the tests and tell me what fails.",
    "The sidebar is still overlapping the title here, look at the screenshot.",
    "Merge it and release version 2.3.",
    "What is the next step?",
    "Rename this function to loadUser and update the callers.",
    "yes, option 2",
    "Now make the same change in the mobile app.",
    "I installed it, the login works now.",
    "Open the pull request for this.",
    "Check why the server is using so much memory right now.",
    "The colour of this button is wrong, make it blue.",
    "Review the changes and tell me if they are good.",
    "Create a new page for the reports with a chart at the top.",
    "still not working!!",
    "Write a migration that adds a phone column to users.",
    "Explain what this module does.",
    "Update the readme with the new install steps.",
    "done, run it again",
];

/// The two directions as pgvector reads them: the middle of the lasting examples, and of the
/// ordinary ones.
pub(super) struct Directions {
    pub lasting: String,
    pub ordinary: String,
}

static DIRECTIONS: OnceCell<Directions> = OnceCell::const_new();

/// The directions of the loaded model, placed the first time they are asked for. A turn's score
/// is its distance to `ordinary` less its distance to `lasting`.
pub(super) async fn directions(model: &'static Meaning) -> laravel::Result<&'static Directions> {
    DIRECTIONS
        .get_or_try_init(|| async {
            Ok(Directions {
                lasting: middle(model, &LASTING).await?,
                ordinary: middle(model, &ORDINARY).await?,
            })
        })
        .await
}

/// The mean of the examples' vectors, at length 1.
async fn middle(model: &'static Meaning, examples: &[&str]) -> laravel::Result<String> {
    let texts = examples.iter().map(|&text| text.to_owned()).collect();
    let vectors = model.passages(texts).await?;
    let mut mean = vec![0f32; vectors.first().map_or(0, Vec::len)];
    for vector in &vectors {
        for (sum, x) in mean.iter_mut().zip(vector) {
            *sum += x;
        }
    }
    let length = mean
        .iter()
        .map(|x| x * x)
        .sum::<f32>()
        .sqrt()
        .max(f32::MIN_POSITIVE);
    let unit: Vec<f32> = mean.iter().map(|x| x / length).collect();
    Ok(meaning::literal(&unit))
}
