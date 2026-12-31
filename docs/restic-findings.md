# How restic and macOS behave

Tested 2026-12-27 with restic 0.20.0 on macOS 27.3.1, using scratch data and localhost servers.
Each finding was tested, then repeated separately. What was not tested is marked "Untested".
The exceptions, tested once on 2026-12-28: `rewrite`, the time that `ls` takes, damaged snapshots
without a cache, what `check` reads, `find`, `repair`, everything under "Space", and the background job in
the same program as the app.

## Results that look better than they are

| What happens | What restic does | What we do |
|---|---|---|
| A source folder vanishes during the backup | exit 0, snapshot, no message | complete only if restic reported every source as finished |
| The destination is unmounted, and its mount point is a folder the user can write to | exit 0, snapshot written to the startup disk | after the backup, read the new snapshot back from the repository |
| A source is missing at the start | exit 3, named only as plain text: "/path does not exist, skipping" | same check as the first row |
| A temporary file vanishes while restic counts files | error with `during: scan`, exit 0 | ignored, as the backup itself reports real ones |
| A folder or file cannot be read while restic counts files, and is renamed before the backup itself gets there | error with `during: scan`, exit 0, in no snapshot | missing if it is gone at the end. If it is still there, the backup itself has reported it or read it |
| A folder inside a source vanishes, or is away for a moment | often nothing | cannot be told from a normal deletion, see [limits.md](limits.md) |
| A folder or file cannot be read, and is renamed or deleted before the backup ends | exit 3, "permission denied" or the like for the old path | never excused as deleted |
| A file vanishes just before restic opens it | exit 3, the message ends with the path and "no such file or directory". Without a message if it was gone a moment earlier | excused if it is still gone. The same words after another path can be about the repository. Rarely, the message is `xattr.get`, the path and the name of an attribute: not excused, which is the safe side |
| A file changes while it is read | saved as a mixture, no message | check disk images and the like, say so for the rest in [limits.md](limits.md) |

A disk mounted normally under `/Volumes` is safe from the second row: restic exits with 1.

## Running restic

- Exit codes: 1 general, 3 incomplete, 10 no repository, 11 locked, 12 wrong password, 130 stopped.
- Errors, also in JSON, come on stderr. Read both streams at the same time.
- restic can ignore SIGINT and SIGTERM while a read is blocked. (Untested: a read blocked by an iCloud
  download.) SIGKILL works, but leaves a lock: the next backup still runs, and `forget` ends with 11
  until `restic unlock`. After a killed `forget`, `snapshots` ends with 11 too, unless it runs with
  `--no-lock`.
- After SIGINT, restic removes its lock at once, but first finishes the data files that it is just writing: two on a
  disk, up to five on a server, each about 16 MB. Killed before that, it leaves them unfinished, with `-tmp-` or
  `-restic-temp-` in their names. Neither `check` nor `prune` removes them. On a disk, each can take the space of a
  whole one.
- `unlock` removes every lock with the name of this computer whose process it cannot find or signal, also
  of another user, or another Mac with the same name. `prune` then deleted what a running backup had just
  saved. That backup still ended with 0, and `check` found missing data.
- Every process of the same user can read the environment of a process (`ps -Eww`), but not a password
  given on stdin, which restic accepts.
- An unchanged backup of 200,000 small files took 6.6 s and added 4 to 12 KB.
- An interrupted first backup leaves no snapshot: everything is read again, and nearly all of it stored
  again if it ran for less than about 10 minutes.
- If SIGINT comes when `backup` has saved its snapshot but not yet ended, it can exit with 130 although it has printed
  the summary and the snapshot is there (6 of 40 tries, tested on 2026-12-29).
- restic never returns to a file after reporting it as finished.
- If an unchanged file can no longer be opened, `backup` says "incomplete metadata" and exits with 3, but
  the snapshot has the contents from the parent.
