//! A private key exported by Rimu, taken into GnuPG.

/// GnuPG imports an exported key with its passphrase, keeps it locked, and
/// opens mail with it. Run with
/// `cargo test -p rimu-crypto --test pgp_export -- --ignored`.
#[test]
#[ignore = "needs GnuPG on the PATH"]
fn gnupg_imports_an_exported_key_and_opens_mail_with_it() {
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;
    use std::time::{SystemTime, UNIX_EPOCH};

    use rimu_crypto::{encrypt_pgp, PgpSecretKey};

    let content = b"Content-Type: text/plain\r\n\r\nThe door code is 4471.\r\n";
    let passphrase = "correct horse \u{e9}";
    let now = u32::try_from(SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()).unwrap();
    let me = PgpSecretKey::generate("Gleb", "me@work.example").unwrap();
    let exported = me.export_armored(passphrase).unwrap();
    let mail = encrypt_pgp(&me, content, &[me.public_key().clone()], now).unwrap();

    let home = std::env::temp_dir().join(format!("rimu-gpg-export-{}", std::process::id()));
    std::fs::create_dir(&home).unwrap();
    std::fs::set_permissions(&home, std::fs::Permissions::from_mode(0o700)).unwrap();
    let path = |name: &str| home.join(name).to_str().unwrap().to_string();
    std::fs::write(path("key.asc"), exported.as_bytes()).unwrap();
    std::fs::write(path("mail.asc"), mail).unwrap();
    let gpg = |passphrase: &str, arguments: &[&str]| {
        let output = Command::new("gpg")
            .env("GNUPGHOME", &home)
            .args(["--batch", "--yes", "--pinentry-mode", "loopback", "--passphrase", passphrase])
            .args(arguments)
            .output()
            .unwrap();
        (output.status.success(), output.stdout, String::from_utf8_lossy(&output.stderr).into_owned())
    };
    let kill_all = || Command::new("gpgconf").env("GNUPGHOME", &home).args(["--kill", "all"]).status();
    let imported = gpg(passphrase, &["--import", &path("key.asc")]);
    // The agent remembers passphrases; without it each attempt stands alone.
    let _ = kill_all();
    let refused = gpg("wrong", &["--decrypt", &path("mail.asc")]);
    let _ = kill_all();
    let opened = gpg(passphrase, &["--decrypt", &path("mail.asc")]);
    let _ = kill_all();
    std::fs::remove_dir_all(&home).unwrap();
    assert!(imported.0 && imported.2.contains("secret keys imported: 1"), "{}", imported.2);
    assert!(!refused.0, "the wrong passphrase opened it");
    assert!(opened.0, "{}", opened.2);
    assert_eq!(opened.1, content);
}
