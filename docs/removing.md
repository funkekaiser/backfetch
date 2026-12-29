# Removing Backfetch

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
