//! The pinned list of translation models.
//!
//! `catalog.json` is made by `make-catalog.py` from Mozilla's model registry.
//! For each language pair it names one model and, for each of its files, the
//! address, the size and SHA-256 of the gzip file as served, and the size and
//! SHA-256 once unpacked. Rimu downloads only these files and refuses one
//! whose size or hash differs, so a changed or swapped file on the server is
//! never loaded.
//!
//! Every model translates to or from English. A pair without English goes
//! through it: [`Catalog::route`] returns one model or two.

use std::collections::BTreeMap;

use serde::Deserialize;

/// The catalog shipped with this build.
const BUNDLED: &str = include_str!("../catalog.json");

/// The language every model translates to or from.
pub const PIVOT: &str = "en";

/// What a file of a model is for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FileRole {
    /// The model itself.
    Model,
    /// The lexical shortlist.
    LexicalShortlist,
    /// One vocabulary for both languages.
    Vocab,
    /// The source language's vocabulary, where the two differ.
    SrcVocab,
    /// The target language's vocabulary, where the two differ.
    TrgVocab,
}

/// One file of a model.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogFile {
    /// Path under the catalog's base address, ending in `.gz`.
    pub path: String,
    /// Size of the gzip file in bytes.
    pub gz_size: u64,
    /// SHA-256 of the gzip file, lowercase hex.
    pub gz_sha256: String,
    /// Size once unpacked.
    pub size: u64,
    /// SHA-256 once unpacked, lowercase hex.
    pub sha256: String,
}

impl CatalogFile {
    /// The file's name once unpacked: the last part of its path without `.gz`.
    pub fn name(&self) -> &str {
        let name = self.packed_name();
        name.strip_suffix(".gz").unwrap_or(name)
    }

    /// The file's name as it is served: the last part of its path.
    pub fn packed_name(&self) -> &str {
        self.path.rsplit('/').next().unwrap_or(&self.path)
    }
}

/// One model: one direction of one language pair.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct CatalogModel {
    /// Source language code (`ru`, `zh_hant`).
    pub from: String,
    /// Target language code.
    pub to: String,
    /// Mozilla's name for the model's size class (`tiny`, `base`, `base-memory`).
    pub architecture: String,
    /// The model's files by role.
    pub files: BTreeMap<FileRole, CatalogFile>,
}

impl CatalogModel {
    /// The catalog key of the model, `from-to`.
    pub fn key(&self) -> String {
        format!("{}-{}", self.from, self.to)
    }

    /// Bytes to download for the whole model.
    pub fn download_size(&self) -> u64 {
        self.files.values().map(|file| file.gz_size).sum()
    }

    /// Bytes the model takes on disk once unpacked.
    pub fn disk_size(&self) -> u64 {
        self.files.values().map(|file| file.size).sum()
    }
}

