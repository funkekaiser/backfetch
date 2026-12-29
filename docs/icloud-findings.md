# How restic backs up files that are only in iCloud

**Result: it works.** restic 0.20.0 backs up iCloud-only ("dataless") files correctly from a
background job, as long as the download policy is switched on. Nothing was silently skipped. A failing
download was not tested.

To evict a file means to remove its local copy. The file itself stays in iCloud.

Tested 2026-12-27 on macOS 27.3.1, Apple silicon, APFS, "Optimize Mac Storage" on, with generated files
only. Every backup ran from launchd, and content was compared by SHA-256.

## Cases

`spike/run.sh` ran twice with the same results. Case 5b was a separate manual run.

| # | Case | Result |
|---|---|---|
| 1 | Known file, then evicted | **Pass.** Reported `unchanged`, not downloaded, content matches |
| 2 | New file, already evicted | **Pass.** Downloaded, content matches |
| 3 | Known file changed (same size), then evicted | **Pass.** Reported `modified`, new content saved |
| 4 | Control: policy off, and launchd's default | **Pass.** Exit code 3, file named in the JSON |
| 5 | Folder whose files are all evicted | **Pass.** Known and new files all in the snapshot |
| 5b | Folder that is itself iCloud-only | **Pass** with the policy on. With it off or default: exit code 3 and each folder named |
| 6 | Source folder added | **Pass** with `--group-by host,tags`. With the default grouping the known file was downloaded again |
| 7 | File that cannot be downloaded | **Not tested.** No way to cause it without going offline |

## Details

- **The download policy carries over to restic.** The helper sets
  `IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES` to `ON` for its process with `setiopolicy_np` and spawns
  restic, which inherits it.
- **restic reports each finished file, but only with `--json -vv`** (`verbose_status` messages with
  `action` `new`, `modified` or `unchanged`, and `item`; folders end with `/`). That does not prove
  the file is safe. Only the final `summary` with a `snapshot_id` does.
- **Errors:** `{"message_type":"error","during":"archival","item":"<path>","error":{"message":…}}`,
  then `{"message_type":"exit_error","code":3,…}`. The cause is `EDEADLK`, "resource deadlock
  avoided". The same error can appear twice, so remove duplicates by `item`. For a folder, `item`
  is the folder: the files in it are unknown and cannot be counted.
- **iCloud-only folders are common:** more than 100 on the test Mac.
  Evicting a folder did not create one. A folder made on a second Mac arrived in that state, which is
  how 5b was tested.
- **Evicting:** a new file can only be evicted after its upload, here about 35 s.
  `brctl evict <folder>` can report success with files still local, so check `SF_DATALESS` on each file.
- **Looking can download.** Listing an iCloud-only folder fetches its contents list. A scan that
  must not change anything should set the policy to `OFF` first and treat `EDEADLK` as "iCloud-only".
- **Permission:** a launchd job reading `~/Documents` triggers the "Documents folder" prompt and
  **waits without a time limit** until it is answered. One answer for the helper covered restic.
  This was not tested with Full Disk Access.

## Evicting during a backup

Tested separately with generated files (24 of 8 MB, then smaller sets), restic running from launchd:

- **It works.** Each file was evicted as soon as restic reported it as finished. At most 2 of 24 were
  local at the same time, no eviction was refused, the restored files matched, and
  `restic check --read-data` was clean.
- **A download changes the modification time by about 100 nanoseconds,** because iCloud rounds it.
  Evicting alone does not. restic notes the time before the download, so files made on a Mac and
  evicted before their first backup are downloaded **once more** by the second backup. Hardly anything is
  stored again, and the third backup downloaded nothing.
- When comparing times before and after a download, allow a difference of 1 microsecond.

## Not covered

- case 7, and with it whether a stalled download can hang a backup
- large files, thousands of evicted files, and a nearly full disk. Backfetch leaves out
  files that are too large for the free space, but this was only tested with a stand-in for iCloud.
  Whether macOS refuses a download by itself, and what restic then does, is untested
- Intel Macs and macOS versions other than 27.3.1
