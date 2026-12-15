//! Templates across the bridge.
//!
//! The app lists the templates (texts the person writes often), saves one
//! under a name, removes one and puts a removed one back (undo). Templates
//! are global, not per account; see `rimu_store::templates`.

use rimu_store::{SaveTemplate, Template, TemplateFile, TemplateId, TEMPLATE_FILES_LIMIT};

use crate::{Result, Rimu};

/// A file of a template: its description; the bytes are read by key.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TemplateFileInfo {
    /// The file name shown and attached.
    pub filename: String,
    /// Its media type, such as `application/pdf`.
    pub mime: String,
    /// Its size in bytes.
    pub size: u64,
    /// The random hex id naming its bytes in the store.
    pub key: String,
}

impl From<TemplateFile> for TemplateFileInfo {
    /// Convert the stored file.
    fn from(file: TemplateFile) -> Self {
        TemplateFileInfo { filename: file.filename, mime: file.mime, size: file.size, key: file.key }
    }
}

impl From<TemplateFileInfo> for TemplateFile {
    /// Convert back to the stored file.
    fn from(info: TemplateFileInfo) -> Self {
        TemplateFile { filename: info.filename, mime: info.mime, size: info.size, key: info.key }
    }
}

/// A template: a named text with an optional subject.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TemplateInfo {
    /// Its id.
    pub id: i64,
    /// The name shown in the list, without surrounding spaces.
    pub name: String,
    /// The subject it puts into a message; may be empty.
    pub subject: String,
    /// The text, as Markdown.
    pub markdown: String,
    /// Its files, in order.
    pub files: Vec<TemplateFileInfo>,
}

impl From<Template> for TemplateInfo {
    /// Convert the stored row.
    fn from(template: Template) -> Self {
        TemplateInfo {
            id: template.id.0,
            name: template.name,
            subject: template.subject,
            markdown: template.markdown,
            files: template.files.into_iter().map(TemplateFileInfo::from).collect(),
        }
    }
}

impl From<TemplateInfo> for Template {
    /// Convert back to the stored row.
    fn from(info: TemplateInfo) -> Self {
        Template {
            id: TemplateId(info.id),
            name: info.name,
            subject: info.subject,
            markdown: info.markdown,
            files: info.files.into_iter().map(TemplateFile::from).collect(),
        }
    }
}

/// What saving a template did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SaveTemplateResult {
    /// Inserted or updated; this is the stored template.
    Saved {
        /// The stored template.
        template: TemplateInfo,
    },
    /// Another template has this name, ignoring case and surrounding
    /// spaces.
    NameTaken,
    /// An id was given that no template has.
    Missing,
    /// The name is empty after dropping surrounding spaces.
    EmptyName,
    /// The files add up to more than [`Rimu::template_files_limit`] bytes.
    TooLarge,
    /// A file's key names no stored file.
    MissingFile,
}

