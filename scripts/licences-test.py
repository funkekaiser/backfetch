#!/usr/bin/env python3
"""Tests scripts/licences.py with a made-up restic, library, Swift package and font, and without the network."""
import base64
import hashlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile

sys.dont_write_bytecode = True
# In a Git hook these name this repo, and the made-up ones would be created in it.
for variable in [name for name in os.environ if name.startswith("GIT_")]:
    del os.environ[variable]
REPO = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
spec = importlib.util.spec_from_file_location("licences", f"{REPO}/scripts/licences.py")
licences = importlib.util.module_from_spec(spec)
spec.loader.exec_module(licences)

MIT = "Permission is hereby granted, free of charge, to any person.\n"
OWN = "Copyright 2020 Anna\n\n" + MIT
FOREIGN = "// Copyright (c) 2019 Somebody Else, Inc.\n// Permission is hereby granted by them.\n\npackage big\n"
FONT_OWNER = "Copyright 2016 The Big Font Authors (https://example.com/big-font)"


def zipped(files):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as archive:
        for name, text in files.items():
            archive.writestr(name, text)
    return data.getvalue()


def checksum(files):
    listing = "".join(f"{hashlib.sha256(files[name].encode()).hexdigest()}  {name}\n" for name in sorted(files))
    return "h1:" + base64.b64encode(hashlib.sha256(listing.encode()).digest()).decode()


