//! Meaning: the local model that turns text into a vector, so the record is found by what was
//! meant and not only by its words. The model (multilingual-e5-small, 384 numbers a text) runs
//! inside Core, on two threads: nothing said in a session leaves the server. Its three files
//! (about 470 MB) are downloaded once from Hugging Face, at a pinned revision and checked against
//! their hashes, into `storage/models`.
//!
//! The vectors live in `brain_meaning`, a table with a pgvector column that [`start`] makes once
//! the server's Postgres has the extension (`ainkrad core install` adds it; Core's own role may
//! not). Without the extension or the model, search goes by words only.
//!
//! That table is kept out of the backups and a restore leaves the extension out
//! (`crate::backups`): a backup must restore on a server without the extension too, and Core's
//! role can't put the extension back. The vectors are made again from the record after a restore.

use std::fs;
use std::path::Path;
use std::sync::OnceLock;

use candle_core::{DType, Device, Tensor};
use candle_nn::VarBuilder;
use candle_transformers::models::bert::{BertModel, Config};
use laravel::db;
use laravel::http::client;
use laravel::stream::TryStreamExt;
use sha2::{Digest, Sha256};
use tokenizers::{Tokenizer, TruncationParams};
use tokio::io::AsyncWriteExt;
use tokio::sync::Mutex;

use crate::config::core::Core;

/// How much of a text the model reads, in tokens: a message's start says what it is about, and
/// the work grows with the square of this.
const TOKENS: usize = 256;
/// The threads the model works on, whatever the server has: indexing must never crowd Core out.
const THREADS: usize = 2;
/// Where the model's files are.
const SOURCE: &str = "https://huggingface.co/intfloat/multilingual-e5-small/resolve";
/// The revision the hashes below are of. The files are kept in a folder of this name, so a newer
/// revision never loads an older one's files.
const REVISION: &str = "614241f622f53c4eeff9890bdc4f31cfecc418b3";
/// The model's files and their SHA-256.
const FILES: [(&str, &str); 3] = [
    (
        "config.json",
        "69137736cab8b8903a07fe8afaafdda25aac55415a12a55d1bffa9f581abf959",
    ),
    (
        "tokenizer.json",
        "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39",
    ),
    (
        "model.safetensors",
        "1a55775f53449dac10a2bcbc312469fac40b96d53198c407081a831f81c98477",
    ),
];

static LOADED: OnceLock<Meaning> = OnceLock::new();
/// One start at a time: a second would download the same files over the first's.
static STARTING: Mutex<()> = Mutex::const_new(());

/// The loaded model.
pub struct Meaning {
    /// Its name, kept with every vector it made: another model's vectors aren't compared with
    /// its own, and are made again.
    pub name: &'static str,
    model: Model,
}

enum Model {
    E5(Box<E5>),
    /// The tests' stand-in: texts that share words are close.
    #[cfg(debug_assertions)]
    Words,
}

struct E5 {
    bert: BertModel,
    tokenizer: Tokenizer,
    pool: rayon::ThreadPool,
}

/// What a text is to the model: e5 was trained with these two prefixes.
#[derive(Clone, Copy)]
enum Kind {
    Passage,
    Query,
}

/// The model, once it is loaded and this database holds its vectors.
pub async fn ready() -> laravel::Result<Option<&'static Meaning>> {
    match LOADED.get() {
        Some(meaning) if table().await? => Ok(Some(meaning)),
        _ => Ok(None),
    }
}

