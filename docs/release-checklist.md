# Release checklist

Automatic tests cannot answer the questions of macOS, evict real iCloud files or judge a window. So go through
this by hand before each release. Use generated files, except where it says otherwise.

## Before the tag

- [ ] The gate and the last weekly run of `stress` passed on GitHub. GitHub turns weekly runs off when a public
      repository had no commit for 60 days.
- [ ] Look for security fixes since the last release: in restic, Swift Argument Parser, and the actions that the workflows
      use. [Updating restic](../CONTRIBUTING.md#updating-restic) comes first if it has one.
- [ ] `make spike` passes: restic can still read iCloud-only files, also when launchd starts it.
- [ ] `README.md` and `docs/limits.md` describe what this version does and does not cover.
- [ ] The pictures in `README.md` still look like the app. If not, run `make screenshots` and copy `menu-complete-light.png`
      and `restore-one-light.png` from `build/screenshots` to `docs/images/menu-light.png` and `restore-light.png`, and the
      same for `dark`.
- [ ] `docs/PRIVACY.md` and the privacy page of the website are still true: does the app send or store anything new?

Then tag the commit on `main`. The tag is the only place for the version:

```sh
git tag v1.2.3
git push origin v1.2.3
```

The workflow `release` runs the gate, builds, waits for approval, signs, has Apple notarise the app and makes a
**draft** with `Backfetch-1.2.3.zip` and its checksum. Nobody else can see a draft.

**Before you approve the signing,** compare the commit of the tag with `main`, and read what has changed in `.github/` and
`scripts/` since the last release. The workflow comes from the tagged commit, so your approval is the last check:

```sh
git fetch origin && git log -1 v1.2.3 && git diff v1.2.2 v1.2.3 -- .github scripts
```

## With the app from the draft

Download it with a browser, because macOS checks only downloaded apps in full, and move it to Applications.

- [ ] It opens without a warning about its origin, also on a Mac that never had it. The settings show the right
      version, and the first launch works without a network.
- [ ] **Update:** install it over the previous version, with a backup that this version made. No question about
      the Keychain or folders comes again, the next backup is complete, and an old one can be restored.
- [ ] **Setup from the start,** best in a new user account: a disk, then a server or S3 storage. Print the
      recovery sheet. Refuse one folder: the backup is incomplete and names it. Allow it again.
- [ ] **Keychain:** showing the recovery sheet asks for Touch ID or the password. After a restart, the next hourly
      backup runs without a question. `backfetch restore` in Terminal asks too, and restores nothing after "Cancel".
- [ ] **iCloud:** put files into `~/Documents/Backfetch Test/`, evict them, and back up. They are in the backup,
      and only in iCloud again afterwards.
- [ ] **Three destinations:** back up to all, with new files that are only in iCloud, large ones too. One runs and the
      others wait for their turn. All become complete, and the next ones download nothing. Unplug one disk: the others go
      on, and the menu says which one it waits for. Remove the oldest: its job is gone, and its backups are still there.
- [ ] **Clicking through:** every window and menu item, light and dark, once with the keyboard only. Stop a
      backup, pull the disk out during one, turn "Open at login" off and on.
- [ ] **A big backup:** at least 100 GB and 200,000 generated files. A second one is quick, and the check and
      the clean-up come to an end. Note how long they take, and the estimate in setup too.
- [ ] **A real restore:** some folders, and everything into a new folder, as on a new Mac with only the recovery
      sheet, best on another Mac or in a new user account. Compare with `diff -r`.
- [ ] **Intel:** the tests only run on Apple processors. Make a backup and a restore on an Intel Mac, or say in
      the release notes that this was not tested.

Remove the test files, test backups and the test account. If something fails, delete the draft, fix it and use a new
version. Never move or delete a tag: the app links to the source code there. Otherwise, it depends on who the build is
for. Whenever you publish, keep the line about the source code in the release notes.

- **Only the maintainer:** leave it a draft. Nobody else can see it.
- **Testers:** write the release notes, tick **"Set as a pre-release"** and publish it. Send them the link to this
  release. The app asks GitHub for the
  [latest release](https://docs.github.com/en/rest/releases/releases#get-the-latest-release), which is never a draft or
  a pre-release, so nobody gets a notice about it.
- **Everybody:** write the release notes and publish it without that tick. The app then tells everybody with an older
  version.

Download links in the README and on the website always lead to `/releases/latest`, never to the list of all releases.
Otherwise somebody could get a test build by mistake.

## Setting up the signing, once

This needs a paid membership in the Apple Developer Program. Without the secrets, the workflow stops before
signing and makes no draft.

1. **Certificate:** create one of the type "Developer ID Application" in the Apple developer account. Export it
   with its private key from Keychain Access as a `.p12` file, with a long password of only letters and digits.
   Keep a copy of both in a safe place. Later versions need a certificate of the same team, otherwise macOS
   locks the app out of its Keychain items.
2. **Key for notarising:** in App Store Connect, under Users and Access > Integrations, create a team key with the
   role "Developer". The `.p8` file can only be downloaded once.
3. **Environment:** in the settings of the GitHub repository, create the environment `release` **before the first
   tag**. Add a required reviewer, allow deployments only from tags that match `v*`, and do not let administrators bypass
   these rules.
4. **Secrets:** add these to the environment, not to the repository, where every workflow could read them:

| Secret | Contents |
|---|---|
| `SIGNING_CERTIFICATE` | the `.p12` file as base64: `base64 -i certificate.p12` |
| `SIGNING_CERTIFICATE_PASSWORD` | its password |
| `NOTARY_KEY` | the text of the `.p8` file |
| `NOTARY_KEY_ID` | the ID of that key |
| `NOTARY_ISSUER` | the issuer ID, shown above the list of keys |

5. **Tags and `main`:** add a ruleset that lets only maintainers create tags that match `v*`, and nobody change or delete
   them. Add another one that forbids force pushes to `main`.
6. Delete the exported files from the Mac, except the safe copy.
