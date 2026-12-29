# Backfetch

A free, open-source Mac backup app, built on [restic](https://restic.net). restic does the hard part: it stores, encrypts
and checks the backups. Many thanks to everybody who works on it.

**Not ready yet.** The app, its background job and a few Terminal commands exist, but were only tested with
generated files. Don't trust it with your data.

macOS can move files to iCloud and leave only placeholders behind ("Optimize Mac Storage").
Backups can miss those files. Backfetch is meant to include them, and to tell you plainly
whenever something could not be backed up.

- [docs/plan.md](docs/plan.md): the design, what is built and what comes next
- [docs/icloud-findings.md](docs/icloud-findings.md) and
  [docs/restic-findings.md](docs/restic-findings.md): what was tested, and what was not
- [docs/repairing.md](docs/repairing.md): what to do if Backfetch says that your backups are damaged
- [docs/PRIVACY.md](docs/PRIVACY.md): what leaves your Mac, and what stays on it
- [docs/architecture.md](docs/architecture.md): how the code is organised
- [docs/release-checklist.md](docs/release-checklist.md): what is tried by hand before a release

## What it will back up

The app offers two choices:

- **My files** (the default): your home folder with hidden files, but without `~/Library`. The exception is
  iCloud Drive and the iCloud folders of apps, which are in there and are included.
- **Everything** (optional): also the rest of `~/Library`, with Mail, Messages, Safari and app data. This
  needs Full Disk Access.

In Finder, "Show Earlier Versions in Backfetch" in the menu of a file or folder shows it as it was in older backups.

You can leave out files and folders. Other disks and folders outside your home folder are not included.

## A second backup place

A disk next to the Mac can be stolen or burn together with it. So you can have your backups in two places, for example
on a disk and on a server. Each gets backups of its own, straight from the Mac, so damage in one cannot reach the other.
Two is the most.

**Connect a disk at least every three days,** also the one for the second place. If a place has had no complete backup
for longer than that, Backfetch warns you every day.

You can add the second place in the settings, once the first is set up. It gets a recovery sheet of its own, with the
same key. If you stop using it, the backups there stay.

## What it does not cover

- **It is a backup, not an archive.** Files that you delete on the Mac stay in the backups that are kept,
  but most backups are removed over time. Don't delete the only copy of something because it is in the
  backup.
- **Versions between two kept backups.** Backfetch keeps the last backup of each of the last 24 hours
  and 30 days that have one, and of every week. It removes the others once a week. A backup that is known to
  be incomplete never replaces a complete one.
- **The oldest backups, once space runs out.** When the backup disk is full, or the backups on a server have
  reached the size limit that you set, Backfetch removes the oldest ones, a few at a time. It never removes
  those of the last 30 days that have one, or the newest complete one, and none for space before there is a
  complete one. Nobody knows beforehand how much space a backup needs. So some old ones can be gone although
  the new one does not fit in the end. Backfetch then tells you.
- **The last 2% of the backup disk,** but no more than 20 GB. They have to stay free for cleaning up.
- **No backup is removed at all** unless a check has found no damage right before.
- **A server or storage plan that is full before the size limit is reached.** Backups then fail, and nothing is
  removed to make room. So set a limit that is no higher than the space you have there.
- **Backups whose contents have gone bad.** Backfetch checks once a week that all parts of your backup are
  there. It does not re-read their contents, so it does not notice if a disk or server returns something
  else than what was saved.
- **Someone who takes over your Mac.** A person or a harmful program with access to your account may
  also be able to delete the backup.
- **Photos that are only in iCloud.** If Photos itself is set to "Optimize Mac Storage", the
  originals are not files on this Mac.
- **Other cloud services** such as Dropbox, Google Drive or OneDrive (`~/Library/CloudStorage`).
- **Files that change while they are being read.** The copy can then be a mixture of old and new.
  Backfetch checks this only for disk images, encrypted containers and the disks of virtual machines,
  because such a copy may be unusable: files of at least 10 MB whose names end in `.dmg`,
  `.sparseimage`, `.img`, `.hc`, `.tc`, `.vmdk`, `.vdi`, `.vhd`, `.vhdx`, `.qcow2`, `.hdd`, `.hds` or
  `.raw`. If one of them changes during the backup, the copy is kept, but the backup is incomplete and names
  the file. The next backup reads it again, so close it before then.
  **All other files that change while being read are not reported.** That includes databases, images made
  of many small files (`.sparsebundle`), and containers with another ending. Logs and the databases of
  apps change all the time, so nearly every backup would be incomplete.
- **Files that are only in iCloud and too large for the free space on this Mac.** To back up a file,
  it has to be downloaded for a moment. If there is no room for that, it is left out and named, and
  everything else is backed up. With two backup places, each backup uses only half of the free space for
  this, so a file can be left out that would fit with one. With less than 3 GB of free space, none is downloaded. The exception is a folder whose list of contents is itself only in iCloud:
  its files are not known beforehand, so a very large one there, or less than 2 GB of free space, can stop
  the whole backup. Files downloaded from such a folder also stay on this Mac after the backup.
- **A file that was changed without a new time and moved to iCloud before the next backup.** A few
  programs keep the size and time of a file on purpose, as some encrypted containers can be set to do.
  Backfetch notices such a change as long as the file is on this Mac.

These places in the home folder are left out with either choice:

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

## New versions

Once a day, the app asks GitHub for the number of the latest version, so that the menu can say if there is a newer one.
It sends nothing about you or your Mac, but GitHub sees your IP address. [docs/PRIVACY.md](docs/PRIVACY.md) says what else
leaves your Mac, and what stays on it.

## Removing Backfetch

1. In the settings, click "Turn Backfetch Off…". This ends the hourly backups and the opening at login.
2. Quit Backfetch in its menu, and move the app to the Trash.
3. To remove the rest too, delete the folders `~/Library/Application Support/Backfetch` (settings) and
   `~/Library/Caches/Backfetch`, and the file `~/Library/Preferences/app.backfetch.Backfetch.plist` if it is there.
   In Finder, "Go to Folder…" in the menu "Go" opens such a path.
4. The recovery key stays in the login keychain. **Delete it only if you have the recovery sheet at hand:** without
   the key, nobody can open your backups any more. In the app Keychain Access, delete the entries named "Backfetch".

Your backups stay where they are. To delete them as well, delete the backup folder on the disk or server.

If you have deleted the app without turning it off, delete the files in `~/Library/LaunchAgents` whose names begin with
`app.backfetch.`, and log out and in again.

## Contributing

Bug reports and ideas are welcome. Code contributions are not accepted yet, see
[CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems privately, as described in
[SECURITY.md](SECURITY.md).

Built with the help of AI (Claude).

## Licence

Copyright © 2026 The Backfetch authors. Licensed under the GNU General Public License, version 3 or
(at your option) any later version. See [LICENSE](LICENSE). It comes without any warranty.

restic is a separate program under the BSD 2-clause licence. The licences of restic, of everything that it is built with,
and of the Swift packages and fonts in the app are in [packaging/licences](packaging/licences). The app shows them in its
settings, under "Credits and Licences".