class Licences(unittest.TestCase):
    def setUp(self):
        self.addCleanup(os.chdir, os.getcwd())
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        os.chdir(self.root)

        self.library = {
            "example.com/Big@v1.0.0/LICENSE": OWN,
            "example.com/Big@v1.0.0/big.go": FOREIGN,
            "example.com/Big@v1.0.0/own.go": "// Copyright (c) 2024 Anna. All rights reserved.\n\npackage big\n",
            "example.com/Big@v1.0.0/unused.go": "// Copyright 2011 Not Built In\n\npackage big\n",
        }
        restic = {"github.com/restic/restic@v9.0.0/LICENSE": "Copyright 2014 restic\n\n" + MIT}
        go = io.BytesIO()
        with tarfile.open(fileobj=go, mode="w:gz") as archive:
            for name, text in {"go/LICENSE": "Copyright 2009 Go\n", "go/PATENTS": "Patents\n",
                               "go/src/runtime/a.go": "package runtime\n"}.items():
                info = tarfile.TarInfo(name)
                info.size = len(text)
                archive.addfile(info, io.BytesIO(text.encode()))
        release = {"files": [{"filename": "go1.99.src.tar.gz", "sha256": hashlib.sha256(go.getvalue()).hexdigest()}]}
        self.network = {
            "https://proxy.golang.org/example.com/!big/@v/v1.0.0.zip": zipped(self.library),
            "https://proxy.golang.org/github.com/restic/restic/@v/v9.0.0.zip": zipped(restic),
            "https://sum.golang.org/lookup/github.com/restic/restic@v9.0.0":
                f"1\ngithub.com/restic/restic v9.0.0 {checksum(restic)}\n".encode(),
            "https://go.dev/dl/?mode=json&include=all": json.dumps([release]).encode(),
            "https://go.dev/dl/go1.99.src.tar.gz": go.getvalue(),
        }
        self.addCleanup(setattr, licences, "download", licences.download)
        licences.download = self.network.__getitem__

        self.put("scripts/fetch-restic.sh", "VERSION=9.0.0\n")
        self.put("LICENSE", "GPL\n")
        self.put("Package.swift", '.target(name: "Own", path: "Own")\n')
        self.put("packaging/restic-notices.txt", "For restic 9.0.0. Something else is in it.\n")
        self.put_restic(["example.com/Big"])
        self.put_font("BigFont")
        self.put("packaging/licences/BigFont.txt", FONT_OWNER + "\n\nOFL\n")
        self.put_packages(self.make_package("swift-thing"))
        licences.write()

    def put(self, path, contents):
        if os.path.dirname(path):
            os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as file:
            file.write(contents if isinstance(contents, bytes) else contents.encode())

    def text(self, path):
        with open(path, encoding="utf-8") as file:
            return file.read()

    def put_restic(self, names):
        """The same for each kind of processor, as in the real one."""
        entries = "".join(f"dep\t{name}\tv1.0.0\t{checksum(self.library)}\n" for name in names)
        files = ["/usr/local/go/src/runtime/a.go", "/restic/cmd/restic/main.go",
                 "/home/go/pkg/mod/golang.org/x/net@v1/a.go", "/home/go/pkg/mod/example.com/!big@v1.0.0/big.go",
                 "/home/go/pkg/mod/example.com/!big@v1.0.0/own.go"]
        one = (b"\xff Go buildinf:" + b"0" * 18 + b"\x06go1.99"
               + f"path\tgithub.com/restic/restic/cmd/restic\nmod\tgithub.com/restic/restic\t(devel)\t\n{entries}".encode()
               + b"\0" + "\0".join(files).encode() + b"\0")
        self.put("vendor/restic/restic", one * 2)

    def put_font(self, name, owner=FONT_OWNER):
        self.put(f"packaging/fonts/{name}.ttf", b"\0\1\0\0" + owner.encode("utf-16-be"))

    def make_package(self, name, files=None):
        """Returns its entry in Package.resolved."""
        folder = f".build/checkouts/{name}"
        for file, text in (files or {"LICENSE.txt": "Swift licence\n"}).items():
            self.put(f"{folder}/{file}", text)
        for arguments in (["init", "-q"], ["add", "."],
                          ["-c", "user.name=a", "-c", "user.email=a@example.com", "-c", "commit.gpgsign=false",
                           "-c", "core.hooksPath=/dev/null", "commit", "-qm", "a"]):
            subprocess.run(["git", "-C", folder, *arguments], check=True)
        revision = licences.git(folder, "rev-parse", "HEAD").decode().strip()
        return {"identity": name, "location": f"https://example.com/{name}.git",
                "state": {"version": "1.0.0", "revision": revision}}

    def put_packages(self, *pins):
        self.put("Package.resolved", json.dumps({"pins": pins}))

    def put_app(self):
        self.put("App.app/Contents/MacOS/Backfetch", b"\xcf\xfa\xed\xfe program")
        self.put("App.app/Contents/Helpers/restic", b"\xca\xfe\xba\xbe program")
        self.put("App.app/Contents/Resources/Fonts/BigFont.ttf", b"font")
        self.put("App.app/Contents/Resources/backfetch", "#!/bin/zsh\n")
        shutil.copytree("packaging/licences", "App.app/Contents/Resources/Licences")
        shutil.copy("LICENSE", "App.app/Contents/Resources/Licences/Backfetch.txt")

    def assertFails(self, message, action, *arguments):
        with self.assertRaises(SystemExit) as failure:
            action(*arguments)
        self.assertIn(message, str(failure.exception.code))

    # Collecting

    def test_everything_is_collected(self):
        credits = json.loads(self.text("packaging/licences/credits.json"))
        self.assertEqual(
            [(entry["kind"], entry["name"], entry["version"], entry["link"]) for entry in credits],
            [("program", "restic", "9.0.0", "https://restic.net"),
             ("libraries", "Go and the libraries in restic", "9.0.0", "https://go.dev"),
             ("package", "swift-thing", "1.0.0", "https://example.com/swift-thing.git"),
             ("font", "Big Font", None, "https://example.com/big-font")])
        self.assertEqual(self.text("packaging/licences/swift-thing.txt"), "Swift licence\n")
        self.assertIn("Copyright 2014 restic", self.text("packaging/licences/restic.txt"))
        text = self.text("packaging/licences/restic-libraries.txt")
        self.assertIn("\nGo go1.99: 1, 2\nexample.com/Big v1.0.0: 3, 4\nOthers: 5\n", text)
        self.assertIn("Something else is in it.", text)
        licences.check()

    def test_owners_in_source_code_are_named_unless_the_licence_does(self):
        text = self.text("packaging/licences/restic-libraries.txt")
        self.assertIn("Copyright (c) 2019 Somebody Else, Inc.\nPermission is hereby granted by them.\n", text)
        self.assertNotIn("2024 Anna", text)
        self.assertNotIn("Not Built In", text)

    def test_terms_are_kept_for_each_part_and_names_only_once(self):
        terms = "/* Copyright 1993 Sun\n * Permitted {} */\n"
        sources = [b"// Copyright 1999 Sun\n", terms.format("here").encode(), terms.format("there").encode(),
                   b"// Copyright 2001\n// Name On Next Line\n", b"// The copyright is explained elsewhere.\n"]
        self.assertEqual(
            licences.notices(sources, [OWN]),
            ["Copyright 1993 Sun\nPermitted here", "Copyright 1993 Sun\nPermitted there",
             "Copyright 2001\nName On Next Line"])

    def test_a_library_without_a_licence(self):
        self.library.pop("example.com/Big@v1.0.0/LICENSE")
        self.network["https://proxy.golang.org/example.com/!big/@v/v1.0.0.zip"] = zipped(self.library)
        self.put_restic(["example.com/Big"])
        self.assertFails("no licence found for example.com/Big v1.0.0", licences.write)

    def test_a_changed_download(self):
        for address, name in [("https://proxy.golang.org/example.com/!big/@v/v1.0.0.zip", "example.com/Big v1.0.0"),
                              ("https://go.dev/dl/go1.99.src.tar.gz", "go1.99.src.tar.gz")]:
            original = self.network[address]
            self.network[address] = zipped({"example.com/Big@v1.0.0/LICENSE": "Other terms\n"})
            self.assertFails(f"checksum mismatch for {name}", licences.write)
            self.network[address] = original

    def test_a_package_without_a_licence(self):
        self.put_packages(self.make_package("bare", {"README.md": "Hello\n"}))
        self.assertFails("no licence found for the Swift package bare", licences.write)

    def test_a_package_in_another_version(self):
        pin = self.make_package("other")
        pin["state"]["revision"] = "0" * 40
        self.put_packages(pin)
        self.assertFails("is not the version in Package.resolved", licences.write)

    def test_what_is_gone_is_removed(self):
        self.put_packages()
        licences.write()
        self.assertFalse(os.path.exists("packaging/licences/swift-thing.txt"))
        licences.check()

    # Checking

    def test_a_new_package(self):
        pins = json.loads(self.text("Package.resolved"))["pins"]
        self.put_packages(*pins, self.make_package("new"))
        self.assertFails("missing: new 1.0.0", licences.check)

    def test_a_package_that_was_updated_or_removed(self):
        pin = json.loads(self.text("Package.resolved"))["pins"][0]
        pin["state"]["version"] = "1.1.0"
        self.put_packages(pin)
        self.assertFails("missing: swift-thing 1.1.0\nnot used: swift-thing 1.0.0", licences.check)

    def test_a_package_that_the_list_of_packages_does_not_contain(self):
        for line in ('.package(path: "../mine")', '.package(name: "mine", path: "../mine")',
                     '.binaryTarget(name: "mine", url: "https://example.com/mine.zip")'):
            self.put("Package.swift", line)
            self.assertFails("Package.swift has a package from a folder or a finished program", licences.check)
            self.assertFails("Package.swift has a package from a folder or a finished program", licences.write)

    def test_a_font_without_a_licence_or_with_that_of_another(self):
        self.put_font("New", "Copyright 2020 New")
        self.assertFails("the font New.ttf has no licence", licences.check)
        self.put("packaging/licences/New.txt", FONT_OWNER + "\n")
        self.assertFails("does not begin with the copyright line that is in the font New.ttf", licences.check)

    def test_a_library_that_came_or_went(self):
        self.put_restic(["example.com/Big", "example.com/new"])
        self.assertFails("missing: example.com/new v1.0.0", licences.check)
        self.put_restic(["example.com/new"])
        self.assertFails("not in restic: example.com/Big v1.0.0", licences.check)

    def test_a_new_restic(self):
        self.put("scripts/fetch-restic.sh", "VERSION=9.1.0\n")
        self.assertFails("restic-notices.txt is not for restic 9.1.0", licences.check)
        self.assertFails("restic-notices.txt is not for restic 9.1.0", licences.write)
        self.put("packaging/restic-notices.txt", "For restic 9.1.0. Nothing.\n")
        self.assertFails("missing: restic 9.1.0", licences.check)

    def test_a_text_that_was_changed_or_is_missing(self):
        for file in ("restic.txt", "restic-libraries.txt", "swift-thing.txt", "BigFont.txt"):
            path = f"packaging/licences/{file}"
            original = self.text(path)
            self.put(path, original + "x")
            self.assertFails(f"changed: {path}", licences.check)
            self.put(path, original)
        os.remove("packaging/licences/restic.txt")
        self.assertFails("missing: packaging/licences/restic.txt", licences.check)

    def test_a_changed_notice(self):
        self.put("packaging/restic-notices.txt", "For restic 9.0.0. One more thing is in it.\n")
        self.assertFails("changed: packaging/restic-notices.txt", licences.check)

    def test_no_list_at_all(self):
        os.remove("packaging/licences/credits.json")
        self.assertFails("credits.json is missing", licences.check)

    def test_a_restic_that_cannot_be_read(self):
        self.put("vendor/restic/restic", b"something else")
        self.assertFails("cannot read the list of libraries", licences.check)

    # The app

    def test_a_complete_app(self):
        self.put_app()
        licences.check("App.app")

    def test_something_in_the_app_without_a_licence(self):
        for path in ("Helpers/helper", "Resources/Fonts/New.otf", "Resources/deep/down/lib.dylib",
                     "Frameworks/New.framework/Versions/B/Updater.app/Contents/MacOS/Updater"):
            self.put_app()
            self.put(f"App.app/Contents/{path}", b"\xcf\xfa\xed\xfe")
            self.assertFails(f"without a licence: Contents/{path}", licences.check, "App.app")
            shutil.rmtree("App.app")

    def test_a_licence_that_the_app_would_not_show(self):
        self.put("packaging/licences/helper.txt", "Terms\n")
        self.put_app()
        self.put("App.app/Contents/Helpers/helper", b"\xcf\xfa\xed\xfe")
        self.assertFails("credits.json, which scripts/licences.py writes, does not fit the app\n"
                         "without a licence: Contents/Helpers/helper", licences.check, "App.app")

    def test_a_framework_counts_as_one(self):
        self.put_packages(self.make_package("sparkle"))
        licences.write()
        self.put_app()
        self.put("App.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate", b"\xcf\xfa\xed\xfe")
        licences.check("App.app")

    def test_a_licence_that_is_not_in_the_app(self):
        for file, message in [("restic.txt", "missing: App.app/Contents/Resources/Licences/restic.txt"),
                              ("credits.json", "the app has another credits.json, or none"),
                              ("Backfetch.txt", "the app does not contain our own licence")]:
            self.put_app()
            os.remove(f"App.app/Contents/Resources/Licences/{file}")
            self.assertFails(message, licences.check, "App.app")
            shutil.rmtree("App.app")


class ThisRepo(unittest.TestCase):
    def test_is_up_to_date(self):
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(REPO)
        licences.check()


if __name__ == "__main__":
    unittest.main()
