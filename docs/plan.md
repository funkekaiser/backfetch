# Backfetch: design and plan

Backfetch is a free, open-source Mac backup app for ordinary people: choose a destination (USB disk or
folder, SFTP, S3-compatible storage), grant access once, save a recovery key, forget about it. It includes
files that exist only in iCloud, and always says what it missed.

**Why:** with "Optimize Mac Storage" on, macOS replaces local files with placeholders. Backups in the
background cannot read those by default and leave them out: about 16,000 files (55 GB) on one real Mac.

| Phase | State |
|---|---|
| 1. Prove that restic can back up iCloud-only files | done, results in [icloud-findings.md](icloud-findings.md); a failing download is untested |
| 2. The layer around restic, and a command line | in progress: the libraries exist, the command line does not |
| 3. Menu bar app | not started |

## Phase 2: the layer around restic, and a command line

**restic is the backup engine.** It does all storage, encryption, deduplication and pruning; Backfetch
reimplements none of that. This phase builds the rest, as a Swift package for macOS 15 and later
([architecture.md](architecture.md)).

Sections marked *planned* are not built. The others are in the libraries, except for what setup or the app
shows, offers or recommends.

**restic:** version 0.20.0. `scripts/fetch-restic.sh` makes one universal binary from the official ones and
checks their SHA-256 values. A build with it must include restic's BSD licence notice.

### iCloud files

- Backfetch switches downloads off for its own scan, so that looking never downloads anything, and on before
  it starts restic, which inherits that. Files in iCloud-only folders cannot be counted: say so, never
  guess.
- Every backup uses `--json -vv`, a fixed `--host` and `--tag`, and `--ignore-ctime` if anything is only in
  iCloud.
- Untested: whether a stalled download can hang restic. If nothing moves for an hour, the backup is stopped
  and has **failed**, naming the files in progress.
- Untested: whether macOS refuses a download when space is short. We expect restic to name the file and go
  on.

### Choosing the parent snapshot

restic reads only what has changed since a parent snapshot. We always choose it ourselves: the newest one of
this Mac that can be read, whatever came of its backup, otherwise none. Its ID is never stored, because
tagging changes it.

- What the parent lacks, such as an unreadable folder or a disconnected disk, is read in full by the next
  backup, which downloads its iCloud-only files again if they fit. With an older parent, one unreadable file
  would cause this every time.
- **Changes that keep size and time** are hidden from restic by `--ignore-ctime`, for later backups too. So
  every scan, also without iCloud-only files, notes local files whose ctime is newer than the start of the
  parent. Only an ordinary change is left to restic: its time is newer than the end of the parent and the
  same as the ctime. For the others, often just moved or downloaded files, `restic rewrite` makes a copy of
  the parent without them, so that restic reads them in full.
- **This reduced parent is not a backup** and contains nothing that its original does not. It has the tag
  `rewrite` and the date 2000-01-01, so it is never "latest". It is removed as soon as restic is done, or
  after a crash by the next tidy-up, but only if the original is still there.
- If it cannot be made, probably because the parent is damaged, restic reads everything. That downloads all
  iCloud-only files again, every time until the repository is repaired, but misses nothing.
- A folder that the scan cannot read completely is left out of the parent too: restic may be able to read it
  later.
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
  example from Migration Assistant, would replace each other's backups. And `restic unlock` can remove the
  lock of a backup in another account, or on another Mac with the same name: `prune` then deletes what it
  has just saved.
- Setup only creates new repositories, so a new Mac starts a new backup. Before it may go on with the old
  one, Backfetch has to make sure that the old Mac has stopped.
- One damaged or unreadable snapshot does not stop new backups. If restic cannot list them all (limit: 5
  minutes), we read each one (limit: 30 seconds) and choose a parent among the others.
- A backup folder inside a source is refused, unless an exclusion leaves it out in the spelling that restic
  sees.
- Remove only stale locks (`restic unlock`, at the start of each run), never `--remove-all`. Stop restic
  with SIGINT, then SIGKILL after 10 seconds.
- Restore always goes into a new folder and never overwrites anything. Later: back to where a file was, with
  the same care.

**Full disks**

- **Full backup disk:** nothing is removed just to make room. The failed backup runs `prune`, which frees
  what it had written itself, and not even that while there is damage. If the weekly tidy-up is due, it runs
  instead, with the same rules as always, or a full disk would stop it for good. The user is told to delete
  other files on the disk, but nothing in the backup folder, or to use a larger disk. A full server is not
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
  mentioned.
