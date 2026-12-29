# Removing Backfetch

1. In the settings, click "Turn Backfetch Off…". This ends the hourly backups and the opening at login.
2. Quit Backfetch in its menu, and move the app to the Trash.
3. To remove the rest too, delete the folders `~/Library/Application Support/Backfetch` (settings) and
   `~/Library/Caches/Backfetch`, and the file `~/Library/Preferences/app.backfetch.Backfetch.plist` if it is there.
   In Finder, "Go to Folder…" in the menu "Go" opens such a path.
4. The recovery key stays in the login keychain. **Delete it only if you have the recovery sheet at hand:** without
   the key, nobody can open your backups any more. In the app Keychain Access, delete the entries named "Backfetch".

5. If you had a server or cloud storage, Backfetch could still log in there. On the server, remove the line that ends with
   `backfetch` from the file `authorized_keys`, or delete this key on the page of your provider. For cloud storage, delete
   the access keys that you made for Backfetch.

Your backups stay where they are. To delete them as well, delete the backup folder on the disk or server.

If you have deleted the app without turning it off, delete the files in `~/Library/LaunchAgents` whose names begin with
`app.backfetch.`, and log out and in again.

## If somebody else may have your recovery sheet

The sheet alone opens nothing: they also need the backup disk, or a login at your server or storage. If they could get
that, start again with a new key. Adding another backup location is not enough, because all of them have the same key.

From step 2 until the first new backup is complete, there are no new backups. So do this when you have time.

1. **Keep the old sheet.** Until the new backups are complete, it is the only way into the old ones.
2. In the settings, select each backup location and click −. The backups there stay.
3. Open the app Keychain Access and search for "Backfetch". Delete the entry with the account `recovery-key`. Backfetch
   only makes a new key if there is none.
4. In the menu of Backfetch, click "Add Backup Location…", choose a **new folder**, and print the new sheet. Its key must be
   a different one. The same disk is fine if there is room for both backups. Do this for each location.
5. Once each location has a complete backup, delete the old backup folders. Older versions of your files and deleted files
   are only in there, so first restore what you still need. Then destroy the old sheet.

If somebody has copied the old backups already, the old key still opens that copy. Nothing can change that afterwards. If
passwords were in it, change them.
