//! Local semantic embeddings and an on-disk vector store for Rimu.
//!
//! * [`Embedder`] — backend trait; [`FastEmbedder`] (multilingual-e5-small via
//!   ONNX), [`LazyEmbedder`] (loads a model on first use) and [`HashEmbedder`]
//!   (deterministic, for tests).
//! * [`chunks_for_message`] — turn a message into embeddable chunks.
//! * [`VectorStore`] — append-only, crash-safe, int8-quantized brute-force index.
//! * [`ModelSpec`] / [`E5_SMALL`] — the model's files, pinned to one commit, and
//!   [`download_model`] / [`verify_or_download_model`] — fetch them into the
//!   cache, resumably and verified.

mod chunk;
mod download;
mod embedder;
mod fast;
mod hash;
mod lazy;
mod model_files;
mod store;

pub use chunk::chunks_for_message;
pub use download::{
    download_model, verify_model_on_disk, verify_or_download_model, FetchReply, FetchSink, ModelDownloadError,
    ModelDownloadProgress, ModelFetch,
};
pub use embedder::{l2_normalize, Embedder};
pub use fast::{FastEmbedOptions, FastEmbedder};
pub use hash::HashEmbedder;
pub use lazy::LazyEmbedder;
pub use model_files::{ModelFile, ModelSpec, E5_SMALL};
pub use store::VectorStore;
