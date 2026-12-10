//! Translating with the installed models.
//!
//! [`Translator`] joins the catalog, the models directory and the engine:
//! given two languages it finds the one or two models that connect them,
//! checks they are installed, and runs the texts through the engine.

use std::path::{Path, PathBuf};

use rimu_bergamot::{Engine, EngineError, Markup, ModelFiles};

use crate::catalog::{Catalog, CatalogModel, FileRole};
use crate::download::{installed_path, is_installed};

/// Why a translation could not be made.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TranslateError {
    /// No model, or pair of models, connects the two languages.
    #[error("there is no translation from {from} to {to}")]
    NoRoute {
        /// Source language code.
        from: String,
        /// Target language code.
        to: String,
    },
    /// A model the translation needs is not downloaded.
    #[error("the {0} model is not downloaded")]
    NotInstalled(String),
    /// The engine failed.
    #[error(transparent)]
    Engine(#[from] EngineError),
}

/// The engine's view of an installed model.
///
/// Inputs: the models directory and the model. Returns the paths of its
/// files, or `None` when the catalog entry lacks one (ruled out when the
/// catalog was parsed).
fn model_files(dir: &Path, model: &CatalogModel) -> Option<ModelFiles> {
    let path = |role| installed_path(dir, model, role);
    let (source_vocab, target_vocab) = match path(FileRole::Vocab) {
        Some(shared) => (shared.clone(), shared),
        None => (path(FileRole::SrcVocab)?, path(FileRole::TrgVocab)?),
    };
    Some(ModelFiles {
        model: path(FileRole::Model)?,
        shortlist: path(FileRole::LexicalShortlist)?,
        source_vocab,
        target_vocab,
    })
}

/// Something that translates texts between two languages.
///
/// [`Translator`] is the real one; callers hold this trait so they can be
/// tested, and built, without the engine.
pub trait TextTranslator: Send + Sync {
    /// Translates texts from one language into another.
    ///
    /// Inputs: two language codes, the texts and whether they are HTML
    /// fragments. Returns one translation for each text, in order.
    fn translate(&self, from: &str, to: &str, texts: &[&str], markup: Markup) -> Result<Vec<String>, TranslateError>;
}

/// Translates with the models in one directory.
pub struct Translator {
    /// The pinned models.
    catalog: Catalog,
    /// Where models are installed.
    dir: PathBuf,
    /// The process's engine.
    engine: &'static Engine,
}

impl Translator {
    /// Starts a translator.
    ///
    /// Inputs: the catalog, the models directory and the number of
    /// translation threads. Returns it, or the engine's error (a build
    /// without the engine answers [`EngineError::NotBuilt`]).
    pub fn new(catalog: Catalog, dir: PathBuf, workers: usize) -> Result<Self, TranslateError> {
        Ok(Self { catalog, dir, engine: Engine::shared(workers)? })
    }

    /// The models a translation needs, in the order to apply them.
    ///
    /// Inputs: the catalog and two language codes. Returns one or two
    /// models, or [`TranslateError::NoRoute`].
    pub fn route<'a>(catalog: &'a Catalog, from: &str, to: &str) -> Result<Vec<&'a CatalogModel>, TranslateError> {
        catalog.route(from, to).ok_or_else(|| TranslateError::NoRoute { from: from.to_string(), to: to.to_string() })
    }
}

impl TextTranslator for Translator {
    /// Translates through the installed models: an error when the pair has
    /// no route, a model is not installed or the engine fails.
    fn translate(&self, from: &str, to: &str, texts: &[&str], markup: Markup) -> Result<Vec<String>, TranslateError> {
        let mut chain = Vec::new();
        for model in Self::route(&self.catalog, from, to)? {
            if !is_installed(&self.dir, model) {
                return Err(TranslateError::NotInstalled(model.key()));
            }
            chain.push(model_files(&self.dir, model).ok_or_else(|| TranslateError::NotInstalled(model.key()))?);
        }
        Ok(self.engine.translate(&chain, texts, markup)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_unknown_pair_has_no_route() {
        let catalog = Catalog::bundled();
        assert_eq!(
            Translator::route(&catalog, "xx", "en").unwrap_err(),
            TranslateError::NoRoute { from: "xx".to_string(), to: "en".to_string() }
        );
        assert_eq!(Translator::route(&catalog, "ru", "de").unwrap().len(), 2);
    }

    #[test]
    fn model_files_follow_the_catalog_names() {
        let catalog = Catalog::bundled();
        let russian = model_files(Path::new("/m"), &catalog.models["ru-en"]).unwrap();
        assert_eq!(russian.model, Path::new("/m/ru-en/model.ruen.intgemm.alphas.bin"));
        assert_eq!(russian.source_vocab, russian.target_vocab);
        let japanese = &catalog.models["en-ja"];
        if japanese.files.contains_key(&FileRole::SrcVocab) {
            let files = model_files(Path::new("/m"), japanese).unwrap();
            assert_ne!(files.source_vocab, files.target_vocab);
        }
    }

    #[cfg(not(feature = "engine"))]
    #[test]
    fn a_build_without_the_engine_says_so() {
        let made = Translator::new(Catalog::bundled(), PathBuf::from("/m"), 1);
        assert!(matches!(made, Err(TranslateError::Engine(EngineError::NotBuilt))));
    }
}
