//! The embedding model for `--semantic`: the pinned, hash-checked download
//! and a load that never touches the network.
//!
//! The model is fetched with `rimu_embed::verify_or_download_model` from
//! addresses pinned to one commit, the same downloader the app uses, and then
//! loaded with `FastEmbedder::from_verified_cache`, which reads the checked
//! files from disk. See "Search model" in `docs/architecture.md`.

use std::io::IsTerminal;
use std::path::Path;
use std::sync::atomic::AtomicBool;

use anyhow::Context;
use rimu_embed::{
    verify_or_download_model, FastEmbedOptions, FastEmbedder, FetchReply, FetchSink, ModelDownloadProgress, ModelFetch,
    ModelSpec, E5_SMALL,
};
use rimu_net::{DownloadSink, UreqDownload};

/// Bytes in a megabyte, as progress is printed.
const MB: u64 = 1_000_000;

/// [`ModelFetch`] over the real HTTPS client.
struct NetFetch {
    /// The streaming client.
    client: UreqDownload,
}

/// Hands a [`DownloadSink`]'s calls to a [`FetchSink`].
struct SinkAdapter<'a> {
    /// Where the body goes.
    inner: &'a mut dyn FetchSink,
}

impl DownloadSink for SinkAdapter<'_> {
    /// Pass the start of a reply on.
    fn begin(&mut self, resumed: bool) -> std::io::Result<()> {
        self.inner.begin(resumed)
    }

    /// Pass a chunk of the body on.
    fn write(&mut self, chunk: &[u8]) -> std::io::Result<()> {
        self.inner.write(chunk)
    }
}

impl ModelFetch for NetFetch {
    /// One checked HTTPS GET, streamed into the sink.
    fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> Result<FetchReply, String> {
        let reply = self.client.get(url, offset, &mut SinkAdapter { inner: sink }).map_err(|e| e.to_string())?;
        Ok(FetchReply { status: reply.status, location: reply.location })
    }
}

/// Make sure a model is in the cache, pinned and verified.
///
/// Inputs: the model, the cache directory, the fetcher and a callback given
/// the progress. Does nothing over the network when the model is already
/// verified; otherwise hashes the files on disk and downloads what is
/// missing or damaged. Returns an error saying why the model could not be
/// made ready.
fn prepare_model(
    spec: &ModelSpec,
    cache_dir: &Path,
    fetch: &dyn ModelFetch,
    progress: &mut dyn FnMut(ModelDownloadProgress),
) -> anyhow::Result<()> {
    // Ctrl-C ends the process; partial files stay and the next run continues them.
    let never = AtomicBool::new(false);
    verify_or_download_model(spec, cache_dir, fetch, &never, progress)
        .with_context(|| format!("could not download the embedding model into {}", cache_dir.display()))
}

/// Load the embedding model for `--semantic`, downloading it first if needed.
///
/// Input: the model cache directory. Prepares the pinned model (see
/// [`prepare_model`]) over HTTPS, printing progress to stderr when it is a
/// terminal, then loads it from disk only. Returns the embedder, or an error
/// when the download or the load fails.
pub fn load_embedder(cache_dir: &Path) -> anyhow::Result<FastEmbedder> {
    let show = std::io::stderr().is_terminal();
    let mut shown = false;
    let mut report = |p: ModelDownloadProgress| {
        if show && p.done < p.total {
            shown = true;
            eprint!("\rembedding model: {} / {} MB\x1b[K", p.done / MB, p.total / MB);
        }
    };
    let fetch = NetFetch { client: UreqDownload::new() };
    let prepared = prepare_model(&E5_SMALL, cache_dir, &fetch, &mut report);
    if shown {
        eprint!("\r\x1b[K");
    }
    prepared?;
    FastEmbedder::from_verified_cache(cache_dir, FastEmbedOptions::default())
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use rimu_embed::ModelFile;

    use super::*;

    /// A fake server with one small file; records every URL asked for.
    struct OneFile {
        /// The file's bytes.
        body: &'static [u8],
        /// The URLs requested, in order.
        requests: Mutex<Vec<String>>,
    }

    impl ModelFetch for OneFile {
        /// Serve the body from the requested offset.
        fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> Result<FetchReply, String> {
            self.requests.lock().unwrap().push(url.to_string());
            sink.begin(offset > 0).map_err(|e| e.to_string())?;
            sink.write(&self.body[offset as usize..]).map_err(|e| e.to_string())?;
            Ok(FetchReply { status: if offset > 0 { 206 } else { 200 }, location: None })
        }
    }

    /// The test file's content.
    const BODY: &[u8] = b"0123456789abcdef";

    /// A one-file model whose hash matches [`BODY`].
    fn spec() -> ModelSpec {
        let hash: &'static str = Box::leak(blake3::hash(BODY).to_hex().to_string().into_boxed_str());
        let files: &'static [ModelFile] =
            Box::leak(Box::new([ModelFile { path: "onnx/model.onnx", size: BODY.len() as u64, blake3: hash }]));
        ModelSpec { repo_dir: "models--test", revision: "rev1", base_url: "https://hub.example/r/rev1/", files }
    }

    /// With the model missing, preparing it calls the pinned downloader.
    #[test]
    fn missing_model_is_downloaded_from_the_pinned_address() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = OneFile { body: BODY, requests: Mutex::new(Vec::new()) };
        let mut last = None;
        prepare_model(&spec, dir.path(), &fetch, &mut |p| last = Some(p)).unwrap();
        assert_eq!(*fetch.requests.lock().unwrap(), vec!["https://hub.example/r/rev1/onnx/model.onnx".to_string()]);
        assert_eq!(last, Some(ModelDownloadProgress { done: 16, total: 16 }));
        assert!(spec.is_verified(dir.path()));
    }

    /// With the model complete and verified, preparing it asks nothing.
    #[test]
    fn verified_model_touches_no_network() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = OneFile { body: BODY, requests: Mutex::new(Vec::new()) };
        prepare_model(&spec, dir.path(), &fetch, &mut |_| {}).unwrap();
        let again = OneFile { body: b"", requests: Mutex::new(Vec::new()) };
        prepare_model(&spec, dir.path(), &again, &mut |_| {}).unwrap();
        assert!(again.requests.lock().unwrap().is_empty());
    }
}
