#!/usr/bin/env python3
"""Collects the licences of everything that is built into the pinned restic: Go itself and its libraries.

    scripts/restic-licences.py           writes packaging/restic-libraries.txt (needs the network)
    scripts/restic-licences.py --check   fails if that file does not belong to vendor/restic/restic

A Go program contains the list of its libraries, with a checksum for the source code of each. So the list
cannot be out of date, and every download is checked.
"""
import base64
import hashlib
import io
import os
import re
import sys
import urllib.request
import zipfile

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
RESTIC = "vendor/restic/restic"
OUTPUT = "packaging/restic-libraries.txt"
LICENCE_FILE = re.compile(r"(licen[cs]e|copying|copyright|notice|patents)([-_.].*)?", re.IGNORECASE)
SOURCE_CODE = (".go", ".py", ".js", ".h", ".c", ".s")
LINE = "=" * 80


def libraries():
    """{(name, version): checksum} from the binary for each processor. Go itself has no checksum."""
    with open(RESTIC, "rb") as file:
        binary = file.read()
    found = {}
    # The header has 32 bytes. After it come the length of Go's version and the version.
    versions = re.findall(rb"\xff Go buildinf:.{18}[\x00-\x7f](go[0-9][0-9.]*)", binary, re.DOTALL)
    lists = re.findall(
        rb"path\tgithub\.com/restic/restic/cmd/restic\nmod\t[^\n]*\n((?:(?:dep|=>)\t[^\n]*\n)+)", binary)
    if len(versions) != 2 or len(lists) < 2:
        sys.exit(f"error: cannot read the list of libraries in {RESTIC}")
    for version in versions:
        found[("Go", version.decode())] = None
    for entries in lists:
        for entry in entries.decode().splitlines():
            kind, name, version, checksum = entry.split("\t")
            if kind != "dep" or not checksum.startswith("h1:"):
                sys.exit(f"error: a replaced library or one without a checksum is not supported: {entry}")
            found[(name, version)] = checksum
    return found


def download(url):
    with urllib.request.urlopen(url, timeout=60) as answer:
        return answer.read()


def licences_of_go(version):
    address = f"https://raw.githubusercontent.com/golang/go/{version}"
    return [download(f"{address}/{name}") for name in ("LICENSE", "PATENTS")]


def licences_of(name, version, checksum):
    # Go's rule for addresses: a capital letter becomes "!" and the small one.
    escaped = re.sub("[A-Z]", lambda letter: "!" + letter.group().lower(), f"{name}/@v/{version}")
    archive = zipfile.ZipFile(io.BytesIO(download(f"https://proxy.golang.org/{escaped}.zip")))
    names = sorted(archive.namelist())
    # Go's checksum of a library: the SHA-256 of a list with the SHA-256 of each file.
    listing = "".join(f"{hashlib.sha256(archive.read(file)).hexdigest()}  {file}\n" for file in names)
    if checksum != "h1:" + base64.b64encode(hashlib.sha256(listing.encode()).digest()).decode():
        sys.exit(f"error: checksum mismatch for {name} {version}")
    # Also in subfolders, because some libraries contain parts of others.
    files = [file for file in names
             if LICENCE_FILE.fullmatch(file.rsplit("/", 1)[-1]) and not file.lower().endswith(SOURCE_CODE)]
    return [archive.read(file) for file in files]


def write():
    texts = []
    listing = []
    for (name, version), checksum in sorted(libraries().items()):
        found = licences_of_go(version) if name == "Go" else licences_of(name, version, checksum)
        numbers = []
        for data in found:
            text = "\n".join(line.rstrip() for line in data.decode("utf-8-sig").splitlines()).strip("\n")
            if not text:
                continue
            if text not in texts:
                texts.append(text)
            number = texts.index(text) + 1
            if number not in numbers:
                numbers.append(number)
        if not numbers:
            sys.exit(f"error: no licence found for {name} {version}")
        listing.append(f"{name} {version}: {', '.join(map(str, numbers))}\n")
    with open(OUTPUT, "w", encoding="utf-8") as file:
        file.write("restic contains Go and these libraries. The numbers name the texts below that belong to each.\n"
                   "The source code of a library is at https://proxy.golang.org/<name>/@v/<version>.zip, with\n"
                   "\"!\" and the small letter for each capital letter. That of Go is at https://go.dev/dl/.\n\n")
        file.writelines(listing)
        for number, text in enumerate(texts, 1):
            file.write(f"\n{LINE}\nText {number}\n{LINE}\n\n{text}\n")
    print(f"{OUTPUT}: {len(listing)} entries, {len(texts)} texts")


def check():
    try:
        with open(OUTPUT, encoding="utf-8") as file:
            head, *parts = re.split(rf"\n{LINE}\nText (\d+)\n{LINE}\n", file.read())
    except FileNotFoundError:
        sys.exit(f"error: {OUTPUT} is missing. Run: make licences")
    texts = {number for number, text in zip(parts[::2], parts[1::2]) if text.strip()}
    listed = {}
    for name, version, numbers in re.findall(r"^(\S+) (\S+): ([\d, ]+)$", head, re.MULTILINE):
        listed[(name, version)] = set(numbers.split(", "))
    wanted = set(libraries())
    problems = [f"missing: {name} {version}" for name, version in sorted(wanted - set(listed))]
    problems += [f"not in restic: {name} {version}" for name, version in sorted(set(listed) - wanted)]
    problems += [f"without its text: {name} {version}"
                 for (name, version), numbers in sorted(listed.items()) if not numbers <= texts]
    if problems:
        sys.exit("\n".join([f"error: {OUTPUT} does not belong to this restic. Run: make licences"] + problems))


if sys.argv[1:] == ["--check"]:
    check()
elif not sys.argv[1:]:
    write()
else:
    sys.exit(__doc__)