/// Makes the record searchable by meaning, if it can be: makes the vectors' table once Postgres
/// has pgvector, and loads the model (downloading it the first time). Safe to call again: it
/// goes on from what is missing, and a second call waits for the first.
pub async fn start() -> laravel::Result<()> {
    let wanted = laravel::config().section::<Core>().brain_model.clone();
    let _one = STARTING.lock().await;
    if wanted.is_empty() || ready().await?.is_some() {
        return Ok(());
    }
    if !table().await? {
        let added = async {
            db::query!("CREATE EXTENSION IF NOT EXISTS vector")
                .statement()
                .await?;
            db::query!(
                "CREATE TABLE IF NOT EXISTS brain_meaning (
                   session_id text, seq bigint, origin text,
                   model text NOT NULL, embedding halfvec(384) NOT NULL,
                   PRIMARY KEY (session_id, seq, origin),
                   FOREIGN KEY (session_id, seq, origin) REFERENCES brain_record ON DELETE CASCADE)"
            )
            .statement()
            .await
        };
        if let Err(error) = added.await {
            tracing::warn!(%error, "search by meaning is off: the database has no pgvector extension yet (sudo ainkrad core install adds it)");
            return Ok(());
        }
    }
    if LOADED.get().is_none() {
        let meaning = match wanted.as_str() {
            "e5-small" => {
                let dir = laravel::config()
                    .app
                    .storage_path(format!("models/multilingual-e5-small/{REVISION}"));
                download(&dir).await?;
                let e5 = laravel::task::spawn_blocking(move || E5::load(&dir)).await??;
                Meaning {
                    name: "multilingual-e5-small",
                    model: Model::E5(Box::new(e5)),
                }
            }
            #[cfg(debug_assertions)]
            "words" => Meaning {
                name: "words",
                model: Model::Words,
            },
            other => {
                return Err(laravel::Error::msg(format!(
                    "BRAIN_MODEL is `{other}`: use e5-small, or leave it empty for search by words only."
                )));
            }
        };
        let _ = LOADED.set(meaning);
    }
    Ok(())
}

impl Meaning {
    /// The vectors of messages of the record, in their order.
    pub async fn passages(&'static self, texts: Vec<String>) -> laravel::Result<Vec<Vec<f32>>> {
        laravel::task::spawn_blocking(move || {
            (texts.iter())
                .map(|text| self.vector(Kind::Passage, text))
                .collect()
        })
        .await?
    }

    /// The vector of a search.
    pub async fn query(&'static self, text: &str) -> laravel::Result<Vec<f32>> {
        let text = text.to_owned();
        laravel::task::spawn_blocking(move || self.vector(Kind::Query, &text)).await?
    }

    fn vector(&self, kind: Kind, text: &str) -> laravel::Result<Vec<f32>> {
        match &self.model {
            Model::E5(e5) => e5.vector(kind, text).map_err(|error| {
                laravel::Error::msg(format!("The model couldn't read a text: {error}"))
            }),
            #[cfg(debug_assertions)]
            Model::Words => Ok(words(text)),
        }
    }
}

impl E5 {
    fn load(dir: &Path) -> laravel::Result<Self> {
        let failed = |what: &str, error: String| {
            laravel::Error::msg(format!("The model's {what} couldn't be loaded: {error}"))
        };
        let config = fs::read_to_string(dir.join("config.json"))?;
        let config: Config =
            serde_json::from_str(&config).map_err(|e| failed("config", e.to_string()))?;
        let mut tokenizer = Tokenizer::from_file(dir.join("tokenizer.json"))
            .map_err(|e| failed("tokenizer", e.to_string()))?;
        tokenizer
            .with_truncation(Some(TruncationParams {
                max_length: TOKENS,
                ..Default::default()
            }))
            .map_err(|e| failed("tokenizer", e.to_string()))?;
        let weights = candle_core::safetensors::load(dir.join("model.safetensors"), &Device::Cpu)
            .map_err(|e| failed("weights", e.to_string()))?;
        let weights = VarBuilder::from_tensors(weights, DType::F32, &Device::Cpu);
        let bert =
            BertModel::load(weights, &config).map_err(|e| failed("weights", e.to_string()))?;
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(THREADS)
            .build()
            .map_err(|e| failed("threads", e.to_string()))?;
        Ok(Self {
            bert,
            tokenizer,
            pool,
        })
    }

