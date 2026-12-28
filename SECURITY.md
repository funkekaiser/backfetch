# Security

Backfetch will ask for access to your files and hold the key to your backups, so security
problems matter here more than usual.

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

- A program that runs under the same user account can read the storage keys while a backup runs, and
  the SSH key at any time. Use storage keys that are limited to one bucket, and a server account that
  is limited to the backup folder.
- Whoever has the recovery key and can reach the backup can read everything in it.
