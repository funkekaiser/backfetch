# Still to be tested by hand

What nobody has tried yet with the finished app. A line goes away once it passed, with the result in the document
that describes the feature. What has to be tried again before each release is in the
[release checklist](release-checklist.md).

New features add their own lines here when they are built.

## First try, next to an existing backup

- [ ] Setup with real clicks: a disk, the macOS questions about folders, printing the recovery sheet, typing in
      three groups of the key.
- [ ] Leaving out folders in setup: with +, by dropping them on the list, and with "Leave Out" next to a large folder.
      Afterwards they are in the list in the settings and not in the backup.
- [ ] "Include" takes back "Leave Out" next to a large folder. A double click on "Leave Out" still leaves it out.
- [ ] With VoiceOver: setup reads the result after measuring and after "Leave Out", and the heading of each new page.
- [ ] How long setup needs to add up a real home folder, and that the window stays usable and "Cancel" works meanwhile.
- [ ] A real disk that is too small: the two sizes are about right. The same when adding a second location.
- [ ] The first backup of a real home folder becomes complete, or names what is missing.
- [ ] Files that are only in iCloud are in the backup, and only in iCloud again afterwards.
- [ ] Restore some files, one of them from iCloud, and compare them with the originals.
- [ ] All versions of a file that was changed a few times.
- [ ] Hourly backups go on for some days, also after sleep and a restart, and without the app being open.
- [ ] Notifications appear, for example when a folder is refused.
- [ ] Showing the recovery key asks for Touch ID or the Mac password.
- [ ] The menu opens and closes quickly, also during a backup.
- [ ] After a release, the version before it says "New version available" in the menu, and "Open Page" shows it.
      After a pre-release, it says nothing.

## Finder: "Show Earlier Versions in Backfetch"

With made-up files and `Backfetch.app` in Applications. The try-out app does not have this item.

- [ ] The item appears right after the first start, without logging out or turning anything on. Note whether it is directly
      in the menu or under "Services".
- [ ] A file and a folder in Documents, on the Desktop and in iCloud Drive, also with "Desktop & Documents Folders" in
      iCloud: the window shows the right versions, and the folder in the newest backup.
- [ ] A file that is only in iCloud is still only there afterwards.
- [ ] With Backfetch closed, it opens and shows the same.
- [ ] A deleted file: its folder, then an older backup.
- [ ] Something on another disk, in a folder that is left out, and a new file: the window says so and names the place.
- [ ] Several selected items: the first one is shown.
- [ ] With several backup locations: the window asks where to look, and "Choose Another…" goes back. With one disk
      disconnected too.
- [ ] While a restore is running: its window comes to the front, and the restore goes on. The same with backups opened
      with a typed recovery key, and while the panel for the new folder is open.
- [ ] With two copies of the app on the Mac, and on macOS 15, 26 and 27.

- [ ] "Credits and Licences" at the end of the settings: every licence opens at once and scrolls smoothly, "Back" and
      "Done" work with the keyboard too, and the links open.

## "Browse Backups in Finder"

- [ ] With real clicks: the window says that it is opening, closes itself, and Finder's window is in front. A second click
      only brings that window to the front.
- [ ] Icons, columns, Quick Look, search, sorting by date and tags in Finder. Copying a folder out, and a large film.
- [ ] Opening files in Preview, TextEdit, Pages, Photos and a video player.
- [ ] "About this backup" of a real incomplete backup, opened in TextEdit and with Quick Look.
- [ ] Ejecting in the sidebar of Finder, then opening again. The same while a file is open in Preview.
- [ ] Quitting and removing a location while a file is open: the app names the right program. "Quit Anyway" works.
- [ ] Logging out, restarting and shutting down while the volume is there: nothing holds it up.
- [ ] A disk that is asleep, a disk that is pulled out while the volume is there and connected again, and sleep of the Mac.
- [ ] Quitting while a large file is just being read from a slow server: after about 5 seconds, the app says that it is
      still in use, and "Cancel" works before that.
- [ ] A real server and real S3 storage: how long it takes to open, "Cancel", and a lost connection.
- [ ] A new backup appears without opening it again.
- [ ] After "Force Quit" during browsing, the next start removes what is left.
- [ ] On macOS 15, 26 and 27.

## Before the beta

- [ ] Record what the finished app sends during a setup, a backup and a restore, with a server and with S3: only what
      [PRIVACY.md](PRIVACY.md) says.

- [ ] A real server (SFTP) and real S3 storage: setup, backup, restore, a lost connection, a full server.
- [ ] Three backup locations at once with real iCloud files: one runs, the others wait, and all become complete.
- [ ] A waiting backup that is stopped after its next full hour has passed: whether launchd starts it again at once.
- [ ] Adding, selecting and removing locations with real clicks, and the menu with five of them on a small screen.
- [ ] A new Mac or a new user account: restore with only the recovery sheet.
- [ ] The steps in [removing.md](removing.md#if-somebody-else-may-have-your-recovery-sheet) for a sheet that somebody else
      may have, with made-up files and Keychain Access: the new sheet has another key, and the old one still opens the old
      backups. So far, only an automatic test with a stand-in for the Keychain has done this.
- [ ] Whether macOS asks before another program reads the backups that are open in Finder.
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
