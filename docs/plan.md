# Backfetch: design and plan

Backfetch is a free, open-source Mac backup app for ordinary people: choose a destination, grant access
once, print a recovery key, forget about it. It puts a simple app around restic, includes files that exist
only in iCloud, and always says what it missed.

**Why:** with "Optimize Mac Storage" on, macOS replaces local files with placeholders. Backups in the
background cannot read those by default and leave them out: about 16,000 files (55 GB) on one real Mac.

How the code does it is in [architecture.md](architecture.md), test results are in
[icloud-findings.md](icloud-findings.md) and [restic-findings.md](restic-findings.md), and gaps that users
should know about are in [limits.md](limits.md).

## What is built, and what comes next

It is proven that restic can back up iCloud-only files. What this document describes is built, unless it says otherwise.
The main parts were tested with [made-up files](try-out.md), also with the real launchd and Keychain, but not with clicks
in the real windows. Several destinations were only tested with stand-ins for these two. What nobody has tried by hand yet
is in [to-test.md](to-test.md). What comes next, in this order:

1. **Network shares (SMB) as a place for backups.** Before the beta. The connection is built and tested with a server on
   the same Mac, but nothing uses it yet, and setup refuses them. Next comes [a try with a real server](try-share.md),
   because only that shows what macOS asks.
2. **Originals of iCloud Photos,** also those that are not on this Mac. Before the beta.
3. **Trying everything with real files, permissions and notifications,** next to an existing backup.
4. **A first run of the release pipeline** with a developer account. Before the beta. The workflow exists, but
   signing and notarising have not been tried yet.
5. **Better protection from harmful programs on the same Mac,** see the known limits in [SECURITY.md](../SECURITY.md).
   Before the first release.
6. **Logins that can add backups but not delete them for good,** as protection from ransomware. After the beta, first for
   Backblaze B2, and only with what restic and the provider support themselves.

**Not planned:** usage data, several backup plans, pausing, other engines, other folders or disks as sources for one of the destinations, Windows, Linux, or the Mac App
Store, whose sandbox conflicts with backing up the whole home folder.

## Promises that protect data

- A backup is **complete**, **incomplete** (with the list of missed files) or **failed**, and never called
  better than it is. Complete means that restic finished every source and the snapshot could be read back.
  Only files that were deleted, moved or away for a moment meanwhile may be missing. They are mentioned if restic
  reports them, which it often does not. Excusing a reported one needs both: every
  error of restic about the file says that it does not exist, and it is still gone at the end.
- A backup only adds. **One function removes old backups,** right after a clean check. Any doubt means that
  nothing is removed.
- An incomplete backup never replaces a complete one. A backup without a label is never removed.
- **One repository, one Mac, one user account.** Otherwise two Macs with copied settings could replace each
  other's backups. So a new Mac starts a new repository.
- A restore goes into a new folder and never overwrites anything. If something is missing or damaged, the name of the
  folder says so. It does not begin if it would fill the disk of this Mac.
- Only files that were iCloud-only before the backup are evicted again (the local copy is removed), and only
  once restic has finished them and if they have not changed.
- restic gets keys only if it is signed with the same certificate as the running app. Builds without a certificate cannot
  check that.
- Passwords and keys are never in arguments, logs or settings. The exception is the SSH key: ssh needs a
  file, without a passphrase, because a background job cannot ask for one.

## Backups

**What:** *Files* are always backed up: the home folder without `~/Library`, but with iCloud Drive and the iCloud
folders of apps. *App data* adds the rest of `~/Library` and needs Full Disk Access. macOS shows alarming
warnings about that, so it is off at the start.

- Files cannot be turned off, because a backup without them would look complete and be nearly empty.
- App data is one choice and not one for each app. That would need a list of folders, and if Apple moved one, its data would
  be missing without a word.
- If the settings lack this choice, or have one that is not known, they count as damaged.
- Until photos that are only in iCloud can be backed up, there is no choice for them. The setup, its last page and "What is
  not backed up?" say that they are not included yet.

There is one list of folders to leave out, empty at the
start. Setup shows it before the first backup, and the settings have it later. Leaving out a folder does not remove it
from older backups, and the app says so.

