//! Public keys and certificates learned from mail, for checking
//! signatures. The store keeps the bytes; `rimu-crypto` gives them meaning.

use rimu_model::mailbox_as_kept;
use rusqlite::{params, OptionalExtension};

use crate::db::Store;
use crate::error::Result;

/// Where a stored OpenPGP key came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PgpKeySource {
    /// The `Autocrypt` header of the sender's own mail. Nothing but that
    /// mail vouches for the key.
    Autocrypt,
    /// A key file the user added for the address. Nobody but the user's
    /// choice vouches for the key.
    File,
}

impl PgpKeySource {
    /// The word the source is stored as.
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            PgpKeySource::Autocrypt => "autocrypt",
            PgpKeySource::File => "file",
        }
    }

    /// Read a stored source.
    ///
    /// Input: the stored word. Returns the source, or `None` for a word a
    /// newer build wrote.
    pub(crate) fn from_str(word: &str) -> Option<Self> {
        match word {
            "autocrypt" => Some(PgpKeySource::Autocrypt),
            "file" => Some(PgpKeySource::File),
            // A source this build does not know: the caller skips the key.
            _ => None,
        }
    }
}

/// An OpenPGP public key to remember.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewPgpKey<'a> {
    /// The primary key's fingerprint, upper-case hex.
    pub fingerprint: &'a str,
    /// The key ids of the primary key and its subkeys, 16 upper-case hex
    /// characters each.
    pub key_ids: &'a [String],
    /// The address the key was learned for.
    pub email: &'a str,
    /// The key, binary.
    pub key: &'a [u8],
    /// Where it came from.
    pub source: PgpKeySource,
    /// The date of the mail that announced it, or when the user added its
    /// file, Unix seconds; a date ahead of the clock counts as now.
    pub announced_at: i64,
}

/// A stored key after a newer copy of it was merged in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MergedPgpKey {
    /// The merged key, binary.
    pub key: Vec<u8>,
    /// The key ids of its primary key and subkeys, 16 upper-case hex
    /// characters each.
    pub key_ids: Vec<String>,
}

/// A stored OpenPGP public key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredPgpKey {
    /// The primary key's fingerprint, upper-case hex.
    pub fingerprint: String,
    /// The key, binary.
    pub key: Vec<u8>,
    /// The addresses that announced the key, with how each did, first
    /// announcement first. Never empty.
    pub addresses: Vec<PgpKeyAddress>,
}

/// An address a stored OpenPGP key was learned for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PgpKeyAddress {
    /// The address, lower-case.
    pub email: String,
    /// How the address announced the key.
    pub source: PgpKeySource,
}

/// An S/MIME certificate stored for an address.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct StoredCertificate {
    /// The certificate, DER.
    pub certificate: Vec<u8>,
    /// The certificates between it and its root, DER; empty when there are
    /// none or they are not known.
    pub intermediates: Vec<Vec<u8>>,
}

/// Certificates as one column holds them: each as its length (four bytes,
/// big-endian) and its bytes.
fn joined(certificates: &[Vec<u8>]) -> Vec<u8> {
    let mut out = Vec::new();
    for certificate in certificates {
        // A certificate is a few kilobytes; one that is not is left out.
        let Ok(len) = u32::try_from(certificate.len()) else { continue };
        out.extend_from_slice(&len.to_be_bytes());
        out.extend_from_slice(certificate);
    }
    out
}

/// Take apart what [`joined`] made. Input: the column. Returns the
/// certificates up to the first that is cut short.
fn separated(mut column: &[u8]) -> Vec<Vec<u8>> {
    let mut certificates = Vec::new();
    while let Some((len, rest)) = column.split_first_chunk::<4>() {
        let len = u32::from_be_bytes(*len) as usize;
        let Some(certificate) = rest.get(..len) else { break };
        certificates.push(certificate.to_vec());
        column = &rest[len..];
    }
    certificates
}

