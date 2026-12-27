# Developing the macOS app

How to test, package and release the app in `apps/macos`, and what to know
before changing it. To build and run it first, see the
[app's guide](../apps/macos/README.md#build-and-run). Run every command from
`apps/macos`, unless it says otherwise.

- **Work on it**: [Before you start](#before-you-start), [Tests](#tests),
  [Pictures of the app](#pictures-of-the-app), [Icons and themes](#icons-and-themes),
  [Sign-in clients](#sign-in-clients)
- **Ship it**: [Packaging](#packaging),
  [The build for the App Store](#the-build-for-the-app-store),
  [Installing a build on this Mac](#installing-a-build-on-this-mac),
  [Updates](#updates), [Releasing](#releasing)

## Before you start

`swift` does not notice changes to the core, so run `./build-core.sh` after
each. Only one process can open a data directory at a time.

`swift run` has no app bundle. Such a run has no icon, no notifications and no
updates, is not in Spotlight, and cannot be the default mail app.

Only the packaged app on its own data adds mail to Spotlight, so a test run
cannot replace your entries. `RIMU_SPOTLIGHT=1` changes that.

### In the code

Every call into the core blocks, so models make them off the main thread
(`Background.run`).

Each command is a case of `MailCommand`, which holds its title, icon, shortcuts
and menu. The menus, the keyboard and the command palette read it, so a new
command goes there first.

The app keeps two web views ready and empties them between messages, because
building one is slow. One that was allowed remote content is never reused:
WebKit cannot remove everything it remembers about a server.

### Where secrets are

Passwords and refresh tokens are in the login Keychain (service `app.rimu.mail`,
one item for each address), whichever data directory is used. When the Keychain
has none, the app reads `<data dir>/dev-secrets/<address>`, which is meant for
development only.

OpenPGP keys are in the Keychain too (service `app.rimu.mail.pgp`). With
`RIMU_DATA` set they are files in `dev-secrets`, and no S/MIME certificates are
read.

## Tests

```bash
swift test
```

Most tests run against `FakeMailService`. A few open the real core on a
temporary directory or load mail into a real `WKWebView`. None reaches a mail
server or uses the system Keychain.

The `CommandPair` tests check that two commands given at once do the same as one
after the other. They take one of each kind. To run every pair, use
`RIMU_ALL_PAIRS=1 swift test --filter CommandPair`.

The packaging and release scripts have tests too:

```bash
python3 -m unittest discover -s scripts/tests
```

## Pictures of the app

The app can take pictures of its own windows, to check a layout without
clicking and without the screen recording permission:

```bash
RIMU_DATA="$(mktemp -d)" RIMU_SNAPSHOT_DIR=/tmp/shots RIMU_SNAPSHOT_KEYS=c swift run Rimu
```

It photographs the main window, types the keys, photographs every window and web
view, and quits.

An empty data directory shows the empty states. To show mail, use a copy of a
data directory, since some sample states write to it. The app's own data is
refused.

Such a run reads no passwords or keys and starts no sync. It can still use the
network in two cases. Images load in mail from a sender the copied data always
allows, or after "Load once". And `RIMU_SNAPSHOT_TRANSLATION=translate`
downloads a missing language model.

| Variable | Effect |
| --- | --- |
| `RIMU_SNAPSHOT_DIR` | The folder for the pictures. Setting it turns the mode on |
| `RIMU_SNAPSHOT_KEYS` | Keys to type: `j` opens the first message, `↓` `↑` `→` `←` are the arrows, `⌘` holds Command for the next key |
| `RIMU_SNAPSHOT_SETTLE` | Seconds to wait after the keys. A short wait catches the undo bar |
| `RIMU_SNAPSHOT_APPEARANCE` | `light` or `dark` |
| `RIMU_SNAPSHOT_THEME` | A theme by name |
| `RIMU_SNAPSHOT_TEXT_SIZE` | `small`, `default`, `large` or `larger` |
| `RIMU_SNAPSHOT_WINDOW_SIZE` | The main window's size, such as `1440x900` |
| `RIMU_SNAPSHOT_SETTINGS` | A pane of Settings to open, such as `accounts` |

Many more show one feature in a sample state, such as a failed send. The comment
at the top of
[DevSnapshot.swift](../apps/macos/Sources/RimuUI/App/DevSnapshot.swift) lists
them.

## Icons and themes

`Icon.swift` is generated from the vector shapes in `scripts/icons.json`, an
export of the design file. A test compares the two. After changing the JSON:

```bash
python3 scripts/gen_icons.py
```

The app icon, the crown of a rimu tree, is `Packaging/Rimu.icon`. Open it with
Icon Composer, which comes with Xcode. The main readme shows a small copy of
it, `docs/images/rimu-icon.png`.

The colours of the built-in themes are in `scripts/themes`. `theme-tokens.json`
is exported from the design file, and `theme-tokens-local.json`, with the Mono
theme, is kept by hand. From the root of the repository:

```bash
python3 scripts/themes/gen_themes.py
python3 scripts/themes/contrast_fix.py audit
python3 scripts/themes/avatar_fix.py audit
```

The first writes `ThemeToken.swift` and `BuiltInThemeData.swift`. The others
check that text is readable and that avatars stand out from the rows, and
propose the smallest change in lightness for a colour that misses.

In every built-in theme, text meets a contrast of 4.5:1 and control outlines 3:1
on their usual backgrounds. Tests check it.

## Sign-in clients

### Microsoft

A build from this repository has no Microsoft client id, so its Outlook button
is disabled. To get one, register an application in Microsoft Entra:

1. Allow accounts in any organisation and personal Microsoft accounts.
2. Add the platform "Mobile and desktop applications" with the redirect URI
   `http://localhost`. This is a public client, so it has no secret.
3. Save the client id as `{"client_id": "…"}` in `microsoft-oauth-client.json`
   in the data directory, or in `Packaging/microsoft-oauth-client.local.json`,
   which `package.sh` compiles into the app.

Rimu asks for `IMAP.AccessAsUser.All`, `SMTP.Send` and `offline_access`.

### Google

This is optional, as new Gmail accounts use an app password. The app offers
Google's sign-in page only to accounts that already use it; `rimu account add`
adds one with `--google`. Create an OAuth client of the type "Desktop app" in
Google's console, for the scope `https://mail.google.com/`, and save the JSON
file it gives you as `google-oauth-client.json` in the data directory or as
`Packaging/google-oauth-client.local.json`.

Git ignores all of these files.

## Packaging

```bash
./package.sh
```

This builds the core and the app and writes `build/Rimu.app`, for the kind of
processor it was built on. It needs the full Xcode 26 or newer, whose `actool`
compiles the icon. The ad-hoc signature runs on this Mac only, unless you set:

| Variable | Effect |
| --- | --- |
| `RIMU_SIGN_IDENTITY` | Sign with this "Developer ID Application" certificate |
| `RIMU_NOTARY_PROFILE` | Also notarize, with a profile stored by `xcrun notarytool store-credentials` |
| `RIMU_PACKAGE_DIR` | Put `Rimu.app` in this folder instead of `build` |
| `RIMU_SPARKLE_PUBLIC_KEY` | Check updates with this key instead of the one in `Packaging/sparkle-public-key.txt` |

## The build for the App Store

```bash
RIMU_APP_STORE=1 ./package.sh
```

This writes `build/app-store/Rimu.app`, which runs in the App Sandbox and has
no Sparkle. The ad-hoc build is for trying the sandbox: it is called "Rimu
Trial", has an identity of its own (`app.rimu.mail.trial`), and starts with no
mail. For a package to upload to App Store Connect, set all three:

| Variable | Effect |
| --- | --- |
| `RIMU_SIGN_IDENTITY` | Sign with this "Apple Distribution" certificate |
| `RIMU_INSTALLER_IDENTITY` | Sign the package with this "3rd Party Mac Developer Installer" certificate |
| `RIMU_PROVISIONING_PROFILE` | The App Store provisioning profile for `app.rimu.mail` |

**A signed build takes over the mail of the downloaded Rimu.** Both have the
same identity, and on the first launch macOS moves
`~/Library/Application Support/Rimu` and the settings into the sandbox
(`Packaging/container-migration.plist`). The downloaded Rimu then starts empty.

macOS does not let a sandboxed app make itself the default mail app, so Settings
› General links to Mail's settings instead. Apple does not document that link;
if it fails, Rimu opens Mail.

What the builds do differently is in `Distribution`. Code that only one of them
can compile goes in `#if APP_STORE`. To test the build for the App Store:

```bash
RIMU_APP_STORE=1 swift test --scratch-path .build/app-store
```

In the sandbox only the file chosen in a save panel can be written, nothing
beside it. Write such a file with `ChosenFile` or `AttachmentSession`.

## Installing a build on this Mac

```bash
./install.sh
```

This packages the app with the first "Developer ID Application" certificate in
the Keychain and the notary profile `rimu`, and replaces
`~/Applications/Rimu.app`. The old copy goes to the Trash. The variables above
work here too. `RIMU_INSTALL_DIR` changes the folder, and `RIMU_INSTALL_OPEN=0`
leaves the app closed.

## Updates

The packaged app updates itself with [Sparkle](https://sparkle-project.org).
The App Store updates its own build.

Once a day the app reads `https://rimu.email/appcast.xml` and installs a newer
build without asking. It runs from the next start. "Update automatically" in
Settings › General turns this off, and Rimu › Check for Updates… looks at once.

An update must be signed with the EdDSA key whose public half is in the
installed build. A build packaged without a public key never looks for updates.
To distribute a build of your own, use your own key and change `SUFeedURL` in
`Packaging/Info.plist`.

## Releasing

The version is `version` in the root `Cargo.toml`, and the build number is the
number of commits. Sparkle compares build numbers, so a release must come from a
later commit than the last one. A signed build refuses a shallow checkout.
`git fetch --unshallow` gets the rest.

### Needed once

1. The update signing key. `Packaging/sparkle-public-key.txt` holds the public
   half, and the private half must be in the login Keychain.
2. A "Developer ID Application" certificate in the Keychain and a notary
   profile (`xcrun notarytool store-credentials <profile>`).
3. The website's repository,
   [rimu-app/website](https://github.com/rimu-app/website), checked out beside
   this one as `website`. If it is elsewhere, `RIMU_RELEASE_SITE` names its
   `public` folder.
4. A public `rimu-app/rimu` repository, since the updates are downloaded from
   its releases without signing in.

To make a new pair of keys, run
`.build/artifacts/sparkle/Sparkle/bin/generate_keys` after a `swift build`, and
save the public key it prints in that file. **Keep a copy of the private key**
(`generate_keys -x <file>`): without it no installed copy accepts another
update.

### For each release

```bash
RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" RIMU_NOTARY_PROFILE=profile ./release.sh
```

It packages and notarizes the app, writes
`build/updates/Rimu-<version>-<build>.zip`, and adds the release to
`public/appcast.xml` in the website's checkout, after checking the new entry
against the archive. `RIMU_RELEASE_NOTES=notes.md` adds release notes.

The script uploads nothing. Then:

1. Push the commit and create the release `v<version>-<build>` in
   `rimu-app/rimu`, a tag on that commit, with the zip as its asset. The feed
   names this address, so the tag and the file name must be exactly these.
2. When the asset is up, commit and push `public/appcast.xml` in the website's
   repository. Installed apps start downloading once the feed is published.

If you prepare a release and do not publish it, restore the feed in the
website's checkout before you run the script again for the same commit.

To try the script, set `RIMU_RELEASE_UNSIGNED=1` and a throwaway key in
`RIMU_SPARKLE_PUBLIC_KEY` and `RIMU_SPARKLE_KEY_FILE`. A trial writes to a new
temporary folder and must not be published.
