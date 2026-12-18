//! Public keys and certificates learned from mail, for checking
//! signatures. The store keeps the bytes; `rimu-crypto` gives them meaning.

use rusqlite::params;

use crate::db::Store;
use crate::error::Result;

/// Where a stored OpenPGP key came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PgpKeySource {
    /// The `Autocrypt` header of the sender's own mail. Nothing but that
    /// mail vouches for the key.
    Autocrypt,
}

impl PgpKeySource {
    /// The word the source is stored as.
    fn as_str(self) -> &'static str {
        match self {
            PgpKeySource::Autocrypt => "autocrypt",
        }
    }

    /// Read a stored source.
    ///
    /// Input: the stored word. Returns the source, or `None` for a word a
    /// newer build wrote.
    fn from_str(word: &str) -> Option<Self> {
        match word {
            "autocrypt" => Some(PgpKeySource::Autocrypt),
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
}

/// A stored OpenPGP public key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredPgpKey {
    /// The key, binary.
    pub key: Vec<u8>,
    /// Where it came from.
    pub source: PgpKeySource,
}

impl Store {
    /// Remember an OpenPGP public key.
    ///
    /// Inputs: the key and the current time in Unix seconds. A key whose
    /// fingerprint is already stored is left as it is (its first address,
    /// source and date stay). Returns whether the key was new.
    pub fn save_pgp_key(&self, key: &NewPgpKey<'_>, now: i64) -> Result<bool> {
        self.write(|tx| {
            let added = tx.execute(
                "INSERT OR IGNORE INTO pgp_key (fingerprint, email, key, source, first_seen) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![key.fingerprint, key.email.trim().to_lowercase(), key.key, key.source.as_str(), now],
            )? > 0;
            if added {
                for key_id in key.key_ids {
                    tx.execute(
                        "INSERT OR IGNORE INTO pgp_key_id (key_id, fingerprint) VALUES (?1, ?2)",
                        params![key_id, key.fingerprint],
                    )?;
                }
            }
            Ok(added)
        })
    }

    /// The stored OpenPGP keys that have a key id.
    ///
    /// Input: key ids, 16 upper-case hex characters each, as a signature
    /// names its maker. Returns every stored key whose primary key or one
    /// of whose subkeys has one of the ids, oldest first, each once; keys
    /// from a source this build does not know are left out.
    pub fn pgp_keys_with_ids(&self, key_ids: &[String]) -> Result<Vec<StoredPgpKey>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT k.fingerprint, k.key, k.source FROM pgp_key_id i JOIN pgp_key k ON k.fingerprint = i.fingerprint \
                 WHERE i.key_id = ?1 ORDER BY k.first_seen, k.fingerprint",
            )?;
            let mut seen: Vec<String> = Vec::new();
            let mut keys: Vec<StoredPgpKey> = Vec::new();
            for key_id in key_ids {
                let rows = stmt
                    .query_map(params![key_id], |row| {
                        Ok((row.get::<_, String>(0)?, row.get::<_, Vec<u8>>(1)?, row.get::<_, String>(2)?))
                    })?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                for (fingerprint, key, source) in rows {
                    let Some(source) = PgpKeySource::from_str(&source) else { continue };
                    if !seen.contains(&fingerprint) {
                        seen.push(fingerprint);
                        keys.push(StoredPgpKey { key, source });
                    }
                }
            }
            Ok(keys)
        })
    }

    /// Remember an S/MIME certificate seen on mail whose signature held.
    ///
    /// Inputs: the sender's address the certificate names, the certificate
    /// (DER), the end of its validity and the current time, both in Unix
    /// seconds. A certificate already stored for the address is left as it
    /// is. Returns whether it was new.
    pub fn save_smime_certificate(&self, email: &str, certificate: &[u8], not_after: i64, now: i64) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "INSERT OR IGNORE INTO smime_certificate (email, certificate, not_after, first_seen) \
                 VALUES (?1, ?2, ?3, ?4)",
                params![email.trim().to_lowercase(), certificate, not_after, now],
            )? > 0)
        })
    }

    /// The S/MIME certificates stored for an address.
    ///
    /// Input: the address (case does not matter). Returns the certificates
    /// (DER), the one valid longest first.
    pub fn smime_certificates(&self, email: &str) -> Result<Vec<Vec<u8>>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT certificate FROM smime_certificate WHERE email = ?1 ORDER BY not_after DESC, certificate",
            )?;
            let rows = stmt
                .query_map(params![email.trim().to_lowercase()], |row| row.get(0))?
                .collect::<rusqlite::Result<Vec<Vec<u8>>>>()?;
            Ok(rows)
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
        NewPgpKey { fingerprint, key_ids, email: " Anna@Petrova.Example ", key: bytes, source: PgpKeySource::Autocrypt }
    }

    #[test]
    fn keys_are_found_by_any_of_their_key_ids_and_kept_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let ids_a = vec!["AAAAAAAAAAAAAAAA".to_string(), "BBBBBBBBBBBBBBBB".to_string()];
        let ids_c = vec!["CCCCCCCCCCCCCCCC".to_string()];
        assert!(store.save_pgp_key(&key("FA", &ids_a, b"key a"), 10).unwrap());
        assert!(store.save_pgp_key(&key("FC", &ids_c, b"key c"), 20).unwrap());
        assert!(!store.save_pgp_key(&key("FA", &ids_c, b"other bytes"), 30).unwrap(), "the first copy stays");

        let found = store.pgp_keys_with_ids(&["BBBBBBBBBBBBBBBB".to_string()]).unwrap();
        assert_eq!(found, vec![StoredPgpKey { key: b"key a".to_vec(), source: PgpKeySource::Autocrypt }]);
        let both = store.pgp_keys_with_ids(&[ids_a[0].clone(), ids_a[1].clone(), ids_c[0].clone()]).unwrap();
        assert_eq!(both.iter().map(|k| k.key.clone()).collect::<Vec<_>>(), vec![b"key a".to_vec(), b"key c".to_vec()]);
        assert!(store.pgp_keys_with_ids(&["DDDDDDDDDDDDDDDD".to_string()]).unwrap().is_empty());
        assert!(store.pgp_keys_with_ids(&[]).unwrap().is_empty());
    }

    #[test]
    fn certificates_are_kept_once_per_address() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        assert!(store.save_smime_certificate("Anna@Petrova.Example", b"short", 100, 1).unwrap());
        assert!(store.save_smime_certificate("anna@petrova.example", b"long", 900, 2).unwrap());
        assert!(!store.save_smime_certificate("anna@petrova.example", b"long", 900, 3).unwrap());
        assert_eq!(store.smime_certificates("ANNA@petrova.example").unwrap(), vec![b"long".to_vec(), b"short".to_vec()]);
        assert!(store.smime_certificates("other@petrova.example").unwrap().is_empty());
    }
}
