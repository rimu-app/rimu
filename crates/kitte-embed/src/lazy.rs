//! An embedder that loads its model the first time text is embedded.
//!
//! Loading the ONNX model takes seconds and over a gigabyte of memory, so a
//! caller that may never embed anything (a search over a mailbox without
//! vectors) should not pay for it when it opens.

use std::sync::{Arc, Mutex};

use anyhow::{anyhow, bail};

use crate::embedder::Embedder;

/// Loads the real embedder; called until it succeeds once.
type Loader = Box<dyn Fn() -> anyhow::Result<Box<dyn Embedder>> + Send + Sync>;

/// Wraps an embedder whose model id and dimension are known up front and
/// whose model is loaded on first use.
pub struct LazyEmbedder {
    /// Model id reported before and after loading.
    model_id: String,
    /// Dimension reported before and after loading.
    dim: usize,
    /// Loads the model.
    loader: Loader,
    /// The loaded embedder, once a load has succeeded.
    loaded: Mutex<Option<Arc<dyn Embedder>>>,
}

impl LazyEmbedder {
    /// Describe an embedder without loading it.
    ///
    /// Inputs: the model id and dimension the loaded embedder will have, and
    /// the function that loads it. Returns the wrapper; nothing is loaded yet.
    pub fn new(
        model_id: &str,
        dim: usize,
        loader: impl Fn() -> anyhow::Result<Box<dyn Embedder>> + Send + Sync + 'static,
    ) -> Self {
        Self { model_id: model_id.to_string(), dim, loader: Box::new(loader), loaded: Mutex::new(None) }
    }

    /// Whether the model has been loaded.
    pub fn is_loaded(&self) -> bool {
        self.loaded.lock().is_ok_and(|slot| slot.is_some())
    }

    /// The loaded embedder, loading it now if needed.
    ///
    /// Concurrent first uses wait for one load. A failed load is returned as
    /// the error and tried again by the next call. A model whose dimension
    /// differs from the announced one is refused.
    fn get(&self) -> anyhow::Result<Arc<dyn Embedder>> {
        let mut slot = self.loaded.lock().map_err(|_| anyhow!("embedder loader mutex poisoned"))?;
        if let Some(embedder) = slot.as_ref() {
            return Ok(Arc::clone(embedder));
        }
        let embedder: Arc<dyn Embedder> = Arc::from((self.loader)()?);
        if embedder.dim() != self.dim {
            bail!("the loaded model has dimension {}, expected {}", embedder.dim(), self.dim);
        }
        *slot = Some(Arc::clone(&embedder));
        Ok(embedder)
    }
}

impl Embedder for LazyEmbedder {
    /// The announced dimension; does not load the model.
    fn dim(&self) -> usize {
        self.dim
    }

    /// Load the model if needed, then embed the passages with it.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        self.get()?.embed_passages(texts)
    }

    /// Load the model if needed, then embed the query with it.
    fn embed_query(&self, query: &str) -> anyhow::Result<Vec<f32>> {
        self.get()?.embed_query(query)
    }

    /// The announced model id; does not load the model.
    fn model_id(&self) -> &str {
        &self.model_id
    }
}
