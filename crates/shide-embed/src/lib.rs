//! Local semantic embeddings and an on-disk vector store for Shide.
//!
//! * [`Embedder`] — backend trait; [`FastEmbedder`] (multilingual-e5-small via
//!   ONNX), [`LazyEmbedder`] (loads a model on first use) and [`HashEmbedder`]
//!   (deterministic, for tests).
//! * [`chunks_for_message`] — turn a message into embeddable chunks.
//! * [`VectorStore`] — append-only, crash-safe, int8-quantized brute-force index.

mod chunk;
mod embedder;
mod fast;
mod hash;
mod lazy;
mod store;

pub use chunk::chunks_for_message;
pub use embedder::{l2_normalize, Embedder};
pub use fast::{FastEmbedOptions, FastEmbedder};
pub use hash::HashEmbedder;
pub use lazy::LazyEmbedder;
pub use store::VectorStore;
