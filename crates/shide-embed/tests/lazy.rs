//! The lazily loaded embedder: nothing is loaded until text is embedded.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

use shide_embed::{Embedder, HashEmbedder, LazyEmbedder};

/// A lazy hash embedder and the counter of how often its loader ran.
fn lazy() -> (LazyEmbedder, Arc<AtomicUsize>) {
    let loads = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&loads);
    let embedder = LazyEmbedder::new("hash-16", 16, move || {
        counter.fetch_add(1, Ordering::SeqCst);
        Ok(Box::new(HashEmbedder::new(16)) as Box<dyn Embedder>)
    });
    (embedder, loads)
}

/// The id and dimension are known without loading; the model loads once, on first use.
#[test]
fn the_model_loads_on_first_use_and_only_once() {
    let (embedder, loads) = lazy();
    assert_eq!(embedder.model_id(), "hash-16");
    assert_eq!(embedder.dim(), 16);
    assert!(!embedder.is_loaded());
    assert_eq!(loads.load(Ordering::SeqCst), 0);

    let query = embedder.embed_query("invoice").unwrap();
    assert_eq!(query.len(), 16);
    assert!(embedder.is_loaded());
    let passages = embedder.embed_passages(&["invoice".to_string()]).unwrap();
    assert_eq!(passages[0], query, "the hash embedder treats both the same");
    assert_eq!(loads.load(Ordering::SeqCst), 1);
}

/// A failed load is reported and tried again on the next use.
#[test]
fn a_failed_load_is_retried() {
    let attempts = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&attempts);
    let embedder = LazyEmbedder::new("hash-16", 16, move || {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            anyhow::bail!("no network");
        }
        Ok(Box::new(HashEmbedder::new(16)) as Box<dyn Embedder>)
    });
    let error = embedder.embed_query("invoice").unwrap_err();
    assert!(format!("{error:#}").contains("no network"));
    assert!(!embedder.is_loaded());
    assert!(embedder.embed_query("invoice").is_ok());
    assert_eq!(attempts.load(Ordering::SeqCst), 2);
}

/// A loaded model of another dimension than announced is refused.
#[test]
fn a_model_of_the_wrong_dimension_is_refused() {
    let embedder = LazyEmbedder::new("hash-16", 16, || Ok(Box::new(HashEmbedder::new(8)) as Box<dyn Embedder>));
    assert!(embedder.embed_query("invoice").is_err());
}
