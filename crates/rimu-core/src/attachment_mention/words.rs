//! The words and phrases that say a file is attached, one table per language.
//!
//! Policy:
//! - Every table is scanned on every text: there is no language detection, and
//!   a word that two languages share ("anexo") simply sits in both tables.
//! - A word matches only whole (see `matcher.rs`): letters, digits, `_` or a
//!   combining mark on either side mean no match, so "detached", "attaché"
//!   and "Anhänger" never match "attached", "attach" or "Anhang". Hyphens and
//!   apostrophes separate words, so "PDF-Anhang" and "l'allegato" match.
//! - Matching ignores letter case (Unicode lower case) except for entries
//!   marked [`Case::Exact`], and treats Russian "ё" as "е" (entries are written
//!   with "ё" where the spelling has it). Nothing else is folded: "piece
//!   jointe" without the accent does not match.
//! - A space in an entry matches one or more whitespace characters (a
//!   no-break space too); a hyphen matches a hyphen or whitespace, so "ci
//!   joint" is found as well as "ci-joint".
//! - Inflected forms are listed one by one; there is no stemming.
//! - A word that mostly means something else in ordinary mail is left out or
//!   listed only inside a phrase; each such choice is noted at its table.

/// How an entry is compared with the text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Case {
    /// Letter case is ignored (and "ё" is "е").
    Any,
    /// The text must be written exactly as the entry (used for
    /// abbreviations that are ordinary words in lower case).
    Exact,
}

/// One word or phrase of a table.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Entry {
    /// The word or phrase as it is usually written.
    pub(crate) text: &'static str,
    /// How it is compared.
    pub(crate) case: Case,
}

/// An entry compared without regard to letter case.
///
/// Input: the word or phrase. Returns the entry.
const fn any(text: &'static str) -> Entry {
    Entry { text, case: Case::Any }
}

/// An entry that must be written exactly so.
///
/// Input: the word. Returns the entry.
const fn exact(text: &'static str) -> Entry {
    Entry { text, case: Case::Exact }
}

/// English.
///
/// "reattach" and its forms are listed ("I've reattached the file"); the
/// "re-attached" spelling is found through "attached" anyway. "unattached",
/// "detached" and "attaché" are other words and never match. "enclosure",
/// "enclosing" and "enclose" are left out: in ordinary mail they are mostly
/// about fences and code. "attached" also means fond of ("I'm attached to the
/// idea"); the owner asked for it and it is kept. "PFA" ("please find
/// attached", common in Indian English) is matched in capitals only.
/// "attachement" is left out: in French it means affection.
pub(crate) const ENGLISH: &[Entry] = &[
    any("attach"),
    any("attached"),
    any("attaches"),
    any("attaching"),
    any("attachment"),
    any("attachments"),
    any("reattach"),
    any("reattached"),
    any("reattaching"),
    any("enclosed"),
    exact("PFA"),
];

/// Russian.
///
/// "вложение" in every case and number, although "вложения" is also
/// "investments": the owner asked for it. "вложил", "вложила", "вложили" are
/// kept for the same reason (they also mean "invested", "put in").
/// "приложение" alone is left out (it is also "app", "application"); only
/// "в приложении" is listed, which can still mean "in the app" — the owner
/// asked for it. "в приложение" ("into the app") is left out. "приложить" is
/// left out ("приложить усилия", to make an effort, is common); the past and
/// future forms ("приложил", "приложу") and the participles ("приложенный
/// файл") are kept. "вложенный" alone means "nested" too, so it is listed only
/// with "файл". The slang "аттач"/"атач" and its common forms are listed.
pub(crate) const RUSSIAN: &[Entry] = &[
    any("вложение"),
    any("вложения"),
    any("вложению"),
    any("вложением"),
    any("вложении"),
    any("вложений"),
    any("вложениям"),
    any("вложениями"),
    any("вложениях"),
    any("во вложении"),
    any("во вложениях"),
    any("вложил"),
    any("вложила"),
    any("вложили"),
    any("вложенный файл"),
    any("вложенные файлы"),
    any("вложенном файле"),
    any("вложенным файлом"),
    any("прикрепил"),
    any("прикрепила"),
    any("прикрепили"),
    any("прикрепляю"),
    any("прикрепляем"),
    any("прикреплю"),
    any("прикрепить"),
    any("прикреплён"),
    any("прикреплена"),
    any("прикреплено"),
    any("прикреплены"),
    any("прикреплённый"),
    any("прикреплённая"),
    any("прикреплённое"),
    any("прикреплённые"),
    any("прикреплённого"),
    any("прикреплённом"),
    any("прикреплённым"),
    any("прикреплённых"),
    any("прикреплённую"),
    any("приложил"),
    any("приложила"),
    any("приложили"),
    any("приложу"),
    any("прикладываю"),
    any("прикладываем"),
    any("приложен"),
    any("приложена"),
    any("приложено"),
    any("приложены"),
    any("приложенный"),
    any("приложенная"),
    any("приложенное"),
    any("приложенные"),
    any("приложенного"),
    any("приложенном"),
    any("приложенным"),
    any("приложенных"),
    any("приложенную"),
    any("прилагаю"),
    any("прилагаем"),
    any("прилагается"),
    any("прилагаются"),
    any("прилагаемый"),
    any("прилагаемые"),
    any("прилагаемом"),
    any("в приложении"),
    any("аттач"),
    any("аттачи"),
    any("аттача"),
    any("аттаче"),
    any("в аттаче"),
    any("аттачу"),
    any("зааттачил"),
    any("зааттачила"),
    any("атач"),
    any("атачи"),
    any("атаче"),
    any("в атаче"),
];

