# Privacy

Backfetch has no account, no ads and no usage statistics. We never receive your files, your recovery key or your
passwords.

## What leaves your Mac

**Your backups** go only to the places you choose: a disk, a server or cloud storage. The contents and names of your files
and folders are encrypted on your Mac first. Whoever has the disk, or runs the server or storage, can still see:

- how much is stored, and when it was added or removed
- the name of your user account and of your Mac when the backup location was set up, which are stored there unencrypted
- for a server or cloud storage: your internet address (IP address), the user name or access key ID you use there, and
  technical details such as the type of program

If you use a storage provider, its own privacy rules apply.

**A question about new versions.** While Backfetch is open, it asks GitHub at most once a day for the latest version, from
the first start on. GitHub sees your IP address, the time and the name "Backfetch". The question contains nothing about
you, your Mac, your files or the version you have. We don't get to see these requests.

Backfetch is open as long as its dog is in the menu bar, also without a window. After setup it opens at every login,
unless you turn that off in its settings. The question itself cannot be turned off at the moment, but it is not asked
while Backfetch is closed. Your hourly backups still run then.

**Links** to GitHub and to other projects open in your browser, and only when you click them.

**What macOS does.** To back up files that are only in iCloud, Backfetch has macOS download them from Apple. If Backfetch
crashes, macOS may write a report. Whether Apple gets it depends on your choice in System Settings, under
Privacy & Security. Backfetch itself sends no reports.

## What stays on your Mac

- Your settings, the choices of a setup that you have not finished, and the results of the last backups, in
  `~/Library/Application Support/Backfetch`. They can include the names of files that could not be backed up. For a server,
  the SSH key is there too.
- A log of when backups, checks and clean-ups began, how they ended, which problems there were, and when you turned
  Backfetch off or on again, with the versions of Backfetch and macOS. It is the file `log.txt` in the same folder, and "Show Log" at the end of the settings opens it. It
  contains no names of files, folders, servers or users, and no keys. It never gets larger than 500 KB: the oldest lines
  go first. Backfetch never sends it to anybody. If you turn on "App data", it is also in your encrypted backups, like
  the rest of this folder except the SSH key.
- Encrypted working copies of parts of the backup, in `~/Library/Caches/Backfetch`.
- While you browse backups in Finder: readable copies of the files that you or your programs open there, in a temporary
  folder that only your user account can open. They are only kept for a short time, and are gone once the backups are
  ejected. After a crash, some can stay until you open Backfetch again.
- Your recovery key and the keys for cloud storage, in the login keychain of your Mac. Backfetch does not sync them to
  iCloud.
- Small files in `~/Library/LaunchAgents`, so that macOS starts the backups.
- When Backfetch last asked for a new version, and the answer, in its preferences.

If you delete the app, all this and your backups stay until you delete them.
[Removing Backfetch](removing.md) says how.

**The recovery sheet** shows your recovery key and where the backup is. Whoever has it and can reach the backup can read
your files. Backfetch only passes it on to macOS for printing. Keep it somewhere safe.

## Why, how long, and your rights

The question to GitHub is there so that you hear about new versions, also those that fix mistakes. The law calls this a
legitimate interest (GDPR, Article 6(1)(f)). We store nothing from it. GitHub is a US company, so your IP address may be
handled in the US. GitHub's [privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement)
describes that, and says that it takes part in the EU-US Data Privacy Framework.

You can ask us for a copy of your data, have it corrected, deleted or handed over to you, and limit or object to its use.
Usually we have none, unless you wrote to us. You can also complain to a data protection authority.

Who is responsible and how to reach us is on [backfetch.app/privacy](https://backfetch.app/privacy).
