#!/usr/bin/env python3
"""Writes the open source licences of everything that is shipped inside each app: mac.txt, iphone.txt, android.txt, windows.txt.

The texts come from the packages on this computer. Nothing is fetched and nothing is sent. A package without a licence text, or with
a licence that nobody here has said yes to, stops it with the package's name.

    make licences
"""

import itertools
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEXTS = Path(__file__).resolve().parent / "texts"

# Those that fit an app in a store and our own Apache 2.0. Of several to choose from, the first here is taken: its text is the same
# for every package, so the page stays short.
FINE = ["Apache-2.0", "MIT", "BSD-3-Clause", "BSD-2-Clause", "ISC", "Zlib", "Unicode-3.0", "CDLA-Permissive-2.0", "IJG", "Unlicense"]
# Used unchanged and with a link to its source, which is all that the MPL asks for. Every other package with it needs a decision first.
MPL = {"uniffi", "uniffi_core", "uniffi_pipeline", "uniffi_bindgen", "uniffi-bindgen-cs"}

# How to recognise a text, with every space and sign left out.
SIGNS = {
    "Apache-2.0": "apachelicenseversion20",
    "MIT": "permissionisherebygrantedfreeofchargetoanyperson",
    "BSD-3-Clause": "maybeusedtoendorseorpromoteproducts",
    "BSD-2-Clause": "redistributionanduseinsourceandbinaryforms",
    "ISC": "permissiontousecopymodifyandordistributethissoftware",
    "Zlib": "thissoftwareisprovidedasiswithoutanyexpressorimpliedwarranty",
    "Unicode-3.0": "unicodelicensev3",
    "CDLA-Permissive-2.0": "communitydatalicenseagreementpermissiveversion20",
    "IJG": "independentjpeggroup",
    "Unlicense": "thisisfreeandunencumberedsoftware",
    "MPL-2.0": "mozillapubliclicenseversion20",
}
# These name no author, so the same text is right for every package that left it out.
STANDARD = {"Apache-2.0": ROOT / "LICENSE", "MPL-2.0": TEXTS / "MPL-2.0.txt"}

# The advice at the end of Apache's own file.
USUAL = (
    r"(APPENDIX: How to apply the Apache License to your work\. .* identification within third-party archives\.)? ?"
    r"(Licensed under the Apache License, Version 2\.0 .* limitations under the License\.)?"
)

IJG_LINE = "This software is based in part on the work of the Independent JPEG Group."


class Missing(Exception):
    pass


def plain(text):
    return re.sub(r"[^a-z0-9]", "", text.lower())


def choices(expression):
    """Every set of licences that satisfies an SPDX expression. The older "MIT/Apache-2.0" means either."""
    words = re.findall(r"[()]|[^\s()]+", expression.replace("/", " OR "))

    def either():
        found = both()
        while words and words[0] == "OR":
            words.pop(0)
            found += both()
        return found

    def both():
        found = one()
        while words and words[0] == "AND":
            words.pop(0)
            found = [a | b for a, b in itertools.product(found, one())]
        return found

    def one():
        word = words.pop(0)
        if word == "(":
            found = either()
            words.pop(0)
            return found
        if words and words[0] == "WITH":
            word = " ".join([word, words.pop(0), words.pop(0)])
        return [frozenset([word])]

    return either()


def chosen(name, expression):
    fine = FINE + (["MPL-2.0"] if name in MPL else [])
    good = [choice for choice in choices(expression or "nothing") if choice <= set(fine)]
    if not good:
        raise Missing(f"{name}: its licence is {expression or 'not given'}. Somebody has to decide whether that fits.")
    return min(good, key=lambda choice: (len(choice), sum(map(fine.index, choice))))


def apache(text):
    """The part of an Apache licence that is the same everywhere, and the authors that some write around it. None: it's another text."""
    end = re.search(r"END OF TERMS AND CONDITIONS", text)
    start = re.search(r"Apache License", text)
    standard = STANDARD["Apache-2.0"].read_text()
    terms = lambda whole: plain(whole[whole.index("Apache License"):whole.index("END OF TERMS")])
    if not start or not end or terms(text).replace("https", "http") != terms(standard).replace("https", "http"):
        return None
    around = text[: start.start()] + text[end.end() :]
    # Another licence in the same file would be lost. What usually comes after the terms is only how to use them.
    rest = re.sub(r"\s+", " ", re.sub(r"(?m)^\s*Copyright\b.*$", "", around))
    if not re.fullmatch(USUAL, rest.strip()):
        return None
    authors = [line.strip() for line in around.splitlines() if re.match(r"\s*Copyright\b", line) and not re.search(r"yyyy", line)]
    return standard[: standard.index("END OF TERMS AND CONDITIONS")].strip("\n") + "\n\n   END OF TERMS AND CONDITIONS", authors


def texts(name, expression, folder):
    """The texts of one package that belong on the page."""
    need = chosen(name, expression)
    found, have = [], set()
    for file in sorted(folder.iterdir()):
        if not file.is_file() or not re.match(r"(un)?licen[cs]e|copying|copyright|notice", file.name, re.I) or file.suffix in (".rs", ".html"):
            continue
        text = file.read_text(errors="replace")
        kinds = {kind for kind, sign in SIGNS.items() if sign in plain(text)}
        # Notices and what belongs to others count whatever was chosen.
        is_notice = re.search(r"third|notice|copyright|other", file.name, re.I)
        if not (is_notice or not kinds or kinds & need):
            continue
        have |= kinds
        if same := apache(text):
            found.append(same[0])
            found += ["\n".join(same[1])] if same[1] else []
        else:
            found.append(text)
    for one in sorted(need - have):
        if one not in STANDARD:
            raise Missing(f"{name}: it says {expression}, but its folder {folder} has no text of {one}.")
        text = STANDARD[one].read_text()
        found.append(apache(text)[0] if one == "Apache-2.0" else text)
    return " AND ".join(sorted(need)), found