/// German.
///
/// Separable verbs ("ich hänge die Datei an") are not found: the parts can be
/// far apart. "Anlage" and "Anlagen" alone are left out (a plant, a
/// facility, an investment); "in der Anlage" and "als Anlage" are listed.
/// "Dateianhang" is listed because the whole-word rule cannot find "Anhang"
/// inside it; "PDF-Anhang" is found through "Anhang".
pub(crate) const GERMAN: &[Entry] = &[
    any("Anhang"),
    any("Anhangs"),
    any("Anhanges"),
    any("Anhänge"),
    any("Anhängen"),
    any("im Anhang"),
    any("Dateianhang"),
    any("Dateianhänge"),
    any("Dateianhängen"),
    any("angehängt"),
    any("angehängte"),
    any("angehängten"),
    any("angehängter"),
    any("angehängtes"),
    any("angehängtem"),
    any("beigefügt"),
    any("beigefügte"),
    any("beigefügten"),
    any("beigefügter"),
    any("beigefügtes"),
    any("beifügen"),
    any("angefügt"),
    any("anbei"),
    any("beiliegend"),
    any("beiliegende"),
    any("beiliegenden"),
    any("in der Anlage"),
    any("als Anlage"),
];

/// French.
///
/// "PJ" is matched in capitals only ("pj" is not an abbreviation people
/// write in lower case). "joint" and "jointe" alone are left out (a joint, a
/// seal); they are listed in "ci-joint", "pièce jointe", "fichier joint" and
/// "document joint". "je (vous) joins" is the usual way to say "I attach".
/// "attaché" is left out (attached to, fond of; also a diplomat).
pub(crate) const FRENCH: &[Entry] = &[
    any("pièce jointe"),
    any("pièces jointes"),
    any("en pièce jointe"),
    any("en pièces jointes"),
    exact("PJ"),
    any("ci-joint"),
    any("ci-jointe"),
    any("ci-joints"),
    any("ci-jointes"),
    any("fichier joint"),
    any("fichiers joints"),
    any("document joint"),
    any("documents joints"),
    any("je joins"),
    any("je vous joins"),
    any("je te joins"),
    any("nous joignons"),
    any("nous vous joignons"),
    any("en annexe"),
    any("annexé"),
    any("annexée"),
    any("annexés"),
    any("annexées"),
];

/// Spanish.
///
/// "adjunto" is also "deputy, assistant" ("profesor adjunto"); kept, it is
/// rare in mail. "anexo" is shared with Portuguese.
pub(crate) const SPANISH: &[Entry] = &[
    any("adjunto"),
    any("adjunta"),
    any("adjuntos"),
    any("adjuntas"),
    any("adjuntar"),
    any("adjuntado"),
    any("adjuntada"),
    any("adjuntados"),
    any("adjuntamos"),
    any("adjunté"),
    any("archivo adjunto"),
    any("archivos adjuntos"),
    any("anexo"),
    any("anexos"),
    any("anexado"),
];

/// Portuguese (Brazil and Portugal).
pub(crate) const PORTUGUESE: &[Entry] = &[
    any("anexo"),
    any("anexos"),
    any("anexa"),
    any("anexas"),
    any("anexado"),
    any("anexada"),
    any("anexados"),
    any("anexadas"),
    any("anexei"),
    any("anexamos"),
    any("anexar"),
    any("anexando"),
    any("em anexo"),
    any("segue anexo"),
    any("segue em anexo"),
    any("seguem anexos"),
    any("seguem em anexo"),
    any("arquivo anexo"),
    any("arquivos anexos"),
    any("ficheiro anexo"),
    any("ficheiros anexos"),
];

/// Italian.
pub(crate) const ITALIAN: &[Entry] = &[
    any("allegato"),
    any("allegati"),
    any("allegata"),
    any("allegate"),
    any("in allegato"),
    any("allego"),
    any("alleghiamo"),
    any("allegare"),
    any("allegando"),
    any("allegherò"),
];

/// Dutch.
///
/// "toegevoegd" (added) is left out: it is said of anything added. The
/// separable "voeg … bij" is not found.
pub(crate) const DUTCH: &[Entry] = &[
    any("bijlage"),
    any("bijlagen"),
    any("bijlages"),
    any("in de bijlage"),
    any("in bijlage"),
    any("als bijlage"),
    any("bijgevoegd"),
    any("bijgevoegde"),
    any("bijgesloten"),
    any("bijgaand"),
    any("bijgaande"),
];

/// Every table, in the order they are listed above.
pub(crate) const TABLES: &[&[Entry]] = &[ENGLISH, RUSSIAN, GERMAN, FRENCH, SPANISH, PORTUGUESE, ITALIAN, DUTCH];
