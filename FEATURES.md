# SaveKey features, by app

The shared feature list of the SaveKey family. **SaveKey for iPhone is the reference** (its README's
Features table); SaveKey for Android and SaveKey for Desktop follow it. Each project keeps its own
column up to date through a pull request in this file.

The first version was written in SaveKey for Desktop (December 2026), from the iPhone README, the
Android code and the Desktop code. The Android column was checked by the SaveKey for Android project
(12 December 2026). It describes Android's main branch. The list then moved here, to the SaveKey for
iPhone repository, and the iPhone column was checked against the iPhone code (13 December 2026).

✅ has it · 🟡 partly (see note) · ❌ not yet · ➖ not possible or not needed on that platform ·
⭐ unique to that app

| Area | Feature | iPhone | Android | Desktop |
|---|---|---|---|---|
| Formats | Read KDBX 3.1, 4.0, 4.1; save KDBX 4.x; AES-256, ChaCha20; Argon2d/id, AES-KDF; gzip | ✅ | ✅ | ✅ (Android's engine) |
| Unlocking | Master password and/or key file (XML v1/v2, 32-byte, 64-hex, any file) | ✅ | ✅ | ✅ |
| | Quick unlock (Face ID / Touch ID; fingerprint; system authentication) | ✅ | ✅ | ✅ Linux: keyring and polkit (password or fingerprint), in the Flatpak too; Windows Hello; Touch ID or the Mac's password |
| | Read-only mode, remembered per database | ✅ | ✅ | ✅ |
| Browsing | Nested groups, search (all fields), sorting | ✅ | ✅ | ✅ |
| | Custom icons, expired-entry markers | ✅ | ✅ | ✅ |
| Appearance | Automatic / Light / Dark, logo colours for icons | ✅ | ✅ | ✅ |
| Languages | en, de, es, fr, it, nb, nn, pt-BR, pt-PT; choose in Settings | ✅ | ✅ | ✅ |
| Website icons | Optional site logos, off by default, fetched directly over HTTPS | ✅ | ✅ (the only use of Android's internet permission) | ✅ (post-quantum TLS: X25519MLKEM768) |
| Entries | Copy with auto-clearing clipboard | ✅ | ✅ | ✅ |
| | Reveal with colour-coded characters | ✅ | ✅ | ✅ |
| | Strength meter | ✅ | ✅ | ✅ |
| | Protected custom fields, notes | ✅ | ✅ | ✅ |
| | Tags | ✅ | ✅ | ✅ |
| | Expiry | ✅ | ✅ | ✅ |
| | Attachments (preview, share/save, add, remove) | ✅ Quick Look | ✅ open, share, save | ✅ open in its app, save to…; no preview |
| | Full history with restore | ✅ | ✅ | ✅ |
| One-time passwords | TOTP (SHA-1/256/512), HOTP, Steam; live countdown | ✅ | ✅ | ✅ |
| | Set up by QR, `otpauth://` link or by hand | ✅ camera, picture | ✅ camera, picture | ✅ picture (screenshot), link, by hand |
| | Reads KeePassXC, KeePass 2.47+, legacy KeePassXC, KeeOtp formats | ✅ | ✅ (engine) | ✅ (engine) |
| Editing | Create, edit, delete entries and groups; Recycle Bin | ✅ | ✅ | ✅ |
| | Recycle Bin shown in the app's language, whatever the file calls it | ✅ | ❌ | ✅ |
| | Group notes and "Include in search" | ✅ | ✅ | ✅ |
| | Duplicate entries | ✅ | ✅ | ✅ |
| | Move entries and groups | ✅ | ✅ | ✅ |
| | 69 standard icons, custom icons from pictures | ✅ | ✅ | ✅ |
| Payment cards | New card, scan number/holder/expiry, brand, Luhn, KeePassDX template | ✅ | 🟡 no scanning (owner's choice); photos of the front and back can be kept | 🟡 no scanning (owner's choice, as on Android); photos of the front and back can be kept, chosen from files |
| Secure notes | New note, Notes folder behaviour | ✅ | ✅ | ✅ |
| Generator | Passwords (4–128, look-alikes, include/exclude), EFF passphrases | ✅ | ✅ | ✅ |
| Databases | New database | ✅ | ✅ | ✅ |
| | Database settings (name, Recycle Bin, history limits, cipher, KDF with calibration, compression, change master key) | ✅ | ✅ | ✅ |
| | Import from other password managers (Bitwarden JSON/CSV, Apple Passwords, Chrome/Edge/Brave, Firefox, 1Password, LastPass, Proton Pass), export as Bitwarden JSON or CSV | ✅ in Database settings, or into a new database from the start screen; also Safari's ZIP, all Bitwarden item types, Proton Pass and LastPass cards | ❌ | ✅ in Database settings, or into a new database from the start screen; into a new group, folders as groups; also Safari's ZIP, all Bitwarden item types, Proton Pass and LastPass cards; export after a warning (unencrypted) |
| | Bitwarden's password-protected JSON, export and import | ✅ | ❌ | ❌ |
| | "Export to another app" (FIDO Credential Exchange) | 🟡 iOS 26 and later, only in `SaveKey.xcodeproj` (paid Apple accounts), sending and receiving; not tried on an iPhone yet | ❌ | ➖ |
| AutoFill | Fill passwords in other apps / browsers | ✅ Password AutoFill (only in `SaveKey.xcodeproj`, for paid Apple accounts) | ✅ Android Autofill, inline suggestions | 🟡 auto-type (KeePass sequences) on Linux (Wayland portal, X11), Windows and macOS, with each entry set for one-page or two-page logins (or its own sequence); browser integration in a later version |
| Sync | Check the file every few seconds, merge like KeePassXC, read-only shows the latest | ✅ | ✅ | ✅ (every 3 s) |
| | Keep working when sync tools replace the file ("Follow in folder") | ✅ | ✅ | ✅ files are opened by path, so a replaced file is read from the same place |
| | Offer conflict copies (rclone, Syncthing, Dropbox, Nextcloud, iCloud) for merging | ✅ | ✅ also InLines' copies; the merged copy is deleted (no Recently Deleted on Android) | ✅ also InLines' copies; the merged copy is deleted once the merge is saved |
| | Backup of the previous version before each save | ✅ a private copy per database, not in iCloud or computer backups, deleted with the database; each save is read back, and the previous version is written back if it differs | ✅ a private copy per database; each save is read back, and the copy is written back if it differs | ✅ (owner-only, in SaveKey's folder; deleted with the database) |
| Security | Auto-lock in the background | ✅ | ✅ | ✅ (no SaveKey window active) |
| | Privacy cover in the app switcher | ✅ | ✅ (FLAG_SECURE) | ➖ |
| | Clipboard local-only with expiry; cleared when locking | ✅ | ✅ | ✅ (always cleared on quit) |
| | Attachments in a protected temporary folder wiped on lock | ✅ | ✅ | ✅ (also on quit and start) |
| Screen protection | Block screenshots, screen recording, AI screen readers | ✅ (screenshots blank on iOS 27 and later) | ✅ | ➖ Linux has no way to do it; left out on Windows and macOS too, so every system has the same settings |
| | Hide during screen sharing (only the logo) | ✅ | ✅ Android 15+; earlier, Block screenshots blanks recordings | ➖ |
| | Keep other (AI) keyboards out | ✅ Allow other keyboards, off by default | 🟡 Android can't refuse them: same setting, a warning with Switch keyboard; every keyboard is asked not to learn (incognito) | ➖ |
| Desktop | Keyboard shortcuts (KeePassXC style) | ➖ | ➖ | ⭐ |
| Releases | Published release | ✅ v1.0.0, v1.1.0, v1.2.0 | ✅ v1.0.0, v1.1.0, v1.2.0 | ✅ v1.0.0 (Linux package and Flatpak, Windows, Mac with Apple silicon) |

InLines is the family's sync tool, not a password manager, so it has no column here: the SaveKey
apps open the `.kdbx` files it keeps in step (and InLines is not finished yet).