- A full disk makes the backup fail with "no space left on device", but sometimes with "unable to save
  snapshot: … no such file or directory" for a temporary file instead. On APFS there may then be no room for
  the lock that `prune` needs. If other files take the last byte of an HFS+ disk, even `check` ends after 0.2 seconds
  with "unable to create lock in backend: open …/locks/…: no space left on device". On APFS, this
  happens too, but there sometimes still is room for the lock. macOS can report some MB as free on such an APFS disk,
  so the free space does not show that it is full. The message is the same if the disk with `TMPDIR` is full, where restic
  writes temporary files.
- Without a connection, ssh says "Connection refused", "Operation timed out" or "Could not resolve hostname" after
  "ssh: ", and S3 says "dial tcp". With wrong access keys, S3 storage says "The Access Key Id you provided does not
  exist" or "The request signature we calculated does not match". `KnownCause` relies on these words. (Tested with
  `rclone serve s3`. Untested: the words of real providers.)
- On a read-only disk, restic tries for up to 15 minutes to create its lock. `--no-lock` avoids that.
- `ls`, `snapshots` and `restore` with `--no-lock` work while another restic holds an exclusive lock, and change nothing
  in the repository. Without the option, `restore` tries for many minutes to create its lock on a server that only
  allows reading.
- If the disk is pulled out during a restore, restic finishes the data files that are open, then reports each file that
  it cannot restore and exits with 1.
- If the repository is inside a source, every backup saves the one before it again.

## Parent and changed files

- With `--ignore-ctime`, needed for iCloud-only files, restic compares only size, time to the nanosecond,
  and inode. A file that was replaced by an identical copy is read again, but a change that keeps size
  and time goes unnoticed. The new snapshot takes over the new ctime, so restic does not find the change
  later either, even without the option. So we use it only while some files are only in iCloud.
- Folders that could not be read are missing from the snapshot. If it is the parent, known iCloud-only
  files in them are downloaded once more.
- A file that is missing from the parent is read in full. A copy of the parent without some files
  therefore makes restic read just these again.
- `restic rewrite --exclude-file` makes such a copy, with `--new-time` even if the exclusions match
  nothing. Without `--forget`, the original always stays. The copy keeps the tags, gets the tag `rewrite`
  as well, and names the ID of its original in `original`. For 200,000 files it took 2.5 s with one
  entry, 6 s with 2,000 and 37 s with 20,000. It fails if a part of the snapshot is damaged.
- `restic ls --json` shows the size and times of a file, noted before restic reads it. With paths, also
  of files, it shows only those that exist. It compares every file with every path: for 200,000 files in
  one folder, 20 paths took 5 s, 500 took 113 s, and the whole list 2 s.
- `restic find --json` with a full path only opens the folders on the way to it. With 300 backups of 20,000 files on
  the internal disk it took 1.1 s, also without a cache, and 0.6 s for 50 of them. With only a name it took 27 s.
  `ls` for one folder takes 0.55 s for each backup. Untested: a server.
- `find` does not show the contents of a file, but `cat tree <ID>:<folder>` does, as IDs. That takes 0.5 s for each
  backup.
- If a part of a backup is damaged, `find` writes that into the middle of its JSON, goes on and exits with 0. If one
  of the snapshots asked for is gone, it finds nothing and exits with 1. A disk that is pulled out during the
  search looks like damage in every backup.

## Snapshots and retention

- `forget` can drop a complete snapshot and keep a later incomplete one from the same day. With
  `--group-by host,tags`, snapshots with other tags cannot do that.
- `--keep-…` counts only hours, days and weeks that have a snapshot. If there are fewer than asked for,
  the oldest one is kept too, so always with `--keep-weekly unlimited`.
- `forget --prune` frees nothing if it removes no snapshot, not even what failed backups left behind.
  `prune` as a command of its own does.
- Tagging changes the snapshot ID, and `--parent` with an ID that is gone makes the backup fail.
- `--time` sets the time of the snapshot. `summary.backup_end` is still the real end, and `tag` keeps
  both.

## Space

- `restic stats --mode raw-data` with several snapshots counts data that they share only once. So removing
  backups frees the data of all minus the data of those that stay. With 24 generated backups, 493 MB in all:

  | Oldest removed | Their own sizes added up | Estimate | Really freed |
  |---|---|---|---|
  | 3 | 738 MB | 0.1 MB | 0.1 MB |
  | 6 | 1770 MB | 96.2 MB | 96.2 MB |
  | 12 | 3571 MB | 114.4 MB | 114.3 MB |
  | 20 | 5881 MB | 228.5 MB | 228.5 MB |