**When:** launchd starts the job hourly, at login, when a disk is connected and for "Back up now". No backup
depends on the app being open. After each failure in a row, whatever the reason, the next automatic try waits twice
as long: 1, 2, then at most 4 hours. A backup that ends, complete or incomplete, sets that back, and "Back up now" never
waits.

**One after the other:** only one backup runs at a time on this Mac, whatever its destination. The others wait for their
turn, with their scan too, and start by themselves. The lock is held until the last iCloud copy of a backup is removed again
and its check and clean-up are done, and the system frees it if the program crashes. So two backups never download the
same files or take each other's space, and restic needs its memory only once.

- Whoever has gone longest without a backup goes first. What counts is the start of the last turn, whatever came of it, or a place
  that always fails would push in front of the others. It is saved before the backup begins, so that one that is cut off
  by a power cut again and again does not come first after every restart. So several very long backups cannot keep a short
  one waiting for a day: in a simulated year, it had a turn at least every 5 hours next to four of 70 minutes, and every 6
  next to two of 170, or every 8 if one of the backups always fails. If the turn were left to chance, it could be 25 to 45
  hours. "Back up now" does not jump the queue.
- A backup that hangs while it waits holds up each of the others for about a minute only. A wrong clock or a status that
  cannot be read never stops anybody.
- After a backup, its destination is not due for an hour, and longer after failures. If a backup was over within an hour,
  with its wait, the hour counts from when it asked, or one of ten minutes would run only every other hour. Otherwise it
  counts from its end.
- While a backup waits, that is shown, and it can be stopped. If a first backup has not had its turn for a week, that
  is a problem that the app names, like a complete one that is too old.
- The wait is not a part of the backup: its time counts from the turn, and a stop while it waits is no failed try. A disk
  that is not connected does not wait for a turn. If the last complete backup is too old, that is said also during a wait.
- A long first upload makes all others wait until it is done or stopped.

**Where:** a disk, a server (SFTP) or S3-compatible storage. Setup refuses a folder on the disk that holds
the home folder, also on another partition or in a disk image that is stored there, and one inside the home
folder. A disconnected disk means "waiting", not "failed", until the last backup is too old. If it is pulled out during a backup, that one has
failed.

**On a hotspot:** while this Mac is online only through a phone's hotspot, or whatever else macOS calls an expensive
connection, backups to servers and cloud storage wait, with their clean-up. A first backup could use up the data of a
whole month. Disks go on as usual, a cable counts before the hotspot, and restoring is never held up.

- The menu says "Waiting for Wi-Fi". Like a disk that is away, that is no problem until the last complete backup is over
  a week old, or there has been none a week after the location was added.
- Waiting solves nothing, and neither does a stop. If the last backup before it failed or was incomplete, that stays a problem on a hotspot: the user
  may have to do something, such as enter new access keys. Without its disk, connecting that comes first, so the menu only
  mentions it. Neither makes a known problem news again.
- If the connection becomes a hotspot during a backup, that stops and has not failed. If it is noticed only by a broken
  connection, that is no failure either, unless the reason is certainly another one.
- A clean-up that a hotspot cuts off stays due, and nobody has to know, unless its check had already missed a file. If none
  could end for two weeks after its time, the user is told, because damage would go unnoticed.
- "Back Up Now" does not care about it, and there is no setting. If macOS does not say what the connection is, the backup is
  made.
- The job looks again every hour, and needs no turn for that. So a server that waits holds up nobody.
- Low Data Mode changes nothing. It can be on for the Wi-Fi at home, so it would need other words and an own way out.

**When something is in the way:**

- If nobody answers when macOS asks about a folder, the backup has failed after 60 seconds. A refused folder
  makes it incomplete. Both name the folder.
- If nothing moves for an hour, the backup is stopped and has failed.
- 2 GB stay free on this Mac: a backup that downloads anything stops there. With less than 3 GB, none is
  downloaded in the first place, so that small changes do not stop the backup of everything else. iCloud-only files that do not fit are left out and named, so that they do not
  stop the backup of all others.
- A disk image, container or virtual machine whose date is newer than the start of the backup, right after
  it was read, is named as in use. Its copy is kept, and the backup is incomplete.

