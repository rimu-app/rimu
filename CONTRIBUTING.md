# Contributing to Rimu

Rimu is early and small. For anything larger than a fix, open an issue first:
new screens and wording are designed before they are built.

Report a security problem privately, not in an issue or a pull request: see
[SECURITY.md](SECURITY.md).

## Set up

Follow [Building the app](README.md#building-the-app) for the tools and the
order: clone with Git, get the submodules, `./build-core.sh`, then the Swift
commands from `apps/macos`. For the Rust core alone you need only Rust; see
[Getting started](README.md#getting-started).

Never try changes on your own mail first. `RIMU_DATA=<an empty folder>` gives
the app, and `--data` the `rimu` command, a data directory of its own.
Passwords go to the login Keychain whichever directory is used.

## Check your change

Run what your change touches. From the root of the repository:

```bash
cargo test --workspace
```

```bash
cargo clippy --workspace --all-targets -- -D warnings
```

After a change to the core that the app sees, and for every change to the app,
from `apps/macos`:

```bash
./build-core.sh
```

```bash
swift test
```

`swift test` uses the bindings and the library `build-core.sh` made last; it
does not notice that the core has changed since.

The scripts have tests of their own (`python3`, no packages needed). The last
one runs on macOS only:

```bash
python3 -m unittest discover -s scripts/trackers/tests
python3 -m unittest discover -s scripts/notices/tests
python3 -m unittest discover -s apps/macos/scripts/tests
```

Once the repository is public, every pull request and push to `main` runs all
of this on GitHub and packages an ad-hoc signed app
([ci.yml](.github/workflows/ci.yml)), without access to provider accounts or
signing keys. While it is private, the checks are skipped.

## Generated files

Change the source and run the generator; never edit the result.

| File | Generator |
| --- | --- |
| `apps/macos/Sources/RimuUI/Design/Icons/Icon.swift` | `scripts/gen_icons.py`, from `apps/macos` ([how](apps/macos/README.md#design)) |
| `ThemeToken.swift`, `BuiltInThemeData.swift` in `apps/macos/Sources/RimuUI/Model` | `python3 scripts/themes/gen_themes.py` |
| `crates/rimu-render/trackers/trackers.txt` | [scripts/trackers](scripts/trackers/README.md) |
| `LICENSES/rust-crates.md` | `python3 scripts/notices/rust_notices.py`, after every change of `Cargo.lock` |
| Swift bindings (not in Git) | `apps/macos/build-core.sh` |

## Tests and samples

- Add a test that fails without your change.
- Tests reach no real server and need no account. Use the scripted servers in
  `crates/rimu-sync/tests` and `FakeMailService` in the app's tests.
- Everything in a test, sample or picture is made up: invented names, and
  addresses at `example.com`, `example.org`, `example.net` or a `.example`
  domain, unless the provider's own domain is what is tested. Never reduce a
  real message to a fixture.
- A test that needs a key makes a throwaway one, or uses those in
  `crates/rimu-crypto/tests/fixtures`, which its `make.sh` made for this.

## Style

- Document every function: what it does, its inputs, what it returns.
- Match over every case of an enum; no catch-all that hides a new one.
- Say what works today in the README of the part you change, in the same pull
  request.
- Rust code follows `rustfmt.toml` as rustfmt 1.10.0 reads it (it comes with
  Rust 1.99; `cargo fmt --version` tells). About a hundred older files do not
  yet, so do not run `cargo fmt` over the workspace or over a file you only
  touch: format the lines you write. CI does not check the format until the
  whole tree has been formatted once, in a commit of its own.
- Commit subjects say what changes, in about 72 characters.