- Databases are not checked, see the README.

### Removing old backups

**A backup only adds. One weekly step removes, and any doubt means that nothing is removed.** This is on
from the start, also in the beta, to find mistakes in it early. What is kept will change with the plan to
[fill the disk](#next-fill-the-disk-like-time-machine).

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

**Repairing:** a guide for users is planned and has to exist before the first tester. `restic repair` keeps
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

- *Folder/USB:* recognise the volume by UUID and the repository ID, because cloned disks share a UUID. A
  disconnected disk means "waiting", not "failed", until the last backup is too old. Create a repo only
  during setup, never in an empty mount point.
- *SFTP:* the `ssh` of macOS and a key made for Backfetch. Show the server's fingerprint once, then pin that
  key. No password logins, and never the user's own SSH agent.
- *S3:* endpoint, bucket, region and keys. HTTPS only, except for localhost in tests.
- Before each backup, open the repository (limit: 30 seconds), to notice wrong keys or a missing network
  quickly.

### Sources (the choice in setup is planned)

- *My files (default):* Documents, Desktop, Downloads, iCloud Drive and the other normal folders in the home
  folder. Needs only the usual macOS question for each protected folder.
- *Everything (optional):* the whole home folder, with Mail, Messages, Safari and app data in `~/Library`.
  Needs Full Disk Access, which shows alarming warnings since macOS 27.3, so it is not the default.

Setup says what "My files" leaves out and how to add it. A folder without permission makes the backup
incomplete and is named, never skipped silently. The README and the app list all default exclusions, such as
caches and Trash, and known gaps, such as other cloud services and Photos with its own "Optimize Mac
Storage" on.

### Command line and help (planned)

- **Commands:** `init`, `backup`, `status`, `snapshots`, `history`, `restore`, `check`, `report`. Built with
  Apple's Swift Argument Parser.
- **`history <file>`** lists the versions of one file with date and size, from `restic find`, and `restore`
  brings one back into a new folder. Equal versions count once. It says if one comes from an incomplete
  backup.
- **Help on the website:** guides written by hand, and a command reference generated from the command line.
  `make gate` fails if it no longer matches. Plain HTML without scripts.

### Report for support (planned)

`report` prints a text that the user can read and then send. Backfetch never sends it.

- A fixed list says what is in it: versions of Backfetch, restic and macOS, type of destination, settings
  such as the schedule, free space, and times, results, error codes and file counts of the last 30 or so
  attempts, which the status has to keep.
- File and folder names are replaced, each always by the same stand-in: `/Users/anna/Taxes/2025.pdf` becomes
  `~/folder1/file1.pdf`.
- User, server, bucket and host names, keys and passwords are never in it. Unknown messages from restic are
  only counted: they can contain anything. Tests check this with made-up names.

## Phase 3: small menu bar app (planned)

- **Setup:** choose a destination → choose "My files" or "Everything" → grant the permissions (guided,
  checked by trying a read) → save and confirm the recovery key → first backup.
- **Emergency sheet:** the recovery sheet on one page that a family member can follow. It is printed
  directly and warns against saving it on the Mac or in iCloud Drive.
- **Checking the recovery key:** after printing, the key disappears from the screen and the user types three
  random groups of it from the sheet. Only then does the first backup start. After a wrong group, the sheet
  can be printed again. The page also says: "Keep this somewhere other than on this Mac." Once a year the
  app asks for one group again, to notice a lost sheet in time. Backups go on regardless.
- **Showing or printing the key again** needs Touch ID or the Mac password. There is no "change key" button,
  because the data stays encrypted with the same inner key. If somebody else may have the sheet and access
  to the backup, the app recommends a new backup with a new key and new storage access data, then deleting
  the old one.
- **The menu bar icon is a dog.** It sleeps when all is backed up, runs during a backup, and sits with an empty
  mouth when something needs attention. Always also in words, and still with "Reduce motion".
- **Menu:** last result in plain words, progress, "Back up now", "Show missed files", "Restore…",
  "Settings…", "Copy report for support" (shows the text first). Notifications only when something needs
  attention.
- **Restore:** a timeline of the backups, to browse folders as they were, find deleted files, or see all
  versions of a file. Preview, then restore into a new folder. Show progress.
- **Schedule:** hourly, or daily on battery. An incomplete backup counts like a complete one. A failed one
  does not count, so the next try follows an hour later, on battery only if the last snapshot is a day old.
  Warn when the last *complete* backup is too old, and offer to exclude a file that can never be read.
- **Demo mode, from the start:** made-up sample data. It never reads the user's files, settings or Keychain,
  and never starts a backup. Only development builds contain it, so nobody mistakes it for a real one.
- **Screenshots for the website** come from a script in demo mode for every release. The maintainer checks
  them first.

### Tested before writing the helper

Small signed apps on macOS 27.3.1, with a self-signed certificate:

1. **Full Disk Access** for the app also covers the helper and restic. All three keep it after an update.
2. **`SMAppService`,** which registers the helper, accepts only the first build of a self-signed app. After
   an update, macOS refused to start the helper (`OS_REASON_CODESIGNING`). A plist in
   `~/Library/LaunchAgents` works, also after an update: use that for development, and test again with a
   paid developer account.
3. **Keychain items** cannot be shared without prompts. App, helper and command line could each read only
   their own, and after an update not even that. With a self-signed certificate, every update would ask for
   the Keychain password again, and background backups could not run until somebody answers. So the released
   app needs a paid developer account; test again with one before the first release. Only the helper should
   read the secrets.
4. **The normal folder permissions** cover the helper and restic for Desktop, Documents, Downloads and
   iCloud Drive: one question per folder, in the app's name. They survive an update. A refused folder gives
   a clear error ("Operation not permitted", for restic exit code 3) and never looks empty.
5. **An unanswered question** holds the helper until somebody answers. It can also come later, after a
   folder was switched off in System Settings. So the app asks for every folder during setup, and the helper
   first checks each one with a time limit. No answer counts as "not allowed".

## Next: fill the disk, like Time Machine

**Planned, not built yet.** Decided on 2026-12-28. It replaces the numbers for keeping backups and the rule
that a full disk never leads to removing backups.

- **What is kept:** hourly backups for a day, daily ones for a month, weekly ones until the disk is nearly
  full.
- **Safety margin:** 2% of the disk stays free, because restic needs space to clean up. If a backup reaches
  it, Backfetch stops the backup, makes room and tries again.
- **When:** once a week, and right away when the margin is reached. Later perhaps also by hand.
- **Order:** the check as before, and nothing is removed unless it is clean. Then the usual thinning out and
  `prune`. Only if the margin was reached and there is still too little space, remove the oldest backup,
  `prune`, measure again, and repeat.
- **How much to free:** twice what the stopped backup had written, which doubles by itself if the next try
  does not fit either. At least another 2%, or small backups would start a clean-up every hour.
- **Never removed for space:** backups of the last 30 days and the newest complete one. If that is not
  enough, Backfetch stops and says that the disk is too small.
- **`prune` in small steps:** it writes the data to keep before it deletes the old. On an almost full test
  disk it failed, and the repository stayed intact. Repeated with `--max-repack-size` at half of the free
  space, it worked: from 41 to 168 MB free in 9 steps. With `0` it freed only 2 MB. We never use
  `--unsafe-recover-no-free-space`.
- **Servers and cloud storage** have a limit for the size of the repository instead. What is left is the
  limit minus that size, so the server is never asked for its free space. Setup suggests twice the size of
  the backed-up files, including those only in iCloud. The user can change it. A backup may go over it, and
  the clean-up follows. If the server is full before that, the backup fails, the app says so, and nothing is
  removed.
- **Warning after 30 days without a clean check:** on a Mac that is only used briefly, it may never finish.
  Nothing is removed then, but damage would go unnoticed.
- Setup says that the oldest backups are removed when space runs out, and the app shows how far back they
  go.

Open: whether less than 2% is enough. restic names no number. A small test needed about 0.1% of the
repository, a restic developer suggests 10 to 20 GB for 4 TB. Test on a larger disk.

## Next, after the first version: a second backup location (planned)

It protects against losing the Mac and the disk next to it together, for example with a disk at home and
cloud storage.

- Same files, same schedule: "Add a second location" in the settings.
- Each location is a repository of its own, backed up from the Mac and not copied from the first one: damage
  in one cannot reach the other.
- Each has its own result, weekly tidy-up and "too old" warning. If the disk is not connected, the other
  backup still runs. The app never shows one "complete" that hides an outdated location.
- Back up both in a row and evict only then, to download iCloud-only files once if there is space.
- Prepare now: a list of destinations in the configuration and a status for each, even while only one is
  allowed.

## Next: trust in the backup (planned)

- **"Something looks wrong":** if unusually many files change or disappear at once, warn and stop removing
  old backups until the user has looked. Backups go on. This helps with a folder deleted by accident and
  with ransomware on this Mac, but not against somebody who can delete the backup itself. Test the limits
  with normal days: false warnings get ignored.
- **Practice restore:** once a month, restore a few random files into a temporary folder and compare them
  with the originals, and with the checksums in the backup because the originals may have changed. Then
  delete the restored copies and say how many files were tested. Never download iCloud-only files for it.
  `check` still runs.

## Later (planned)

**A backup that this Mac cannot delete.** Optional, in case somebody takes over the Mac: Backfetch can add
backups there, but nothing on this Mac can delete them.

- The storage has to enforce it, because whoever controls the Mac controls Backfetch too. A USB disk cannot.
  Ways to test: restic's `rest-server` or `rclone serve restic` with `--append-only`, and S3 storage that
  keeps deleted files for a fixed time.
- Old backups are then removed by the storage, or with a second access that is not on this Mac. Without
  that, the location only grows, and the app says so.
- An attacker could still add many bad backups with false dates, so that a clean-up removes the good ones.
  The rule for removing has to withstand that.

**A new Mac:** choose the location, enter the recovery key, get the files back step by step, the most
important folders first, never over existing files. Restoring everything into a new folder on another Mac
has to work in the first version already.

**"What's taking up space?":** the folders that make the backup big, with one click to leave them out. The
app says that this only affects new backups, and that space is freed as old ones are removed.

**Restoring from Finder,** once the timeline works well: drag a file from it into a folder, never replacing
one without asking, or right-click a file in Finder → "Show earlier versions". Not `restic mount`: every
user would have to install macFUSE, a system extension. Apple's File Provider and FSKit are much more work,
so only after these two.

## Tests on every change, and releases

`main` is the tested current state, not what people use. Only a version tag such as `v1.0.0` is a release.

**From the day the repo is public,** GitHub Actions runs `make gate` on every pull request and push to
`main`, and builds the app once there is one.

**Before the beta (planned),** a version tag starts the release:

1. Run the gate again and build the app, with the restic version that the repo pins and verifies.
2. Sign the app and have Apple check it ("notarise"), which needs the paid developer account. The signing
   key is a GitHub secret for the release step only, never for a pull request.
3. Create a **draft** release on GitHub with the download, its checksum and the list of changes.
4. The maintainer installs it, makes a backup, restores from it and only then publishes the draft. This
   stays manual: a bad version must not reach people.
5. The website's download link then leads to the new version, and Homebrew is updated.

A published release is never changed: a mistake gets a new version. Beta versions are pre-releases, so the
normal download link does not lead to them. Documentation changes in the same commit as the code.

## Not planned for the first version

Auto-updates, several backup plans, other engines, Windows/Linux.

Backfetch collects no usage data.

**Not in the Mac App Store:** its mandatory sandbox conflicts with backing up the whole home folder, and
probably with running restic and `ssh`.

## Verification

- **Phase 2, covered by `make test`:** the decisions in Core, and whole backups with restore and check, for
  a disk, SFTP and S3 (`rclone` plays the server), also with a full disk, damaged data and other failures.
  For files that are too large, the free space is made up and a file flag stands for iCloud.
- **Random histories:** `make stress` makes backups over many months while files change, sources are
  missing, restic is killed, the clock is wrong, and the repository is damaged. It checks that nothing was
  removed without a clean check right before, nothing without the label `finished`, that all promised
  backups are there, and that everything left can be read. `make gate` runs a few short ones.
- **Phase 2, not covered yet:** a power cut or crash of Backfetch itself during a backup, real SFTP servers
  and S3 providers, the real Keychain, and scanning and evicting real iCloud files with the Swift code. The
  last two have to be tried by hand.
- **Phase 3:** set up the app from scratch. The scheduled backup must run with the app closed. Then back up
  one evicted file, restore it and compare checksums.
- **Before relying on it:** run it next to an existing backup, not instead of it, until several real
  restores have worked.