    /// The mean of the model's last layer over the text's tokens, at length 1.
    fn vector(&self, kind: Kind, text: &str) -> candle_core::Result<Vec<f32>> {
        let text = match kind {
            Kind::Passage => format!("passage: {text}"),
            Kind::Query => format!("query: {text}"),
        };
        let tokens = (self.tokenizer.encode(text, true)).map_err(candle_core::Error::wrap)?;
        self.pool.install(|| {
            let ids = Tensor::new(tokens.get_ids(), &Device::Cpu)?.unsqueeze(0)?;
            let last = self.bert.forward(&ids, &ids.zeros_like()?, None)?;
            let mean = last.mean(1)?.squeeze(0)?;
            let length = mean.sqr()?.sum_all()?.sqrt()?;
            mean.broadcast_div(&length)?.to_vec1()
        })
    }
}

/// Each word counted in one of 384 places chosen by its hash, at length 1.
#[cfg(debug_assertions)]
fn words(text: &str) -> Vec<f32> {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut vector = vec![0f32; 384];
    for word in text.split(|c: char| !c.is_alphanumeric()) {
        if !word.is_empty() {
            let mut hasher = DefaultHasher::new();
            word.to_lowercase().hash(&mut hasher);
            vector[(hasher.finish() % 384) as usize] += 1.0;
        }
    }
    let length = vector.iter().map(|x| x * x).sum::<f32>().sqrt();
    if length == 0.0 {
        vector[0] = 1.0;
        return vector;
    }
    vector.iter().map(|x| x / length).collect()
}

/// A vector as pgvector reads it: `[0.1,0.2,…]`.
pub fn literal(vector: &[f32]) -> String {
    let numbers: Vec<String> = vector.iter().map(f32::to_string).collect();
    format!("[{}]", numbers.join(","))
}

/// This database has the vectors' table.
async fn table() -> laravel::Result<bool> {
    let found = db::query!("SELECT count(*) FROM pg_tables WHERE schemaname = current_schema() AND tablename = 'brain_meaning'")
        .scalar::<i64>()
        .await?;
    Ok(found > Some(0))
}

/// The model's files in `dir`, downloading those that aren't there. A file is only put in place
/// once its hash is right, so one that is there is whole.
async fn download(dir: &Path) -> laravel::Result<()> {
    fs::create_dir_all(dir)?;
    for (name, sha256) in FILES {
        let path = dir.join(name);
        if path.exists() {
            continue;
        }
        tracing::info!(file = name, "downloading the Brain's model");
        let part = dir.join(format!("{name}.part"));
        let fetched = fetch(name, &part).await;
        if fetched.as_deref().ok() != Some(sha256) {
            // Never left behind, whatever went wrong: a partial file of this size can fill the
            // disk the database and its backups are on.
            let _ = fs::remove_file(&part);
            fetched?;
            return Err(laravel::Error::msg(format!(
                "The model's {name} isn't the file Core expects (its hash differs), so it wasn't kept."
            )));
        }
        fs::rename(&part, &path)?;
    }
    Ok(())
}

/// Downloads the model's file `name` into `part`, and returns its SHA-256.
async fn fetch(name: &str, part: &Path) -> laravel::Result<String> {
    let mut file = tokio::fs::File::create(part).await?;
    let mut hash = Sha256::new();
    let mut chunks = client::get(format!("{SOURCE}/{REVISION}/{name}"))
        .ensure_successful()
        .stream()
        .await?
        .chunks();
    while let Some(chunk) = chunks.try_next().await? {
        hash.update(&chunk);
        file.write_all(&chunk).await?;
    }
    file.sync_all().await?;
    Ok(hex::encode(hash.finalize()))
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;

    #[test]
    fn the_stand_in_puts_texts_that_share_words_close() {
        let cosine =
            |a: &str, b: &str| -> f32 { words(a).iter().zip(words(b)).map(|(x, y)| x * y).sum() };
        assert!(cosine("Rotate the signing key", "rotate the signing key!") > 0.99);
        assert!(cosine("Rotate the signing key", "Deploy through staging") < 0.01);
        assert_eq!(words("!!").iter().sum::<f32>(), 1.0);
        assert_eq!(literal(&[0.5, -1.0]), "[0.5,-1]");
    }
}
