# Security

Backfetch has access to your files and holds the key to your backups, so security problems matter here more than
usual.

**Please report them privately,** not as a public issue: on the repository page on GitHub, choose
*Security*, then *Report a vulnerability*.

Of special interest is anything that could

- reveal the recovery key, storage keys or the SSH key
- let another program use Backfetch's access to files
- change, delete or overwrite files, or damage a backup
- make a backup look complete when it is not

There is no release yet, so only the current state of `main` is supported. Problems in restic itself
belong to the [restic project](https://github.com/restic/restic/security).

## Known limits

**Harmful programs in your own user account.** Your backups are encrypted, which protects them from whoever has the disk
or runs the server. It does not protect them reliably from a harmful program that already runs on your Mac under your
account. Such a program

- may be able to read your backups through Backfetch, and also files that macOS would otherwise ask you about
- may be able to get the recovery key
- can read the SSH key at any time, the keys for cloud storage while a backup runs, and everything in your backups while
  they are open in Finder

It cannot get the recovery key by putting another program in the place of restic in a copy of Backfetch. The Keychain would
give the key to that copy, but Backfetch only lets a restic run that has the same certificate as itself. An app that you
build without a certificate cannot check that. It also cannot get files with `backfetch restore`, unless you confirm it with
Touch ID or the password of your Mac.

Making the first two harder still is planned before the first release. What helps already:

- Only install programs that you trust, and keep macOS up to date.
- Do not give Backfetch Full Disk Access unless you need "App data", which is off at the start.
- Eject the backups in Finder when you are done.
- Use storage keys that only work for one bucket, and a server account that can only reach the backup folder.
- Have a second backup location, best a disk that is not always connected.

**The recovery key.** Whoever has it and can reach a backup can read everything in it.
[If somebody else may have your recovery sheet](docs/removing.md#if-somebody-else-may-have-your-recovery-sheet) says what to
do then.
