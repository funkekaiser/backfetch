# Trying out Backfetch with made-up files

About 25 minutes and the wait for the full hour, before each release. It runs a development build with the real Keychain and the real launchd, so
backups also start every hour and when the disk is connected. The files, the backup disks and the recovery key are
made up. Your own files cannot get into the backup, and a Backfetch that you use yourself is not touched: the
try-out has other names for its jobs and its keys.

```sh
scripts/try-out.sh start    # makes everything in build/try-out and opens the app
scripts/try-out.sh clean    # removes everything, also after a failure
```

Open the app only with `start`. The backup disks are only in memory, 800 MB in all, so they are gone after a restart: then
run `clean` and begin again. If macOS asks for a permission, note what it asked.

1. **Set up.** Choose "Backfetch Test Disk" from the sidebar. First try the made-up home folder: it is refused. On the
   second page, leave out `Downloads` with +, and take it off the list again with −. The disk is large enough, because the
   big film is nearly empty, so setup does not ask about its size. Type
   one of the three groups wrong once: that is refused too.
2. **Stop.** The first backup takes about a minute. Click the dog and then "Stop". It ends within seconds, and the
   dog does not ask for attention.
3. **Back up now.** It counts to about 129 GB, because one film only pretends to be big, and ends with "Backed up".
   Once more: only a few seconds.
4. **Restore.** Delete `Desktop/Shopping list.txt` in the made-up home folder and restore it into the made-up
   `Desktop`. Do not restore `Movies` or the whole home folder: the film would then really take 129 GB.
5. **Browse in Finder.** Click "Browse Backups in Finder". A window of Finder shows "Backups on Backfetch Test Disk", with
   a folder for today and in it one for each time. Under "Home Folder", open the shopping list and copy it out. The stopped
   backup, if it is there, has "(incomplete)" in its name and a text file "About this backup". Leave the list open in
   TextEdit or Preview and quit Backfetch: it names the program, if that still uses the file. Close it, quit, and the volume
   is gone. Run `start` again.
6. **Pull the disk.** Eject it in Finder and click "Back Up Now": it waits for the disk. `start` connects the disk
   again, and the next backup works. Then touch the film (`touch "build/try-out/home/Movies/Long film.dat"`), back up,
   and eject the disk with "Force Eject" meanwhile: the backup has failed because the disk was disconnected, and the next one
   works.
7. **Wait for the full hour.** If the last backup is at least 55 minutes old, there is a new one.
8. **A second location.** In the settings, click + below "Backup locations". "Backfetch Test Disk" is refused, "Backfetch
   Second Disk" works. The recovery key is the same. The menu has a row for each. Click "Back Up Now": one runs, and the
   other says that it waits for its turn. Eject one disk and back up again: that one waits for its disk, and the other goes
   on. Click "Restore…", choose the second one, and restore the shopping list. "Browse Backups in Finder…" asks for the
   location too. Then select the first in the settings and click −: it is gone from the menu, its folder on the disk is
   still there, and the second one still gets backups.
9. **As on a new Mac.** Write down the recovery key and copy the folder `Backfetch` from the backup disk to another
   place. Run `clean`, then `start`, and choose in setup to restore from an existing backup: the copy. Delete the copy
   afterwards, and run `clean`.

**What this does not show:** real iCloud files, the questions of macOS about your folders, Full Disk Access, Touch ID,
notifications, opening at login, servers and cloud storage, a disk that is too small, and how long real backups take.
