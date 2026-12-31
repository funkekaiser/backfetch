# What Backfetch does not cover

The short version is in the [README](../README.md#what-it-does-not-cover).

## How long backups are kept

- **It is a backup, not an archive.** Files that you delete on the Mac stay in the backups that are kept,
  but most backups are removed over time. Don't delete the only copy of something because it is in the
  backup.
- **Versions between two kept backups.** Backfetch keeps the last backup of each of the last 24 hours
  and 30 days that have one, and of every week. It removes the others once a week. A backup that is known to
  be incomplete never replaces a complete one, but it can replace an earlier incomplete one that missed other files.
- **The oldest backups, once space runs out.** When the backup disk is full, or the backups on a server have
  reached the size limit that you set, Backfetch removes the oldest ones, a few at a time. It never removes
  those of the last 30 days that have one, or the newest complete one, and none for space before there is a
  complete one. Nobody knows beforehand how much space a backup needs. So some old ones can be gone although
  the new one does not fit in the end. Backfetch then tells you.
- **No backup is removed at all** unless a check has found no damage right before.
- **A server or storage plan that is full before the size limit is reached.** Backups then fail, and nothing is
  removed to make room. So set a limit that is no higher than the space you have there.
- **The last 2% of the backup disk,** but no more than 20 GB. They have to stay free for cleaning up.
- **A backup disk that is full to the last byte,** for example because of other files on it. Then not even the
  clean-up can start, because restic has to write a small file first. Backfetch says so and makes no backups until
  there is space again. Move other files off this disk, or delete those you no longer need and empty the
  Trash. The stored backups are not affected. Never delete anything in the backup folder itself: that can destroy all your
  backups. You can still restore files from it, but not while a backup to it runs or waits.
- **A server or storage plan that is full to the last byte.** Then "Restore…" may not work either, because restic cannot
  write its lock there. "Browse Backups in Finder" needs no lock.

## On a phone's hotspot

**Backups to a server or cloud storage wait for Wi-Fi,** also for days. The menu says so, and after a week without a complete
backup you are reminded. "Back Up Now" makes one all the same. Backfetch relies on macOS to know that a connection is a
hotspot. It may not notice that with some phones, or with a VPN, and then backs up as usual.

## Files in iCloud and other clouds

- **Files that are only in iCloud and too large for the free space on this Mac.** To back up a file,
  it has to be downloaded for a moment. If there is no room for that, it is left out and named, and
  everything else is backed up. With less than 3 GB of free space, none is downloaded. The exception is a folder whose list of contents is itself only in iCloud:
  its files are not known beforehand, so a very large one there, or less than 2 GB of free space, can stop
  the whole backup. Files downloaded from such a folder also stay on this Mac after the backup.
- **A file that was changed without a new time and moved to iCloud before the next backup.** A few
  programs keep the size and time of a file on purpose, as some encrypted containers can be set to do.
  Backfetch notices such a change as long as the file is on this Mac.
- **Photos that are only in iCloud.** If Photos itself is set to "Optimize Mac Storage", the
  originals are not files on this Mac.
- **Other cloud services** such as Dropbox, Google Drive or OneDrive (`~/Library/CloudStorage`).

## Data of apps

- **While "App data" is off, as it is at the start:** mail and notes that are only on this Mac, messages, Safari, backups of
  an iPhone, and all else that apps keep in `~/Library`. What apps keep in iCloud Drive or in their own iCloud folder is
  backed up.
- **While it is on, you get files back, not working apps.** Some apps may not be able to use their files again, and it was
  not tried with any. Do not count on it for saved passwords.

## Files that change while they are being read

The copy can then be a mixture of old and new. Backfetch checks this only for disk images, encrypted containers and the
disks of virtual machines of at least 10 MB, because such a copy may be unusable. If one of them changes during the
backup, the copy is kept, but the backup is incomplete and names the file. The next backup reads it again, so close it
before then.

These endings are checked: `.dmg`, `.sparseimage`, `.img`, `.hc`, `.tc`, `.vmdk`, `.vdi`, `.vhd`, `.vhdx`, `.qcow2`, `.hdd`, `.hds` or `.raw`.

**All other files that change while being read are not reported.** That includes databases, images made of many small files
(`.sparsebundle`), and containers with another ending. Logs and the databases of apps change all the time, so nearly
every backup would be incomplete.

## Files that are moved during a backup

A file or folder that is moved while a backup runs, or is away for a moment, can be missing in that backup without a
message. The next backup has it, if it is in its place then.

## Backups in Finder

"Browse Backups in Finder" shows what is in the backups, with these limits:

- **It only opens the backup locations in the settings.** For the backups of another Mac or of a location that you have
  removed, use "Restore from an Existing Backup…".
- **Names of more than 255 bytes are shortened,** because macOS does not allow longer ones there. That is about 255 plain
  letters, and fewer with accents or emoji. All other names are as they were. "Restore…" does not shorten them.
- **A file "._X" next to a file "X" is not shown.** macOS takes it for the tags and other attributes of
  "X". If "X" has any, a file with these is there instead. `cp -Rp` in Terminal copies those files too, Finder does not.
  "Restore…" has the real "._X".
- **Some details are lost there.** Copies have the usual permissions, and hard links become separate files. Names of more
  than 253 bytes lose their tags and other attributes. Dates before 1970 are shown as 1970, and those after February
  2106 as that. "Restore…" has none of these limits.
- **Sockets, devices and what restic itself does not save are not shown.**
- **To open a file, this Mac needs as much free space as the file has, and 4 GB more.** "Restore…" does not need the
  4 GB.
- **New backups appear after up to 6 minutes.**
- **What is missing in an incomplete backup** is only known in detail for the last backup. For older ones, the text file
  "About this backup" only says that something may be missing.
- **If stored data is damaged,** Backfetch says so when you browse, but not in which files. Those give an error when you
  open them.
- **It cannot be ejected while a program has something from it open** or still waits for it. If you quit Backfetch anyway, or log out, that
  program can no longer read it. The backups are not changed.
- **Other programs can read the backups too while they are open,** also files for which macOS would otherwise ask you
  first. Eject them when you are done.
- **Searching through all backups needs much memory,** because Backfetch remembers each file that was listed. Ejecting frees
  it.
- **It was not tested with a real server or in every program.**

## Restoring

- **2 GB stay free on this Mac,** also if you restore to another volume that shares its space. If what you restore does
  not fit beside that, Backfetch does not begin and says how much is missing. It stops if other programs take the space
  meanwhile. On another disk, only the files themselves have to fit. Space that macOS could still free by itself, for
  example from local Time Machine snapshots, does not count.
- **Files with several names (hard links) need a folder on this Mac or a disk formatted for Mac.** On a disk with exFAT or
  FAT32, only one of the names is restored. Backfetch lists the others.

## Damage and access

- **Backups whose contents have gone bad.** Backfetch checks once a week that all parts of your backup are
  there. It does not re-read their contents, so it does not notice if a disk or server returns something
  else than what was saved. That only comes out when a clean-up or a restore reads them, and it affects all backups that
  use them.
- **A failing disk may only show as "Something went wrong".** If a backup fails because stored data cannot be trusted,
  Backfetch checks at once, and warns of damage if there is any. If a disk only reports an error, Backfetch does not know
  the cause. It then says that it cannot tell whether your stored backups are all right.
- **A server that was set up anew and has another key.** Backfetch no longer connects to it until you confirm the new key:
  click the location in Settings, then "Edit Login…". This only works if your backups are still in the same folder there.
- **Someone who takes over your Mac.** A person or a harmful program with access to your account may
  also be able to read the backups and to delete them. [SECURITY.md](../SECURITY.md#known-limits) says what helps.
- **Someone who has the disk or runs the server.** They cannot read your files, but they can delete backups. Backfetch may
  not notice if a single one is missing, and the next clean-up then removes the data that only this one used. So have a
  second backup location.

## Warnings

- **If you quit Backfetch and turn off opening at login,** backups go on, but nobody tells you about problems.

## Places that are always left out

These places in the home folder are left out, whether "App data" is on or off:

| Left out | Why |
|---|---|
| `.Trash`<br>`Library/Mobile Documents/com~apple~CloudDocs/.Trash` | Files you have already thrown away |
| `Library/Caches`<br>`Library/Containers/*/Data/Library/Caches`<br>`Library/Group Containers/*/Library/Caches`<br>`.cache` | Temporary copies that apps make again |
| `Library/Containers/*/Data/tmp` | Temporary files of apps |
| `Library/Logs`<br>`Library/Containers/*/Data/Library/Logs` | Technical records for troubleshooting |
| `Library/CloudStorage` | Other cloud services, see above |
| `Library/Developer/Xcode/DerivedData` | Build results that Xcode makes again |
| `Library/Developer/CoreSimulator` | Simulated devices, which Xcode can create again |
| `.npm/_cacache`<br>`.gradle/caches`<br>`.yarn/berry/cache`<br>`.bun/install/cache`<br>`.cargo/registry`<br>`.nuget/packages`<br>`.pub-cache/hosted`<br>`.swiftpm/cache`<br>`.android/cache` | Downloads that npm, Gradle, Yarn, Bun, Cargo, NuGet, Dart, Swift and the Android tools fetch again |
| `Library/Application Support/Backfetch/id_backfetch` | The key with which Backfetch logs in to your server. If it is gone, click that location in Settings, then "Edit Login…". Backfetch then shows a new one, which you have to add to the server |
