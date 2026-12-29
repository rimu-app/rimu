//! On-device translation for Rimu.
//!
//! * [`catalog`] is the pinned list of models Rimu may download: Mozilla's
//!   Firefox Translations models, each file with its size and SHA-256.
//! * [`download`] fetches a model, checks it and keeps it on disk.
//! * [`detect`] says what language a text is written in.
//! * [`translator`] runs texts through the installed models.
//!
//! Nothing here sends mail text anywhere: the engine (`rimu-bergamot`) runs
//! on this machine, and the only network use is downloading model files the
//! user asked for.

pub mod catalog;
mod chinese;
pub mod detect;
pub mod download;
pub mod translator;

pub use catalog::{Catalog, CatalogError, CatalogFile, CatalogModel, FileRole};
pub use detect::detect_language;
pub use rimu_bergamot::{EngineError, Markup};
pub use translator::{TextTranslator, TranslateError, Translator};

/// Whether this build contains the translation engine.
///
/// Returns false when the `engine` feature is off; [`Translator::new`] then
/// fails with [`EngineError::NotBuilt`].
pub fn engine_built() -> bool {
    rimu_bergamot::Engine::is_built()
}
