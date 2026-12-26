# rimu-embed

Search by meaning: turns text into vectors on this machine and keeps them in
an on-disk store.

- `FastEmbedder` runs **intfloat/multilingual-e5-small** (384 dimensions) with
  ONNX Runtime. `LazyEmbedder` loads it on first use, so a process that never
  embeds anything never loads it. `HashEmbedder` is a deterministic stand-in
  for tests.
- `verify_or_download_model` fetches the model: files pinned to one commit
  (`E5_SMALL`), each checked against a known hash. Loading
  (`FastEmbedder::from_verified_cache`) never uses the network.
- `chunks_for_message` cuts a message into the pieces to embed.
- `VectorStore` holds int8 vectors in memory and scans all of them for a
  query: a million take about 390 MB and a few milliseconds, so there is no
  approximate index.

It runs on the CPU only: with CoreML the same model was several times slower.
The app embeds in the background with one thread.

## Vector file

`vectors.seg` is an append-only log with a checksum per record; its layout is
in [src/store.rs](src/store.rs). Opening it replays the log and cuts it at the
first damaged record. It is rewritten when more than a fifth of it is dead, and
emptied when the model changes.

## Tests

```bash
cargo test -p rimu-embed
cargo test -p rimu-embed --release --test perf -- --ignored --nocapture   # speed; downloads the model
```

`build.rs` links clang's compiler-rt on macOS: without it, release test
binaries that use `FastEmbedder` fail to link (`___isPlatformVersionAtLeast`).