- That needs `prune --max-unused 0`. By default restic leaves up to 5% unused, and freed only 76 of the 96 MB.
- With 100,000 files of 1.5 KB and one backup a day, 120 files changed in each, one estimate on the internal
  disk took 0.9 s for 100 backups, 2.7 s for 200 and 4.4 s for 300, and 4.8 s without a cache. Finding the
  smallest number among 300 takes about 11 of them. Untested: a large repository on a slow disk or a server.
- `prune` writes the data to keep before it deletes the old. On an almost full disk it failed, and the
  repository stayed intact. Repeated with `--max-repack-size` at half of the free space, it worked: from 41
  to 168 MB free in 9 steps. With `0` it freed only 2 MB. In a small test it needed about 0.1% of the
  repository as free space. Untested on a large disk.

## Damage

- `backup` calls itself a success even if stored data is gone or damaged. Only `check` and `prune`
  notice, and `prune` reports it as plain text.
- With one stored file missing, the next backup reported success, although 3 to 8 of 120 files could not be
  restored. `forget` then removed intact backups and kept damaged ones.
- `check` finds a missing file in `data`. It finds changed contents only with `--read-data`, which reads
  everything.
- `check` does not notice that the file of a snapshot is gone.
- A `check` that is stopped with SIGINT ends with 130, whatever it was doing. Before that, it can complain about parts
  of an intact repository.
- If the connection breaks while `check` lists the data files, it first names that error ("List(data) failed") and then
  calls every file missing: "pack … does not exist". Tested with an SFTP connection that was cut there.
- With its cache, restic lists a snapshot as fine although its file at the destination is damaged. With
  `--no-cache` it notices.
- If one snapshot is damaged and not in the cache, `snapshots` lists none, and `backup` without
  `--parent` or `--force` fails. `list snapshots` still shows all IDs, and the others can be read by ID.
- If the file of a snapshot gives a read error, such as error 500 from a server, `snapshots` tries again
  for up to 15 minutes.
- If a part of the parent is damaged and not in the cache, `backup` names the folder with "the repository
  could be damaged", reads everything in it and exits with 3. Unchanged folders are not stored again, so
  the new snapshot is damaged as well.
- `repair snapshots --forget` keeps the tags of a snapshot, also if it had to empty a file in it.
  `tag --remove` works while data is missing.
- After `repair index`, `backup` notices which data of unchanged files is gone, stores them again and exits with 3. Older
  snapshots with the same files are then whole again. Tested with a data file that was missing or cut off.
- `repair snapshots` shortens a file by the missing part, or empties it. `restore` then exits with 0 and says nothing.
- With an unreadable snapshot, `tag`, `backup` without a parent and `repair snapshots` fail until
  `repair snapshots --forget <full ID>` has removed it. `check` prints that command.

## Exclusions and paths

- An exclusion does not apply to a source itself, even if that is a single file.
- Many exclusions are slow: with 200,000 empty files, 2,000 entries took 10 s, 20,000 took 43 s and
  100,000 took 174 s, instead of 6 s.
- `Foundation.Process` changes composed letters such as "ü" in arguments into letter plus accent. restic
  compares patterns byte by byte, so an exclusion would do nothing.
