# Backfetch: design and plan

Backfetch is a free, open-source Mac backup app for ordinary people: choose a destination (USB disk or
folder, SFTP, S3-compatible storage), grant access once, save a recovery key, forget about it. It includes
files that exist only in iCloud, and always says what it missed.

**Why:** with "Optimize Mac Storage" on, macOS replaces local files with placeholders. Backups in the
background cannot read those by default and leave them out: about 16,000 files (55 GB) on one real Mac.

| Phase | State |
|---|---|
| 1. Prove that restic can back up iCloud-only files | done, results in [icloud-findings.md](icloud-findings.md); a failing download is untested |
| 2. The layer around restic | the libraries exist |
| 3. Menu bar app, also usable from Terminal | in progress: the background job, the Terminal commands, setup and the windows work together, tested with stand-ins for launchd and the Keychain. The clean-up when space runs out is missing |

## Phase 2: the layer around restic

**restic is the backup engine.** It does all storage, encryption, deduplication and pruning; Backfetch
reimplements none of that. This phase builds the rest, as a Swift package for macOS 15 and later
([architecture.md](architecture.md)).

Sections and points marked *planned* are not built, and neither is anything in phase 3 or after it, unless it
says so there. The others are in the libraries, except for what setup or the app shows, offers or recommends.

**restic:** version 0.20.0. `scripts/fetch-restic.sh` makes one universal binary from the official ones and
checks their SHA-256 values. A build with it must include restic's BSD licence notice.

### iCloud files

- Backfetch switches downloads off for its own scan, so that looking never downloads anything, and on before
  it starts restic, which inherits that. Files in iCloud-only folders cannot be counted: say so, never
  guess.
- Every backup uses `--json -vv`, a fixed `--host` and `--tag`, and `--ignore-ctime` if anything is only in
  iCloud.
- If nothing moves for an hour, the backup is stopped and has **failed**, naming the files in progress.
- Untested: whether a stalled download can hang restic, and whether macOS refuses one when space is short.

### Choosing the parent snapshot

restic reads only what has changed since a parent snapshot. We always choose it ourselves: the newest one of
this Mac that can be read, whatever came of its backup, otherwise none. Its ID is never stored, because
tagging changes it.

- What the parent lacks, such as an unreadable folder, is read in full by the next backup, which downloads
  its iCloud-only files again if they fit. With an older parent, this would happen every time.
- **Changes that keep size and time** are hidden from restic by `--ignore-ctime`, for later backups too. So
  every scan, also without iCloud-only files, notes local files whose ctime is newer than the start of the
  parent. Only an ordinary change is left to restic: its time is newer than the end of the parent and the
  same as the ctime. For the others, `restic rewrite` makes a copy of the parent without them, so that
  restic reads them in full.
- **This reduced parent is not a backup** and contains nothing that its original does not. It has the tag
  `rewrite` and the date 2000-01-01, so it is never "latest". It is removed as soon as restic is done, or
  after a crash by the next tidy-up, but only if the original is still there.
- If it cannot be made, probably because the parent is damaged, restic reads everything, and downloads all
  iCloud-only files again, every time until the repository is repaired. Nothing is missed.
- A folder that the scan cannot read completely is left out of it too.
- The snapshot's time is when the scan began, so that no change falls in between. It is in UTC, like the
  hours, days and months that are kept.
- If the clock was wrong and the parent's time is in the future, every local file is read once. A file that
  was changed while the clock was behind can be missed.

### Rules that protect data

Evidence: [restic-findings.md](restic-findings.md).

**Results**

- Every backup is **complete**, **incomplete** (with the list of missed files) or **failed**. Complete needs
  exit code 0, every source reported as finished, and a new snapshot that can be read back from the
  repository.
- One exception: exit code 3 still counts as complete, with a note, if every file that restic names was
  deleted or moved meanwhile and restic said nothing that we do not understand.
- There is one pass of restic per backup. A second one could read less than the first.
- The result is saved before the tidy-up. Stopping that is not a failed backup.