impl Store {
    /// Remember an OpenPGP public key for an address.
    ///
    /// Inputs: the key with the address that announced it, the current
    /// time in Unix seconds, and a function that merges this copy into the
    /// stored one. A key whose fingerprint is not stored yet is stored as
    /// given. For one that is, `merge` is called with the stored bytes
    /// (inside the same transaction, so two copies arriving at once
    /// cannot lose each other's additions): what it returns replaces the
    /// stored bytes and adds to the key ids, and `None` leaves the stored
    /// key as it is. The key's first date stays either way. The address is
    /// added to the addresses the key was learned for unless it is there
    /// already; the newest announcement of it is remembered, and a key the
    /// user adds from a file counts as from a file from then on. Returns
    /// whether anything changed: the key is new, its bytes changed, this
    /// address is new for it or the key is from a file now.
    pub fn save_pgp_key(
        &self,
        key: &NewPgpKey<'_>,
        now: i64,
        merge: &dyn Fn(&[u8]) -> Option<MergedPgpKey>,
    ) -> Result<bool> {
        let email = mailbox_as_kept(key.email);
        self.write(|tx| {
            let stored: Option<Vec<u8>> = tx
                .query_row("SELECT key FROM pgp_key WHERE fingerprint = ?1", params![key.fingerprint], |row| row.get(0))
                .optional()?;
            let (bytes, key_ids): (Option<&[u8]>, Vec<String>) = match &stored {
                None => (Some(key.key), key.key_ids.to_vec()),
                Some(stored) => match merge(stored) {
                    Some(merged) if merged.key != *stored => {
                        tx.execute(
                            "UPDATE pgp_key SET key = ?2 WHERE fingerprint = ?1",
                            params![key.fingerprint, merged.key],
                        )?;
                        (None, merged.key_ids)
                    }
                    Some(_) | None => (None, Vec::new()),
                },
            };
            if let Some(bytes) = bytes {
                tx.execute(
                    "INSERT INTO pgp_key (fingerprint, email, key, source, first_seen) VALUES (?1, ?2, ?3, ?4, ?5)",
                    params![key.fingerprint, email, bytes, key.source.as_str(), now],
                )?;
            }
            let changed = stored.is_none() || !key_ids.is_empty();
            for key_id in &key_ids {
                tx.execute(
                    "INSERT OR IGNORE INTO pgp_key_id (key_id, fingerprint) VALUES (?1, ?2)",
                    params![key_id, key.fingerprint],
                )?;
            }
            let named = tx.execute(
                "INSERT OR IGNORE INTO pgp_key_address (fingerprint, email, source, first_seen, announced_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![key.fingerprint, email, key.source.as_str(), now, key.announced_at.min(now)],
            )? > 0;
            tx.execute(
                "UPDATE pgp_key_address SET announced_at = ?3
                 WHERE fingerprint = ?1 AND email = ?2 AND COALESCE(announced_at, 0) < ?3",
                params![key.fingerprint, email, key.announced_at.min(now)],
            )?;
            let named = named
                || match key.source {
                    PgpKeySource::Autocrypt => false,
                    PgpKeySource::File => {
                        tx.execute(
                            "UPDATE pgp_key_address SET source = ?3
                             WHERE fingerprint = ?1 AND email = ?2 AND source <> ?3",
                            params![key.fingerprint, email, key.source.as_str()],
                        )? > 0
                    }
                };
            Ok(changed || named)
        })
    }

    /// Whether an OpenPGP key is stored for an address.
    ///
    /// Inputs: the key's fingerprint, upper-case hex, and the address.
    pub fn has_pgp_key_for(&self, fingerprint: &str, email: &str) -> Result<bool> {
        self.read(|conn| {
            Ok(conn.query_row(
                "SELECT EXISTS (SELECT 1 FROM pgp_key_address WHERE fingerprint = ?1 AND email = ?2)",
                params![fingerprint, mailbox_as_kept(email)],
                |row| row.get(0),
            )?)
        })
    }

    /// The stored OpenPGP keys that have a key id.
    ///
    /// Input: key ids, 16 upper-case hex characters each, as a signature
    /// names its maker. Returns every stored key whose primary key or one
    /// of whose subkeys has one of the ids, oldest first, each once, with
    /// the addresses it was learned for. An address learned from a source
    /// this build does not know is left out, and so is a key with no
    /// address left.
    pub fn pgp_keys_with_ids(&self, key_ids: &[String]) -> Result<Vec<StoredPgpKey>> {
        self.read(|conn| {
            let mut by_id = conn.prepare(
                "SELECT k.fingerprint, k.key FROM pgp_key_id i JOIN pgp_key k ON k.fingerprint = i.fingerprint \
                 WHERE i.key_id = ?1 ORDER BY k.first_seen, k.fingerprint",
            )?;
            let mut addresses_of = conn.prepare(
                "SELECT email, source FROM pgp_key_address WHERE fingerprint = ?1 ORDER BY first_seen, email",
            )?;
            let mut keys: Vec<StoredPgpKey> = Vec::new();
            for key_id in key_ids {
                let rows = by_id
                    .query_map(params![key_id], |row| Ok((row.get::<_, String>(0)?, row.get::<_, Vec<u8>>(1)?)))?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                for (fingerprint, key) in rows {
                    if keys.iter().any(|known| known.fingerprint == fingerprint) {
                        continue;
                    }
                    let addresses: Vec<PgpKeyAddress> = addresses_of
                        .query_map(params![fingerprint], |row| {
                            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
                        })?
                        .collect::<rusqlite::Result<Vec<_>>>()?
                        .into_iter()
                        .filter_map(|(email, source)| {
                            Some(PgpKeyAddress { email, source: PgpKeySource::from_str(&source)? })
                        })
                        .collect();
                    if !addresses.is_empty() {
                        keys.push(StoredPgpKey { fingerprint, key, addresses });
                    }
                }
            }
            Ok(keys)
        })
    }

