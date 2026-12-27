# The command line

`rimu` syncs accounts into the same local store as the app and searches it. It
is a development tool. Only one process, the app or `rimu`, can use a data
directory at a time.

**`rimu sync` and `rimu watch` can change the server.** They download mail, and
they also send whatever waits in the data directory: queued mail, flags, moves,
drafts and what rules do. In a new data directory nothing waits.

`RIMU_DATA` names another data directory, and `--data` does so for one command.
On Linux the default is `$XDG_DATA_HOME/rimu`, or `~/.local/share/rimu` without
that variable.

## Set up an account

```bash
cargo build --release -p rimu-cli
./target/release/rimu account servers you@example.org   # look the servers up; adds nothing
./target/release/rimu account add you@example.org --host imap.example.org
./target/release/rimu sync
```

`account add` asks for the password and saves it in the system keychain. The
SMTP server is guessed from the IMAP host unless `--smtp-host` and `--smtp-port`
name it. A server without encryption is refused.

With `--microsoft` or `--google` you sign in in the browser. This needs
[an OAuth client of your own](macos-development.md#sign-in-clients) in the data
directory.

## Search and act

```bash
./target/release/rimu search 'in:inbox is:unread invoce'
```

The typo is on purpose: it still finds "invoice". The first column is a message
id, which the other commands take; put it in place of 42. For 43 take one from
`rimu search in:projects`. What they do shows locally at once and reaches the
server with the next sync.

```bash
./target/release/rimu mark read 42
./target/release/rimu move 42 archive
./target/release/rimu move 43 inbox --in Projects   # a message outside the Inbox: say where it is
./target/release/rimu send --to someone@example.com --subject "Hello" --body "Hi **there**."
```

`send` takes Markdown and files with `--attach`. For an image in the text, use
`--inline chart.png` and write `![Chart](cid:chart.png)` in the body. An account
that signs its mail is refused, because `rimu` reads none of your certificates
or keys.

## Other commands

| Command | What it does |
| --- | --- |
| `rimu watch` | Syncs one account, then fetches new Inbox mail as it arrives until Ctrl-C |
| `rimu outbox` | Lists mail that waits or was refused |
| `rimu draft` | Saves or discards a draft |
| `rimu --semantic embed` | Indexes mail by meaning, and downloads the search model if needed |
| `rimu --semantic search` | Searches by meaning too. `RIMU_SEMANTIC=1` does the same |

`rimu help <command>` lists every option. `RIMU_LOG=debug` prints logs.