**Changes that keep size and time:** with iCloud-only files, restic must ignore the ctime, or it would
download everything again. It then misses such changes, also in later backups. So the scan looks for them,
and restic gets a copy of the last snapshot without these files as its parent, which makes it read them in
full. This copy is not a backup. It is dated 2000-01-01, so that it is never "latest", and removed right
after use.

## Removing old backups

Every finished snapshot gets the label `complete` or `incomplete`. It has none if Backfetch crashed before.

The clean-up runs once a week, and at once if the backup disk is full or the size limit is exceeded. 2% of the
backup disk stay free, but no more than 20 GB, because restic needs space to clean up. Whether it is full is
measured. Above that margin, only restic's own words count.

If other files fill the disk to the last byte, restic cannot write the lock that the check needs, so nothing can be
removed. Backfetch then asks the user to move other files away, and tries again with every backup, because that fails
within a second.

If a backup fails because restic calls stored data damaged, the check runs at once too, but at most once a day, and
nothing is removed after it. Otherwise damage that stops every backup would never be confirmed.

1. **Check.** If it is not clean, remove nothing.
2. If a backup has a later date than this one, the clock is or was wrong: remove nothing.
3. **Thin out,** separately for each label: 24 hourly and 30 daily backups, then weekly ones. Free the space
   with `prune`, in steps of at most half the free space.
4. If there is enough space now, stop here.
5. **Remove the oldest** that are needed, in one step, but only if there has ever been a complete backup.
   Never those of the newest 30 days that have a backup, the newest complete one, or any without a label. If
   even all the others are too few, remove none and say that the disk is too small. That can also turn out
   only after a few were removed, because the target grows.
6. **Measure.** If the space did not appear, say so, and remove nothing more for space until the next weekly
   turn.

After any other problem, the clean-up is tried again a day later, also if it was stopped or if something else
used the backup, such as a restore. If the size limit was raised since then, the next backup tries it. The
status names the problem and the time of the next try. Too little space is no longer a problem as soon as a
backup fits again. If the user or a shutdown has stopped it once, nothing is
wrong, so that is no notification. If it happens again, it is one, because otherwise nobody would hear of a
check that never ends. After a sign of damage, a stopped check is tried again with the next backup.
If a check had already missed a file when it was stopped, by whomever, that is said at once, but not yet called damage.

**Meanwhile, what failed backups leave on a full disk is freed after each of them,** with `prune` alone and only if no
damage is known. No backup is removed, and restic removes nothing if it misses anything that a backup needs.
Otherwise these leftovers could fill the disk and block all backups until the next clean-up, although the files
would fit again.

- **How much is enough:** nobody knows what the stopped backup still needed. The target is twice what it had
  written, at least the margin once more. So it grows with each try.
