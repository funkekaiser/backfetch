# Architecture

How the code is organised and why. What to build, in which order, and the rules that protect data are in
[plan.md](plan.md).

## Modules

```
                  Backfetch.app                         thin: windows, text, arguments,
                         │                              start of the job
                  BackfetchEngine                       touches the Mac: processes, files,
                         │                              Keychain, volumes, iCloud
                  BackfetchCore                         pure: types, parsing, decisions
```

Arrows point down only. SwiftPM enforces this, because each target lists what it may import.

| Target | Contains | Must not |
|---|---|---|
| `BackfetchCore` | config and status types, the `Backend` protocol, the `Situation` and its words, what is backed up, restic output parsing, backup result, "is a backup due", which disk is full and how much has to be freed, which iCloud-only files fit on this Mac, which files may have changed unnoticed or while they were read, labels and what is kept, choosing the parent snapshot, building repository URLs | start processes, read the disk or the clock |
| `BackfetchEngine` | running restic, scanning for iCloud-only files and evicting them, Keychain, finding volumes, SSH keys, config and status files, setup, launchd, one backup from start to end, looking into backups | print, or know about a user interface |
| `Backfetch` | the app: `Window/`, `Job/` and `Terminal/`, one folder for each way to start it. | contain backup logic |
| `TryShare` | a small program for [trying a real server](try-share.md) with shared folders. In no release | be used by the others |
| `BackfetchTestSupport` | what the tests of the engine and of the app share, in `Tests/` | be used by anything but tests |

To evict a file means to remove its local copy. The file itself stays in iCloud.