def cargo(*arguments):
    result = subprocess.run(["cargo", *arguments, "--locked", "--offline"], cwd=ROOT, capture_output=True, text=True)
    if result.returncode:
        raise Missing(result.stderr)
    return result.stdout


def engine(targets):
    """The crates that end up in the engine. Not those for tests and builds, nor macros, which only run while it is built."""
    names = set()
    for target in targets:
        # `cargo metadata` mixes in what the server and the tests switch on. The tree is exact, but has no folders.
        tree = cargo("tree", "-p", "tiptop-engine", "-e", "normal,no-proc-macro", "--target", target, "--prefix", "none", "--no-dedupe", "--format", "{p}")
        names |= {tuple(line.split()[:2]) for line in tree.splitlines() if line}
    about = {(one["name"], "v" + one["version"]): one for one in json.loads(cargo("metadata", "--format-version", "1"))["packages"]}
    # It wrote the code between the engine and the app.
    names |= {key for key in about if key[0] == "uniffi_bindgen"}
    for name, version in sorted(names):
        if name.startswith("tiptop-"):
            continue
        package = about[(name, version)]
        folder = Path(package["manifest_path"]).parent
        licence, found = texts(name, package["license"], folder)
        yield name, version[1:], licence, found, f"https://crates.io/crates/{name}/{version[1:]}"
    yield standard_library()


def standard_library():
    """Without a version: it changes every six weeks, and what is shipped is whatever the build had."""
    home = Path(subprocess.run(["rustc", "--print", "sysroot"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip())
    unicode = home / "share/doc/rust/licenses/Unicode-3.0.txt"
    if not unicode.exists():
        raise Missing(f"Rust standard library: {unicode} isn't there.")
    found = [apache(STANDARD["Apache-2.0"].read_text())[0], unicode.read_text()]
    return "Rust standard library", "", "Apache-2.0 AND Unicode-3.0", found, "https://github.com/rust-lang/rust"


def csharp_generator():
    """Like uniffi_bindgen, for the C# side."""
    script = (ROOT / "apps/windows/build.ps1").read_text()
    version = re.search(r"\$generator = '([^']+)'", script)[1]
    return "uniffi-bindgen-cs", version, "MPL-2.0", [STANDARD["MPL-2.0"].read_text()], f"https://github.com/NordSecurity/uniffi-bindgen-cs/tree/{version}"


def swift():
    """The Apple apps use only what belongs to the system. Whoever adds a package has to add it here too."""
    package = (ROOT / "packages/RemoteKit/Package.swift").read_text()
    if ".package(" in package:
        raise Missing("packages/RemoteKit/Package.swift: it uses another package now, and this script doesn't read those yet.")
    for app in ("mac", "ios"):
        block = re.search(r"^packages:\n((?:  .*\n)+)", (ROOT / f"apps/{app}/project.yml").read_text(), re.M)
        others = [line.strip() for line in block[1].splitlines() if not line.strip().startswith("RemoteKit:")]
        if others:
            raise Missing(f"apps/{app}/project.yml: {others[0]}: this script doesn't read Swift packages yet.")
    return []


def page(title, packages):
    lines = [title, ""]
    if not packages:
        return "\n".join(lines + ["This app contains no open source software by others."]) + "\n"
    if any(name == "jpeg-encoder" for name, *_ in packages):
        lines += [IJG_LINE, ""]
    lines += ["This app contains open source software by others. The numbers lead to the licences below.", ""]
    # The same text in other lines is the same text.
    order, whose, text_of = {}, {}, {}
    for name, version, licence, found, source in packages:
        numbers = []
        for text in found:
            key = plain(text)
            number = order.setdefault(key, len(order) + 1)
            text_of.setdefault(number, "\n".join(line.rstrip() for line in text.strip("\n").splitlines()))
            if number not in numbers:
                numbers.append(number)
                whose.setdefault(number, []).append(name)
        about = " ".join(part for part in (name, version) if part)
        lines.append(f"{about}, {licence}: {', '.join(map(str, numbers))}")
        if "MPL-2.0" in licence:
            lines.append(f"  Its source, unchanged: {source}")
    for number, text in text_of.items():
        lines += ["", "", "-" * 60, f"{number}. {', '.join(dict.fromkeys(whose[number]))}", "", text]
    return "\n".join(lines) + "\n"


PAGES = {
    "mac": ("Open source in Tiptop Remote for Mac", swift),
    "iphone": ("Open source in Tiptop Remote for iPhone and iPad", swift),
    # The Kotlin and Java libraries are still missing here, and the NuGet packages below.
    "android": ("Open source in Tiptop Remote for Android", lambda: [*engine(["aarch64-linux-android", "x86_64-linux-android"])]),
    "windows": ("Open source in Tiptop Remote for Windows", lambda: [*engine(["x86_64-pc-windows-msvc"]), csharp_generator()]),
}


def main(out):
    problems = []
    for name, (title, packages) in PAGES.items():
        try:
            text = page(title, packages())
            (out / f"{name}.txt").write_text(text)
            print(f"{name}.txt: {len(text) // 1024} KB")
        except Missing as problem:
            problems.append(f"{name}: {problem}")
    if problems:
        sys.exit("\n".join(problems))


if __name__ == "__main__":
    main(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "licences")
