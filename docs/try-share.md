# Trying a real server with a shared folder

About 15 minutes at the Mac, with a NAS or another computer that shares a folder. It shows what no test can: what macOS asks,
whether one answer counts for the app, the background job and restic, and how a real server behaves.

```sh
SIGN_ID=<name of a certificate> scripts/try-share.sh    # asks for the server and the login
scripts/try-share.sh clean                              # removes what is left, for example after a crash
```

It builds an app of its own, "Backfetch Share Test". Your Backfetch, its backups and its keys are not touched. Without
`SIGN_ID` it works too, but macOS then takes every build for another app.

1. Take a user of the server who may write in the shared folder.
2. Start it and type in the server, the shared folder, the user name and the password. The password is not shown. Type it
   carefully: macOS may send a wrong one several times, and some servers then lock the user out for a while.
3. **Stay there and click Allow when macOS asks something.** Each step waits up to 5 minutes for that. Note what was
   asked, in whose name, and whether it was in part 1 (the app) or part 2 (the background job).
4. If it says "Still working" at "Making a folder on the server", look for a question, also behind other windows. **Write
   down if there is none.** That wait has been seen before, and its cause is not known.
5. Read the report, `build/try-share-report.txt`. It has no names and no password.
6. Run it again. Questions that come a second time mean that an answer does not survive an update of the app.
7. If you like, run `tccutil reset All app.backfetch.test.share`, start it once more and click Don't Allow. The report should
   then say that macOS does not allow it.

**What it does:** it connects, makes one new folder "Backfetch Test …" on the server, saves about 20 MB of made-up files there,
reads the backup over a new connection, checks it, restores it and compares the files. First the app does all of that, then a
job of launchd. At the end it removes the folder on the server, if that has its own mark, and everything on this Mac. If a
connection did not end normally, one empty folder stays until the Mac is restarted, and it says so.

**What it does not show:**

- Whether the user name and the password are right, if it says that macOS already had a login. macOS uses such a login if
  the typed one is refused. To check them, disconnect the server in Finder, wait a few minutes and try again, or restart first.
- A server that is asleep, switched off or full, a changed password, and large backups.
