# Repairing damaged backups

This guide is for you if Backfetch says: "The last check found damage in your stored backups, so some files may not
be restorable from them."

It means that a part of the stored data is gone or unreadable, for example because a disk is failing or files
were deleted in the backup folder. The files on your Mac are not affected. Until this is solved, Backfetch goes
on making backups if it still can, but calls none of them complete and removes no old ones.

## What can be saved, and what not

- **Files that are still unchanged on your Mac** can be saved again. The old backups that share them are then whole
  again too.
- **Older versions and deleted files** whose data is gone are lost. No program can bring them back.
- **The repair cuts the missing part out of a file.** What stays is a shorter or empty file with the old name. A later
  restore does not warn you about it. So keep the list from step 6.
- **A whole folder, or a whole backup,** disappears if its list of contents is gone and cannot be saved again.

## 1. Restore what you need now

If you need something from an old backup, restore it first, with "Restore…" in the menu of Backfetch. Before the
repair, Backfetch still names each file that it cannot restore.

## 2. Start a new backup somewhere else, if you can

A disk that has lost data once can do it again. In the settings of Backfetch, add another
disk or server to the list of backup locations. Once its first backup is complete, you can remove the damaged one from
the list. The old backups there stay as they are.

You can stop here and keep the old backups only for restoring. The steps below are for going on with the damaged
ones. If there is room, first copy the whole backup folder, because a repair cannot be undone.

## 3. Turn Backfetch off, and look

In the settings, click "Turn Backfetch Off…". Then nothing else changes the backups meanwhile.

Connect the backup disk and open Terminal. This makes restic available, the program that Backfetch uses for the backups:

```sh
export PATH="/Applications/Backfetch.app/Contents/Helpers:$PATH"
```

Now type the lines that begin with `export` from "How to restore without Backfetch" on your recovery sheet, without the
one for `FOLDER`. For a server or cloud storage, you need your own login there, as the sheet says. After the next line,
type the recovery key, which stays invisible:

```sh
read -rs RESTIC_PASSWORD && export RESTIC_PASSWORD
```

Look for the damage. This changes nothing:

```sh
restic check
```

If it finds errors on a server or in cloud storage, enter it once more, because a broken connection can look like
damage. Then go by the last result:

- **"no errors were found":** nothing is damaged now. Perhaps the connection was the problem. Go to step 7.
- **A line with `restic repair snapshots --forget` and a long ID:** the entry of one backup is unreadable, and this backup
  is lost. Enter exactly this line, *with* the ID, to remove the entry. Otherwise the next steps do not work.
- **A line with `restic repair packs`:** if it says "does not exist" above, there is nothing to save, so skip it. For any
  other reason, enter it. It saves the parts that are still good, and leaves a copy of the damaged file in the
  current folder.
- **"config or key … is damaged" for every command:** a file without which restic cannot read anything is damaged. The steps
  below do not help then. Leave the backup folder as it is and start new backups somewhere else, as in step 2.
- **"repository is already locked":** if Backfetch is off and no restore is running, enter `restic unlock` and try again.

Don't enter the line `restic repair snapshots --forget` *without* an ID yet.

## 4. Remove the labels, and repair the index

```sh
restic tag --tag backfetch --remove complete,incomplete
restic repair index
```

The first line makes sure that Backfetch never removes a backup from before the repair, or replaces an intact one with a
repaired one. The second makes the list of the stored data right again.

If the first line reports an error, stop here and don't go on with the repair.

## 5. Save again what is still on your Mac

This needs some free space on the backup disk. If it is full, the cause can be backups that failed because of that: while there is
damage, nobody can remove what they have left there. So first move other files off the disk. If there are none, it is
best to stop here and use a new location, as in step 2.

Otherwise go on with step 6. Backfetch can make room again once a check has found no damage, but then also files that are still
on your Mac are cut out of the old backups. The new backups have them.

Turn Backfetch on, wait until the backup is finished, and turn it off again. It notices which files are missing from the
backups and stores them again. It can call this backup incomplete and name these files, and it still says that the
backups are damaged. Both are normal here.

Then look again:

```sh
restic check
```

If no errors were found, everything is back. Go to step 7.

## 6. Cut out what is lost

```sh
restic tag --tag backfetch --remove complete,incomplete
restic repair snapshots --forget | tee "$HOME/Desktop/Repaired backups.txt"
restic check
```

The file "Repaired backups.txt" on your desktop now lists each backup and what is missing from it. "removed missing
content" means that this file is shorter or empty in this backup. Keep the list, but not only in the backup.

The last line should say that no errors were found. If not, don't rely on these backups: start new ones in another place,
as in step 2.

## 7. Turn Backfetch on, and check

Close Terminal and turn Backfetch on. It checks the backups again within about a day. Once it has found no damage, the
message is gone.

Then restore a few files from the newest backup and open them.

Backfetch never removes the backups from before the repair, not even if space runs out. If you no longer need one, turn
Backfetch off, enter the lines from step 3 again and remove it with its ID from the list:

```sh
restic snapshots
restic forget --prune ID
```