**Repository**

- **One repository, one Mac, one user account.** The configuration notes the hardware ID and account.
  Anywhere else, a backup is refused before restic is started. Otherwise two Macs with copied settings, for
  example from Migration Assistant, would replace each other's backups, and `restic unlock` could remove the
  lock of a running backup.
- Setup only creates new repositories, so a new Mac starts a new backup. Before it may go on with the old
  one, Backfetch has to make sure that the old Mac has stopped.
- One damaged or unreadable snapshot does not stop new backups. If restic cannot list them all (limit: 5
  minutes), we read each one (limit: 30 seconds) and choose a parent among the others.
- A backup folder inside a source is refused, unless an exclusion leaves it out in the spelling that restic
  sees.
- Remove only stale locks (`restic unlock`, at the start of each run), never `--remove-all`. Stop restic
  with SIGINT, then SIGKILL after 10 seconds.
- A new Mac can restore from the old backup with its recovery key. It writes nothing there and removes no lock.
- Restore always goes into a new folder and never overwrites anything. Later: back to where a file was, with
  the same care.

**Full disks**

- **Full backup disk:** nothing is removed just to make room. The failed backup runs `prune`, which frees
  what it had written itself, and not even that while there is damage. If the weekly tidy-up is due, it runs
  instead, with the same rules as always, or a full disk would stop it for good. The user is told to delete
  other files there, but nothing in the backup folder, or to use a larger disk. A full server is not
  recognised: there the tidy-up waits for the next backup that works.
- "No space left" can mean the backup disk or this Mac, where restic keeps temporary files. The free space
  of both decides, and only a full backup disk is pruned. If neither seems full, restic's text is shown.
- **Small Macs:** as soon as restic has finished a file that was iCloud-only before the run, evict it again:
  the local copy is removed, the file itself stays in iCloud. Never evict a file that was local, or one that
  changed since. Files in iCloud-only folders are not known before, so they are not evicted.
- **Floor:** stop with an explanation if free space on this Mac drops below a floor, which stays the same
  until there is a snapshot. A very large file in an iCloud-only folder can still stop the whole backup,
  every time, because its size is not known before.
- **Files too large for the free space** must not stop the backup of all others. Those that cannot be
  downloaded without going below the floor are left out before restic starts. The backup is then incomplete
  and names each one, with the space needed and available. A file that is unchanged since the parent needs
  no download and stays in the backup. If that cannot be looked up, it counts as not saved. Files that fit
  only one at a time take several backups.

**Files in use**

- A disk image, encrypted container or virtual machine disk that changes while restic reads it may be
  unusable in the backup. For such files from 10 MB (`FragileFile`), size, times and inode are compared
  before and after reading. If one has changed, the backup is incomplete and names it. The copy is kept, and
  the next backup reads the file again, also if its time was set back. A deleted or moved one is only
  mentioned. Databases are not checked, see the README.

### Removing old backups

