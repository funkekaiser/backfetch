# CLAUDE.md

Instructions for AI coding assistants that work in this repo. The rules on data safety apply to
everyone.

Backfetch is a Mac backup app built around restic. **`docs/plan.md` is the source of truth** for
the design. Read it first, and update it when a finding changes the design. `docs/architecture.md`
says where code belongs, `CONTRIBUTING.md` how it is written.

## Rules

- Data safety and integrity come before everything else, including convenience and speed.
- restic does all storage, encryption, deduplication and pruning. Never reimplement those.
- Never report an incomplete backup as a success. Files that were deleted or moved while the backup
  ran do not make it incomplete, but they are mentioned.
- Never use `--exclude-cloud-files`: skipping those files is the problem Backfetch exists to solve.
- Always show gaps: what was missed, and what Backfetch does not cover.
- No secrets in logs or arguments, and none in files. The one exception is the SSH key for SFTP,
  which ssh can only read from a file.
- Test only on generated files. iCloud tests stay in `~/Documents/Backfetch Test/`. Never evict
  (remove the local copy, while the file itself stays in iCloud), move or change any other file.
- Remove test folders, scratch repos and test launchd jobs afterwards, including after a failure.
- Never change iCloud settings, take the Mac offline or grant permissions. Ask the maintainer.
- No personal data, host names or secrets in files or commits.
- Commit each finished step with a conventional commit message (`feat(core): …`).

## Notes

- Test iCloud behaviour from launchd, not only from a terminal: they can differ.
- No automatic test uses the real Keychain. Try it by hand, from the logged-in desktop session: it
  fails in an SSH session.

## Commands

`make help` lists the targets. `make gate` (lint and tests) must pass before every commit.
Run `make hooks` once per clone.
