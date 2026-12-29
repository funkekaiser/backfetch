# Still to be tested by hand

What nobody has tried yet with the finished app. A line goes away once it passed, with the result in the document
that describes the feature. What has to be tried again before each release is in the
[release checklist](release-checklist.md).

New features add their own lines here when they are built.

## First try, next to an existing backup

- [ ] Setup with real clicks: a disk, the macOS questions about folders, printing the recovery sheet, typing in
      three groups of the key.
- [ ] The first backup of a real home folder becomes complete, or names what is missing.
- [ ] Files that are only in iCloud are in the backup, and only in iCloud again afterwards.
- [ ] Restore some files, one of them from iCloud, and compare them with the originals.
- [ ] All versions of a file that was changed a few times.
- [ ] Hourly backups go on for some days, also after sleep and a restart, and without the app being open.
- [ ] Notifications appear, for example when a folder is refused.
- [ ] Showing the recovery key asks for Touch ID or the Mac password.
- [ ] The menu opens and closes quickly, also during a backup.
- [ ] After a release, the version before it says in the menu that there is a newer one, and "Open Page" shows it.

- [ ] "Credits and Licences" at the end of the settings: every licence opens at once and scrolls smoothly, "Back" and
      "Done" work with the keyboard too, and the links open.

## Before the beta

- [ ] Record what the finished app sends during a setup, a backup and a restore, with a server and with S3: only what
      [PRIVACY.md](PRIVACY.md) says.

- [ ] A real server (SFTP) and real S3 storage: setup, backup, restore, a lost connection, a full server.
- [ ] Two backup places at once with real iCloud files.
- [ ] A new Mac or a new user account: restore with only the recovery sheet.
- [ ] A backup of at least 100 GB: how long the check, the estimate and the clean-up take.
- [ ] A Mac with 8 GB of memory, and one with an Intel processor.
- [ ] A download from iCloud that fails or hangs, and a power cut during a backup.
- [ ] VoiceOver, and using every window with only the keyboard.
- [ ] Somebody who does not know the app sets it up without help.

## Automatic checks and releases

- [x] All tests run on GitHub for each push.
- [x] The weekly run with random histories.
- [ ] Certificate, key for notarising, and the protected environment `release` are set up.
- [ ] A first tag makes a signed and notarised draft for both kinds of processor.
- [ ] The workflow stops, and makes no draft, if the tests, the signature or the notarising fail.
- [ ] The downloaded app opens without a warning on a Mac that never had it.
- [ ] A second version, installed over the first, keeps the key and the folder permissions.
