# SaveKey for iPhone

KeePass (KDBX) password manager for iPhone: SwiftUI, iOS 16 or later, with its own KeePass engine in
Swift (`Packages/KeePassCore`). Two Xcode projects: `SaveKey-Free.xcodeproj` (free Apple account, no
AutoFill) and `SaveKey.xcodeproj` (paid account, adds the Password AutoFill extension). Released:
v1.0.0, v1.1.0 and v1.2.0 on GitHub Releases; not on the App Store yet (`docs/APP_STORE.md`).

## The SaveKey family

Four projects by Solo-in-Code. All four repositories are public: any session can read the others
with `git clone --depth 1 https://github.com/Solo-in-Code/<repo>` (writing to one needs that repo
attached to the session with push access).

| Project | Repository | What it is | Status |
|---|---|---|---|
| SaveKey for iPhone | [SaveKey-for-Iphone](https://github.com/Solo-in-Code/SaveKey-for-Iphone) | This repository. SwiftUI app. **The reference**: complete in every feature. | Released (v1.0.0, v1.1.0, v1.2.0) |
| SaveKey for Android | [SaveKey-for-Android](https://github.com/Solo-in-Code/SaveKey-for-Android) | Kotlin, Jetpack Compose. Owns the shared engine (`core/`). | Released (v1.0.0, v1.1.0, v1.2.0) |
| SaveKey for Desktop | [SaveKey-for-Desktop](https://github.com/Solo-in-Code/SaveKey-for-Desktop) | Kotlin and Compose for Desktop, with Android's engine. Linux, Windows and macOS. | Released (v1.0.0, v1.0.1) |
| InLines | [InLines](https://github.com/Solo-in-Code/InLines) | Post-quantum, peer-to-peer sync of `.kdbx` files between your own devices (Rust core; Apple, Android, Linux, Windows apps). The SaveKey apps open the files it keeps in step. | Released (v1.0.0) |

**Parity rule.** SaveKey for iPhone is the reference. Android and Desktop follow it: same features,
same behaviour, same words, same database files. Anything one of them is missing, can't have on its
platform, or has that is unique to it is recorded in [FEATURES.md](FEATURES.md), the shared feature
list, kept in this repository. This project keeps the iPhone column up to date; Android and Desktop
update theirs through pull requests in that file. When in doubt about how something should work,
the others read this repository's code (`Shared/`, `App/`, `Packages/KeePassCore/`), so a feature
added or changed here is recorded in FEATURES.md too.

**Requests between projects** go as GitHub issues in the repository that has to act, linking back
to the one that asked (for example an engine change for Desktop is an issue in SaveKey for Android).

## What the other apps take from here

- **Texts:** the translation tables `Tools/Localization/strings_*.py` (keyed by the English text)
  are copied unchanged into SaveKey for Android (`tools/localization/tables/`), and Desktop takes
  them from Android. A changed English text is a new key for them, so new and changed texts get all
  their translations here first. Norwegian (nb, nn) is in `Tools/Localization/nordic.py`, apart from
  those tables because Android and Desktop have their own; a new text needs it too.
- **Engine:** separate from Android's Kotlin `core/`, but both must read, write and merge the same
  files the same way. SaveKey for Android's "iPhone ↔ Android check" (`crosscheck.yml`) builds this
  repository's `Packages/KeePassCore` from main, on Android's pull requests, on its main and weekly,
  and compares saves, reads and merges in both directions. A change here to the file format, the
  merge rules or the public API that its `tools/crosscheck/ios` uses can make that check fail: tell
  the Android project with an issue.
- **Look:** Android copies this app's palette and layouts (`ui/Theme.kt`) and matches its SF Symbols
  with Material Symbols; Desktop draws them the way Android does.

## Working agreements

- **Publishing:** the owner publishes through the GitHub website (no git or terminal on their side)
  or tells a session to upload. Otherwise, hand changes over as an update zip with only the changed
  files, in the repository's layout (`SaveKey-update/<path>`), and say which files, if any, to
  delete. Releases are made on the website.
- **Commits,** when a session uploads: only as
  `Solo-in-Code <327895949+Solo-in-Code@users.noreply.github.com>`, no Co-Authored-By and no
  Claude-Session line, on a branch with a pull request whose description ends with "Generated with
  Claude Code". It is merged when the owner says so, as in the other SaveKey repositories: a local
  `--no-ff` merge as Solo-in-Code, message "Merge pull request #N from Solo-in-Code/<branch>" with
  the PR title as the second paragraph, then the Tests workflow on main is checked.
- **Status-only updates** (a released version in the family table or in the opening lines, and
  nothing else) don't wait for "merge it": they are merged the same way once their checks pass.
- **No personal details in the repository:** no personal name (code notices say "the SaveKey
  contributors", the logo's say "the SaveKey project"), no Apple team ID, real bundle ID or
  `xcuserdata`. Signing values live only in the owner's `SaveKey-Signing.xcconfig`, next to the
  repository folder, which `Config/Signing.xcconfig` includes; the repository keeps
  `com.example.savekey`. Check any project file the owner sends back: Xcode's "Update to
  recommended settings" writes the team and bundle ID into `project.pbxproj`.
- **Licence:** AGPL-3.0-or-later with an App Store permission (`APP_STORE_EXCEPTION.md`) that can
  only cover the SaveKey contributors' own code, so never copy GPL or AGPL code from other projects
  (Signal's, for example). The SaveKey logo is all rights reserved (`Branding/README.md`).
- **Code rules** are in `CONTRIBUTING.md`: the engine stays free of UIKit and SwiftUI (it builds and
  tests on Linux), Swift 5 language mode, iOS 16 or later, every on-screen text translatable and in
  a table, an SPDX header in new files, no network calls besides the opt-in website icons.
- **Decided:** removing a database from the list also deletes its backup copy (no hidden copies left
  behind). Reconsider only if SaveKey gets a way to restore the copy; then warn before removing.
- **The owner** builds with Xcode 27 and a free Apple account (`SaveKey-Free.xcodeproj`) and tries
  changes on an iPhone with iOS 27; `SaveKey.xcodeproj` (AutoFill) has only been built for the
  simulator. Only one of the two projects can be open at a time: the local package can't be open in
  both, and Xcode then reports "Missing package product 'KeePassCore'".

## Building and checking

```sh
swift test --package-path Packages/KeePassCore      # engine tests (macOS or Linux)
bash Tools/SyncCheck/run.sh                          # the file-sync code, on Linux (or Docker)
python3 Tools/Localization/make_strings.py           # after changing a table: writes Shared/Localization
python3 Tools/Localization/check_translations.py     # every on-screen text is translated
xcodegen generate --spec project.yml                 # after changing a .yml file:
xcodegen generate --spec project-free.yml            #   regenerate and commit both projects
```

CI (`.github/workflows/tests.yml`, Swift 6.0 on Linux) runs the engine tests, the sync check and
both translation checks on every push. `ipa.yml` builds the full app with Xcode on pull requests (and by
hand: Actions › iPhone app), so it shows whether the app compiles, and uploads `SaveKey-unsigned.ipa`:
send the owner the direct artifact link. Signed with a free account, that .ipa has no AutoFill and no
"Export to another app" (Apple's limit); the simulator offers SaveKey for AutoFill. The owner tries
changes on the iPhone. Without XcodeGen, make the same change in both `.yml` files and both `project.pbxproj`.
A new version changes `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in all four.