/// What is wrong with a catalog.
#[derive(Debug, thiserror::Error)]
pub enum CatalogError {
    /// The text is not the catalog's JSON.
    #[error("the model catalog cannot be read: {0}")]
    Parse(#[from] serde_json::Error),
    /// A model lacks a file it cannot work without, or its key and
    /// languages disagree, or a hash or address is malformed.
    #[error("the model catalog entry {0} is not usable: {1}")]
    Entry(String, &'static str),
}

/// The pinned models and where they are served from.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Catalog {
    /// Mozilla's storage, where the models come from: the address the file
    /// paths are appended to, without a trailing `/`.
    pub base_url: String,
    /// The mirror the app downloads from, without a trailing `/`: every
    /// file is there under its packed name (the last part of its path).
    /// Without one the app downloads from `base_url`.
    #[serde(default)]
    pub mirror_url: Option<String>,
    /// The models by key (`ru-en`).
    pub models: BTreeMap<String, CatalogModel>,
}

/// Whether `text` is a lowercase hex SHA-256.
fn is_sha256(text: &str) -> bool {
    text.len() == 64 && text.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

impl Catalog {
    /// The catalog shipped with this build.
    ///
    /// Panics if the bundled file is malformed, which a unit test rules out.
    pub fn bundled() -> Self {
        Self::parse(BUNDLED).expect("the bundled model catalog is valid")
    }

    /// Reads and checks a catalog.
    ///
    /// Input: the JSON text. Every model must have its model file, its
    /// shortlist and either one vocabulary or a source and a target one;
    /// paths must be plain relative `.gz` paths and hashes SHA-256. Returns
    /// the catalog or what is wrong with it.
    pub fn parse(json: &str) -> Result<Self, CatalogError> {
        let catalog: Catalog = serde_json::from_str(json)?;
        if !catalog.base_url.starts_with("https://") || catalog.base_url.ends_with('/') {
            return Err(CatalogError::Entry("baseUrl".to_string(), "not an https address without a trailing slash"));
        }
        if catalog.mirror_url.as_ref().is_some_and(|url| !url.starts_with("https://") || url.ends_with('/')) {
            return Err(CatalogError::Entry("mirrorUrl".to_string(), "not an https address without a trailing slash"));
        }
        for (key, model) in &catalog.models {
            let bad = |why| Err(CatalogError::Entry(key.clone(), why));
            if *key != model.key() {
                return bad("key and languages disagree");
            }
            if model.from != PIVOT && model.to != PIVOT {
                return bad("neither language is English");
            }
            let has = |role| model.files.contains_key(&role);
            let vocab = has(FileRole::Vocab) ^ (has(FileRole::SrcVocab) && has(FileRole::TrgVocab));
            if !has(FileRole::Model) || !has(FileRole::LexicalShortlist) || !vocab {
                return bad("a needed file is missing");
            }
            for file in model.files.values() {
                let plain_path = file.path.ends_with(".gz")
                    && !file.path.starts_with('/')
                    && file.path.split('/').all(|part| !part.is_empty() && part != "." && part != "..")
                    && file.path.bytes().all(|b| b.is_ascii_alphanumeric() || b"/._-".contains(&b));
                if !plain_path {
                    return bad("a file path is not a plain relative .gz path");
                }
                if !is_sha256(&file.gz_sha256) || !is_sha256(&file.sha256) {
                    return bad("a hash is not SHA-256");
                }
            }
        }
        Ok(catalog)
    }

    /// The address a file is downloaded from: on the mirror when the
    /// catalog names one, else in Mozilla's storage.
    pub fn url(&self, file: &CatalogFile) -> String {
        match &self.mirror_url {
            Some(mirror) => format!("{mirror}/{}", file.packed_name()),
            None => format!("{}/{}", self.base_url, file.path),
        }
    }

    /// The models that translate `from` into `to`, in the order to apply them.
    ///
    /// Inputs: two language codes. Returns one model when the catalog has
    /// the pair, two when both languages have a model to and from English,
    /// and `None` when the pair cannot be translated or the languages are
    /// the same.
    pub fn route(&self, from: &str, to: &str) -> Option<Vec<&CatalogModel>> {
        if from == to {
            return None;
        }
        if let Some(direct) = self.models.get(&format!("{from}-{to}")) {
            return Some(vec![direct]);
        }
        let first = self.models.get(&format!("{from}-{PIVOT}"))?;
        let second = self.models.get(&format!("{PIVOT}-{to}"))?;
        Some(vec![first, second])
    }

    /// The languages mail can be translated from into `to`, sorted.
    pub fn sources_for(&self, to: &str) -> Vec<&str> {
        let mut sources: Vec<&str> = self
            .models
            .values()
            .map(|model| model.from.as_str())
            .chain(std::iter::once(PIVOT))
            .filter(|from| self.route(from, to).is_some())
            .collect();
        sources.sort_unstable();
        sources.dedup();
        sources
    }

    /// The languages mail can be translated into, sorted: English and every
    /// language with a model from English.
    pub fn targets(&self) -> Vec<&str> {
        let mut targets: Vec<&str> = self
            .models
            .values()
            .filter(|model| model.from == PIVOT)
            .map(|model| model.to.as_str())
            .chain(std::iter::once(PIVOT))
            .collect();
        targets.sort_unstable();
        targets.dedup();
        targets
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_bundled_catalog_is_valid_and_covers_the_registry() {
        let catalog = Catalog::bundled();
        assert_eq!(catalog.models.len(), 118);
        let russian = &catalog.models["ru-en"];
        assert_eq!(russian.files[&FileRole::Model].name(), "model.ruen.intgemm.alphas.bin");
        assert_eq!(russian.files[&FileRole::Model].size, 31_561_787);
        assert_eq!(russian.download_size(), 22_805_722 + 2_139_703 + russian.files[&FileRole::Vocab].gz_size);
        assert_eq!(
            catalog.url(&russian.files[&FileRole::Model]),
            "https://github.com/rimu-app/translation-models/releases/download/2026-12-10/model.ruen.intgemm.alphas.bin.gz"
        );
    }

    #[test]
    fn files_are_downloaded_from_the_mirror_when_there_is_one_and_have_one_name_each() {
        let mut catalog = Catalog::bundled();
        let mut names = std::collections::BTreeSet::new();
        for file in catalog.models.values().flat_map(|model| model.files.values()) {
            assert!(names.insert(file.packed_name().to_string()), "{} is served twice", file.packed_name());
        }
        catalog.mirror_url = None;
        let model = &catalog.models["ru-en"].files[&FileRole::Model];
        assert_eq!(catalog.url(model), format!("{}/{}", catalog.base_url, model.path));
    }

    #[test]
    fn routes_go_direct_or_through_english() {
        let catalog = Catalog::bundled();
        let keys = |from, to| catalog.route(from, to).map(|models| models.iter().map(|m| m.key()).collect::<Vec<_>>());
        assert_eq!(keys("ru", "en"), Some(vec!["ru-en".to_string()]));
        assert_eq!(keys("en", "de"), Some(vec!["en-de".to_string()]));
        assert_eq!(keys("ru", "de"), Some(vec!["ru-en".to_string(), "en-de".to_string()]));
        assert_eq!(keys("en", "en"), None);
        assert_eq!(keys("xx", "en"), None);
        assert_eq!(keys("ru", "xx"), None);
        assert!(catalog.targets().contains(&"en") && catalog.targets().contains(&"ru"));
        assert!(catalog.sources_for("en").contains(&"ru") && !catalog.sources_for("en").contains(&"en"));
        assert!(catalog.sources_for("ru").contains(&"en") && catalog.sources_for("ru").contains(&"de"));
    }

    #[test]
    fn a_catalog_with_an_unsafe_entry_is_refused() {
        let good =
            r#"{"baseUrl":"https://h.example","models":{"ru-en":{"from":"ru","to":"en","architecture":"tiny","files":{
            "model":{"path":"a/m.bin.gz","gzSize":1,"gzSha256":"HASH","size":2,"sha256":"HASH"},
            "lexicalShortlist":{"path":"a/l.bin.gz","gzSize":1,"gzSha256":"HASH","size":2,"sha256":"HASH"},
            "vocab":{"path":"a/v.spm.gz","gzSize":1,"gzSha256":"HASH","size":2,"sha256":"HASH"}}}}}"#
                .replace("HASH", &"ab".repeat(32));
        assert!(Catalog::parse(&good).is_ok());
        for (from, to) in [
            ("a/m.bin.gz", "../m.bin.gz"),
            ("a/m.bin.gz", "/a/m.bin.gz"),
            ("a/m.bin.gz", "a/m.bin"),
            ("https://h.example", "http://h.example"),
            ("\"from\":\"ru\"", "\"from\":\"de\""),
            ("\"to\":\"en\"", "\"to\":\"de\""),
            ("\"vocab\"", "\"srcVocab\""),
        ] {
            assert!(Catalog::parse(&good.replace(from, to)).is_err(), "{to}");
        }
        assert!(Catalog::parse(&good.replacen(&"ab".repeat(32), "xyz", 1)).is_err());
    }
}