**Why two libraries:** the rules that protect data sit in Core, where every case can be tested in
milliseconds without a disk, network or iCloud. Anything Core needs from outside (time, free
space, restic's output) is passed in as a value.

## Messages

A message is an `Explanation`: words for the user, and details with what restic or macOS said. Errors of our own have
both as a `DetailedError`, and everything else gets words that say that the cause is unknown. `KnownCause` holds the
few causes that restic, ssh or a storage provider name without doubt.

The first paragraph of the words, up to the first empty line, is the `brief`: about three sentences with all that is
important. The menu and notifications say only that, and `Status.brief` puts it together with the state. If something is
left out, the menu shows "Show Details…" for the window with the rest, or "Show Details" below the message. Other
windows show all words, and the details after a click. "Copy Message", Terminal and "About this backup" always contain
both, and so does the status file.

## One program

`Backfetch.app` is one program that starts in three ways: normally as the menu bar app, with `run` and the ID
of a destination as the background job, and with `cli` from Terminal, through a small script named `backfetch`. Only `Program.swift` tells
them apart.

**Only the job makes backups, and only launchd starts it,** also for "Back up now". "Stop" is a signal that
launchd passes on. A test fails if anything else in the code starts one.

The job starts every hour, at login and when a disk is connected. It backs up if there is a request or if
`Schedule` says that it is time, and otherwise ends at once. It is also time if the last try was waiting for its disk,
so connecting it is enough, or for Wi-Fi. Without a known ID, `run` ends with an error and never opens a window. After failures it is time after 1, 2, then every 4 hours, counted from the start of the
last try. If that ended less than 5 minutes ago, it is not time yet, so that others get their turn. On mains power it keeps the Mac awake meanwhile. After a stop it ends within 60 seconds, whatever hangs.

**The job, the app and Terminal send each other nothing.** The job writes its state to small files, and the
app and Terminal read them: the lasting status, and the progress about once a second. Only a
request for a backup goes to the job, as a file that it deletes when it starts. Whether a
backup is running or waiting for its turn is decided by the lock of its destination alone, which readers ask about but never take.

| Part | Task |
|---|---|
| `Backend`, `DestinationBackend` | the two protocols in Core. The first has what exists once: settings, turning off, adding and removing destinations. The second has what each destination has: state, back up now, stop, its backups, recovery sheet. `LiveBackend` and `LiveDestination` do it. `DemoBackend` has made-up data and exists only in development builds |
| `Situation` | the state as one plain value. One function in Core turns it into words and the picture of the dog, for app and Terminal alike |
| `LaunchJobs` | installs, starts, stops and repairs the jobs. The only place that calls `launchctl`. While a backup runs, it repairs nothing, and the next try follows an hour later. It also writes or removes the file that opens the app at login, as the switch in the settings says. The job does not depend on that |

**The log** is one text file, `log.txt` in our folder, to which the job, the app and Terminal add lines with `LogFile`. Each
line is a `LogEvent` from Core, which has no case with free text, so nobody can put a name into it by accident: errors and
the words of restic only choose a `LogProblem`. Of an unknown error, only the name of its type or its number gets in. A
writer locks the file for one line. If it does not get the lock within about a second, or the line cannot be written, the line is
lost.

In the app, one observed object holds the `Situation` and the windows follow it. It reads the state every 2
seconds while a backup runs or the menu is open, otherwise every 10. When it opens and then once an hour, the app
repairs the job. If that fails, for example because the app was moved while it was open, the menu and a notification
say so until it is solved. They do the same if a new attempt is more than 2 hours late, counting only
time in which the Mac was awake: if this Mac has no free space, the job cannot even save that it has failed.

**Turned off,** `isTurnedOff` in the settings comes first and the job is removed after it. So whatever fails in between,
no new backup starts, and the same hourly repair removes what is left.

**The list of destinations** is in the one file with the settings, `config.json`, and that file alone decides which there are.
Each has an ID that is made up once. Named after it are its job (`app.backfetch.job.<ID>`), its login in the Keychain, and
its folder `destinations/<ID>` with the status, the progress, a request, the lock and the host key of its server. The
recovery key and the SSH key exist once. In Terminal, `status`, `backup` and `stop` are about all destinations. `snapshots`
and `restore` need `--from <name>` if there are several, and otherwise name them and stop. `restore` asks for Touch ID or
the Mac's password once the backup is chosen and before it writes anything, because every program can start it. Over SSH,
macOS probably cannot ask. The recovery sheet says how to restore with restic there.

**Adding and removing** has one step that decides, which is saving the settings:

- Added: first its login is saved, then the settings with the new entry, and after that its job is installed. Cut short after
  the settings, the hourly repair installs the job.
- Removed: first its job goes, then its entry under the lock of the destination, and after that its login and its folder. Cut
  short before the settings, it is still in the list and the repair turns the job on again. Cut short after them, the
  repair removes what is left.

So a folder without settings means that the settings were lost (`DamagedSettings`). The repair removes jobs that belong to
nothing in the list. If the list cannot be read, it removes none. It works for each destination separately, so that a
problem with one does not keep the others from it.

**Two locks,** both of the system, so a crash frees them. `backup.lock` in the folder of a destination says that its job is
there. `turn.lock` in our folder lets one backup at a time work. The job takes the first, gives up at once if its disk is not
connected, and then waits for the second one. It tries twice a second, because waiting inside the system could not be stopped.

**Who is next:** a job that has got `turn.lock` knows that nobody else is running, so every other destination whose `backup.lock`
is held is waiting too. If one of them comes before it in `PlaceInLine`, by the start of the last turn in its status, the job lets
go of the turn and goes on waiting (`WaitingLine`). That start is saved at the beginning of the turn, in case the Mac loses power. The jobs need no messages or files for that. The first in line never gives way,
and nobody gives way to the same one more than 120 times in one wait, about a minute, in case that one hangs.

**The models of the windows:** there is one `AppModel` for what exists once: the settings, the list, turning off, the summary for the
menu and the dog, notifications, and the yearly question. It holds a `DestinationModel` for each entry in the list, with
the state, the problem and the buttons of that one. A model stays the same object as long as its entry is in the list, so what the
user has just asked for is not forgotten. If the settings cannot be read for a moment, the list on the screen stays. `RestoreChoice` belongs to the restore window: nothing is
chosen in it until there is only one destination or the user has clicked on one. `NoticeSchedule` gets the problems of
all destinations at once and returns at most one notification.

If the menu would be higher than the screen, the part about the destinations scrolls, and the rows below it stay.

**The bundle:** `make app` builds `build/Backfetch.app` with restic in `Contents/Helpers` and the `backfetch` script
in `Contents/Resources`, signed with the hardened runtime. It has no Dock icon (`LSUIElement`), and `packaging/`
contains the texts for the questions of macOS, the entitlement for the photo library and all licences. `make licences`
collects those of restic, of Go and the libraries in it, and of the Swift packages; the licence of a font is put there
together with the font. The app shows the list that it writes, `credits.json`. `make app` fails, without needing the
network, if a program, Swift package or font has no licence or the list is out of date, or if restic is not signed in the
way that the app expects. Tests run the real program in a temporary folder,
with a script in place of `launchctl` and a password that everybody knows. Only debug builds contain the code
for that, and `make app` fails if it finds it. Debug builds refuse to start without such a folder, except for the
made-up data of `--demo`, so none can touch the real settings. They also refuse a folder whose `home` is a link, or is
or contains the real home folder.

`scripts/try-out.sh` runs a debug build in such a folder with the real Keychain and launchd, to
[try everything by hand](try-out.md). Its jobs and its keys have names of their own. The files for launchd stay in
the folder, so launchd forgets the jobs at logout.

One function in Core, `shown`, turns full paths into "iCloud Drive/…" or "~/…", in the windows, notifications and
Terminal. It is applied last, to the finished text. Saved paths and those given to restic stay as they are.

In `Window/`, `Models/` decides what is shown and is tested with a made-up `Backend` and a made-up `Mac`, the
protocol for panels, printing and notifications. `Views/` only draws, with the colours, text styles, controls, lists and
window frames of `Look/`, which has each of them once. `make screenshots` draws every
window with made-up data, light and dark, without opening one.

## One backup

1. Take the lock, so that a destination has one job at a time. Refuse settings from another Mac or
   account. A status that cannot be read is renamed and kept, and the backup goes on with an empty one,
   which takes over known damage if that part can be read. Settings that cannot be read are an error.
   Then wait for the turn, unless the disk is not connected, and read settings and status again after it. Everything
   below happens in that turn.
2. Turn the choice of the user into sources and exclusions, with the names that are in `~/Library` now. If it
   cannot be listed, the backup has failed. Find the destination and open the repository. A disconnected disk
   ends here as "waiting". So does a server or cloud storage while `Hotspot` says that this Mac is online only through one,
   unless there was a request. That is looked at before the wait for the turn, right after it, and then about once a
   second, as another reason to stop. Remove stale locks and choose the newest readable snapshot as the parent.
3. Scan the sources for iCloud-only files, and for local files that may have changed without restic noticing
   it. If a folder does not answer within 60 seconds, for example because macOS is asking the user about it,
   the backup has failed and names it. A refusal is an answer: the backup goes on, is incomplete and names
   the folder. If there are local files that may have changed, make a copy of the parent without them. If some
   iCloud-only files are too large for the free space, look them up in the parent, and leave out those
   that restic would have to download.
4. Allow downloads for this process, then spawn restic, which inherits that.
5. Turn restic's output lines into `BackupMessage` values for `BackupReport`. Meanwhile evict finished
   files that were iCloud-only before, look at disk images and similar files right after they were read,
   and stop restic if space runs out on this Mac or the backup disk, or nothing moves for a long time. Then
   remove the copy of the parent.
6. `BackupReport` decides: complete, incomplete or failed. With files left out in step 3, or in use
   meanwhile, it is at most incomplete. Read the snapshot back to confirm it.
7. Save the status, because the next steps can take hours and may be cut short.
8. Label the snapshot, `complete` or `incomplete`.
9. Tidy up (`Repository.tidyUp`) if it is due, or if the backup disk is full or the size limit exceeded.
   Damage changes the status to incomplete. After a backup that failed for another reason, this does not
   happen. If something goes wrong, or if it is stopped, the status says so, and it is tried again a day later.
   Until then, after a backup that did not fit on the disk, `prune` alone frees what it has left there.
10. Save the status again.

Meanwhile `progress.json` says what the backup is doing: waiting for its turn, preparing, backing up, checking or making room, with
restic's counters. It is only for showing, and removed at the end. Whether a backup runs is known from the lock.

A stop works during every step. A wait for the turn and the scan end at once. The short steps that finish a backup get up to
20 more seconds, so that a good backup does not count as failed. restic is asked to end, and killed if it has not done so 45
seconds after the stop, all its commands together. That leaves time to save the status before launchd kills the job
after 60 seconds.

## Setup

The steps are those of `Backend`. `Setup` does them, and `SetupModel` leads through them:

1. **Prepare the destination.** On a disk, the window suggests a new folder named `Backfetch`, which is created
   here. Refuse one that no backup should use: any folder on the disk of the home folder or inside it, a folder inside another
   backup, a read-only disk, the empty mount point of a disk that is gone. Save a new recovery key in the Keychain, or
   take the one that is there, then create the repository.
2. **Ask for the folders,** one after the other, each with a limit of 60 seconds. This can be cancelled and begun
   again. With "App data", that includes the folder of each app in `Containers` and `Group Containers`, because macOS can
   refuse single ones. The settings do the same when "App data" is turned on. Turning it off asks nothing.
3. **Compare the files with a disk,** or **ask for the size limit** of a server or cloud storage. For a disk,
   `Backend.roomOnDisk` is the free space minus the margin of `FullDisk`. If everything was measured and fits, setup goes
   on by itself. `FilesSize` has the size of each folder that could be left out, so that leaving out one of them needs no
   second scan. Any other change does. For a server, twice the size of the files is the suggested limit. In both cases the
   scan that also comes before each backup adds up the files, which can take minutes. If it fails or is cancelled, setup
   can go on all the same, for a server with a limit that was typed in.
4. **Show the recovery sheet.** A key that was not made in this setup is only shown
   after Touch ID or the Mac's password, because there can be backups with it, even if there are no settings.
5. **Finish.** Compare the three groups with the key in the Keychain, open the new repository with it. Then, while nothing else
   changes the settings, compare its repository and its disk with all in the list, save the S3 keys and add it to the settings.
6. **Turn on opening at login and the hourly backups to it,** which also starts the first one. If that fails, the user is told. Setup stays
   finished, and `DestinationBackend.repairBackgroundJob` tries again.

If setup is broken off, it begins again with the destination, and shows the choice of what to back up as it was last: with
"Continue" on that page, or after a change on a later one. If that cannot be read, the page is as at the first time. An empty repository that the saved key opens is
its own and is used again. Any other stays untouched and is refused.

**Restoring from an existing backup** is the second choice on the first page, for a new Mac or damaged settings.
The user names the place and types the recovery key, and the restore window shows those backups until it is
closed. The key stays in memory, nothing is written to the backup, and setup can begin again afterwards.

**Another destination** goes through the same steps, without those about files and folders. What is left out in
step 3 is saved together with the new entry in the last step, so a setup that is broken off changes nothing. It gets the recovery key that is
there, so its sheet needs Touch ID. The IDs of the repositories and the disks are compared once more in the last step, because
two setups can be open at the same time.

**Setup can also be done again** in two other cases. Settings from another Mac or account count as none. Damaged settings are
shown as a problem until the new setup is finished, and are then kept under another name. In both cases the
existing backup stays as it is, and the new one needs a folder of its own.

**Typing the recovery key in again** replaces the saved one only after the new one has opened a repository in the list.
An entry that macOS no longer lets us read is removed and added again.

**"Edit Login…"** changes how to get to the same repository (`ChangedLogin.swift`), and never makes a new one:

1. Take a share of `backup.lock`, so that no backup of this destination begins with one login and ends with the other. If one is
   running or waiting, the change is refused.
2. Open the repository with the new login and compare its ID. For a server, a folder of its own holds the new host key, so the
   old one stays as it is.
3. Let restic write a lock and remove it again. The login is refused only if the server or provider does not allow that. A full
   server does not count, because the old login would not help there either.
4. If the address, port, user or host key is another one, make the clean-up with its check due. The ID also fits a copy in which
   data is missing, and restic would rely on that data. So the backups are checked right after the next one. If that check is stopped, the backup after it
   checks again. If it fails for another reason, the user is told, and it is tried again a day later. Until a check has found the damage, a backup that relies on missing data counts as complete.
5. Put the new secrets into the free one of the two places in the Keychain.
6. Save the settings with the new address and the place that counts now. Only this step decides.
7. Remove the old secrets.

The page asks a server for its host key before each try, and uses it only if it is the saved one or the one that the user has confirmed.

A shared folder will need nothing else than one more case in `NewLogin`, with its password in the same two places.

## Restoring from an existing backup

`Backend.openExisting` is for a new Mac: it takes the place and the recovery key, before or without setup, and
returns `StoredBackups`. That is also the part of `Backend` that lists, shows and restores the backups of this Mac,
so both use the same code (`OpenedBackups`) and the same window can show either.

- **Nothing is written there and nothing removed,** not even a lock: the other Mac may still be using the repository.
  If it removes old backups during a restore, files can be missing. The restore then is incomplete and names them.
- **Nothing is saved here.** The keys stay in memory. For a server, a folder of its own holds the host key and a link
  to our SSH key, because the backups of this Mac may go to another server.
- A damaged backup is reported, and the others can still be restored.

## The lock of a restore

A restore locks the repository, so that no clean-up removes what it still needs. restic has to write a file for that. On a
backup disk without any space it cannot, although all backups can be read. The restore then does without, but takes a
share of `backup.lock`, so that no job of this destination begins meanwhile. `isHeld` does not count that as a backup. If
somebody else has locked the repository, restic says so before it tries to write, and nothing is restored. On a disk that
can only be read, nobody can clean up, so no lock is needed. On a server, restic tries for many minutes and then gives up.

## The folder of a restore

Every restore makes a new folder. While it runs, and for good if it is stopped, the name ends with "(not finished)". If
something is missing or damaged at the end, it ends with "(incomplete)", because a damaged or cut-off file has its right
name, size and date. Only a complete one gets the plain name. `RestoreResult.location` says which.

First, `restic restore --dry-run` says how large everything is together, without a lock and without writing anything. If
that does not fit, the restore does not begin. During the restore it would be too late: restic takes all the space of a
file as soon as it makes it. On this Mac, 2 GB have to stay free, as with downloads for a backup (`RestoreSpace`). This is
also watched while the restore runs, because other programs need space too.

## All versions of a file

`VersionsModel` asks `StoredBackups.versions` for them, for the backups of this Mac and of another one alike. That
runs `restic find` with the full path for 100 backups at a time, without a lock. `FileCopy` in Core decides which
copies are the same: size, date, ctime and inode are. If only size and date are, the contents are compared
with `restic cat tree`. A version is shown with its newest complete backup, or with the newest one if none is
complete. If backups seem damaged, all are searched once more, because a pulled disk or a clean-up looks the same.
Those that still are get counted and named, and the others are searched without them.

## Earlier versions from Finder

`NSServices` in `Info.plist` makes the menu item, and macOS starts the app for it if necessary. `FinderService` takes the
path from the pasteboard, which any program can fill, so only a file URL with a plain path counts. The app offers the
service only after it has read its state once, because a call can arrive at once. Development builds never offer it.

`FinderItem` turns the path into the one in the backups: it follows all links, because restic saves a link only as a
link, and takes the spelling of the disk, because restic compares bytes. It never opens the item, so nothing is
downloaded. `RestoreModel` then opens the versions or the folder. Whether something is outside of what is backed up is
decided by the folders that the backups name themselves, not by the settings.

## All backups as a volume

"Browse Backups in Finder" belongs to `BrowseModel`. It gets a `MountedBackups` from `DestinationBackend.mountBackups()`,
keeps it until it is ejected, and opens it in Finder. Its window is only there while there is something to choose, to wait
for or to say. If the user cancels, a volume that still comes is removed at once. The words of restic and macOS are only in
`BrowseProblem.details`.

Finder can eject the volume at any time, and then its `folder` is nil. `eject()` asks macOS as Finder does, tries for
5 seconds because Finder may still be loading a preview, and then throws `BackupsInUse` with the name of the program, if
macOS gives one. While a program waits for restic, it does not even ask: macOS would wait as long as that program, and
nobody else could use this volume or eject another one meanwhile. If macOS itself does not answer, it gives up after 30.
Only `stop()` forces it, for "Quit Anyway" and at logout.

The engine behind it is `BackupVolume`, with a repository and the name of its place. macOS can mount a folder
from an NFS server without an extension or an administrator, so a small one runs inside the app, in `Volume/`:

- `VolumeLayout` in Core decides which folders there are, and from which snapshot and folder each gets its contents.
  `AboutBackup` writes the text file that says what is wrong with a backup.
- `VolumeServer` answers macOS, `VolumeTree` has the lists of folders, and `VolumeContents` the contents of files.
  All of them share one lock. What needs restic waits without it, and the call is answered later.
- `VolumeRepository` is the way to the backups. If restic fails, it looks whether the disk is at another place or the keys
  have changed, and then tries once more with these. Each failure is in the log of the system, with only its kind visible to
  everybody, because Finder just says that something cannot be read.
- `VolumeJobs` runs at most three processes of restic, without a lock on the repository, so that backups and clean-ups
  never wait. Lists come from `restic cat tree`, whose format is internal to restic: `TreeEntry` refuses what it does
  not know, and a test with a real backup fails if it changes.
- Small files are fetched together with `restore`, others alone with `dump`. A large one can be read while it is still
  coming, but its end only after restic has finished without an error and the size is right. Everything else is a read
  error. The copies on this Mac are deleted from their folder as soon as they are open.
- `AttributeFile` makes the files "._X" from which macOS takes attributes and tags.
- `VolumeFolder` is where it is mounted, in the temporary folder of the user and so in no backup. A lock on it tells the
  next start whether a crash has left it.

Our own process never opens anything on the volume, only Finder and other programs do. macOS can hold up whoever opens
something there without a limit, probably while a question to the user is open
([seen](restic-findings.md#shared-folders)). In tests, `waitForAccess` makes the first `open`.

The secret in the handle of the top folder only protects the moment until macOS is connected. After that, other programs
can find it out. So the server must never accept a second connection.

Known limit: if the app crashes, the port is free, and macOS tries to reach the server for some seconds more. Another
program, also of another user, could answer instead and keep the volume, with contents of its own. It learns nothing from the
backups that way. The app's next start removes such a volume, with `Backend.removeOldVolumes()`.

`scripts/try-volume.sh` shows made-up backups in Finder.

## Shared folders

So far, only the connection is built, and nothing that a user can reach uses it. `ShareMount` is one connection to a shared
folder (SMB), hidden from Finder. It never uses or ejects one of the user.

- **Our own process never opens anything on the share,** because macOS can hold it up there without a limit. Only children do:
  restic and small programs of macOS. `ShareMount` starts them all, so it knows who is still alive.
- **The folder where it is mounted** is outside of the home folder, has a new name for each connection, and nobody can write
  in it. It is removed only if every child has ended and macOS has said that there is no connection: it refused one, or a
  normal disconnect worked. Otherwise it stays, empty, until the Mac is restarted. A restic that has lost its server would
  make a missing folder again, write the backup to this Mac and end well. And macOS can finish a connection that we have
  given up, which nothing could disconnect without its folder ([both tested](restic-findings.md#shared-folders)).
- **What was written over one connection counts only when it is seen over a new one** (`renewed`), because macOS answers from
  its memory.
- `ShareWatch` asks the server for its space once a minute, with a child, while restic works. Without an answer for 5
  minutes, restic is stopped. A slow answer, an error that restic had at the server, a connection that macOS had to make
  again by itself, or a share that has to be disconnected by
  force is an interruption (`wasInterrupted`). After one, only a check can tell whether the server has lost something. A new
  connection takes this over from the old one.
- **Whether the password is right** is only known if `isLoginConfirmed` says so, because macOS can use another login.
- **Whoever hangs is killed,** and the share is disconnected by force. Nobody waits for that to finish: macOS goes on with it
  even when we have ended. The next connection does the same for what a crash has left. A lock on the folder tells whether
  somebody still uses it.
- `ShareProblem` in Core turns the codes of macOS into words.

## Decisions

| Decision | Reason |
|---|---|
| Backups are removed in one function only, `Repository.tidyUp`, directly after a clean check. A test fails if the sources contain a second way | with a removal after every backup, each mistake in judging that backup could cost older ones |
| What a stopped backup has written is counted from the dates of the files | other programs change the free space too, and a target that is too high would remove too many backups |
| The status keeps the size limit with which a clean-up failed | the next backup sees by itself that the limit is higher now. The app must not write the status, because the job does |
| The tag `backfetch` means the home folder for ever. Every other source gets snapshots and a tag of its own | with the same tag, thinning out would remove backups of the home folder for a newer one of the other source, and the command on printed recovery sheets would restore the wrong one |
| Only a snapshot with a label can be removed | if anything goes wrong before that, it is kept too long and not lost |
| One program for app, job and Terminal | macOS ties Keychain items and folder permissions to a program |
| [Swift Argument Parser](https://github.com/apple/swift-argument-parser) reads the Terminal commands | by Apple, Apache 2.0, no further packages. Help, errors and unknown options are easy to get wrong |
| Without "App data", the other folders in `~/Library` are excluded one by one | an exclusion of `~/Library` takes everything in it along, also the iCloud folders, even if those are a source of their own. 120 exclusions made no difference for restic with 200,000 files |
| The home folder is the source, not each folder in it | restic reports a source that disappears as missing, and files directly in the home folder come and go |
| Each destination has its own job, instead of one that goes to all | whatever goes wrong with one, the others are started all the same, and each can be stopped alone |
| Only one backup runs at a time | two would remove iCloud copies that the other is about to read, share the free space, and need twice the memory. Rules for that would be many, and one lock is one. The price: a long first upload makes the others wait |
| One file with the settings and the list | what counts for all is there once, and one step decides whether a destination exists |
| The login of a destination has two places in the Keychain, and the settings say which one counts | an entry cannot be replaced together with the settings in one step, and half a login would stop the backups |
| `restore` never chooses a destination by itself | the user would not know from which backup the files are |
| State in files instead of messages between programs | a backup must not depend on the app, and a file can still be read after a crash |
| At login, launchd runs `open` and not the program itself | macOS may open the app again by itself, and there would be two |
| A backup that the user has stopped is no alarm in the app, also the very first one, but any other failure is. Only the app remembers that, so after a restart it counts as failed | the job cannot tell "Stop" from a logout |
| restic is started suspended, and only runs after the check of its signature (`ResticSignature`). Every start with keys goes through `ResticRunner`, also for shared folders | the Keychain gives the recovery key to an app in which only restic was exchanged ([tested](restic-findings.md#macos-permissions-and-keychain)). A file could be exchanged again after a check, a process cannot |
| That check also refuses a restic that has already used computing time | every program of the user can wake a suspended one. A false one could leave a child that reads the key, and then turn itself into the real restic |
| Only the signature of the running app decides whether there is a check | builds without a certificate have nothing to compare, and a setting could be changed by the program that the check is against |
| What restic has to fulfil is found out when the program starts, not when it first needs restic | macOS can no longer say it once the app was updated, and a job can wait for hours for its turn |
| If the Keychain or the check refuses, Backfetch first looks whether its own file was replaced or removed (`ReplacedApp`) | it then only has to be opened again, and nobody has to type in the key or download anything |
| `launchctl` and the SSH tools are not started with `Foundation.Process` | its `waitUntilExit` sometimes misses the end and then waits for ever |
| Whether the app opens at login is in the settings, not only in the file for launchd | a repair could not tell a file that was lost from one that is not wanted |
| The menu is an AppKit status item with a small window | an ordinary menu cannot show a progress bar and longer sentences, and SwiftUI's `MenuBarExtra` does not say when it is open |
| The dog is drawn from paths in the code | sharp in every size, in the colour of the menu bar, and no image files to keep in sync |
| The fonts in `packaging/fonts` are read from their files and not installed | they need no entry in `Info.plist`, work in tests and development builds, and if one is missing, the font of macOS is used |
| The fonts are the complete TTF files from [Google Fonts](https://github.com/google/fonts/tree/d50d12f162efc7bde4ce60f64b03949c56c9f317/ofl), not smaller WOFF2 files | names of files can contain any letter, and Apple does not document that macOS can read WOFF2 from an app |
| Windows have an empty toolbar | it moves the three window buttons to where the design has them, without touching them. Buttons below it still get their clicks |
| Switches, segments and the frames of text fields are drawn by us | those of macOS cannot get our colours. For VoiceOver, switches and segments are those of macOS |
| When the last notification came is not saved | after a restart of the app, a problem that is still there is worth another one |
| `sheet-reminder.json` has only the date when the user last had the recovery sheet, and none between the notification and the answer | one notification is enough, also after a restart. A date in the future is left as it is: to correct it while the clock is wrong would bring the question back again and again |
| What is kept is not a setting | nobody can set it yet, and wrong numbers would remove backups |
| Finder gets a Services item, not an extension | an extension is a second, sandboxed program, and Apple means Finder extensions for folders that are synced |
| A setup that was broken off leaves no file with its state, only one with the choice of what to back up (`unfinished-choice.json`) | the Keychain and the repository itself say enough, and a file could contradict them. The choice is nowhere else, and macOS may open the app again in the middle of setup. No backup uses that file |
| Half a repository without its `config` file is refused | it can be left over from setup, or be a damaged backup |
| Files that must be read in full are taken out of a copy of the parent with `restic rewrite` | restic cannot read only some files again, and `--force` would read, and download, all of them. The copy contains less than its original, so removing it loses nothing |
| `--force` if there is no parent | otherwise restic chooses one itself, maybe one that is not ours |
| Development tools: Xcode's `swift format`, and `shellcheck` | one formatter that is also the linter, nothing to keep in sync |
| The version is only in the Git tag. `Info.plist` has 0.0.0, which the app shows as "development version" | two places would contradict each other sooner or later |
| Releases are a zip file for Apple and Intel processors in one | macOS 15 runs on both, and restic exists for both. A disk image would have to be signed and notarised as well |
| Warnings are errors, Swift 6 language mode | the compiler finds data races |
| The volume comes over TCP on this Mac and not over a Unix socket | with a socket, macOS always calls the server "<" |
| The server listens until a connection has shown the secret that only macOS knows at that time. It serves this one, ends all others, and never accepts another | other programs can connect to a port. If the first one were taken, or the port were free earlier, another program could stand in between and get the secret |
| At most 100 files of the volume are open or being fetched | a program may have 256. When they ran out, reads waited for ever, and the volume could not be ejected |
| What is wrong with a backup is in a text file and not in the names of folders | names of backed-up files and folders are never changed, so that they can be compared, searched and copied back |
| Shared folders are connected with NetFS, not with `mount_smbfs` | that needs the password as an argument, and prints it in an error |
| Every use of a shared folder has a connection of its own | Finder's can be ejected at any time, and one that a server crash has broken stays broken |
| The name of the folder for the connections contains the ID of the present start of the Mac | it shows what is from before a restart without a clock, and nothing from then can still be running |
| `package` for what only `TryShare` or `BackfetchTestSupport` needs from the engine | it is no part of what the app uses |

Add a row for every library, and for a choice that affects several files and would otherwise puzzle the next reader. The
reason for anything else belongs in a comment at the code.
