//! Local ONNX embedder backed by `fastembed` (multilingual-e5-small).

use std::path::Path;
use std::sync::Mutex;

use anyhow::{anyhow, Context};
use fastembed::{AutoDevicePolicy, EmbeddingModel, TextEmbedding, TextInitOptions};

use crate::embedder::{l2_normalize, Embedder};
use crate::lazy::LazyEmbedder;

/// Embedding dimension of multilingual-e5-small.
const E5_SMALL_DIM: usize = 384;
/// Model id stored with the vectors made by [`FastEmbedder`].
const E5_SMALL_ID: &str = "fastembed:intfloat/multilingual-e5-small";

/// Tunables for [`FastEmbedder`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FastEmbedOptions {
    /// Texts per ONNX batch.
    pub batch_size: usize,
    /// ONNX Runtime intra-op threads; `None` uses all cores.
    pub threads: Option<usize>,
    /// Maximum tokens per text (longer texts are truncated).
    pub max_length: usize,
    /// Let ONNX Runtime pick accelerators automatically (CoreML on macOS).
    /// Off by default: CoreML recompiles per input shape and was ~10x slower.
    pub auto_accelerator: bool,
}

impl Default for FastEmbedOptions {
    /// Batch 32, all cores, 512 tokens, CPU only.
    fn default() -> Self {
        Self { batch_size: 32, threads: None, max_length: 512, auto_accelerator: false }
    }
}

/// multilingual-e5-small via ONNX Runtime; applies `passage: ` / `query: `.
pub struct FastEmbedder {
    /// The model; `embed` needs `&mut`, so it sits behind a mutex.
    model: Mutex<TextEmbedding>,
    /// Batch size for inference.
    batch_size: usize,
}

impl FastEmbedder {
    /// The model id every `FastEmbedder` reports, known without loading the model.
    pub const MODEL_ID: &'static str = E5_SMALL_ID;
    /// The dimension every `FastEmbedder` reports, known without loading the model.
    pub const DIM: usize = E5_SMALL_DIM;

    /// An embedder that loads the model (downloading it on first use) only
    /// when text is first embedded.
    ///
    /// Inputs: the model cache directory and the options. Returns the lazy
    /// wrapper; opening it costs nothing.
    pub fn lazy(cache_dir: &Path, opts: FastEmbedOptions) -> LazyEmbedder {
        let cache_dir = cache_dir.to_path_buf();
        LazyEmbedder::new(Self::MODEL_ID, Self::DIM, move || {
            Ok(Box::new(Self::with_options(&cache_dir, opts)?) as Box<dyn Embedder>)
        })
    }

    /// Load (downloading on first use) the model into `cache_dir` with default options.
    ///
    /// Returns the embedder or an error if download or session creation fails.
    pub fn new(cache_dir: &Path) -> anyhow::Result<Self> {
        Self::with_options(cache_dir, FastEmbedOptions::default())
    }

    /// Like [`FastEmbedder::new`] with explicit batch size, threads and max length.
    pub fn with_options(cache_dir: &Path, opts: FastEmbedOptions) -> anyhow::Result<Self> {
        let mut init = TextInitOptions::new(EmbeddingModel::MultilingualE5Small)
            .with_cache_dir(cache_dir.to_path_buf())
            .with_max_length(opts.max_length)
            .with_show_download_progress(false);
        if !opts.auto_accelerator {
            init = init.with_auto_device(AutoDevicePolicy::PreferCPU);
        }
        if let Some(t) = opts.threads {
            init = init.with_intra_threads(t);
        }
        let model = TextEmbedding::try_new(init).context("loading multilingual-e5-small")?;
        Ok(Self { model: Mutex::new(model), batch_size: opts.batch_size.max(1) })
    }

    /// Run the model over already-prefixed texts, in length-sorted order to
    /// minimise padding, and return normalized vectors in input order.
    fn run(&self, texts: Vec<String>) -> anyhow::Result<Vec<Vec<f32>>> {
        if texts.is_empty() {
            return Ok(Vec::new());
        }
        let mut order: Vec<usize> = (0..texts.len()).collect();
        order.sort_by_key(|&i| texts[i].len());
        let sorted: Vec<&str> = order.iter().map(|&i| texts[i].as_str()).collect();
        let embs = {
            let mut m = self.model.lock().map_err(|_| anyhow!("embedder mutex poisoned"))?;
            m.embed(&sorted, Some(self.batch_size))?
        };
        if embs.len() != texts.len() {
            return Err(anyhow!("model returned {} vectors for {} texts", embs.len(), texts.len()));
        }
        let mut out: Vec<Vec<f32>> = vec![Vec::new(); texts.len()];
        for (pos, mut v) in embs.into_iter().enumerate() {
            l2_normalize(&mut v);
            out[order[pos]] = v;
        }
        Ok(out)
    }
}

impl Embedder for FastEmbedder {
    /// Always 384.
    fn dim(&self) -> usize {
        E5_SMALL_DIM
    }

    /// Prefix each text with `passage: ` and embed in batches.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        self.run(texts.iter().map(|t| format!("passage: {t}")).collect())
    }

    /// Prefix with `query: ` and embed.
    fn embed_query(&self, query: &str) -> anyhow::Result<Vec<f32>> {
        self.run(vec![format!("query: {query}")])?.pop().ok_or_else(|| anyhow!("no embedding returned"))
    }

    /// `fastembed:intfloat/multilingual-e5-small`.
    fn model_id(&self) -> &str {
        E5_SMALL_ID
    }
}