    /// Remember an S/MIME certificate seen on mail whose signature held.
    ///
    /// Inputs: the sender's address the certificate names, the certificate
    /// with those between it and its root, the end of its validity and the
    /// current time, both in Unix seconds. A certificate already stored for
    /// the address is left as it is; the ones between are added to it when
    /// it has none. Returns whether it was new.
    pub fn save_smime_certificate(
        &self,
        email: &str,
        certificate: &StoredCertificate,
        not_after: i64,
        now: i64,
    ) -> Result<bool> {
        let email = mailbox_as_kept(email);
        let intermediates = joined(&certificate.intermediates);
        self.write(|tx| {
            let is_new = tx.execute(
                "INSERT OR IGNORE INTO smime_certificate (email, certificate, not_after, first_seen, intermediates)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![email, certificate.certificate, not_after, now, intermediates],
            )? > 0;
            tx.execute(
                "UPDATE smime_certificate SET intermediates = ?3
                 WHERE email = ?1 AND certificate = ?2 AND length(COALESCE(intermediates, x'')) = 0",
                params![email, certificate.certificate, intermediates],
            )?;
            Ok(is_new)
        })
    }

    /// The S/MIME certificates stored for an address.
    ///
    /// Input: the address (case does not matter). Returns the certificates,
    /// the one valid longest first.
    pub fn smime_certificates(&self, email: &str) -> Result<Vec<StoredCertificate>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT certificate, intermediates FROM smime_certificate WHERE email = ?1
                 ORDER BY not_after DESC, certificate",
            )?;
            let rows = stmt
                .query_map(params![mailbox_as_kept(email)], |row| {
                    let intermediates: Option<Vec<u8>> = row.get(1)?;
                    Ok(StoredCertificate {
                        certificate: row.get(0)?,
                        intermediates: separated(&intermediates.unwrap_or_default()),
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// When mail from an address first brought a certificate.
    ///
    /// Inputs: the address (case does not matter) and the certificate, DER.
    /// Returns the time, Unix seconds, or `None` when it is not stored.
    pub fn smime_certificate_first_seen(&self, email: &str, certificate: &[u8]) -> Result<Option<i64>> {
        self.read(|conn| {
            Ok(conn
                .query_row(
                    "SELECT first_seen FROM smime_certificate WHERE email = ?1 AND certificate = ?2",
                    params![mailbox_as_kept(email), certificate],
                    |row| row.get(0),
                )
                .optional()?)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A key to store.
    ///
    /// Inputs: the fingerprint, its key ids and the bytes. Returns the key
    /// for `anna@petrova.example` from an Autocrypt header.
    fn key<'a>(fingerprint: &'a str, key_ids: &'a [String], bytes: &'a [u8]) -> NewPgpKey<'a> {
        NewPgpKey {
            fingerprint,
            key_ids,
            email: " Anna@Petrova.Example ",
            key: bytes,
            source: PgpKeySource::Autocrypt,
            announced_at: 5,
        }
    }

    /// The addresses of a stored key, as plain strings.
    fn emails(key: &StoredPgpKey) -> Vec<&str> {
        key.addresses.iter().map(|address| address.email.as_str()).collect()
    }

    #[test]
    fn keys_are_found_by_any_of_their_key_ids_and_kept_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let ids_a = vec!["AAAAAAAAAAAAAAAA".to_string(), "BBBBBBBBBBBBBBBB".to_string()];
        let ids_c = vec!["CCCCCCCCCCCCCCCC".to_string()];
        assert!(store.save_pgp_key(&key("FA", &ids_a, b"key a"), 10, &|_| None).unwrap());
        assert!(store.save_pgp_key(&key("FC", &ids_c, b"key c"), 20, &|_| None).unwrap());
        assert!(
            !store.save_pgp_key(&key("FA", &ids_c, b"other bytes"), 30, &|_| None).unwrap(),
            "the first copy stays"
        );

        let found = store.pgp_keys_with_ids(&["BBBBBBBBBBBBBBBB".to_string()]).unwrap();
        assert_eq!(
            found,
            vec![StoredPgpKey {
                fingerprint: "FA".into(),
                key: b"key a".to_vec(),
                addresses: vec![PgpKeyAddress {
                    email: "anna@petrova.example".into(),
                    source: PgpKeySource::Autocrypt
                }],
            }]
        );
        let both = store.pgp_keys_with_ids(&[ids_a[0].clone(), ids_a[1].clone(), ids_c[0].clone()]).unwrap();
        assert_eq!(both.iter().map(|k| k.key.clone()).collect::<Vec<_>>(), vec![b"key a".to_vec(), b"key c".to_vec()]);
        assert!(store.pgp_keys_with_ids(&["DDDDDDDDDDDDDDDD".to_string()]).unwrap().is_empty());
        assert!(store.pgp_keys_with_ids(&[]).unwrap().is_empty());
    }

    #[test]
    fn a_key_belongs_only_to_the_addresses_that_announced_it() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let ids = vec!["AAAAAAAAAAAAAAAA".to_string()];
        assert!(store.save_pgp_key(&key("FA", &ids, b"key a"), 10, &|_| None).unwrap());
        assert_eq!(emails(&store.pgp_keys_with_ids(&ids).unwrap()[0]), vec!["anna@petrova.example"]);

        let for_mira = NewPgpKey { email: "Mira@Petrova.Example", ..key("FA", &ids, b"key a") };
        assert!(store.save_pgp_key(&for_mira, 20, &|_| None).unwrap(), "a new address for a known key");
        assert!(!store.save_pgp_key(&for_mira, 30, &|_| None).unwrap());
        let found = store.pgp_keys_with_ids(&ids).unwrap();
        assert_eq!(found.len(), 1);
        assert_eq!(emails(&found[0]), vec!["anna@petrova.example", "mira@petrova.example"]);
    }

    #[test]
    fn how_an_address_got_its_key_is_remembered() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let ids = vec!["AAAAAAAAAAAAAAAA".to_string()];
        let from_file = NewPgpKey { source: PgpKeySource::File, ..key("FA", &ids, b"key a") };
        assert!(store.save_pgp_key(&from_file, 10, &|_| None).unwrap());
        let for_mira = NewPgpKey { email: "mira@petrova.example", ..key("FA", &ids, b"key a") };
        assert!(store.save_pgp_key(&for_mira, 20, &|_| None).unwrap());
        let sources: Vec<PgpKeySource> =
            store.pgp_keys_with_ids(&ids).unwrap()[0].addresses.iter().map(|address| address.source).collect();
        assert_eq!(sources, vec![PgpKeySource::File, PgpKeySource::Autocrypt]);
    }

    #[test]
    fn a_newer_copy_is_merged_into_the_stored_key() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let old_ids = vec!["AAAAAAAAAAAAAAAA".to_string()];
        let new_ids = vec!["AAAAAAAAAAAAAAAA".to_string(), "BBBBBBBBBBBBBBBB".to_string()];
        assert!(store.save_pgp_key(&key("FA", &old_ids, b"old"), 10, &|_| panic!("nothing to merge into")).unwrap());

        let merge = |stored: &[u8]| {
            assert_eq!(stored, b"old");
            Some(MergedPgpKey { key: b"old+new".to_vec(), key_ids: new_ids.clone() })
        };
        assert!(store.save_pgp_key(&key("FA", &new_ids, b"new"), 20, &merge).unwrap());
        let found = store.pgp_keys_with_ids(&["BBBBBBBBBBBBBBBB".to_string()]).unwrap();
        assert_eq!(found.len(), 1, "the new subkey's id finds the key");
        assert_eq!(found[0].key, b"old+new");
        assert_eq!(emails(&found[0]), vec!["anna@petrova.example"]);

        // A merge that changes nothing is no change.
        let same = |stored: &[u8]| Some(MergedPgpKey { key: stored.to_vec(), key_ids: new_ids.clone() });
        assert!(!store.save_pgp_key(&key("FA", &new_ids, b"new"), 30, &same).unwrap());
    }

    #[test]
    fn certificates_are_kept_once_per_address() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let short = StoredCertificate { certificate: b"short".to_vec(), intermediates: Vec::new() };
        let long = StoredCertificate { certificate: b"long".to_vec(), intermediates: Vec::new() };
        assert!(store.save_smime_certificate("Anna@Petrova.Example", &short, 100, 1).unwrap());
        assert!(store.save_smime_certificate("anna@petrova.example", &long, 900, 2).unwrap());
        assert!(!store.save_smime_certificate("anna@petrova.example", &long, 900, 3).unwrap());
        assert_eq!(store.smime_certificates("ANNA@petrova.example").unwrap(), vec![long.clone(), short.clone()]);
        // What stands between it and its root is added once it is known.
        let whole = StoredCertificate { intermediates: vec![b"issuing".to_vec(), b"policy".to_vec()], ..long.clone() };
        assert!(!store.save_smime_certificate("anna@petrova.example", &whole, 900, 4).unwrap());
        assert!(!store.save_smime_certificate("anna@petrova.example", &long, 900, 5).unwrap());
        assert_eq!(store.smime_certificates("anna@petrova.example").unwrap(), vec![whole, short]);
        assert!(store.smime_certificates("other@petrova.example").unwrap().is_empty());
    }
}
