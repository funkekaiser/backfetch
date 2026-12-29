#!/usr/bin/env python3
"""Collects the licences of everything that is in the app: restic, Go and the libraries in restic, Swift packages, fonts.

    scripts/licences.py                 writes packaging/licences (needs the network)
    scripts/licences.py --check         fails if something has no licence there, or if it is out of date
    scripts/licences.py --check <app>   also looks at each program and font in that app

What there is to credit is read from the things themselves, so nothing can be forgotten:

- A Go program contains the list of its libraries, with a checksum for the source code of each, and the names of all
  source files in it. Some of those name somebody else in a comment. That is collected too.
- Package.resolved lists the Swift packages.
- Each font in packaging/fonts needs packaging/licences/<name of the font>.txt, put there by hand.

What restic contains but nobody says in a way that can be found is in packaging/restic-notices.txt, written by hand.
The app shows packaging/licences/credits.json.
"""
import base64
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import urllib.request
import zipfile

RESTIC = "vendor/restic/restic"
FOLDER = "packaging/licences"
CREDITS = f"{FOLDER}/credits.json"
FONTS = "packaging/fonts"
NOTICES = "packaging/restic-notices.txt"
LICENCE_FILE = re.compile(r"(licen[cs]e|copying|copyright|notice|patents)([-_.].*)?", re.IGNORECASE)
SOURCE_CODE = (".go", ".py", ".js", ".h", ".c", ".s", ".swift")
FONT_FILE = (".ttf", ".otf", ".ttc", ".woff", ".woff2")
PROGRAM = (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")
LINE = "=" * 80


def read(path):
    with open(path, "rb") as file:
        return file.read()


def tidy(data):
    """The text without what cannot be seen."""
    return "\n".join(line.rstrip() for line in data.decode("utf-8-sig").splitlines()).strip("\n")


# What is there


def restic_version():
    return re.search(r"^VERSION=(\S+)$", read("scripts/fetch-restic.sh").decode(), re.MULTILINE)[1]


def libraries(binary):
    """{(name, version): checksum} from the binary for each processor. Go itself has no checksum."""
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


def source_files(binary):
    """The source files in the binary: "go/src/…", "restic/…" and "<name>@<version>/…"."""
    found = set()
    for path in re.findall(rb"\x00(/[\x21-\x7e]+\.(?:go|s))(?=\x00)", binary):
        path = path.decode()
        if "/pkg/mod/" in path:
            found.add(path.split("/pkg/mod/", 1)[1])
        elif "/go/src/" in path:
            found.add("go/src/" + path.split("/go/src/", 1)[1])
        elif path.startswith("/restic/"):
            found.add(path[1:])
    for start in ("go/src/runtime/", "restic/cmd/restic/", "golang.org/x/"):
        if not any(file.startswith(start) for file in found):
            sys.exit(f"error: cannot read the names of the source files in {RESTIC}")
    return found


def packages():
    """[(name, version, address, revision)]"""
    # Package.resolved does not contain these.
    if re.search(r"\.package\([^()]*\bpath:|\.binaryTarget\(", read("Package.swift").decode()):
        sys.exit("error: Package.swift has a package from a folder or a finished program. Nothing would notice their licences")
    pins = json.loads(read("Package.resolved"))["pins"]
    return [(pin["identity"], pin["state"].get("version") or pin["state"]["revision"], pin["location"],
             pin["state"]["revision"]) for pin in pins]


def fonts(folder=FONTS):
    return sorted(name for name in os.listdir(folder) if name.lower().endswith(FONT_FILE))


# Collecting


def download(url):
    with urllib.request.urlopen(url, timeout=60) as answer:
        return answer.read()


def escaped(name):
    # Go's rule for addresses: a capital letter becomes "!" and the small one.
    return re.sub("[A-Z]", lambda letter: "!" + letter.group().lower(), name)


def source_of_go(version):
    """{path: contents}. The paths begin with "go/"."""
    name = f"{version}.src.tar.gz"
    releases = json.loads(download("https://go.dev/dl/?mode=json&include=all"))
    checksums = [file["sha256"] for release in releases for file in release["files"] if file["filename"] == name]
    archive = download(f"https://go.dev/dl/{name}")
    if checksums != [hashlib.sha256(archive).hexdigest()]:
        sys.exit(f"error: checksum mismatch for {name}")
    with tarfile.open(fileobj=io.BytesIO(archive)) as files:
        return {file.name: files.extractfile(file).read() for file in files if file.isfile()}


def source_of(name, version, checksum):
    """{path: contents}. The paths begin with "<name>@<version>/"."""
    data = download(f"https://proxy.golang.org/{escaped(f'{name}/@v/{version}')}.zip")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        files = {file: archive.read(file) for file in sorted(archive.namelist())}
    # Go's checksum of a library: the SHA-256 of a list with the SHA-256 of each file.
    listing = "".join(f"{hashlib.sha256(files[file]).hexdigest()}  {file}\n" for file in files)
    if checksum != "h1:" + base64.b64encode(hashlib.sha256(listing.encode()).digest()).decode():
        sys.exit(f"error: checksum mismatch for {name} {version}")
    return files


def source_of_restic(version):
    name = "github.com/restic/restic"
    # A public list that nobody can change afterwards.
    answer = download(f"https://sum.golang.org/lookup/{name}@v{version}").decode()
    return source_of(name, f"v{version}", re.search(rf"^{name} v{re.escape(version)} (h1:\S+)$", answer, re.MULTILINE)[1])


def licence_texts(files):
    """All licences, also in subfolders, because some libraries contain parts of others."""
    found = []
    for file in sorted(files):
        if LICENCE_FILE.fullmatch(file.rsplit("/", 1)[-1]) and not file.lower().endswith(SOURCE_CODE):
            text = tidy(files[file])
            if text and text not in found:
                found.append(text)
    return found


def owners(text):
    """The names in copyright lines, without years, signs and the form of a company. Empty for one on the next line."""
    lines = re.findall(r"(?:copyright\b|\(c\)).*(?:\d{4}|\(c\)|©).*", text, re.IGNORECASE)
    names = [re.split("all rights|released", line, flags=re.IGNORECASE)[0].lower() for line in lines]
    ignored = {"copyright", "c", "by", "inc", "llc"}
    return [" ".join(word for word in re.findall(r"[^\W\d_]+", name) if word not in ignored) for name in names]


def notices(sources, licences):
    """Comments in source code that name an owner whom the licences do not name."""
    licence = "\n".join(licences)
    comments = [comment for source in sources for comment in re.findall(
        r"(?:^[ \t]*//[^\n]*\n)+|/\*.*?\*/", source.decode("utf-8", "replace"), re.MULTILINE | re.DOTALL)]
    # The Apache licence only wants its notice in source code.
    if "Apache License" in licence:
        comments = [comment for comment in comments if "Apache License, Version 2.0" not in comment]
    found = []
    # First those with terms of their own ("permission", "permitted"), then those that only name somebody.
    for has_terms in (True, False):
        for comment in comments:
            if ("permi" in comment.lower()) != has_terms:
                continue
            # The same owner can have other terms elsewhere.
            known = owners(licence) if has_terms else owners("\n".join([licence, *found]))
            if all(name and any(name in other for other in known) for name in owners(comment)):
                continue
            lines = [re.sub(r"^\s*(//|/\*+|\*+/|\*(?!\*))?\s?|\s*\*+/$", "", line) for line in comment.splitlines()]
            text = tidy("\n".join(lines).encode())
            if text not in found:
                found.append(text)
    return found


def libraries_text(version, binary):
    """The licences of Go and all libraries in restic, each text only once."""
    names = source_files(binary)
    texts = []
    listing = []

    def add(name, found):
        for text in found:
            if text not in texts:
                texts.append(text)
        listing.append(f"{name}: {', '.join(str(texts.index(text) + 1) for text in found)}\n")

    def collect(name, files):
        found = licence_texts(files)
        if not found:
            sys.exit(f"error: no licence found for {name}")
        return found + notices([files[file] for file in sorted(files) if escaped(file) in names], found)

    for (name, number), checksum in sorted(libraries(binary).items()):
        if name == "Go":
            files = source_of_go(number)
            files = {file: files[file] for file in files if file in names or file in ("go/LICENSE", "go/PATENTS")}
        else:
            files = source_of(name, number, checksum)
        add(f"{name} {number}", collect(f"{name} {number}", files))
    add("Others", [tidy(read(NOTICES))])
    return "".join([
        f"restic {version} is built with Go and these libraries. The numbers say\n"
        "which of the texts below belong to each.\n\n"
        "The source code of Go is at https://go.dev/dl/. That of a library is at\n"
        "https://proxy.golang.org/<name>/@v/<version>.zip, where each capital letter\n"
        "becomes \"!\" and the small letter.\n\n",
        *listing,
        *(f"\n{LINE}\nText {number}\n{LINE}\n\n{text}\n" for number, text in enumerate(texts, 1))])


def package_text(name, address, revision):
    folder = ".build/checkouts/" + re.sub(r"\.git$", "", address.rstrip("/")).rsplit("/", 1)[-1]
    if git(folder, "rev-parse", "HEAD").decode().strip() != revision:
        sys.exit(f"error: {folder} is not the version in Package.resolved")
    files = {file: git(folder, "show", f"HEAD:{file}")
             for file in git(folder, "ls-tree", "-r", "--name-only", "HEAD").decode().splitlines()
             if LICENCE_FILE.fullmatch(file.rsplit("/", 1)[-1])}
    texts = licence_texts(files)
    if not texts:
        sys.exit(f"error: no licence found for the Swift package {name}")
    return f"\n\n{LINE}\n\n".join(texts) + "\n"


def git(folder, *arguments):
    return subprocess.run(["git", "-C", folder, *arguments], check=True, stdout=subprocess.PIPE).stdout


def font_credit(file):
    """The name and the address of a font, and its licence. Fails if the licence is missing or that of another font."""
    stem = os.path.splitext(file)[0]
    path = f"{FOLDER}/{stem}.txt"
    if not os.path.exists(path):
        sys.exit(f"error: the font {file} has no licence. Put it into {path}")
    owner = tidy(read(path)).splitlines()[0]
    # Fonts contain this line too, as UTF-16.
    if not owner.startswith("Copyright") or owner.encode("utf-16-be") not in read(f"{FONTS}/{file}"):
        sys.exit(f"error: {path} does not begin with the copyright line that is in the font {file}")
    address = re.search(r"https://[^\s)]+", owner)
    if not address:
        sys.exit(f"error: the first line of {path} has no address")
    return re.sub(r"(?<=[a-z])(?=[A-Z])", " ", stem), address[0], f"{stem}.txt"


def write():
    binary = read(RESTIC)
    version = restic_version()
    texts = {}
    credits = []

    def credit(kind, name, number, link, file):
        credits.append({"kind": kind, "name": name, "version": number, "link": link, "file": file})

    check_notices(version)
    files = source_of_restic(version)
    own = licence_texts(files)
    # restic's folder is called "restic/" in the binary.
    names = source_files(binary)
    inside = {re.sub("^[^@]*@[^/]*", "restic", file): files[file] for file in files}
    found = own + notices([inside[file] for file in sorted(inside) if file in names], own)
    texts["restic.txt"] = f"\n\n{LINE}\n\n".join(found) + "\n"
    credit("program", "restic", version, "https://restic.net", "restic.txt")
    texts["restic-libraries.txt"] = libraries_text(version, binary)
    credit("libraries", "Go and the libraries in restic", version, "https://go.dev", "restic-libraries.txt")
    for name, number, address, revision in packages():
        texts[f"{name}.txt"] = package_text(name, address, revision)
        credit("package", name, number, address, f"{name}.txt")
    for font in fonts():
        name, address, file = font_credit(font)
        texts[file] = read(f"{FOLDER}/{file}").decode()
        credit("font", name, None, address, file)

    for file in os.listdir(FOLDER):
        if file not in texts:
            os.remove(f"{FOLDER}/{file}")
    for entry in credits:
        data = texts[entry["file"]].encode()
        entry["sha256"] = hashlib.sha256(data).hexdigest()
        with open(f"{FOLDER}/{entry['file']}", "wb") as file:
            file.write(data)
    with open(CREDITS, "w", encoding="utf-8") as file:
        file.write(json.dumps(credits, indent=2, ensure_ascii=False) + "\n")


# Checking


def check_notices(version):
    if not read(NOTICES).decode().startswith(f"For restic {version}. "):
        sys.exit(f"error: {NOTICES} is not for restic {version}. Look at its parts again, then change its first line")


def check(app=None):
    try:
        credits = json.loads(read(CREDITS))
    except FileNotFoundError:
        sys.exit(f"error: {CREDITS} is missing. Run: make licences")
    version = restic_version()
    check_notices(version)

    listed = {(entry["kind"], entry["name"], entry["version"]) for entry in credits}
    wanted = {("program", "restic", version), ("libraries", "Go and the libraries in restic", version)}
    wanted |= {("package", name, number) for name, number, _, _ in packages()}
    wanted |= {("font", font_credit(font)[0], None) for font in fonts()}
    problems = [f"missing: {name} {number or ''}" for _, name, number in sorted(wanted - listed, key=str)]
    problems += [f"not used: {name} {number or ''}" for _, name, number in sorted(listed - wanted, key=str)]

    folders = [FOLDER] + ([f"{app}/Contents/Resources/Licences"] if app else [])
    for folder in folders:
        for entry in credits:
            path = f"{folder}/{entry['file']}"
            if not os.path.exists(path):
                problems.append(f"missing: {path}")
            elif hashlib.sha256(read(path)).hexdigest() != entry["sha256"]:
                problems.append(f"changed: {path}")
    if not problems:
        problems += check_libraries()
    if problems:
        sys.exit("\n".join([f"error: {FOLDER} does not fit. Run: make licences"] + problems))
    if app and (problems := check_app(app, credits)):
        # A program that is not from a Swift package also needs a line wherever restic has one.
        sys.exit("\n".join([f"error: {CREDITS}, which scripts/licences.py writes, does not fit the app"] + problems))


def check_libraries():
    text = read(f"{FOLDER}/restic-libraries.txt").decode()
    listed = set(re.findall(r"^(\S+) (\S+): [\d, ]+$", text.split(LINE)[0], re.MULTILINE))
    wanted = set(libraries(read(RESTIC)))
    problems = [f"missing: {name} {version}" for name, version in sorted(wanted - listed)]
    problems += [f"not in restic: {name} {version}" for name, version in sorted(listed - wanted)]
    if tidy(read(NOTICES)) not in text:
        problems.append(f"changed: {NOTICES}")
    return problems


def check_app(app, credits):
    """Each program, framework and font in the app needs an entry in the list whose licence has its name."""
    licences = f"{app}/Contents/Resources/Licences"
    if not os.path.exists(f"{licences}/credits.json") or read(f"{licences}/credits.json") != read(CREDITS):
        return ["the app has another credits.json, or none"]
    if not os.path.exists(f"{licences}/Backfetch.txt") or read(f"{licences}/Backfetch.txt") != read("LICENSE"):
        return ["the app does not contain our own licence"]
    names = {"backfetch"} | {os.path.splitext(entry["file"])[0].lower() for entry in credits}
    problems = []
    for folder, _, files in os.walk(app):
        for file in files:
            path = os.path.join(folder, file)
            with open(path, "rb") as opened:
                if opened.read(4) not in PROGRAM and not file.lower().endswith(FONT_FILE):
                    continue
            # All of a framework belongs together.
            framework = re.search(r"([^/]+)\.framework/", path)
            name = framework[1] if framework else os.path.splitext(file)[0]
            if name.lower() not in names:
                problems.append(f"without a licence: {os.path.relpath(path, app)}")
    return sorted(problems)


if __name__ == "__main__":
    os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    if sys.argv[1:2] == ["--check"] and len(sys.argv) <= 3:
        check(*sys.argv[2:])
    elif not sys.argv[1:]:
        write()
        print(f"{FOLDER} is up to date")
    else:
        sys.exit(__doc__)
