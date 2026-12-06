//! Local ONNX embedder backed by `fastembed` (multilingual-e5-small).

use std::path::Path;
use std::sync::Mutex;

use anyhow::{anyhow, bail, Context};
use fastembed::{
    AutoDevicePolicy, EmbeddingModel, InitOptionsUserDefined, Pooling, TextEmbedding, TextInitOptions, TokenizerFiles,
    UserDefinedEmbeddingModel,
};

use crate::embedder::{l2_normalize, Embedder};
use crate::lazy::LazyEmbedder;
use crate::model_files::E5_SMALL;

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

    /// An embedder that loads the model only when text is first embedded,
    /// from the verified cache and never from the network.
    ///
    /// Behavior: the load is [`FastEmbedder::from_verified_cache`], so a
    /// cache that is not [verified](crate::ModelSpec::is_verified) makes the
    /// embedding fail (and the next one try again) instead of downloading
    /// anything; `hf-hub` is not used.
    /// Inputs: the model cache directory and the options. Returns the lazy
    /// wrapper; opening it costs nothing.
    pub fn lazy(cache_dir: &Path, opts: FastEmbedOptions) -> LazyEmbedder {
        let cache_dir = cache_dir.to_path_buf();
        LazyEmbedder::new(Self::MODEL_ID, Self::DIM, move || {
            Ok(Box::new(Self::from_verified_cache(&cache_dir, opts)?) as Box<dyn Embedder>)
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

    /// Load the pinned model from the cache, never from the network.
    ///
    /// Behavior: refuses unless [`E5_SMALL`] is
    /// [verified](crate::ModelSpec::is_verified) in `cache_dir` (download it
    /// first with [`crate::verify_or_download_model`]); then reads the files of
    /// the pinned snapshot and builds the model from those bytes, so neither
    /// `fastembed` nor `hf-hub` is asked for anything (environment variables
    /// such as `HF_HOME` and `HF_ENDPOINT` play no part). Pooling and
    /// quantization are what `fastembed` uses for this model (mean, none). The
    /// ONNX file is held in memory while the session is built (about 470 MB).
    /// Inputs: the model cache directory and the options. Returns the
    /// embedder, or an error when the model is not verified, a file cannot be
    /// read or the session cannot be created.
    pub fn from_verified_cache(cache_dir: &Path, opts: FastEmbedOptions) -> anyhow::Result<Self> {
        if !E5_SMALL.is_verified(cache_dir) {
            bail!("the embedding model in {} is not downloaded and verified", cache_dir.display());
        }
        let read = |name: &str| -> anyhow::Result<Vec<u8>> {
            let file =
                E5_SMALL.files.iter().find(|file| file.path == name).ok_or_else(|| anyhow!("no model file {name}"))?;
            let path = E5_SMALL.file_path(cache_dir, file);
            std::fs::read(&path).with_context(|| format!("reading {}", path.display()))
        };
        let tokenizer = TokenizerFiles {
            tokenizer_file: read("tokenizer.json")?,
            config_file: read("config.json")?,
            special_tokens_map_file: read("special_tokens_map.json")?,
            tokenizer_config_file: read("tokenizer_config.json")?,
        };
        let model = UserDefinedEmbeddingModel::new(read("onnx/model.onnx")?, tokenizer).with_pooling(Pooling::Mean);
        let mut init = InitOptionsUserDefined::new().with_max_length(opts.max_length);
        if !opts.auto_accelerator {
            init = init.with_auto_device(AutoDevicePolicy::PreferCPU);
        }
        if let Some(t) = opts.threads {
            init = init.with_intra_threads(t);
        }
        let model = TextEmbedding::try_new_from_user_defined(model, init).context("loading multilingual-e5-small")?;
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

#[cfg(test)]
mod tests {
    use super::*;

    /// Without a verified model nothing is loaded or downloaded: the call
    /// fails at once and leaves the cache untouched.
    #[test]
    fn from_verified_cache_refuses_a_cache_that_is_not_verified() {
        let dir = tempfile::tempdir().unwrap();
        let error = FastEmbedder::from_verified_cache(dir.path(), FastEmbedOptions::default()).err().unwrap();
        assert!(error.to_string().contains("not downloaded and verified"), "{error}");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 0, "nothing was written");
    }

    /// The lazy embedder loads only from the verified cache: with a cache
    /// that is complete but not verified, the first embedding fails at once
    /// and nothing is fetched or written.
    #[test]
    fn the_lazy_embedder_loads_only_a_verified_cache() {
        let dir = tempfile::tempdir().unwrap();
        let cache = dir.path();
        for file in E5_SMALL.files {
            let path = E5_SMALL.file_path(cache, file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::File::create(&path).unwrap().set_len(file.size).unwrap();
        }
        std::fs::create_dir_all(E5_SMALL.ref_path(cache).parent().unwrap()).unwrap();
        std::fs::write(E5_SMALL.ref_path(cache), E5_SMALL.revision).unwrap();
        let before = listing(cache);
        let lazy = FastEmbedder::lazy(cache, FastEmbedOptions::default());
        let error = lazy.embed_query("flight").err().unwrap();
        assert!(format!("{error:#}").contains("not downloaded and verified"), "{error:#}");
        assert!(!lazy.is_loaded());
        assert_eq!(listing(cache), before, "nothing was written");
    }

    /// Every path under a directory, sorted.
    fn listing(dir: &Path) -> Vec<std::path::PathBuf> {
        let mut paths = Vec::new();
        let mut stack = vec![dir.to_path_buf()];
        while let Some(next) = stack.pop() {
            for entry in std::fs::read_dir(&next).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() {
                    stack.push(path.clone());
                }
                paths.push(path);
            }
        }
        paths.sort();
        paths
    }

    /// The model loaded from the verified cache embeds exactly as the one
    /// `fastembed` loads through `hf-hub` from the same files.
    ///
    /// Needs a verified model: `RIMU_TEST_MODELS=<models dir> cargo test -p
    /// rimu-embed --release offline_load -- --ignored`.
    #[test]
    #[ignore]
    fn offline_load_matches_the_hf_hub_load() {
        let dir = std::path::PathBuf::from(std::env::var("RIMU_TEST_MODELS").expect("set RIMU_TEST_MODELS"));
        let offline = FastEmbedder::from_verified_cache(&dir, FastEmbedOptions::default()).unwrap();
        let hub = FastEmbedder::with_options(&dir, FastEmbedOptions::default()).unwrap();
        let texts = vec!["Your flight departs at noon.".to_string(), "Счёт за октябрь".to_string()];
        assert_eq!(offline.embed_passages(&texts).unwrap(), hub.embed_passages(&texts).unwrap());
        assert_eq!(offline.embed_query("flight").unwrap(), hub.embed_query("flight").unwrap());
    }
}
