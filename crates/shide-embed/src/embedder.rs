//! The [`Embedder`] trait implemented by every embedding backend.

/// A text embedding backend producing L2-normalized vectors.
pub trait Embedder: Send + Sync {
    /// Embedding dimension of every returned vector.
    fn dim(&self) -> usize;

    /// Embed document passages, applying the model's passage prefix internally.
    ///
    /// Input: the passages to embed. Output: one L2-normalized vector per
    /// input, in the same order.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>>;

    /// Embed a search query, applying the model's query prefix internally.
    ///
    /// Output: an L2-normalized vector of length [`Embedder::dim`].
    fn embed_query(&self, query: &str) -> anyhow::Result<Vec<f32>>;

    /// Stable model identifier stored with the vector store; a mismatch forces
    /// re-embedding.
    fn model_id(&self) -> &str;
}

/// Scale `v` in place to unit L2 norm; an all-zero vector is left unchanged.
///
/// Input: the vector to normalize. Returns nothing; mutates `v`.
pub fn l2_normalize(v: &mut [f32]) {
    let norm: f32 = v.iter().map(|x| x * x).sum::<f32>().sqrt();
    if norm > 0.0 {
        for x in v.iter_mut() {
            *x /= norm;
        }
    }
}
