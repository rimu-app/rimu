# rimu-embed

Local semantic embeddings and an on-disk vector store.

- `Embedder` trait; `FastEmbedder` (fastembed 7.7, ONNX Runtime, **intfloat/multilingual-e5-small**, 384-d,
  `passage: ` / `query: ` prefixes, CPU only by default) and `HashEmbedder` (deterministic, for tests).
  `FastEmbedder::with_options(cache_dir, FastEmbedOptions { batch_size, threads, max_length, auto_accelerator })`.
  Model id: `fastembed:intfloat/multilingual-e5-small`.
- `LazyEmbedder::new(model_id, dim, loader)` announces an embedder and loads it on first use (a failed load
  is retried by the next call); `FastEmbedder::lazy(cache_dir, options)` is that for the ONNX model, loading
  only through `from_verified_cache` (never `hf-hub`, never the network), so a process that never embeds
  anything never loads it.
- `FastEmbedder::from_verified_cache(cache_dir, options)` builds the model from the files of the pinned
  commit when `E5_SMALL.is_verified(cache_dir)`, without `hf-hub` and without any network (the CLI and the
  app use it).
- `E5_SMALL` names the pinned files; `verify_or_download_model` fetches them for the app and the CLI (pinned
  commit only, every file verified: hashed once and recorded in `<repo>/rimu-verified` with its size and
  modification time, fetched again when it does not match); `verify_model_on_disk` does the same checks with
  no network (the app's readiness check). `download_model` takes any ready cache as it is and is unused.
- `chunks_for_message(subject, body, attachment_names, chunk_chars, max_chunks)`.
- `VectorStore`: append-only log `vectors.seg`, int8 vectors with per-vector scale, all in RAM, rayon brute force.

## Disk format (`<dir>/vectors.seg`, little-endian)

Header: `SHVEC\0\0\x01`, `dim u32`, `model_len u32`, model id. Records: `tag u8` (1 upsert / 2 remove),
`doc u64`, `n u32`, `n x (scale f32, dim x i8)`, 4-byte blake3 checksum. Open replays the log and truncates
at the first torn/corrupt record. `flush` appends + fsyncs; when dead chunks exceed 20% it rewrites
`vectors.seg.tmp` and atomically renames it (stale temp files are deleted on open). A model id/dim change
resets the store. Memory is loaded fully rather than mmapped: scans touch every byte anyway, and a RAM copy
keeps replay-as-source-of-truth simple (1M x 384 is about 390 MB).

## Performance (Apple M1 Max, 10 cores, release)

- Search top-10 over 1M x 384: ~4.4 ms median (3.8-5.0 ms). Open/replay of 1M vectors: ~1 s.
- Embedding, 512 mixed EN/RU ~400-char passages, batch 32, CPU: ~52 passages/sec.
  (With ONNX auto accelerator = CoreML: ~8/sec, so it is off by default. Batch 8: 38/s, 128: 31/s.)
- Same passages, measured 2026-12: all cores ~120/sec; `threads: Some(1)` ~20/sec at any batch size (1 to 32),
  `threads: Some(2)` ~38/sec. The app embeds in the background with one thread and batch 1.

## Tests

```
cargo test -p rimu-embed
cargo clippy -p rimu-embed --all-targets -- -D warnings
cargo test -p rimu-embed --release --test perf -- --ignored --nocapture   # 1M search + model download/throughput
```

`build.rs` links clang's compiler-rt on macOS; without it release test binaries that use `FastEmbedder`
fail to link (`___isPlatformVersionAtLeast`, from ONNX Runtime's CoreML code).
