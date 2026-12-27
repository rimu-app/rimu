# Security

Rimu reads mail from strangers and holds the keys to mailboxes, so please
report anything that could expose either.

## Reporting

Report privately, through GitHub: the repository's **Security** tab, then
[**Report a
vulnerability**](https://github.com/rimu-app/rimu/security/advisories/new). Only
the maintainers see it. Do not open an issue or a pull request for it.

Say what an attacker can do, how to reproduce it, and the version (Settings ›
General) or commit. Use an account and messages made up for the purpose.
Never send passwords, tokens, private keys, real mail, a backup
(`.rimubackup`) or a data directory.

## Which versions

Rimu is early: only the newest state of `main`, and the newest release once
there is one, get fixes.

## What is of interest

For example:

- a message that runs a script, loads something remote without being allowed to,
  or misstates who sent or signed it;
- a password, token or key that is sent to the wrong place, logged or left behind;
- mail that is sent, moved or deleted without the user asking;
- an attachment, invitation, theme or backup that does more than it should;
- an update that is accepted without a valid signature.

How Rimu guards against these is in the architecture:
[Rendering](docs/architecture.md#rendering),
[Signed mail](docs/architecture.md#signed-mail),
[Encrypted mail](docs/architecture.md#encrypted-mail) and
[Backup and recovery](docs/architecture.md#backup-and-recovery).
