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

To evict a file means to remove its local copy. The file itself stays in iCloud.

**Why two libraries:** the rules that protect data sit in Core, where every case can be tested in
milliseconds without a disk, network or iCloud. Anything Core needs from outside (time, free
space, restic's output) is passed in as a value.

## One program

`Backfetch.app` is one program that starts in three ways: normally as the menu bar app, with `run` and the ID
of a destination as the background job, and with `cli` from Terminal, through a small script named `backfetch`. Only `Program.swift` tells
them apart.

**Only the job makes backups, and only launchd starts it,** also for "Back up now". "Stop" is a signal that
launchd passes on. A test fails if anything else in the code starts one.

The job starts every hour, at login and when a disk is connected. It backs up if there is a request or if
`Schedule` says that it is time, and otherwise ends at once. It is also time if the last try was waiting for its disk,
so connecting it is enough. Without a known ID, `run` ends with an error and never opens a window. After failures it is time after 1, 2, then every 4 hours, counted from the start of the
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
and `restore` need `--from <name>` if there are several, and otherwise name them and stop.

**Adding and removing** has one step that decides, which is saving the settings:

- Added: first its login is saved, then the settings with the new entry, and after that its job is installed. Cut short after
  the settings, the hourly repair installs the job.
- Removed: first its job goes, then its entry under the lock of the destination, and after that its login and its folder. Cut
  short before the settings, it is still in the list and the repair turns the job on again. Cut short after them, the
  repair removes what is left.

So a folder without settings means that the settings were lost (`DamagedSettings`). The repair removes jobs that belong to
nothing in the list. If the list cannot be read, it only removes those of versions from before the list. It works for each
destination separately, so that a problem with one does not keep the others from it.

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
network, if a program, Swift package or font has no licence or the list is out of date. Tests run the real program in a temporary folder,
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

This is built.

1. Take the lock, so that a destination has one job at a time. Refuse settings from another Mac or
   account. A status that cannot be read is renamed and kept, and the backup goes on with an empty one,
   which takes over known damage if that part can be read. Settings that cannot be read are an error.
   Then wait for the turn, unless the disk is not connected, and read settings and status again after it. Everything
   below happens in that turn.
2. Turn the choice of the user into sources and exclusions, with the names that are in `~/Library` now. If it
   cannot be listed, the backup has failed. Find the destination and open the repository. A disconnected disk
   ends here as "waiting". Remove stale locks and choose the newest readable snapshot as the parent.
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
   here. Refuse one that no backup should use: any folder on the disk of the home folder or inside it, a read-only disk, the
   empty mount point of a disk that is gone. Save a new recovery key in the Keychain, or
   take the one that is there, then create the repository.
2. **Ask for the folders,** one after the other, each with a limit of 60 seconds. This can be cancelled and begun
   again. The settings do the same after a change between "My files" and "Everything".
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

If setup is broken off, it begins again with the destination. An empty repository that the saved key opens is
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

**Typing the keys in again** replaces the saved ones only after the new ones have opened the repository of the
settings. Entries that macOS no longer lets us read are removed and added again.

## Restoring from an existing backup

`Backend.openExisting` is for a new Mac: it takes the place and the recovery key, before or without setup, and
returns `StoredBackups`. That is also the part of `Backend` that lists, shows and restores the backups of this Mac,
so both use the same code (`OpenedBackups`) and the same window can show either.

- **Nothing is written there and nothing removed,** not even a lock: the other Mac may still be using the repository.
  If it removes old backups during a restore, files can be missing. The restore then is incomplete and names them.
- **Nothing is saved here.** The keys stay in memory. For a server, a folder of its own holds the host key and a link
  to our SSH key, because the backups of this Mac may go to another server.
- A damaged backup is reported, and the others can still be restored.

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
  have changed, and then tries once more with these.
- `VolumeJobs` runs at most three processes of restic, without a lock on the repository, so that backups and clean-ups
  never wait. Lists come from `restic cat tree`, whose format is internal to restic: `TreeEntry` refuses what it does
  not know, and a test with a real backup fails if it changes.
- Small files are fetched together with `restore`, others alone with `dump`. A large one can be read while it is still
  coming, but its end only after restic has finished without an error and the size is right. Everything else is a read
  error. The copies on this Mac are deleted from their folder as soon as they are open.
- `AttributeFile` makes the files "._X" from which macOS takes attributes and tags.
- `VolumeFolder` is where it is mounted, in the temporary folder of the user and so in no backup. A lock on it tells the
  next start whether a crash has left it.

Known limit: if the app crashes, the port is free, and macOS tries to reach the server for some seconds more. Another
program of the same user could answer instead and keep the volume, with contents of its own. It learns nothing from the
backups that way. The app's next start removes such a volume, with `Backend.removeOldVolumes()`.

`scripts/try-volume.sh` shows made-up backups in Finder.

## Shared folders

So far, only the connection is built, and nothing that a user can reach uses it. `ShareMount` is one connection to a shared
folder (SMB), hidden from Finder. It never uses or ejects one of the user.

- **Our own process never opens anything on the share,** because macOS can hold it up there without a limit. Only children do:
  restic and small programs of macOS. `ShareMount` starts them all, so it knows who is still alive.
- **The folder where it is mounted** is outside of the home folder, has a new name for each connection, and nobody can write
  in it. It is removed only if every child has ended and the share is gone. Otherwise it stays, empty, until the Mac is
  restarted. A restic that has lost its server would make a missing folder again, write the backup to this Mac and end
  well ([tested](restic-findings.md#shared-folders)).
- **What was written over one connection counts only when it is seen over a new one** (`renewed`), because macOS answers from
  its memory.
- `ShareWatch` asks the server for its space once a minute, with a child, while restic works. Without an answer for 5
  minutes, restic is stopped. A slow answer, an error that restic had at the server or a share that has to be disconnected by
  force is an interruption (`wasInterrupted`). After one, only a check can tell whether the server has lost something.
- **Whoever hangs is killed,** and the share is disconnected by force. Nobody waits for that to finish: macOS goes on with it
  even when we have ended. The next connection does the same for what a crash has left. A lock on the folder tells whether
  somebody still uses it.
- `ShareProblem` in Core turns the codes of macOS into words and says whether to wait quietly.

## Decisions

| Decision | Reason |
|---|---|
| While there is unknown restic output, no missing file is excused | it could be about another file |
| Backups are removed in one function only, `Repository.tidyUp`, directly after a clean check. A test fails if the sources contain a second way | with a removal after every backup, each mistake in judging that backup could cost older ones |
| Whether the backup disk is full is measured. Above the margin, restic's text counts too | restic removes its unfinished files before we can look. It can also call one of them "no such file or directory". Any other reason must not be hidden |
| What a stopped backup has written is counted from the dates of the files | other programs change the free space too, and a target that is too high would remove too many backups |
| The status keeps the size limit with which a clean-up failed | the next backup sees by itself that the limit is higher now. The app must not write the status, because the job does |
| For the suggested size limit, a file on this Mac counts with the space it takes up | the disk of a virtual machine can be called much larger than what is in it |
| The largest folders in setup are those directly in the home folder, in `Library`, in `Mobile Documents` and in iCloud Drive | `Library` cannot be left out as a whole, and iCloud Drive is too much at once. A folder deeper inside can be chosen with + |
| If the disk is gone when a backup or the clean-up has failed, that is the reason that is shown | restic only says that it cannot open some file |
| Changes of the settings wait for each other | setup, the settings window and the list of missed files each change a part of the same file |
| Only a snapshot with a label can be removed | if anything goes wrong before that, it is kept too long and not lost |
| If a label cannot be set, that is not reported | the snapshot is only kept for longer |
| After a check that found damage, the repository is opened once more | without a connection, restic can report the same |
| One program for app, job and Terminal | macOS ties Keychain items and folder permissions to a program |
| `main` is not `async` | the window app would run inside a task of the main actor and hold up everything else there |
| [Swift Argument Parser](https://github.com/apple/swift-argument-parser) reads the Terminal commands | by Apple, Apache 2.0, no further packages. Help, errors and unknown options are easy to get wrong |
| "My files" excludes the other folders in `~/Library` one by one | an exclusion of `~/Library` takes everything in it along, also the iCloud folders, even if those are a source of their own. 120 exclusions made no difference for restic with 200,000 files |
| The home folder is the source, not each folder in it | restic reports a source that disappears as missing, and files directly in the home folder come and go |
| Each destination has its own job, instead of one that goes to all | whatever goes wrong with one, the others are started all the same, and each can be stopped alone |
| Only one backup runs at a time | two would remove iCloud copies that the other is about to read, share the free space, and need twice the memory. Rules for that would be many, and one lock is one. The price: a long first upload makes the others wait |
| One file with the settings and the list | what counts for all is there once, and one step decides whether a destination exists |
| `restore` never chooses a destination by itself | the user would not know from which backup the files are |
| State in files instead of messages between programs | a backup must not depend on the app, and a file can still be read after a crash |
| Readers ask for the lock with `F_GETLK` | trying to take it, even for a moment, could make a backup that starts just then give up |
| The job starts by the calendar, not every 3600 seconds | launchd catches up on a time of day after sleep, but not on an interval |
| At login, launchd runs `open` and not the program itself | macOS may open the app again by itself, and there would be two |
| `open` gets the ID of the app and not its path | if the app was moved, it still opens at login, and then repairs the job |
| A backup that the user has stopped is no alarm in the app, also the very first one, but any other failure is. Only the app remembers that, so after a restart it counts as failed | the job cannot tell "Stop" from a logout |
| A restore goes into a folder with "(not finished)" in its name, which is removed from the name at the end | after a stop, a crash or a power cut, the last files are cut off, and nobody could tell |
| The job waits for SIGTERM on a thread of its own | a dispatch queue starts nothing while its shared threads are all blocked |
| `launchctl` and the SSH tools are not started with `Foundation.Process` | its `waitUntilExit` sometimes misses the end and then waits for ever |
| Whether the app opens at login is in the settings, not only in the file for launchd | a repair could not tell a file that was lost from one that is not wanted |
| Only exit codes of `launchctl` count | Apple does not promise that its text stays the same |
| The job is not installed while macOS runs the app from a temporary place | launchd would keep a path that is soon gone, and backups would end without a word |
| The menu is an AppKit status item with a small window | an ordinary menu cannot show a progress bar and longer sentences, and SwiftUI's `MenuBarExtra` does not say when it is open |
| The dog is drawn from paths in the code | sharp in every size, in the colour of the menu bar, and no image files to keep in sync |
| The fonts in `packaging/fonts` are read from their files and not installed | they need no entry in `Info.plist`, work in tests and development builds, and if one is missing, the font of macOS is used |
| The fonts are the complete TTF files from [Google Fonts](https://github.com/google/fonts/tree/d50d12f162efc7bde4ce60f64b03949c56c9f317/ofl), not smaller WOFF2 files | names of files can contain any letter, and Apple does not document that macOS can read WOFF2 from an app |
| Windows have an empty toolbar | it moves the three window buttons to where the design has them, without touching them. Buttons below it still get their clicks |
| Switches, segments and the frames of text fields are drawn by us | those of macOS cannot get our colours. For VoiceOver, switches and segments are those of macOS |
| When the last notification came is not saved | after a restart of the app, a problem that is still there is worth another one |
| `sheet-reminder.json` has only the date when the user last had the recovery sheet, and none between the notification and the answer | one notification is enough, also after a restart. A date in the future is left as it is: to correct it while the clock is wrong would bring the question back again and again |
| What is kept is not a setting | nobody can set it yet, and wrong numbers would remove backups |
| Snapshots are read without a lock | a lock that a killed restic has left would make a good backup look failed |
| An unreadable status does not stop backups | it would stop all later ones too. Without a status, the tidy-up is due, so the repository is checked at once |
| Folders are scanned on a thread of its own | while macOS waits for an answer from the user, the thread that opened the folder is held up and cannot be ended |
| The scan counts every entry as movement, and only a standstill has a limit | a very large folder can take longer than 60 seconds |
| `progress.json` is not flushed to the disk, and problems with it are ignored | it is written about once a second and worth nothing after the run |
| Backups of another Mac are read and restored without a lock, and `restic unlock` never runs there | restic takes a lock for abandoned if it has the name of this Mac and names a process that does not run here. Two Macs can have the same name, and a running backup that loses its lock can lose data |
| A restore of our own backups first removes stale locks | a check locks the repository for all others, and after a power cut its lock would stop the restore |
| Finder gets a Services item, not an extension | an extension is a second, sandboxed program, and Apple means Finder extensions for folders that are synced |
| Setup saves the recovery key before it creates the repository | broken off in between, it would leave a repository that nobody can open |
| A setup that was broken off leaves no file with its state | the Keychain and the repository itself say enough, and a file could contradict them |
| A recovery key that cannot be read is not replaced, not even in setup | a backup may need it, so the user has to delete it |
| Half a repository without its `config` file is refused | it can be left over from setup, or be a damaged backup |
| Setup opens all folders at the top of the home folder, and one level more in `Library`, `Mobile Documents`, `Movies`, `Music` and `Pictures` | which folders macOS protects is not documented completely |
| Time limits do not count sleep | a check that takes hours would never end in time on a laptop |
| Files that must be read in full are taken out of a copy of the parent with `restic rewrite` | restic cannot read only some files again, and `--force` would read, and download, all of them. The copy contains less than its original, so removing it loses nothing |
| In the list of files to be read in full, a folder stands for its files if all of them are meant | `rewrite` compares every file with every entry, so a long list is slow |
| Versions with the same size and date are not simply taken for the same | an encrypted container can set its date back after a change, and that version would be hidden |
| In an incomplete backup, every disk image or similar file is named as possibly unusable | which one was in use is only in the status, not in the backup, and a new Mac does not have it |
| Files are looked up in a list of the whole snapshot | `restic ls` compares every file with every path, so asking for many is slower than reading the whole list. We read the times only of the files that we look for |
| restic's output is read with `read` | `FileHandle.read(upToCount:)` waits for 64 KB, so files were evicted seconds too late |
| `--force` if there is no parent | otherwise restic chooses one itself, maybe one that is not ours |
| `--time` with the start of the scan, and `TZ=UTC` | a change between the scan and the start of restic would be lost; local time has one hour twice in autumn |
| For files in use, any change since the backup began counts | one look at the date right after the reading is enough. If the change came before the reading, the copy is good, and the next backup only reads the file once more |
| Files that are too large are looked up in the parent by size, exact time and inode | that is what restic compares with `--ignore-ctime`; with any other rule it would download a file that we expect it to skip |
| Downloads may use 85 % of the space above the floor, and the three largest files must fit in it together | restic reads two files at a time and a third may still be waiting for its eviction; the rest is for small files and for restic's temporary files |
| Files are evicted on threads of their own, not on a dispatch queue | a queue starts nothing while its shared threads are all blocked, and the files would stay on a nearly full disk |
| restic is started with `posix_spawn` | `Foundation.Process` changes the Unicode form of names such as "ü" in arguments, so exclusions would not match |
| restic gets a fixed `PATH` with only the folders of macOS | a program named `ssh` in another folder could otherwise run with our access to files |
| Development tools: Xcode's `swift format`, and `shellcheck` | one formatter that is also the linter, nothing to keep in sync |
| The version is only in the Git tag. `Info.plist` has 0.0.0, which the app shows as "development version" | two places would contradict each other sooner or later |
| Releases are a zip file for Apple and Intel processors in one | macOS 15 runs on both, and restic exists for both. A disk image would have to be signed and notarised as well |
| The list of libraries in restic is read from its binary | it cannot be out of date, and it has checksums for the downloads of the licences |
| The comments in the source files that are in restic are searched for other owners | some libraries contain code of others and name them only there. What is not named in full anywhere is in `packaging/restic-notices.txt`, which has to be looked at again for each restic |
| Warnings are errors, Swift 6 language mode | the compiler finds data races |
| The volume comes over TCP on this Mac and not over a Unix socket | with a socket, macOS always calls the server "<" |
| The server listens until a connection has shown the secret that only macOS gets from us. It serves this one, and ends all others | other programs can connect to a port. If the first one were taken, or the port were free earlier, another program could stand in between and get the secret |
| The volume is mounted with `mount(2)` and not with `mount_nfs` | that takes the address for the name of the server |
| The server answers within 3 seconds, if only with "try later" | after 5 seconds without an answer, macOS begins to take the server for gone, and removes the volume some seconds later, also in the middle of a copy |
| When restic has failed, the volume gives that error for 45 seconds before it tries again | after "try later", macOS asks again only after up to 30 seconds. An error that was forgotten by then would never reach the program, which would wait for ever |
| The volume leaves 4 GB free, twice as much as a backup | a backup that downloads files stops when space is short, and must not be stopped by somebody who looks at old files |
| At most 100 files of the volume are open or being fetched | a program may have 256. When they ran out, reads waited for ever, and the volume could not be ejected |
| What is wrong with a backup is in a text file and not in the names of folders | names of backed-up files and folders are never changed, so that they can be compared, searched and copied back |
| That text file begins with a byte order mark | without it, a program can take the letters for those of another encoding |
| The colour of a tag is added to a file or folder that has only its name | on a network volume, Finder seems to draw only the colour |
| Shared folders are connected with NetFS, not with `mount_smbfs` | that needs the password as an argument, and prints it in an error |
| Every use of a shared folder has a connection of its own | Finder's can be ejected at any time, and one that a server crash has broken stays broken |
| The name of the folder for the connections contains the ID of the present start of the Mac | it shows what is from before a restart without a clock, and nothing from then can still be running |
| `package` for what only `TryShare` needs from the engine | it is no part of what the app uses |

Add a row when a choice would otherwise puzzle the next reader, and for every library.
