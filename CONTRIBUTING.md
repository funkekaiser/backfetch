# Working on Backfetch

Bug reports and ideas are welcome. Report security problems as described in [SECURITY.md](SECURITY.md).

Outside code contributions are not accepted yet, because the project is at an early stage. Once they
are, whoever contributes licenses the work under this project's licence (GPL-3.0 or any later version)
and confirms that they have the right to do so.

## Setup

You need a Mac with macOS 15 or later, Xcode with Swift 6, and `brew install shellcheck rclone samba`. rclone
plays the SFTP and S3 server in the tests, and Samba the server with shared folders. Without them, those tests are skipped.
`TEST_SAMBA` can name another folder with Samba.

```sh
make hooks    # once per clone: checks before each commit and push
make gate     # everything a commit on main must pass
make app      # builds build/Backfetch.app
make help     # all targets

swift run Backfetch --demo    # the app with made-up data; it touches none of your files
scripts/try-out.sh start      # the app with made-up files and real backups, see docs/try-out.md
scripts/try-volume.sh         # made-up backups as a volume in Finder
scripts/try-share.sh          # a real server with a shared folder, see docs/try-share.md
make screenshots              # every window as a picture, in build/screenshots
```

Read [docs/plan.md](docs/plan.md) for the goals and [docs/architecture.md](docs/architecture.md)
for where code belongs.

## Code

- `make fmt` settles all questions of layout.
- Put decisions in `BackfetchCore` as plain functions on values. Put side effects in
  `BackfetchEngine`.
- Handle every error or pass it on. No `try!` or force unwraps. `try?` only where failure is an
  expected answer, not a problem.
- Comments say why, not what. Public declarations get one line of documentation.
- A message for users says what happened, whether their backups are safe, and what they can do now, in short and
  plain words. Never guess a cause: if it is unknown, say so and name the most useful next step. The words of restic
  or macOS only go into the details (`Explanation`, `DetailedError`). The menu and notifications show only the first
  paragraph: about three sentences, the most important first.
- No code for later. Add an option, protocol or target when something uses it.

## Libraries

Prefer a well-kept library to our own version of something that is easy to get wrong. Every package
runs with access to all of the user's files, though, so it has to pass this test:

- it replaces delicate or substantial code, not a few lines
- it is actively maintained by Apple or an established project, and brings few packages with it
- its version is pinned in `Package.resolved`, and updates are read before they are taken
- its licence is compatible with GPL-3.0. After adding or updating a package, run `make licences`
- the reason is in the decisions table in `docs/architecture.md`

A font needs its licence in `packaging/licences/<name of the font file>.txt`, then `make licences`. A new
program in the app needs a line in `scripts/licences.py` wherever restic has one.

## Tests

- Every rule that protects data has a test that fails when the rule is broken.
- Tests use temporary folders and need the network only once, to download restic. Core tests start
  no processes; engine tests run the real restic. Test parsers on real, captured output with
  neutral paths, in `Tests/*/Fixtures/`.
- `make test` puts the temporary folders on a disk in memory, because the tests otherwise mostly wait for the
  SSD. `scripts/test.sh --filter <name>` does the same for a few tests, and plain `swift test` works too.
- If you change how backups are labelled or removed, also run `make stress` for a while. It prints the
  seed and the history of what it finds; `make stress FIRST=<seed> SEEDS=1` repeats it. GitHub runs it
  every week with new seeds, which are in its log.
- Fix a bug by first writing the test that shows it.
- GitHub tests with Swift 6.3, which is stricter than later versions in one case: the tasks of a group cannot share a
  local `Mutex` or `Atomic`. Put it in a small `Sendable` class.
- Tests with real iCloud files use only `~/Documents/Backfetch Test/` and clean up after themselves.

## Commits

[Conventional commits](https://www.conventionalcommits.org): `feat(core): …`, `fix(engine): …`,
`docs: …`. One finished step per commit, and the gate passes on each. No personal data, host names
or secrets; `make lint` checks for the obvious ones.

## Updating restic

1. Download `SHA256SUMS`, `SHA256SUMS.asc` and the two `darwin` files from restic's release page.
2. Check the signature: `gpg --verify SHA256SUMS.asc SHA256SUMS`. The key must be the one that restic
   names in its documentation: `CF8F 18F2 8445 7597 3F79 D4E1 91A6 868B D3F7 A907`. This was done for
   0.20.0.
3. Put the version and the four SHA-256 values into `scripts/fetch-restic.sh`: two from
   `SHA256SUMS`, and two computed from the unpacked files.
4. Look at each part of `packaging/restic-notices.txt` again: is it still in restic, in which version, and does restic
   contain other code whose owner it does not name in full? Then put the new version into its first line. Run
   `make licences` and look at the changes in `packaging/licences`.
5. Run `make restic`, `make gate` and `make spike`. Capture new fixtures if the output changed.
