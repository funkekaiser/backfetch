# Backing up to your own server or NAS

Backfetch can back up to a Synology, a Linux server and most other machines that offer SFTP, a way to move files over an
encrypted connection. On a QNAP, [we advise against it](#qnap). Shared folders (SMB) are not supported yet.

> [!NOTE]
> **Nobody has tried these steps on real devices yet.** They come from the makers' own guides, for Synology those of DSM 7, read in
> December 2026, and from how Backfetch works. Menus can have other names in your version. Keep your existing backup, and
> please [tell us](https://github.com/funkekaiser/backfetch/issues) what was different.

You do five things, in this order:

1. On the server: turn on SFTP, and make a folder and a user only for Backfetch ([Synology](#synology) or
   [Linux](#a-linux-server)).
2. In Backfetch: [type in the server](#what-to-type-into-backfetch) and copy the key that it shows.
3. On the server: add that key.
4. In Backfetch: continue, and [set a size limit](#the-size-limit).
5. On the server: [turn on snapshots](#snapshots-protect-the-backups-from-being-deleted), so that nobody can delete your
   backups from the Mac.

**Before you begin**

- Let your router always give the server the same address, or use its name. If the address changes all the same,
  [enter the new one](#if-something-changes-on-the-server). Your backups stay.
- Do this at home, in the same network as the server. Don't open the server to the internet for Backfetch. If you want
  backups on the road too, use a VPN.

## What to type into Backfetch

In the setup, choose "Server (SFTP)". If Backfetch is set up already, click + under "Backup locations" in Settings first.

| Field | What to enter |
|---|---|
| **Server** | Its name or address, such as `nas.local` or `192.0.2.20`, without `sftp://` and without the port |
| **Port** | `22`, unless you chose another one on the server |
| **User name** | The user that you made for Backfetch. Only letters without accents, digits, dots, hyphens and underscores work |
| **Folder** | A new folder for this Mac, such as `/backfetch/mac`. Backfetch makes it. The sections below say how it begins on your server |

A folder that begins with `/` is counted from the top of what this user can see. Without the `/`, it is inside the user's home
folder. Each Mac needs a folder of its own.

There is no field for a password. Backfetch logs in with a key instead:

1. Click "Connect". Backfetch shows one long line, its key. Click "Copy", and add the line on the server as described below.
   The window can stay open meanwhile. If you close it, "Connect" shows the same line again. Later, it is in Settings:
   click the location, then "Edit Login…" and "Copy SSH Key".
2. Compare the fingerprint, a line that begins with `SHA256:`, with that of the server. Your provider or whoever runs the
   server can tell you. On most Linux servers, this command shows it:

   ```sh
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```

   We found no page in Synology's guides that says where to see it. If you cannot compare it, nothing proves that it is
   really your server. In your own network at home, that is a small risk. Anywhere else, don't go on.
3. Tick "I have added the line, and the fingerprint is the same", and click "Continue". There is no other way to go on, so
   without comparing you confirm something that you could not check. Backfetch now logs in for the first time and makes the
   folder. If something is wrong, it says so here.

## Synology

You need to be an administrator of the NAS.

**Prepare the NAS**

1. **Turn on SFTP:** in Control Panel > File Services > FTP, tick "Enable SFTP service" and click "Apply".
   ([Synology's page](https://kb.synology.com/en-global/DSM/help/DSM/AdminCenter/file_ftp_sftp?version=7))
2. **Turn on home folders,** because the key goes there: in Control Panel > User & Group > Advanced, tick "Enable user home
   service" and click "Apply".
   ([Synology's page](https://kb.synology.com/en-global/DSM/tutorial/user_enable_home_service))
3. **Make a shared folder** only for the backups, for example `backfetch`, in Control Panel > Shared Folder. Put it on a volume with
   the Btrfs file system if you can: snapshots need that. Untick "Enable Recycle Bin", which is on at first. Otherwise the
   NAS may keep everything that Backfetch removes, and fill up.
   ([Synology's page](https://kb.synology.com/en-global/DSM/help/DSM/AdminCenter/file_share_recycle?version=7))
4. **Make a user** only for Backfetch: Control Panel > User & Group > User > "Create".
   ([Synology's page](https://kb.synology.com/en-global/DSM/help/DSM/AdminCenter/file_user_create?version=7))
   - Give it a long random password, and do not put it into the group `administrators`.
   - Shared folders: "Read/Write" for the new folder, "No access" for all others. Leave `homes` as it is: with "No access"
     there, the user could not reach its own home folder.
   - Quota: none, or more than the size limit that you will set in Backfetch.
   - Applications: allow SFTP. Until the key is in place, also allow the DSM desktop and File Station. Deny the rest.

**Add the key**

1. Make a file with the key on your desktop. The order matters, because copying this line replaces what you copied before:
   1. Open the app Terminal on the Mac and paste this line, but don't press Return yet.

      ```sh
      pbpaste | tee ~/Desktop/authorized_keys
      ```

   2. Click "Copy" in Backfetch.
   3. Go back to Terminal and press Return. It shows what is in the file now. That must begin with `ssh-ed25519`. A `%` at the
      end does not matter. If you see something else, do these three steps again.

2. Log in to the NAS in a browser as the new user, and open File Station.
3. Open the folder `home`, make a folder named `.ssh` in it (with the dot), and upload the file into that.
4. Go on in Backfetch. The folder is `/backfetch/mac`: the name of the shared folder, then a new name for this Mac. **Leave out
   `/volume1`,** also if you see it elsewhere: [Synology shows other paths over SFTP](https://restic.readthedocs.io/en/stable/faq.html#creating-new-repository-on-a-synology-nas-via-sftp-fails).
5. Once Backfetch goes on to the next page, deny this user the DSM desktop and File Station again, in Control Panel >
   Application Privileges. Delete the file on your desktop.

**If the NAS does not accept the key,** the usual reason is that other users could change the folders it is in. The new user can
correct that from Terminal on the Mac. Use your own user name and address, and the password of that user:

```sh
sftp -P 22 backfetch@nas.local
```

If it asks whether to continue connecting, compare the fingerprint with the one that Backfetch shows, and type `yes`. Then enter
these lines one by one. The first one shows the folders as Backfetch will see them:

```text
ls /
chmod 755 /home
chmod 700 /home/.ssh
chmod 600 /home/.ssh/authorized_keys
bye
```

Synology describes [logging in with a key](https://kb.synology.com/en-global/DSM/tutorial/How_to_log_in_to_DSM_with_key_pairs_as_admin_or_root_permission_via_SSH_on_computers)
only for administrators. We expect it to work for other users too, but could not confirm it. Don't make the user of Backfetch an
administrator, even if it does not work otherwise: then its key could reach the whole NAS.

## QNAP

**We do not recommend SFTP on a QNAP.** SFTP there is a part of SSH, and QNAP says that
[only administrators can log in with SSH](https://docs.qnap.com/operating-system/qts/5.2.x/en-us/configuring-ssh-connections-928DF42B.html).
So Backfetch would need the login of an administrator:

- A user that can reach only one folder is not possible this way.
- Whoever takes over your Mac could use the key to get into the whole NAS, and perhaps delete its snapshots too.

A disk that you connect to the Mac is the better choice for now. So there are no steps for a QNAP here.

## A Linux server

For Debian and Ubuntu. Others are similar. SFTP is a part of the SSH server, so if you can log in with `ssh`, it is most likely there
already. Keep a second connection open until everything works, so that a mistake cannot lock you out.

1. Make a user without a password, and a folder for the backups. If they should go to another disk, use a folder there instead of
   `/srv/backfetch`.

   ```sh
   sudo adduser --disabled-password backfetch
   sudo mkdir -p /srv/backfetch/backups
   sudo chown backfetch:backfetch /srv/backfetch/backups
   sudo chmod 700 /srv/backfetch/backups
   ```

2. Add the key. Enter these commands one by one. The second one opens an editor. Only then click "Copy" in Backfetch, also if you
   did before, because copying a command replaces it. Paste the line into the editor, check that it begins with `ssh-ed25519`, then
   save and close the editor.

   ```sh
   sudo mkdir -p /home/backfetch/.ssh
   sudo nano /home/backfetch/.ssh/authorized_keys
   sudo chown -R backfetch:backfetch /home/backfetch/.ssh
   sudo chmod 700 /home/backfetch/.ssh
   sudo chmod 600 /home/backfetch/.ssh/authorized_keys
   ```

3. Let this user reach only that folder. Make the file `/etc/ssh/sshd_config.d/backfetch.conf` with:

   ```text
   Match User backfetch
       ChrootDirectory /srv/backfetch
       ForceCommand internal-sftp
       PasswordAuthentication no
       DisableForwarding yes
   ```

   `/srv/backfetch` itself and all folders above it must belong to `root`, and nobody else may write there. Otherwise the server
   refuses the login. ([What these settings mean](https://man.openbsd.org/sshd_config))

4. Check the settings and load them. If the first command prints an error, correct that before you go on.

   ```sh
   sudo sshd -t
   sudo systemctl reload ssh
   ```

5. In Backfetch, the folder is `/backups/mac`. This user no longer sees the `/srv/backfetch` in front of it.

## The size limit

Backfetch asks "How much space may the backups use?" and suggests twice the size of your files. When the limit is reached, it
removes the oldest backups, but always keeps one for each of the last 30 days that have one.

- **Choose clearly less than the free space on the server.** Snapshots need room too: they keep what Backfetch removes until they
  are deleted themselves. Look at the free space now and then in the first weeks.
- If the server is full, or a quota is reached, before the limit is, backups fail and Backfetch removes nothing.
- You can change the limit later: click the location in Settings.

## Snapshots protect the backups from being deleted

Backfetch has to be able to delete old backups. So a harmful program on your Mac could use its key to delete all of them. What
helps is a copy that this key cannot reach: **snapshots, which the server makes by itself.** They remember what a folder looked
like at some time.

Take one each day and keep them for at least two weeks, so that you have time to notice. They only help if the Mac cannot
delete them:

- The user of Backfetch must not be an administrator.
- Don't save the administrator's password on this Mac, also not in the browser. Turn on two-factor login if the server has it.

**Synology:** Install the package Snapshot Replication. Under Snapshots, select the shared folder, then Settings > Schedule >
"Enable snapshot schedule". "Retention" says how long they are kept. This needs a volume with Btrfs.
([Synology's page](https://kb.synology.com/en-global/DSM/help/SnapshotReplication/snapshots?version=7))

Some models with DSM 7.2 or later also have "Enable immutable snapshots": for the time you choose, nobody can delete those, not
even an administrator. ([Synology's page](https://kb.synology.com/en-global/DSM/tutorial/what_is_an_immutable_snapshot))

**Linux:** With the file systems Btrfs or ZFS, a program such as [snapper](http://snapper.io) (Btrfs) or
[sanoid](https://github.com/jimsalterjrs/sanoid) (ZFS) can take them. With the settings above, the user of Backfetch cannot reach
them if they are outside `/srv/backfetch/backups`, or read-only.

**If your backups were deleted:** first click "Turn Backfetch Off…" in its settings. Then log in to the server from another
computer and restore the snapshot, best into a new folder. "Restore from an Existing Backup…" in Backfetch opens it with your
recovery key.

Snapshots are on the same disks as the backups. They do not help if the server breaks, burns or is stolen, so have a second
backup location.

## If something changes on the server

If the server has a new address, port, user or key, click the location in Settings, then "Edit Login…". Backfetch tries the new
login first, and only saves it if it finds the same backups as before. If the server shows another key, compare the
fingerprint again.

The folder cannot be changed there. If you move the backups to a new server, put them in a folder with the same path. Without a
`/` at the beginning, this path is counted from the home folder of the user, so for another user it is another folder.

**Keep the old server until Backfetch has checked the backups on the new one.** Something can be missing in a copy. The check
comes right after the next backup, and the log in the settings then says “Check ended: no damage found.” Restore a few files as a test too.

Your printed recovery sheet still names the old server afterwards. Print a new one.

## If it does not work

| What Backfetch says | What to check |
|---|---|
| "No SSH server answered at …" | Is SFTP turned on? Are address and port right? Are the Mac and the server in the same network? |
| "The server does not accept the SSH key of Backfetch", or "Backfetch could not connect to the server" | Is the user name right? Is the line from "Copy SSH Key" under "Edit Login…" in the file on the server? Does the file begin with `ssh-ed25519`? Is the file named exactly `authorized_keys`, without `.txt`? Is it in the folder `.ssh` in the home folder of that user? Can others write in these folders? |
| "The server does not give Backfetch access to the backup folder, or to something in it" | May the user write in the shared folder, or on Linux in the folder with the backups? Does the path in Backfetch begin as described for your server? |
| "The server did not make the folder for the backups, and does not say why" | Does the path begin as described for your server, on a Synology without `/volume1`? Is the shared folder there, with exactly this name? Is there free space on the server, also within the quota of the user? |
| "Something went wrong while Backfetch worked with this backup location, and it does not know why" | Is there free space on the server, also within the quota of the user? The details below the message have the words of the server |
| "The server shows another key than before" | Was the server set up anew? Then click the location in Settings, and "Edit Login…" to confirm the new key. If you don't know why, don't go on. |
