//! Reading files to attach.

use std::path::Path;

use anyhow::Context;
use shide_core::OutgoingAttachment;

/// MIME types by lower-case file extension, for the common attachment kinds.
const MIME_BY_EXTENSION: &[(&str, &str)] = &[
    ("png", "image/png"),
    ("jpg", "image/jpeg"),
    ("jpeg", "image/jpeg"),
    ("gif", "image/gif"),
    ("webp", "image/webp"),
    ("heic", "image/heic"),
    ("svg", "image/svg+xml"),
    ("pdf", "application/pdf"),
    ("txt", "text/plain"),
    ("md", "text/markdown"),
    ("csv", "text/csv"),
    ("html", "text/html"),
    ("json", "application/json"),
    ("zip", "application/zip"),
    ("docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
    ("xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
    ("pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
    ("ics", "text/calendar"),
];

/// Guess a file's MIME type from its name.
///
/// Input: the file name. Returns the type for a known extension and
/// `application/octet-stream` otherwise.
pub fn mime_for(filename: &str) -> &'static str {
    let extension = filename.rsplit_once('.').map(|(_, ext)| ext.to_ascii_lowercase()).unwrap_or_default();
    MIME_BY_EXTENSION.iter().find(|(known, _)| *known == extension).map_or("application/octet-stream", |(_, mime)| mime)
}

/// Read a file as an attachment.
///
/// Inputs: the path and whether the file is an inline image. An inline image
/// gets its file name as content id, so the Markdown refers to it as
/// `![alt](cid:<file name>)`. Returns the attachment or an error if the file
/// cannot be read.
pub fn read_attachment(path: &Path, inline: bool) -> anyhow::Result<OutgoingAttachment> {
    let data = std::fs::read(path).with_context(|| format!("could not read {}", path.display()))?;
    let filename =
        path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_else(|| "attachment".into());
    Ok(OutgoingAttachment {
        mime: mime_for(&filename).to_string(),
        inline_cid: inline.then(|| filename.clone()),
        filename,
        data,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mime_types_come_from_the_extension() {
        assert_eq!(mime_for("Chart.PNG"), "image/png");
        assert_eq!(mime_for("report.final.pdf"), "application/pdf");
        assert_eq!(mime_for("README"), "application/octet-stream");
        assert_eq!(mime_for("data.bin"), "application/octet-stream");
    }

    #[test]
    fn inline_files_use_their_name_as_content_id() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("chart.png");
        std::fs::write(&path, [1, 2, 3]).unwrap();
        let inline = read_attachment(&path, true).unwrap();
        assert_eq!((inline.filename.as_str(), inline.mime.as_str()), ("chart.png", "image/png"));
        assert_eq!(inline.inline_cid.as_deref(), Some("chart.png"));
        assert_eq!(read_attachment(&path, false).unwrap().inline_cid, None);
        assert!(read_attachment(&dir.path().join("missing"), false).is_err());
    }
}
