//! Deterministic fake embedder for tests (no model download).

use crate::embedder::{l2_normalize, Embedder};

/// Hashes lower-cased alphanumeric tokens into signed buckets and normalizes.
///
/// Texts sharing tokens get a high cosine similarity, which is enough for
/// other crates to test retrieval plumbing without a real model.
#[derive(Debug, Clone)]
pub struct HashEmbedder {
    /// Vector dimension.
    dim: usize,
    /// Model id reported to the vector store.
    id: String,
}

impl HashEmbedder {
    /// Create a hash embedder with `dim` buckets (clamped to at least 1).
    ///
    /// Returns the embedder; its model id is `hash-<dim>`.
    pub fn new(dim: usize) -> Self {
        let dim = dim.max(1);
        Self { dim, id: format!("hash-{dim}") }
    }

    /// Embed one text: each token adds +/-1 to a hashed bucket, then normalize.
    ///
    /// Input: the text. Output: a unit vector (zero vector for token-less text).
    fn embed_text(&self, text: &str) -> Vec<f32> {
        let mut v = vec![0.0f32; self.dim];
        for tok in text.split(|c: char| !c.is_alphanumeric()).filter(|t| !t.is_empty()) {
            let h = blake3::hash(tok.to_lowercase().as_bytes());
            let b = h.as_bytes();
            let bucket = u64::from_le_bytes([b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]]);
            let sign = if b[8] & 1 == 0 { 1.0 } else { -1.0 };
            v[(bucket % self.dim as u64) as usize] += sign;
        }
        l2_normalize(&mut v);
        v
    }
}

impl Embedder for HashEmbedder {
    /// Returns the configured dimension.
    fn dim(&self) -> usize {
        self.dim
    }

    /// Embeds each passage independently; never fails.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        Ok(texts.iter().map(|t| self.embed_text(t)).collect())
    }

    /// Embeds the query with the same function as passages; never fails.
    fn embed_query(&self, query: &str) -> anyhow::Result<Vec<f32>> {
        Ok(self.embed_text(query))
    }

    /// Returns `hash-<dim>`.
    fn model_id(&self) -> &str {
        &self.id
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dot(a: &[f32], b: &[f32]) -> f32 {
        a.iter().zip(b).map(|(x, y)| x * y).sum()
    }

    /// Output is deterministic, unit-norm, and of the right dimension.
    #[test]
    fn deterministic_and_normalized() {
        let e = HashEmbedder::new(64);
        let a = e.embed_query("Hello world привет мир").unwrap();
        let b = e.embed_query("hello WORLD привет мир").unwrap();
        assert_eq!(a.len(), 64);
        assert_eq!(a, b);
        assert!((dot(&a, &a) - 1.0).abs() < 1e-5);
    }

    /// Shared tokens score higher than disjoint ones.
    #[test]
    fn similar_texts_score_higher() {
        let e = HashEmbedder::new(256);
        let p = e.embed_passages(&["invoice for march".into(), "holiday photos beach".into()]).unwrap();
        let q = e.embed_query("march invoice").unwrap();
        assert!(dot(&q, &p[0]) > dot(&q, &p[1]));
    }

    /// Empty text yields a zero vector rather than NaN.
    #[test]
    fn empty_text_is_finite() {
        let v = HashEmbedder::new(8).embed_query("").unwrap();
        assert!(v.iter().all(|x| *x == 0.0));
    }
}
