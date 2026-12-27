# Contributing to Rimu

Rimu is early and small. For anything larger than a fix, open an issue first:
new screens and wording are designed before they are built.

Report a security problem privately, not in an issue or a pull request: see
[SECURITY.md](SECURITY.md).

## Set up

Follow [Building the app](README.md#building-the-app) for the tools and the
order. For the Rust core alone you need only Rust, not the submodules.
[Developing the macOS app](docs/macos-development.md) has more on the app, its
packaging and its releases.

Never try changes on your own mail first: set `RIMU_DATA` to an empty folder
([where data lives](README.md#where-data-lives)).

## Check your change

Run what your change touches. From the root of the repository:

```bash
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
```

After a change to the core that the app sees, and for every change to the app,
from `apps/macos`:

```bash
./build-core.sh
swift test
```

`swift test` uses what `build-core.sh` made last and does not notice changes to
the core.

The scripts have tests of their own (`python3`, no packages needed). The last
one runs on macOS only:

```bash
python3 -m unittest discover -s scripts/trackers/tests
python3 -m unittest discover -s scripts/notices/tests
python3 -m unittest discover -s apps/macos/scripts/tests
```

GitHub runs all of this, and packages the app, for every pull request and push
to `main` ([ci.yml](.github/workflows/ci.yml)). The checks are skipped while
the repository is private.

## Generated files

Change the source and run the generator; never edit the result.

| File | Generator |
| --- | --- |
| `apps/macos/Sources/RimuUI/Design/Icons/Icon.swift` | `python3 scripts/gen_icons.py`, from `apps/macos` |
| `ThemeToken.swift`, `BuiltInThemeData.swift` in `apps/macos/Sources/RimuUI/Model` | `python3 scripts/themes/gen_themes.py` |
| `crates/rimu-render/trackers/trackers.txt` | [scripts/trackers](scripts/trackers/README.md) |
| `LICENSES/rust-crates.md` | `python3 scripts/notices/rust_notices.py`, after every change of `Cargo.lock` |
| Swift bindings (not in Git) | `apps/macos/build-core.sh` |

## Tests and samples

Add a test that fails without your change. Tests reach no real server and need
no account: use the scripted servers in `crates/rimu-sync/tests`, and
`FakeMailService` in the app's tests.

Everything in a test, sample or picture is made up. Use invented names, and
addresses at `example.com`, `example.org`, `example.net` or a `.example` domain,
unless the provider's own domain is what is tested. Never reduce a real message
to a fixture.

A test that needs a key makes a throwaway one, or uses those in
`crates/rimu-crypto/tests/fixtures`, which `make.sh` there made for this.

## Style

- Document every function: what it does, its inputs, what it returns.
- Match over every case of an enum; no catch-all that hides a new one.
- Keep the docs true, in the same pull request. Write for a reader who is new to
  Rimu: short sentences, short paragraphs, and no detail that only the code needs.
- Commit subjects say what changes, in about 72 characters.
- Format only the Rust lines you write, not a whole file: many files do not match
  `rustfmt.toml` yet. It is read as rustfmt 1.10.0 (Rust 1.99) does, and CI does
  not check the format.