- Files for `--exclude-file` and `--include-file` expand `$` and trim spaces. We pass short lists of
  patterns as arguments, with `\` before each of `\ * ? [`, and before a leading `!`.
- An `--include` that matches nothing exits with 0.
- `ls` with a folder lists the folder itself and what is directly in it. If it is not there, `ls` lists nothing and
  exits with 0. `find` takes patterns, so a path has to be escaped.
- `find` exits with 0 even if it could not read a snapshot. It only writes "Unable to load tree", sometimes in the
  middle of its JSON.
- Without a terminal, `restore --json` reports progress several times a second unless `RESTIC_PROGRESS_FPS` is set.

## Destinations

- **SFTP:** every failure is exit 1 with the same general message. The reason is in the stderr lines that
  start with `subprocess ssh:`, but restic often exits before it has passed them all on (seen in 2 of 6 tries with a refused
  connection). Then only "unable to start the sftp session" is left. `ssh -F` still
  uses the user's SSH agent unless the config says `IdentitiesOnly yes`. restic looks for `ssh` in
  `PATH`. ssh reads its configuration file again for every command, and a `ProxyCommand` in it can run
  any program, so we pass all settings as arguments.
- **SFTP, a folder that cannot be used:** tested with the SFTP server of macOS (OpenSSH). A folder whose parents are missing
  is made with them. If they cannot be made, `init` says `sftp: "Failure"`, and `permission denied` if the user may not write
  there. restic writes `MkdirAll`, `OpenFile`, `Open` and `Lstat` in front of these, and small letters for a disk. A refused SSH
  key is `Permission denied (`, with a bracket. Not tested: a Synology.
- **S3:** without a region, wrong keys or a missing bucket are retried for up to 15 minutes. With one
  they fail at once. Empty keys fall back to `~/.aws/credentials`. `init` creates a missing bucket.
- **Names in clear:** each file in `keys/` of a repository has the name of the user account and of the Mac that made the
  key, unencrypted. `init` has no option for them.
- **Disks:** a cloned disk has the same volume UUID. Free space "for important usage" is wrong for our
  purpose, and 0 on external disks.

## Shared folders

Tested 2026-12-29 with Samba 4.25.4 on the same Mac, from Terminal unless something else is said. Not tested yet: a real
server.

- **The share is disconnected during a backup, and its empty folder is removed:** restic makes the folder again, writes to this
  Mac and ends with 0. The server has no snapshot. If the folder stays and nobody can write in it, restic ends with 1 and
  nothing is written here. A test does both ends of this.
- **The server loses a snapshot that it had confirmed:** over the same connection, `snapshots --no-cache` still shows it for
  up to a minute. Over a new one, it is an error.
- **The server crashes during a backup and loses data files that it had confirmed:** once it is back, restic goes on and ends
  with 0, and the snapshot can be read over a new connection too. Only `check` finds it. restic had said "returned error,
  retrying". Sometimes it does not try again, because the server no longer has a file that was being written: then it says
  "Save(…) failed: … no such file or directory" and ends with 1.
- **A silent server** holds up restic without a limit, and SIGKILL does not end it. `umount -f` does, after seconds or
  minutes, and goes on if it is killed itself. Until it is through, even asking whether the folder exists hangs. About 30
  seconds after the server fell silent, macOS sometimes answers `df` from memory, as if all were well, and gives up only
  after more than 2 minutes. A name that was never used gets "Operation timed out" then, so Backfetch asks for one.
- **Codes of NetFS:** 80 for a wrong login, 61 if nothing listens, 65 if there is no such server. 60 within a second for an
  unknown share, but also after 60 to 87 seconds for a server that is silent. So only an early 60 is about the name.
- **macOS can finish a connection that we have given up.** It happened when the server fell silent after the login, also
  after `NetFSMountURLCancel` and after our program was killed. If the folder for it had been removed, `umount -f` found
  nothing, and the share stayed connected until the server ended.
- **While macOS disconnects by force, it no longer lists the share,** but `rmdir` on its folder hangs, for 47 seconds in one
  try, and SIGKILL does not end that. So nothing is asked or removed there after an end by force.
- **If the server refuses a login, macOS tries all others that it has stored,** also those of other users, and does not say so.
  Its list of volumes shows the name that was typed. Logins are stored while a share is connected, and for some time longer if
  the connection did not end normally. Their names can be read (`gss_iter_creds`). A login that the server has accepted is
  there afterwards. If it was not there before, it was ours. That is how `isLoginConfirmed` knows. No way was found to forbid
  the other tries. Each one with a wrong password counts at the server, which may lock the user out.
- **User names with letters such as ü** are refused by macOS itself, also in Apple's own `mount_smbfs`, while Samba's client
  can sign in. "jÜrgen" works. A password with an emoji fails in the same way, one with ü or € works.
- **A server that crashes and is back within seconds** can lose data although restic ends with 0 and says nothing, because
  macOS connects again by itself. Only `check` finds the loss. `smbutil statshares` counts these connections
  (`SESSION_RECONNECT_COUNT`), so Backfetch looks at that before it disconnects. Not tried on macOS 15.
- NetFS connects a shared folder of the same Mac also without `kNetFSAllowLoopbackKey`. So it does not keep anybody from
  saving backups on the same disk.
- NetFS does not keep the dispatch queue for its answer alive. If we do not either, the program crashes.
- **macOS can hold up every program that opens something on a network volume,** also on our own NFS volume. The most likely
  reason is a question of macOS that nobody has answered. Seen on macOS 27.3.1, once for more than 15 minutes:
  - Measured: `open` waited, while `stat` and `df` were answered at once and our server had no call left to answer. In the
    log, `sandboxd` began a request about a permission that it never passed on to the permission service (`tccd`). In `tccd`,
    one thread had been waiting for the answer to a question for about a day, and two more for their turn.
  - Concluded from the stacks, the log and the code of the system library, not proven: `sandboxd` passes on such requests one
    after the other, so all wait behind the first that needs an answer. macOS remembers permissions for a while, so most runs
    of a test went well, also with the question still open.
  - Not known: which app the question was about. Not tested: whether an answer ends the wait at once, and whether a volume
    can be removed meanwhile. `BackupVolume.stop()` gives up after 20 seconds.
  - SIGKILL ends such a wait, unlike one for a silent server.
- **`restic init` needs 5 to 25 seconds** over a share of the same Mac, because it makes 256 folders.
- **On a full server,** restic tries again and again for more than 6 minutes.

## macOS permissions and Keychain

Tested on macOS 27.3.1 with small apps signed with a self-signed certificate.

**With a background job that is a separate program** in the app, here called helper:

- **Full Disk Access** for the app also covers the helper and restic. All three keep it after an update.
- **The normal folder permissions** cover both too, for Desktop, Documents, Downloads and iCloud Drive: one
  question per folder, in the app's name. They survive an update. A refused folder gives a clear error
  ("Operation not permitted", for restic exit code 3) and never looks empty.
- **An unanswered question** holds the helper until somebody answers. It can also come later, after a
  folder was switched off in System Settings.
- **`SMAppService`,** which registers the helper, accepts only the first build of a self-signed app. After an
  update, macOS refused to start the helper (`OS_REASON_CODESIGNING`). A plist in `~/Library/LaunchAgents`
  works, also after an update.
- **Keychain items** cannot be shared without prompts. App, helper and command line could each read only
  their own, and after an update not even that. Untested: `SMAppService` and Keychain with a paid developer
  account. Both have to be tested again with one before the first release.

**With one program,** started normally as the app and by launchd as the job:

- **Keychain:** the job reads the item that the app has saved, without a question. After an update, neither can
  read it (error -25293). Removing it and adding it again works for both.
- **A changed copy of the app** gets the key too, if only another program inside it was exchanged. If the main program was
  changed, the Keychain refuses (-25293). Tested with a self-signed app and a made-up key.
- **An update while the app is running:** if its file was replaced or removed, the Keychain refuses the running program
  (-25293). If it has read the key before, it could sometimes still read it. An app that was only moved gets the key.
  macOS tells the cases apart: the check of the running program says -67034 (replaced) or 100002 (removed). Tested with an
  app without a certificate.
- **Folders:** without Full Disk Access, app and job could open every folder that is backed up without "App data", about 180,000,
  including iCloud Drive, the iCloud folders of other apps, Music and the photo library. Only `~/.Trash` was
  refused. The questions came once, in the app's name, and none came from the job. The permissions survive
  an update. The photo library needs the hardened runtime entitlement for Photos and a text for the
  question. Untested: reading files in these folders.
- **An unanswered question:** the job can give up after a time limit and end. The question stays on the screen.
- **Stop and kill through `launchctl`** also ended a child process of the job, which stood in for restic, and
  the lock was free at once. `F_GETLK` shows whether the job holds the lock, without taking it.
- The job shows no Dock icon and does not keep the app from opening.