- **How much a removal frees:** the data of all backups minus the data of those that would stay. Their own
  sizes say nothing, because backups share data ([tested](restic-findings.md#space)).
- **Servers and cloud storage** seldom get full, so they have a size limit: what must be freed is the size
  of the backups minus the limit, and 2% more, so that this is not needed every hour. Setup suggests twice
  the size of the files, and the settings can change it. The limit belongs to the destination, and a disk
  has none. A limit below the size of the files is allowed, with a warning. If none is set, the
  settings say so.

**The check** is a plain `restic check`, the same for disks, servers and cloud storage. It finds missing files,
but does not read contents again. Reading everything takes hours on a disk, and time and often money on a
server. The check is needed: with one stored file missing, a backup still
[reported success](restic-findings.md#damage). Until a later check is clean, no backup counts as complete. A
check that could not finish, for example without a connection, is no damage, but nothing is removed either. In
both cases the app says so every day until a check is clean.

**Repairing:** `restic repair` keeps the labels, also of a backup in which it has emptied a file, and that
one could then replace an intact one. So the labels go first, and nothing from before the repair is ever
removed. Between repairing the index and the snapshots comes one more backup, because restic then stores again what
is still on the Mac. [repairing.md](repairing.md) is the guide for users. The app links to it, and a test runs its
commands.

**Turning off:** the settings can turn Backfetch off, and on again with one click. That stops a running backup and
removes the hourly job and the opening at login. Backups, settings and keys stay. It is by choice, so it is no alarm,
but the menu and the dog show it. The choice is in the settings, so no repair or restart undoes it. While it is
off, no destination can be added.

## The app

**One program, `Backfetch.app`,** is the menu bar app, the job and the Terminal command, because macOS ties
the key and the folder permissions to a program
([tested](restic-findings.md#macos-permissions-and-keychain)). It opens at login, which one switch in the
settings controls.

- **Setup:** destination, files and what to leave out, permissions, size limit or a look at the size of the disk, printed recovery sheet, first backup. That starts only after
  the user has typed three random groups of the key from the sheet. The window shows the other groups, so that it is
  clear which ones are missing. The first complete backup finishes the setup. When all folders can be opened, setup
  goes on by itself.
- **A disk that looks too small** is only found out after the permissions, because sizes cannot be measured before.
  Setup compares the files, those only in iCloud with their full size, with the free space, minus what has to stay free.
  If they fit, it goes on without a question. If they do not, it names both sizes and the five largest folders, and one
  click leaves each out or takes it back. It is a warning and no block: compression and duplicates can make the files
  fit. If something could not be measured, or the user cancels, setup says so, never that everything fits, and can go
  on. For a further destination, more can be left out too. That counts for all of them, and only once the new one is in
  the list. Whoever goes back and chooses another place begins again with what the settings leave out: the new place may
  have room for everything, and no other page would show what is missing.
- **The recovery sheet** holds what a restore without this Mac needs, except the login at the storage
  provider. Showing the key again needs Touch ID or the Mac password, and so does `backfetch restore` in Terminal, which
  therefore probably does not work over SSH. The settings
  first try whether it opens the backups, and refuse to show a wrong one. There is no "change key" button: the
  data stays encrypted with the same inner key, so if somebody else may have the sheet, only new backups with a new key
  help. A further destination gets the key that is there. [removing.md](removing.md) has the steps.
- **Once a year** after setup, or after the sheet was last confirmed or shown, the menu and one silent
  notification ask whether it is still there. "I Have It" or showing it ends that. With several destinations,
  only "I Have Them" does, because the question is about all sheets. It waits while there is a problem. A date from a wrong clock can make it come late or once too early, but not again and again.
- **One status text** names every problem, the most important one first. A notification comes when a problem
  starts or changes its kind, then once a day. Also a problem: the last complete backup is over a week old. If
  that is the only one, the reminder comes once a week.
- **The menu bar icon is a dog:** asleep, running, or asking for attention.
- **A newer version:** the app, never the job, asks GitHub at most once a day for the latest release. If its number is
  higher, the menu has one quiet line, "New version available", with a link to it. Any failure is silent. Nothing is
  installed by itself.
- **The log:** "Show Log" at the end of the settings opens a text file that helps to say what happened. It has a line for
  the beginning and the end of each backup, check and clean-up, for problems, for turning Backfetch off or on again, and for each start of the app, with
  the versions of Backfetch and macOS. A beginning without an end means that it was cut off, for example by a power cut.
  Backfetch never sends the log to anybody.
  - It has no names of files, folders, servers or users, and no words of restic or macOS. Of an unknown error, only
    the name of its type or its number gets in. If there are only words, it says that the window has them. A location is
    called, for example, "Disk 3F2A", because its name can be that of a server. Its details in the settings say which
    name that is.
  - It has at most 500 KB: if a line does not fit, the older half goes.
  - A log that cannot be written never disturbs a backup.
- **Credits:** the end of the settings leads to everything the app is made with, restic first, with all licences, and to
  [the privacy notice](PRIVACY.md). The build stops if something in the app has no licence.
- **All versions of a file:** the restore window lists the different ones, each once, and restores one of them
  into a new folder. It does not follow a file that was renamed or moved.
- **In Finder:** "Show Earlier Versions in Backfetch" in the menu of a file or folder opens the restore window. A file
  shows all its versions. A folder opens in the newest backup, and choosing an older one shows the same folder as it was
  then, with what was deleted since. Of several selected items, only the first counts. If something is not there, the
  window says which destination was searched, and why if that is known. With several, the user first
  chooses where to look, and can go back and choose another one. It never chooses or switches by itself. If the restore
  window has something that cannot simply be
  opened again (a restore that is running or did not get everything, or backups opened with a typed recovery key), that
  window comes to the front instead and stays as it is. For a folder, it only says that the chosen backup does not
  have it: to search all of them for a folder is not built.
- **All backups in Finder:** "Browse Backups in Finder" is the main way to look into backups. It shows a read-only volume,
  "Backups on T7", with always the same levels: a folder for each day, in it one for each time, in that "Home Folder" and
  "iCloud Drive", and in those the files. Later there can be more next to them with backups of their own, such as an
  archive. A time then shows the newest backup of each up to that time.
  - **Names of backed-up files and folders are never changed,** nor those of "Home Folder" and the others next to it. Only
    the folder of a time can say more, for example "13.00 (incomplete)".
  - If something in a time is incomplete, missing or older than that time, the text file "About this backup" next to the
    folders says so. It names what is missing as far as Backfetch still knows it, and never guesses. If there is nothing to
    say, there is no such file. Nothing is ever added to the backed-up folders.
  - If a check has found damaged data, the last backup has such a text file too, although it is not called incomplete. For
    older ones it would be a guess. Whoever browses is told as well, with the link to the repair guide, also if some
    backups cannot be read at all. One that becomes unreadable while the volume is open stays in it and gives errors: it
    must not disappear without a word.
  - An open volume goes on if macOS connects the disk at another place, or if the user enters a new login or key.
  - With one destination it opens at once. With several, the user chooses, as for restoring. If it is open already, it
    only comes to the front. It also works during a backup and while Backfetch is turned off.
  - New backups appear by themselves within about 6 minutes.
  - It goes when the user ejects it, removes the destination or quits the app. If a program still has something open,
    nothing is forced: after about 5 seconds, or 30 if macOS does not answer, the app says so and names the program if it knows it, and the destination is
    not removed. "Cancel" works meanwhile. For quitting there is also "Quit Anyway". A destination that is being removed
    cannot be opened. At logout it always goes, because the other programs end too.
- **On a new Mac:** choose the place, type the recovery key, restore into a new folder. This never writes
  backups to the old repository and never removes locks of another Mac. Any one recovery sheet is enough. Afterwards
  the window says that nothing is backed up yet, and that each destination has to be added again.

**The list of destinations,** called "Backup locations" in the app, is in the settings and has any number of them, with + and −. All are equal: each can be removed, also
the oldest and the last one. A second one protects against losing the Mac and the disk next to it together. Each is a
repository of its own, backed up from the Mac and not copied, so that damage in one cannot reach another. The app never
hides an outdated one behind a complete one.

- **Each has its own** name, place, size limit, login, recovery sheet, hourly job, status and clean-up. So a server that
  hangs, a full disk or a damaged status never makes a backup to another one fail.
- **All share** what is backed up, opening at login, turning off, and one recovery key with one entry in the Keychain. While
  any destination is in the list, no new key is made: if the saved one is lost, it has to be typed in again first.
- **"Edit Login…" is only for getting to the same backups again,** when a server has another address, port, user or key, or cloud
  storage has other access keys. The new login is tried first, and only saved if it opens the same repository and may
  write there. Until then, and if anything goes wrong, the old one counts. The user has to confirm another host key. A backup
  starts afterwards, unless Backfetch is turned off. After a change of the server, that backup is also checked, because a copy
  on a new server can be incomplete. If the printed recovery sheet now names the wrong server, the app says so. The folder and the bucket cannot be changed.
- **There is no change to another place.** Add the new one, wait for its first backup, and remove the old one. So there is never a time
  without backups. After removing one, its backups and the recovery key stay. The app asks first and says so. Without any
  destination, the menu says that nothing is backed up. One cannot be removed while files are being restored from it.
- **Restoring** begins with the question from which destination, with the date of the last complete backup of each. The same
  window opens other backups with a recovery sheet, for example those of a destination that was removed. That also works
  while Backfetch is turned off.
- **A restore goes on when its window is closed.** Its end is then notified once, and "Restore…" in the menu says how it
  went until the window was opened. The question before quitting mentions a result that nobody has seen, and its location
  cannot be removed until then, because the list of missing files is not saved anywhere.
- Setup refuses the repository and the disk of any destination in the list. The same server or provider is allowed,
  because nobody can tell what is behind it. The disk of another one is only recognised while that is mounted.
- **Settings that cannot be read, or are gone while there is still a status,** are a problem that the app names. They never
  look like "not set up", and no job is removed for them. Setup again is the way out, or bringing the file back. The old
  backups can be opened with the recovery key. The message and the last page of the new setup say that all other
  locations have to be added again.
- With one, the menu is about that one. With several, it has one summary and one "Back Up Now" for all. Below that is a
  short row for each, with its state, its problem and "Stop". It says "Backed up" only if that is true for all, and
  otherwise names the one that is meant. The dog shows the worst of them.
- A new problem is said at once, with the name of its destination. The daily reminder is one for all.
- The limit of a week without a complete backup is the same for all, so a disk kept elsewhere has to come home
  that often. If nothing else is wrong there, the reminder comes once a week and not every day: a disk or a server that is
  away for some days is normal, and a warning that comes too often is no longer read.

## Known gaps

Besides those in [limits.md](limits.md):

- If macOS itself hangs while it reads from a disk, even killing the backup may not end it. It then keeps its turn, and no
  other backup runs until it is stopped, the disk is pulled out or the Mac restarts. The menu shows which one is running, and the
  others warn once their last complete backup is a week old.
- Only the backups of one user account take turns. Those of another account on the same Mac can run at the same time.
- While the files do not fit on the backup disk, each try, up to 6 a day, writes until the disk is full, and also
  downloads iCloud-only files again.
- Once a problem is solved, such as a disk that was pulled out or a missing connection, the next automatic try can
  still be 4 hours away, or almost 5 after a try that did not begin with the hourly start. "Back up now" does not wait.
- If the connection breaks some seconds before the hotspot takes over, that backup counts as failed.
- A backup that ends while a restore from the same place is running gets no label, so it is kept for good.
- The size limit counts the data of the backups. What failed ones leave on a server is not in it until the next
  clean-up.
- If restic has to be killed, because it has not ended 45 seconds after a stop, the few data files that it was just
  writing stay in the repository, unfinished. On a slow connection it can need 12 to 30 seconds. They harm no
  backup, but [restic never removes them](restic-findings.md#running-restic).
- What disappears without a message counts as deleted, such as a disk mounted inside the home folder. The
  backup is called complete and can replace fuller ones of the same hour, day or week.
- If the clock was wrong, a later change that keeps the size and time of a file can be missed, and once the
  date of a backup from the future has come, new backups can have the old content of such a file again.
  Backups from that time are thinned out by their wrong dates. One from the future stops all removal until its date has come, or `restic forget
  <ID>` removes it.
- A connection that breaks during the check and is back right after it can look like damage, until the check
  on the next day.
- The size of the files, for the suggested limit and for the look at the size of the disk, does not include folders whose list of contents is only in iCloud,
  nor those that cannot be opened. For a disk, setup names them.
- If settings and key were lost and a new setup was then begun but not finished, the settings can show the new key for the
  old backups while their server cannot be reached. Otherwise nobody could see the right key without a connection.
- If the app is killed while a changed login is saved, the old or the new access keys can stay in the Keychain unused, until the
  next change or until the destination is removed.
- "Back Up Now" has no effect if it is clicked while a changed login is being tried, which can take a minute with a slow
  server. The app then says that the backup has not started, and the next hourly one makes up for it.
- If the app is killed in the moment between saving the login of a new server and adding it to the list, that login stays in
  the Keychain, and nothing uses it.

## Tests and releases

`make gate` runs all tests, with real restic backups to a disk, SFTP and S3. `make stress` plays many months
with crashes, wrong clocks and damage, and checks that only allowed backups were removed. GitHub runs it once a
week. The Keychain, permissions and real iCloud files are tried by hand.

**A release** starts with a version tag, the only place for the version. GitHub Actions runs the gate, builds the
app for Apple and Intel processors, signs it, has Apple check it and makes a draft. The maintainer goes through the
[checklist](release-checklist.md), with a backup and a restore, and only then publishes. The signing key is
available only to the job that signs, which compiles nothing. This needs a paid developer account: without one,
every update would lock the app out of the Keychain, so the workflow then stops without a draft.

**Before relying on Backfetch,** run it next to an existing backup until several real restores have worked.