impl From<SaveTemplate> for SaveTemplateResult {
    /// Convert the store's answer.
    fn from(saved: SaveTemplate) -> Self {
        match saved {
            SaveTemplate::Saved(template) => SaveTemplateResult::Saved { template: template.into() },
            SaveTemplate::NameTaken => SaveTemplateResult::NameTaken,
            SaveTemplate::Missing => SaveTemplateResult::Missing,
            SaveTemplate::EmptyName => SaveTemplateResult::EmptyName,
            SaveTemplate::TooLarge => SaveTemplateResult::TooLarge,
            SaveTemplate::MissingFile => SaveTemplateResult::MissingFile,
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// Every template, by name ignoring case.
    ///
    /// Returns the templates, or a storage error.
    pub fn templates(&self) -> Result<Vec<TemplateInfo>> {
        Ok(self.core.store().templates()?.into_iter().map(TemplateInfo::from).collect())
    }

    /// Write a file of a template into the store.
    ///
    /// Inputs: the file name, its media type and its bytes. Returns the
    /// record with the key it was stored under; no template refers to it
    /// until [`Rimu::save_template`] is given it.
    pub fn store_template_file(&self, filename: String, mime: String, data: Vec<u8>) -> Result<TemplateFileInfo> {
        Ok(self.core.store().store_template_file(&filename, &mime, &data)?.into())
    }

    /// The bytes of a template file.
    ///
    /// Input: its key. Returns the bytes, or `None` for an unknown key.
    pub fn template_file_data(&self, key: String) -> Result<Option<Vec<u8>>> {
        Ok(self.core.store().template_file_data(&key)?)
    }

    /// Delete the template files nothing refers to.
    ///
    /// Input: the keys to keep although no template has them: those of an
    /// open editor and of a removal that can still be undone. Returns how
    /// many files were deleted.
    pub fn collect_template_files(&self, keep: Vec<String>) -> Result<u32> {
        Ok(self.core.store().collect_template_files(&keep)? as u32)
    }

    /// The most the files of one template may add up to, in bytes.
    pub fn template_files_limit(&self) -> u64 {
        TEMPLATE_FILES_LIMIT
    }

    /// Add a template, or change one.
    ///
    /// Inputs: the id of the template to change (`None` adds one), its name,
    /// its subject, its Markdown text and its files in order (they replace
    /// the template's files; sizes are read from the stored files). Returns
    /// what happened: the stored template, or that the name is taken
    /// (ignoring case), the id unknown, the name empty, the files too large
    /// or one of them missing; in those cases nothing was changed.
    pub fn save_template(
        &self,
        id: Option<i64>,
        name: String,
        subject: String,
        markdown: String,
        files: Vec<TemplateFileInfo>,
    ) -> Result<SaveTemplateResult> {
        let files: Vec<TemplateFile> = files.into_iter().map(TemplateFile::from).collect();
        Ok(self.core.store().save_template(id.map(TemplateId), &name, &subject, &markdown, &files)?.into())
    }

    /// Remove a template.
    ///
    /// Input: its id. Returns what was removed, for
    /// [`Rimu::restore_template`], or `None` when there was none.
    pub fn remove_template(&self, id: i64) -> Result<Option<TemplateInfo>> {
        Ok(self.core.store().remove_template(TemplateId(id))?.map(TemplateInfo::from))
    }

    /// Put a removed template back with its id (undo).
    ///
    /// Input: what [`Rimu::remove_template`] returned. Returns `false` when
    /// it could not come back because its id or its name is in use again.
    pub fn restore_template(&self, template: TemplateInfo) -> Result<bool> {
        Ok(self.core.store().restore_template(&template.into())?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A core in a fresh directory.
    fn rimu() -> (tempfile::TempDir, std::sync::Arc<Rimu>) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        (dir, rimu)
    }

    #[test]
    fn a_template_is_saved_changed_removed_and_restored() {
        let (_dir, rimu) = rimu();
        let SaveTemplateResult::Saved { template } =
            rimu.save_template(None, " Thanks ".into(), "Re: thanks".into(), "Thank **you**".into(), vec![]).unwrap()
        else {
            panic!("refused");
        };
        assert_eq!(template.name, "Thanks");
        let changed =
            rimu.save_template(Some(template.id), "thanks".into(), String::new(), "Thanks".into(), vec![]).unwrap();
        let SaveTemplateResult::Saved { template: changed } = changed else { panic!("refused") };
        assert_eq!((changed.id, changed.subject.as_str()), (template.id, ""));
        assert_eq!(rimu.templates().unwrap(), vec![changed.clone()]);
        let removed = rimu.remove_template(template.id).unwrap().unwrap();
        assert_eq!(removed, changed);
        assert!(rimu.templates().unwrap().is_empty());
        assert!(rimu.restore_template(removed.clone()).unwrap());
        assert_eq!(rimu.templates().unwrap(), vec![removed]);
    }

    #[test]
    fn refusals_cross_the_bridge() {
        let (_dir, rimu) = rimu();
        rimu.save_template(None, "Thanks".into(), String::new(), String::new(), vec![]).unwrap();
        let taken = rimu.save_template(None, " THANKS".into(), String::new(), String::new(), vec![]).unwrap();
        assert_eq!(taken, SaveTemplateResult::NameTaken);
        let empty = rimu.save_template(None, "  ".into(), String::new(), String::new(), vec![]).unwrap();
        assert_eq!(empty, SaveTemplateResult::EmptyName);
        let missing = rimu.save_template(Some(999), "Other".into(), String::new(), String::new(), vec![]).unwrap();
        assert_eq!(missing, SaveTemplateResult::Missing);
        assert_eq!(rimu.templates().unwrap().len(), 1);
    }

    #[test]
    fn files_cross_the_bridge_and_are_collected() {
        let (_dir, rimu) = rimu();
        assert_eq!(rimu.template_files_limit(), 25 * 1024 * 1024);
        let kept = rimu.store_template_file("a.txt".into(), "text/plain".into(), b"alpha".to_vec()).unwrap();
        let stray = rimu.store_template_file("b.txt".into(), "text/plain".into(), b"beta".to_vec()).unwrap();
        assert_eq!((kept.size, kept.filename.as_str()), (5, "a.txt"));
        let saved = rimu.save_template(None, "T".into(), String::new(), String::new(), vec![kept.clone()]).unwrap();
        let SaveTemplateResult::Saved { template } = saved else { panic!("refused") };
        assert_eq!(template.files, vec![kept.clone()]);
        assert_eq!(rimu.template_file_data(kept.key.clone()).unwrap(), Some(b"alpha".to_vec()));
        assert_eq!(rimu.collect_template_files(vec![]).unwrap(), 1);
        assert_eq!(rimu.template_file_data(stray.key).unwrap(), None);
        let removed = rimu.remove_template(template.id).unwrap().unwrap();
        assert_eq!(removed.files, vec![kept.clone()]);
        assert!(rimu.restore_template(removed.clone()).unwrap());
        rimu.remove_template(template.id).unwrap();
        assert_eq!(rimu.collect_template_files(vec![]).unwrap(), 1);
        assert!(!rimu.restore_template(removed).unwrap(), "its bytes were collected");
    }

    #[test]
    fn file_refusals_cross_the_bridge() {
        let (_dir, rimu) = rimu();
        let ghost = TemplateFileInfo {
            filename: "x".into(),
            mime: "text/plain".into(),
            size: 1,
            key: "00000000000000000000000000000001".into(),
        };
        let missing = rimu.save_template(None, "T".into(), String::new(), String::new(), vec![ghost]).unwrap();
        assert_eq!(missing, SaveTemplateResult::MissingFile);
        let big = vec![0u8; rimu.template_files_limit() as usize];
        let a = rimu.store_template_file("big".into(), "x/y".into(), big).unwrap();
        let b = rimu.store_template_file("one".into(), "x/y".into(), vec![1]).unwrap();
        let over = rimu.save_template(None, "T".into(), String::new(), String::new(), vec![a, b]).unwrap();
        assert_eq!(over, SaveTemplateResult::TooLarge);
        assert!(rimu.templates().unwrap().is_empty());
    }
}
