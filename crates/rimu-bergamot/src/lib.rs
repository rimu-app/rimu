//! The Bergamot translation engine, wrapped for Rimu.
//!
//! Bergamot is the Marian-based C++ engine behind Firefox Translations
//! (Mozilla's `inference` directory, MPL-2.0). It runs on this machine and
//! opens no socket. [`Engine`] loads models from files and translates
//! batches of text or HTML fragments through one model, or through two for
//! a pair that has no direct model (German to Russian goes German to
//! English to Russian).
//!
//! The C++ is compiled only with the `engine` feature (see `build.rs`).
//! Without it this crate is a stub: [`Engine::shared`] returns
//! [`EngineError::NotBuilt`], so the workspace builds without cmake.

use std::path::PathBuf;
use std::sync::OnceLock;

#[cfg(feature = "engine")]
mod native;

/// What went wrong in the engine.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum EngineError {
    /// This build does not contain the engine (the `engine` feature is off).
    #[error("the translation engine is not part of this build")]
    NotBuilt,
    /// The service could not be started.
    #[error("the translation engine did not start: {0}")]
    Start(String),
    /// A model's files could not be loaded.
    #[error("the translation model could not be loaded: {0}")]
    Model(String),
    /// A translation failed.
    #[error("the translation failed: {0}")]
    Translate(String),
    /// A text or a path holds a zero byte, which the engine cannot take.
    #[error("a text or a file path holds a zero byte")]
    ZeroByte,
}

/// The files of one model: one direction of one language pair.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ModelFiles {
    /// The model itself (`model.*.intgemm.alphas.bin`), unpacked.
    pub model: PathBuf,
    /// The lexical shortlist (`lex.*.s2t.bin`), unpacked.
    pub shortlist: PathBuf,
    /// The vocabulary of the source language (`*.spm`), unpacked.
    pub source_vocab: PathBuf,
    /// The vocabulary of the target language; the same file as
    /// `source_vocab` for most pairs.
    pub target_vocab: PathBuf,
}

/// Writes a path as a double-quoted YAML string.
fn yaml_string(path: &std::path::Path) -> String {
    let text = path.to_string_lossy();
    let mut out = String::with_capacity(text.len() + 2);
    out.push('"');
    for c in text.chars() {
        if c == '"' || c == '\\' {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('"');
    out
}

impl ModelFiles {
    /// The Marian configuration that loads these files.
    ///
    /// Returns YAML with the settings Mozilla's models are made for: 8-bit
    /// matrices, beam size 1, the shortlist, and soft alignments (needed to
    /// put HTML tags back).
    pub fn config(&self) -> String {
        format!(
            "models:\n  - {model}\nvocabs:\n  - {source}\n  - {target}\nshortlist:\n  - {shortlist}\n  - false\n\
             beam-size: 1\nnormalize: 1.0\nword-penalty: 0\nmax-length-break: 128\nmini-batch-words: 1024\n\
             workspace: 128\nmax-length-factor: 2.0\nskip-cost: true\ncpu-threads: 0\nquiet: true\n\
             quiet-translation: true\ngemm-precision: int8shiftAlphaAll\nalignment: soft\n",
            model = yaml_string(&self.model),
            source = yaml_string(&self.source_vocab),
            target = yaml_string(&self.target_vocab),
            shortlist = yaml_string(&self.shortlist),
        )
    }
}

/// Whether the texts are plain or HTML fragments.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Markup {
    /// Plain text.
    Plain,
    /// HTML fragments: tags are taken out before translating and put back
    /// around the words they belonged to; character references are kept.
    Html,
}

/// A running translation service with the models it has loaded.
pub struct Engine {
    #[cfg(feature = "engine")]
    inner: native::Native,
}

impl Engine {
    /// The engine of this process, started on first use.
    ///
    /// The C++ engine keeps process-wide state (its log), so there is one
    /// engine for the whole process. Input: the number of translation
    /// threads (at least one is used); it counts on the first call only.
    /// Returns the engine, [`EngineError::NotBuilt`] in a build without
    /// the `engine` feature, or why it did not start (the same answer on
    /// every later call).
    pub fn shared(workers: usize) -> Result<&'static Engine, EngineError> {
        static SHARED: OnceLock<Result<Engine, EngineError>> = OnceLock::new();
        SHARED.get_or_init(|| Self::start(workers)).as_ref().map_err(Clone::clone)
    }

    /// Starts the engine; the body of [`Engine::shared`].
    fn start(workers: usize) -> Result<Self, EngineError> {
        #[cfg(feature = "engine")]
        {
            Ok(Self { inner: native::Native::new(workers)? })
        }
        #[cfg(not(feature = "engine"))]
        {
            let _ = workers;
            Err(EngineError::NotBuilt)
        }
    }

    /// Whether this build contains the engine.
    pub fn is_built() -> bool {
        cfg!(feature = "engine")
    }

    /// Translates texts through a chain of models.
    ///
    /// Inputs: one model, or two for a translation by way of a third
    /// language (the first model's target is the second's source); the
    /// texts; and whether they are HTML fragments. Models are loaded on
    /// first use and kept. Returns one translation for each text, in order.
    pub fn translate(&self, chain: &[ModelFiles], texts: &[&str], markup: Markup) -> Result<Vec<String>, EngineError> {
        #[cfg(feature = "engine")]
        {
            self.inner.translate(chain, texts, markup)
        }
        #[cfg(not(feature = "engine"))]
        {
            let _ = (chain, texts, markup);
            Err(EngineError::NotBuilt)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_names_the_files_quoted() {
        let files = ModelFiles {
            model: PathBuf::from("/m/a \"b\"/model.bin"),
            shortlist: PathBuf::from("/m/lex.bin"),
            source_vocab: PathBuf::from("/m/src.spm"),
            target_vocab: PathBuf::from("/m/trg.spm"),
        };
        let config = files.config();
        assert!(config.contains("models:\n  - \"/m/a \\\"b\\\"/model.bin\"\n"));
        assert!(config.contains("vocabs:\n  - \"/m/src.spm\"\n  - \"/m/trg.spm\"\n"));
        assert!(config.contains("shortlist:\n  - \"/m/lex.bin\"\n  - false\n"));
        assert!(config.contains("alignment: soft\n"));
    }

    #[cfg(not(feature = "engine"))]
    #[test]
    fn a_build_without_the_engine_says_so() {
        assert!(!Engine::is_built());
        assert!(matches!(Engine::shared(1), Err(EngineError::NotBuilt)));
    }
}
