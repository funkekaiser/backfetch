<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.svg">
  <img src="docs/images/hero-light.svg" width="100%" alt="Mac backups that work with iCloud. A dog carries locked files from a Mac to a doghouse, which is the backup.">
</picture>

# Backfetch

A free, open-source Mac backup app, built on [restic](https://restic.net). It is meant to include the files that are only
in iCloud, and to tell you plainly whenever something could not be backed up.

> [!WARNING]
> **Not ready yet.** The app, its background job and a few Terminal commands exist, but were only tested with
> generated files. Don't trust it with your data.

[Website](https://backfetch.app) · [What it will back up](#what-it-will-back-up) ·
[Where to](#where-you-can-back-up-to) · [What it does not cover](#what-it-does-not-cover) · [Privacy](docs/PRIVACY.md) ·
[Documentation](#documentation)

<table>
  <tr>
    <td valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
        <img src="docs/images/menu-light.png" width="240" alt="The menu of Backfetch. It says that the last backup was complete, 2 hours ago. Below are Back Up Now, Browse Backups in Finder, Restore, Settings and Quit.">
      </picture>
    </td>
    <td valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/restore-dark.png">
        <img src="docs/images/restore-light.png" width="540" alt="The restore window. On the left is a list of backups with their dates, each complete or incomplete. On the right are the folders in the chosen backup, and a button to restore them into a new folder.">
      </picture>
    </td>
  </tr>
</table>

The menu and the window for restoring files, with made-up data.

## Why

macOS can move files to iCloud and leave only placeholders behind ("Optimize Mac Storage"). Backups can miss those files.
Backfetch is meant to download them for a moment, back them up, and then remove the local copy again.

restic does the hard part: it stores, encrypts and checks the backups. Many thanks to everybody who works on it.

## What it will back up

| | What is in it |
|---|---|
| **Files**<br>always | Your home folder with hidden files, but without `~/Library`. The exception is iCloud Drive and the iCloud folders of apps, which are in there and are included. |
| **App data**<br>off unless you turn it on | The rest of `~/Library`, with Mail, Messages, Safari, iPhone backups and the data of other apps. This needs Full Disk Access. You get the files back, but some apps may not be able to use them again. |

You can leave out files and folders, also before the first backup. Photos that are only in iCloud, other disks and folders
outside your home folder are not included.

## Looking into your backups

"Browse Backups in Finder" in the menu shows all backups of a location like a disk: a folder for each day, in it one for
each time, and in that your files. You can open them and copy them out, but not change them. If a backup is incomplete, the
name of its time says so, and a text file next to your folders says what is known to be missing. So far, this was only
tested with generated files, not with a real server, and not in every program.

"Restore…" puts files into a new folder for you. In Finder, "Show Earlier Versions in Backfetch" in the menu of a file or
folder shows it as it was in older backups.

## Where you can back up to

| | Status |
|---|---|
| **Disk** connected to the Mac | Works in tests with generated files |
| **Server** or NAS (SFTP) | Works in tests with a simulated server, not yet tried with a real one. [How to set it up](docs/nas-and-servers.md) |
| **Cloud storage** (S3-compatible) | Works in tests with simulated storage, not yet tried with a real provider |
| **Network share** (SMB) | Planned |

### More than one backup

A disk next to the Mac can be stolen or burn together with it. So you can have several backup locations, for example a
disk and a server. Each gets backups of its own, straight from the Mac, so damage in one cannot reach another. Backfetch
backs up to one after the other. During a long first backup, the others wait.

**Connect a disk at least once a week.** If a location has had no complete backup for longer than that, Backfetch
reminds you, and then once a week.

**On a phone's hotspot,** backups to servers and cloud storage wait for Wi-Fi. "Back Up Now" does not.

You can add and remove them in the settings, also the oldest and the last one. Each has a recovery sheet of its own, and all
have the same key. If you remove one, the backups there stay. When you restore, you choose from which one.

## What it does not cover

- **It is a backup, not an archive.** Most backups are removed over time. Backfetch keeps the last one of each of the last
  24 hours and 30 days that have one, and of every week. When space runs out, the oldest ones go first.
- **Photos that are only in iCloud,** if Photos is set to "Optimize Mac Storage".
- **Data of apps, unless you turn it on.** That includes iPhone backups, and mail and notes that are only on this Mac.
- **Other cloud services** such as Dropbox, Google Drive or OneDrive.
- **Files that are only in iCloud and too large for the free space on this Mac.** They are left out and named.
- **Most files that change while they are being read.** The copy can be a mixture of old and new, and Backfetch reports
  this only for disk images, encrypted containers and the disks of virtual machines.
- **Backups whose contents have gone bad.** Backfetch checks once a week that all parts of your backup are there, but does
  not re-read their contents.
- **Someone who takes over your Mac** may also be able to read the backups and to delete them.
- **Trash, caches, logs and temporary files,** and what Xcode and package managers can make or download again.

**[All limits in detail](docs/limits.md),** with every place that is left out.

## New versions

Once a day, the app asks GitHub for the number of the latest version, so that the menu can say if there is a newer one.
It sends nothing about you or your Mac, but GitHub sees your IP address. [docs/PRIVACY.md](docs/PRIVACY.md) says what else
leaves your Mac, and what stays on it.

## Documentation

| Document | What it is about |
|---|---|
| [Limits](docs/limits.md) | What Backfetch does not cover, in detail |
| [Your own server or NAS](docs/nas-and-servers.md) | How to set up a Synology or a Linux server for your backups, and why not a QNAP |
| [Privacy](docs/PRIVACY.md) | What leaves your Mac, and what stays on it |
| [Repairing](docs/repairing.md) | What to do if Backfetch says that your backups are damaged |
| [Removing](docs/removing.md) | How to remove Backfetch, what stays, and what to do if somebody else may have your recovery sheet |
| [Plan](docs/plan.md) | The design, what is built and what comes next |
| [Findings on iCloud](docs/icloud-findings.md) and [on restic](docs/restic-findings.md) | What was tested, and what was not |
| [Architecture](docs/architecture.md) | How the code is organised |
| [Release checklist](docs/release-checklist.md) | What is tried by hand before a release |

## If something goes wrong

"Show Log" at the end of the settings opens a small text file that says when backups, checks and clean-ups began and how
they ended. It contains no names of files or servers, so you can add lines from it to a bug report. Reports are public, and
the times show when your Mac was on, so the lines about the problem are enough. Backfetch never sends the log to anybody.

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
