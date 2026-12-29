# Entry point for everything. `make gate` is what every commit on main must pass.
.DEFAULT_GOAL := help
.PHONY: help build app test stress fmt lint gate screenshots icon hooks restic licences spike clean

SWIFT_DIRS := Package.swift Sources Tests
SHELL_FILES := $(wildcard scripts/*.sh spike/*.sh) $(wildcard .githooks/*) packaging/backfetch
STRICT := -Xswiftc -warnings-as-errors

help:  ## list targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

build:  ## compile; warnings are errors
	swift build $(STRICT)

app:  ## build build/Backfetch.app (SIGN_ID=<name of a certificate>, VERSION=, ARCHS=)
	scripts/build-app.sh

test: restic  ## run all tests (with the real restic, in temporary folders)
	scripts/licences-test.py
	scripts/test.sh $(STRICT)

stress: restic  ## run many long random histories (SEEDS=, FIRST=, STEPS=, THREADS=)
	STRESS_SEEDS=$(or $(SEEDS),40) STRESS_FIRST=$(or $(FIRST),1000) STRESS_STEPS=$(or $(STEPS),150) \
	  STRESS_THREADS=$(or $(THREADS),20) scripts/test.sh $(STRICT) --filter RandomHistoryTests

fmt:  ## format the Swift code
	swift format format --in-place --parallel --recursive $(SWIFT_DIRS)

lint:  ## check formatting, Swift rules, shell scripts and private data
	swift format lint --strict --parallel --recursive $(SWIFT_DIRS)
	shellcheck $(SHELL_FILES)
	scripts/check-private.sh

gate: lint test  ## everything a commit must pass

screenshots:  ## draw every window with made-up data into build/screenshots
	rm -rf build/screenshots
	swift run $(STRICT) Backfetch --screenshots build/screenshots

icon:  ## make art/AppIcon.icns again after a change to the drawing
	swift run $(STRICT) Backfetch --icon build/AppIcon.iconset
	mkdir -p art
	iconutil --convert icns --output art/AppIcon.icns build/AppIcon.iconset
	rm -rf build/AppIcon.iconset

hooks:  ## turn on the git hooks for this clone
	git config core.hooksPath .githooks

restic:  ## download the pinned restic, if it is not there yet
	scripts/fetch-restic.sh

licences: restic  ## collect all licences again, after a change of restic, a Swift package or a font
	swift package resolve
	scripts/licences.py

spike:  ## rerun the iCloud proof (needs iCloud Drive; about a minute)
	spike/run.sh

clean:  ## remove Swift build output (keeps restic, the app and the spike helper)
	swift package clean