**A backup only adds. One weekly step removes, and any doubt means that nothing is removed.** This is on
from the start, also in the beta, to find mistakes in it early. This section describes what is built. The
[new clean-up](#clean-up-when-space-runs-out-planned) will change what is kept.

**Labels:** a new snapshot has only the tag `backfetch`. Once the result is known, one call adds `finished`
and either `complete` or `missed-<hash of the list of what was missed>`. A backup is only replaced by a
later one that missed the same. Without `finished` it is never removed: Backfetch crashed, or restic did
not name what was missed.

**The weekly tidy-up** runs after a backup that made a snapshot or found the backup disk full, and stops at
the first problem:

1. `restic check` has to find no damage.
2. The backup that has just run must have the latest date. If not, the clock is or was wrong.
3. `restic forget` keeps, for each label, the last backup of each of the last 168 hours and 30 days that
   have one, and of every month.
4. `restic prune` frees the space.

After a check that was not clean, it is tried again the next day, after a stopped one with the next backup.
If a later step fails, it is tried again after a week, and the status says why old backups are not being
removed. At a sign of damage it does not wait for the week to end.

**The check:**

- It also reads a part of the stored data: a twelfth on a disk (all in about three months), 1/256 on a
  server or in the cloud (4 GB of 1 TB, all in about five years). The next part comes only after a clean
  check, so damage is found again until it is repaired.
- It may take 12 hours, not counting sleep. That is enough for a backup of about 50 TB on a disk that reads
  100 MB/s, because only a twelfth is read. No backup runs meanwhile.
- Damage only counts if a second check finds some too and the repository can still be opened, because a lost
  connection can look the same. Until it is gone, no backup counts as complete. If only the first check
  finds some, nothing is removed either: a failing disk can look like that.

**Known gaps:**

- Versions between two kept backups are lost. Months are kept for good, so every disk is full one day.
- If the list of missed files changes nearly every time, nearly every backup is kept. The beta has to show
  how often.
- What disappears without a message counts as deleted, such as a disk mounted inside a source. The backup is
  called complete and can replace fuller ones of the same hour, day or month.
- A disk that is unplugged during a backup may be saved in part, with the same label as if all were missing.
- Backups made while the clock was behind are thinned out by their wrong dates. One from the future stops
  all removal until its date has come or it is removed by hand with `restic forget <ID>`.
- Data that goes bad is not noticed before its part is read. It affects all backups that use it, so only a
  second location helps.
- If the file of a snapshot disappears from the repository, restic does not notice, and `prune` removes the
  data that only this backup used.

**Repairing:** a guide for users has to exist before the first tester. `restic repair` keeps
the labels, also of a backup in which it has emptied a file, and that one could then replace an intact one.
So the labels go first, and nothing from before the repair is ever removed or called complete. With
Backfetch turned off:

```sh
restic tag --tag backfetch --remove finished,complete
restic repair index
restic repair snapshots --forget
```

### Secrets and recovery sheet

- The repository password and S3 keys live in the Keychain, never in arguments, logs or config files. restic
  gets the password on stdin and S3 keys in an environment built from scratch. Programs of the same user can
  read that environment, so recommend S3 keys limited to one bucket.
- The SSH key is a file that only the user can read, without a passphrase, because a background backup
  cannot ask for one. Recommend a server account limited to the backup folder, if possible with snapshots.
- **Recovery sheet:** when the Mac is gone, the key alone does not restore a remote backup. The sheet holds
  the repository URL, region, recovery key and restic commands. It says that a login at the storage provider
  is needed too, and has no S3 or SSH keys. Setup also offers to copy the key for a password manager: the
  login Keychain does not sync.

### Destinations

- *Folder/USB:* recognise it by volume UUID and repository ID, because cloned disks share a UUID. A
  disconnected disk means "waiting", not "failed", until the last backup is too old. Create a repo only
  during setup, never in an empty mount point.
- *SFTP:* the `ssh` of macOS and a key made for Backfetch, never the user's SSH agent or a password. Show the
  server's fingerprint once, then pin that key.
- *S3:* endpoint, bucket, region and keys. HTTPS only, except for localhost in tests.
- Before each backup, open the repository (limit: 30 seconds), to notice wrong keys or a missing network.

### What is backed up

The rule is built (`Selection`). There are two choices:

- *My files (default):* the home folder with hidden files, without `~/Library`, but with all of
  `~/Library/Mobile Documents`. That holds iCloud Drive and, next to it, the iCloud folders of apps.
- *Everything (optional):* also the rest of `~/Library`, with Mail, Messages, Safari and app data. Needs Full
  Disk Access, which shows alarming warnings since macOS 27.3, so it is not the default.
- The choice is stored and turned into folders at every backup. So a new folder is included by itself.
- Hidden files are small and often cannot be replaced, such as `.ssh`. Caches among them are left out, but only
  known ones: when in doubt, a folder is backed up.
- **One list of folders to leave out,** empty at the start, and none for adding. Setup only says that it
  exists. Leaving out a folder does not remove it from older backups, and the app says so.
- "What is never backed up?" shows the built-in exclusions, such as caches, and the gaps: other disks,
  folders outside the home folder, other cloud services, and photos that are only in iCloud.
- macOS can refuse a folder deep inside an allowed one. So the scan before each backup, which visits every
  folder anyway, names each one that it cannot read.

**"My files" needs no Full Disk Access:** in [a test](restic-findings.md#macos-permissions-and-keychain), every
folder except the Trash could be opened, also the photo library and the iCloud folders of other apps. Reading
the files in them is still to be tested.

### Terminal commands and help

- **Commands:** `backup`, `stop`, `status`, `snapshots` and `restore` are built. Planned: `history`, `check` and
  `report`. They use Apple's Swift Argument Parser. Setup exists only in the app, where macOS asks for
  the folders and the key is confirmed.
- **`history <file>`** (planned) lists the versions of one file with date and size, from `restic find`. Equal versions
  count once. It says if one comes from an incomplete backup. `restore` brings one back into a new folder.
- **Help on the website (planned):** guides, and a command reference that `make gate` checks against the program.

### Report for support (planned)

`report` prints a text that the user can read and then send. Backfetch never sends it.

- A fixed list says what is in it: versions, type of destination, settings, free space, and the results of
  the last 30 or so attempts, which the status has to keep.
- Each file or folder name is always replaced by the same stand-in, such as `~/folder1/file1.pdf`.
- User, server, bucket and host names, keys and passwords are never in it. Unknown messages from restic are
  only counted: they can contain anything. Tests check this with made-up names.

## Phase 3: small menu bar app (in progress)

**One program, `Backfetch.app`,** is the menu bar app, the background job and the Terminal command, so only
one needs the key and the folder permissions ([architecture.md](architecture.md#one-program-planned)).

### When a backup runs

Built. The end of setup turns it on, and the app repairs it each time it opens.

- **macOS (launchd) starts every backup:** hourly, at login, when a disk is connected, and for "Back up
  now". None depends on the app being open. The app itself opens at login, unless that is turned off in the
  settings.
- On battery, once a day is enough. An incomplete backup counts like a complete one. After a failed one, the
  next try follows an hour later, on battery only if the last snapshot is a day old.
- "Stop" ends the job within 60 seconds. There is no second try within one run.

### No gap is silent

- **Nobody answers when macOS asks about a folder:** after 60 seconds the backup has **failed** and names it.
- **A folder is refused,** also deep inside another one: the backup of the rest is **incomplete** and names it.
- Both show at once, as a notification and in the menu bar, until solved. The notification comes when a problem
  starts or changes its kind, then once a day. Neither counts as a complete backup or replaces one.
- Warn when the last *complete* backup is too old, and after 30 days without a clean check: damage could go
  unnoticed. Offer to leave out a file that can never be read. Notify only when something needs attention.

### Setup and recovery key

Built ([architecture.md](architecture.md#setup)).

- **Steps:** destination → "My files" or "Everything" → permissions, checked by trying a read → print the
  recovery sheet and confirm the key → first backup.
- **The first complete backup finishes the setup.** Until then the app says that there is none yet, names
  what is in the way and offers to leave it out. Backups go on every hour and are kept.
- **The recovery sheet** is one page that a family member can follow. It is printed directly and warns
  against saving it on the Mac or in iCloud Drive.
- **Checking the key:** after printing, it disappears from the screen and the user types three random groups
  of it from the sheet. Only then does the first backup start. After a wrong group, the sheet can be printed
  again. Once a year the app asks for one group, to notice a lost sheet; backups go on regardless.
- **Showing or printing the key again** needs Touch ID or the Mac password. There is no "change key" button,
  because the data stays encrypted with the same inner key. If somebody else may have the sheet, the app
  recommends a new backup with a new key and new storage access data, then deleting the old one.

### Menu, restore and demo mode

- **The menu bar icon is a dog.** It sleeps when all is backed up, runs during a backup, and sits with an empty
  mouth when something needs attention. Always also in words, and still with "Reduce motion".
- **Menu:** last result in plain words, progress, "Back up now", "Stop", "Show missed files", "Restore…",
  "Settings…", and "Copy Message" if something is wrong.
- **Restore:** first a simple one, then a timeline to browse folders as they were, find deleted files, or
  see all versions of a file. Preview, then restore into a new folder. Show progress.
- **Demo mode, from the start:** made-up sample data. It never reads the user's files, settings or Keychain,
  and never starts a backup. Only development builds contain it. The website's screenshots use it.
  `swift run Backfetch --demo` shows it, `make screenshots` draws every window into files.

### Clean-up when space runs out (planned)

It replaces today's numbers for keeping backups and the rule that a full disk never leads to removing them.
2% of the backup disk stays free, because restic needs space to clean up. A backup that reaches this margin
is stopped and has failed. The clean-up runs then, and once a week:

1. Check as today. If it is not clean, remove nothing.
2. If a backup has a later date than this one, the clock is wrong: remove nothing.
3. Thin out: 24 hourly and 30 daily backups, then weekly ones. `prune` in steps of at most half the free
   space, and with `--max-unused 0` if space is short.
4. If there is enough space, or this is only the weekly turn, stop here.
5. Otherwise the oldest backups may go, but only if there has ever been a complete one. **Never** those of
   the newest 30 days that have a backup, the newest complete one, or any without the label `finished`.
6. Find the smallest number of them that frees enough. If even all are too few, remove none, say that the
   disk is too small, and try again only once a day.
7. Remove exactly these in one step, then `prune`.
8. Measure. If the space did not appear, say so, and remove nothing more for space until the next weekly
   turn. There is no loop: the next hourly start is the next try.

- **How much is enough:** nobody knows what the stopped backup still needed. The target is twice what it had
  written, at least 2% of the disk. If the next one does not fit either, the target grows by itself.
- **How much a removal frees:** the data of all backups minus the data of those that would stay, both from
  `restic stats --mode raw-data`. It removes nothing, and matched the real gain in a test
  ([restic-findings.md](restic-findings.md#space)). The sizes of the removed backups say nothing: they
  share data with later ones.
- Never use `--unsafe-recover-no-free-space`.
- **Servers and cloud storage:** only steps 1 to 3 at first. Later a size limit for the repository, by
  default twice the size of the files with those only in iCloud, takes the place of the free space. If the
  server is full before that, the backup fails, the app says so, and nothing is removed for it.
- Setup says that the oldest backups go when space runs out. The app shows how far back they reach.

**Open:** how long the estimate, the check and `prune` take with a large backup and hundreds of snapshots, and
whether less than 2% is enough.

### Permissions and Keychain

Conclusions from [the tests](restic-findings.md#macos-permissions-and-keychain):

- One program is enough: started by launchd, it reads the Keychain item that the app has saved, has the same
  folder permissions and shows no Dock icon. A stop or kill also ends the program that it has started.
- Setup asks for every folder, and the job first checks each one with a time limit, because macOS can ask
  again later and waits without end. The question stays on the screen when the job has given up.
- The photo library needs an entitlement and a text for the question.
- The released app needs a paid developer account, or every update would lock it out of the Keychain. Without
  one, the key has to be typed in again after each build.
- During development, a plist in `~/Library/LaunchAgents` starts the job, not `SMAppService`.

### Order of work

1. A test app for permissions and the Keychain: done.
2. Libraries: progress, the folder check, backups go on if the status is unreadable, a locked repository
   stays due, and a restore first removes stale locks: done.
3. The app bundle, the background job, and `backup`, `stop` and `status` in Terminal.
4. Setup, and typing in the key again.
5. Menu, demo mode, missed files, simple restore, notifications for problems. Now it can be used, next to an
   existing backup.
6. The new clean-up, before the first tester.
7. The dog, all notifications, timeline, file history, report, and turning Backfetch off.
8. The size limit for servers.

## Next, after the first version: a second backup location (planned)

It protects against losing the Mac and the disk next to it together.

- Same files and schedule. Each location is a repository of its own, backed up from the Mac and not copied
  from the first: damage in one cannot reach the other.
- Each has its own result, clean-up and "too old" warning, and does not wait for the other. The app never
  shows one "complete" that hides an outdated location.
- Back up both in a row and evict only then, to download iCloud-only files once if there is space.

## Next: trust in the backup (planned)

- **"Something looks wrong":** if unusually many files change or disappear at once, warn and stop removing
  old backups until the user has looked. Backups go on. This helps with accidents and with
  ransomware on this Mac, but not against somebody who can delete the backup itself. Test the limits with
  normal days: false warnings get ignored.
- **Practice restore:** once a month, restore a few random files into a temporary folder, compare them with
  the originals and the checksums in the backup, delete the copies and say how many were tested. Never
  download iCloud-only files for it.

## Later (planned)

**A backup that this Mac cannot delete.** Optional, in case somebody takes over the Mac. The storage has to
enforce it. To test: `rest-server` or `rclone serve restic` with `--append-only`, and S3 storage that keeps
deleted files for a fixed time. Old backups are then removed by the storage, or with a second access that is
not on this Mac, by a rule that withstands many bad backups with false dates.

**A new Mac:** enter the recovery key and get the files back step by step, the most important folders first,
never over existing files. The first version already has to restore everything into a new folder there.

**"What's taking up space?":** the biggest folders, with one click to leave them out of new backups.

**Restoring from Finder:** drag a file from the timeline into a folder, never replacing one without asking,
or right-click a file → "Show earlier versions". Not `restic mount`, which needs a system extension.

## Tests on every change, and releases

GitHub Actions runs `make gate` on every pull request and push to `main`, and builds the app once there is
one. Only a version tag such as `v1.0.0` is a release. **Before the beta (planned),** such a tag starts it:

1. Run the gate again and build the app, with the restic version that the repo pins and verifies.
2. Sign the app and have Apple check it ("notarise"), which needs the paid developer account. The signing
   key is a GitHub secret for the release step only, never for a pull request.
3. Create a **draft** release on GitHub with the download, its checksum and the list of changes.
4. The maintainer installs it, makes a backup, restores from it and only then publishes the draft by hand.
5. The website's download link then leads to the new version, but never to a beta. Homebrew is updated.
6. A published release is never changed: a mistake gets a new version.

## Not planned for the first version

Auto-updates, several backup plans, pausing, watching files for changes, other engines, Windows/Linux.
Backfetch collects no usage data.

**Not in the Mac App Store:** its sandbox conflicts with backing up the whole home folder.

## Verification

- **Phase 2, covered by `make test`:** the decisions in Core, and whole backups with restore and check, for
  a disk, SFTP and S3 (`rclone` plays the server), also with failures such as a full disk or damaged data.
  For files that are too large, free space and iCloud are simulated.
- **Random histories:** `make stress` makes backups over many months with missing sources, killed restic,
  wrong clocks and damage. It checks that only `finished` backups were removed, only right after a clean
  check, that all promised ones are there, and that all can be read. `make gate` runs a few short ones.
- **Phase 2, not covered yet:** a power cut or crash of Backfetch itself, real SFTP servers and S3 providers,
  and, to be tried by hand, the real Keychain and scanning and evicting real iCloud files.
- **Phase 3 (planned), automatic:** the real program, killed at random moments, started twice at once, and
  with broken files; setup broken off after every step; the clean-up with random histories and small disk
  images that fill up; pictures of every window in demo mode.
- **Phase 3 (planned), by hand:** setup from scratch, a scheduled backup with the app closed, and one evicted
  file, backed up, restored and compared.
- **Before relying on it:** run it next to an existing backup, not instead of it, until several real
  restores have worked.
