#!/usr/bin/env python3
"""Writes the open source licences of everything that is shipped inside an app, for its page "Licences".

The texts come from the packages on this computer. Nothing is fetched and nothing is sent. A package without a licence text, or with
a licence that nobody here has said yes to, stops it with the package's name.

    make licences                                   on a Mac: android.txt and mac.txt, and that iPhone still has nothing to show
    licences.py apple [folder]                      without Android
    licences.py android <folder>                    after the Android app is built, which brings its libraries here
    licences.py windows <published app> [folder]    on Windows, after build.ps1: windows.txt

With a folder, the page goes there instead, and it fails when the one in this folder says something else. When something is missing,
the page goes there without it. What has to change together with these pages is in VERSIONING.md.

The file: paragraphs with an empty line between them. "@@ " starts a part, with what it is about. The next line is its licence.
"""

import html
import itertools
import json
import os
import re
import subprocess
import sys
import textwrap
import xml.etree.ElementTree as xml
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HERE = Path(__file__).resolve().parent
TEXTS = HERE / "texts"

# Those that fit an app in a store and our own Apache 2.0. Of several to choose from, the first here is taken: its text is the same
# for every package, so the page stays short.
FINE = ["Apache-2.0", "MIT", "BSD-3-Clause", "BSD-2-Clause", "ISC", "Zlib", "Unicode-3.0", "CDLA-Permissive-2.0", "IJG", "Unlicense", "0BSD"]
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
    standard = STANDARD["Apache-2.0"].read_text(encoding="utf-8")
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


def belongs(name):
    return re.match(r"(un)?licen[cs]e|copying|copyright|notice|third.?party", name, re.I) and not name.endswith((".rs", ".html"))


def files_in(folder):
    files = [file for file in sorted(folder.iterdir()) if file.is_file() and belongs(file.name)]
    return {file.name: file.read_text(encoding="utf-8-sig", errors="replace") for file in files}


def texts(name, expression, files):
    """The texts of one package that belong on the page, each with its licence."""
    need = chosen(name, expression)
    found, have = [], set()
    for file, text in files.items():
        kinds = {kind for kind, sign in SIGNS.items() if sign in plain(text)}
        # Notices and what belongs to others count whatever was chosen.
        is_notice = re.search(r"third|notice|copyright|other", file, re.I)
        if not (is_notice or not kinds or kinds & need):
            continue
        have |= kinds
        if same := apache(text):
            found.append(("Apache-2.0", same[0]))
            found += [("Notice", "\n".join(same[1]))] if same[1] else []
        else:
            found.append(("Notice" if is_notice or not kinds & need else " AND ".join(sorted(kinds & need)), text))
    for one in sorted(need - have):
        if one not in STANDARD:
            raise Missing(f"{name}: it says {expression}, but brings no text of {one}.")
        text = STANDARD[one].read_text(encoding="utf-8")
        found.append((one, apache(text)[0] if one == "Apache-2.0" else text))
    return found


def cargo(*arguments):
    result = subprocess.run(["cargo", *arguments, "--locked", "--offline"], cwd=ROOT, capture_output=True, encoding="utf-8")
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
        found = texts(name, package["license"], files_in(Path(package["manifest_path"]).parent))
        yield f"{name} {version[1:]}", found, f"https://crates.io/crates/{name}/{version[1:]}"
    yield from standard_library(targets)


# Rust's own, all under one entry. Its parts from LLVM ask for nothing in a finished program: that is the LLVM exception.
RUST = {"alloc", "compiler_builtins", "core", "panic_abort", "panic_unwind", "profiler_builtins", "std", "std_detect", "sysroot", "unwind"}
# Only for macros and tests.
NOT_SHIPPED = {"getopts", "proc_macro", "rustc_literal_escaper", "test"}


def rust(*arguments):
    return subprocess.run(["rustc", *arguments], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()


def standard_library(targets):
    """Rust's library, of the version in rust-toolchain.toml, and what it has inside itself."""
    home = Path(rust("--print", "sysroot"))
    papers = home / "share/doc/rust"
    unicode = (papers / "licenses/Unicode-3.0.txt").read_text(encoding="utf-8")
    version = rust("--version").split()[1]
    yield f"Rust standard library {version}", [("Apache-2.0", apache(STANDARD["Apache-2.0"].read_text(encoding="utf-8"))[0]), ("Unicode-3.0", unicode)], ""

    inside = {}
    for target in targets:
        libraries = sorted((home / "lib/rustlib" / target / "lib").glob("*.rlib"))
        if not libraries:
            raise Missing(f"Rust standard library: nothing is installed for {target}.")
        for library in libraries:
            name = library.name.removeprefix("lib").rsplit("-", 1)[0]
            if name in RUST | NOT_SHIPPED or name.startswith("rustc_std_workspace"):
                continue
            # Where it was built, which has the version in it.
            paths = re.findall(rb"[/\\]([A-Za-z0-9_-]+)-(\d+\.\d+\.\d+)[^/\\]*[/\\]src", library.read_bytes())
            inside.setdefault(name, set()).update(version.decode() for crate, version in paths if crate.decode().replace("-", "_") == name)
    listed = {}
    for part in (papers / "COPYRIGHT.html").read_text(encoding="utf-8").split("<h3>📦 ")[1:]:
        name, version = re.match(r"([^<]+?)-(\d+\.\d+\.\d+)", part).groups()
        listed.setdefault(name.replace("-", "_"), {})[version] = (name, part)
    for name, versions in sorted(inside.items()):
        if name not in listed:
            raise Missing(f"{name}: it is inside Rust's standard library, but Rust's list of licences doesn't have it.")
        # That list leaves out some versions. The nearest one stands for them.
        for version in sorted(versions) or [""]:
            newest = max(listed[name], key=lambda one: [int(number) for number in one.split(".")])
            crate, part = listed[name][version if version in listed[name] else newest]
            licence = re.search(r"License:</b> ([^<]*)", part)[1]
            files = re.findall(r"<code>([^<]*)</code></summary>\s*<pre>(.*?)</pre>", part, re.S)
            yield f"{crate} {version}".strip(), texts(crate, html.unescape(licence), {file: html.unescape(text) for file, text in files}), ""


# DLLs that the app's list names by themselves, and the packages that they come in.
INSIDE = {"Microsoft.Web.WebView2.Core.Projection": "Microsoft.Web.WebView2"}


# Packages that only link to Microsoft's terms: the text behind that link, and where to read more.
# Microsoft's list REDIST.TXT (of 21 October 2024) says that the files in this package may be shipped as part of a program. We ship two,
# Microsoft.Windows.SDK.NET.dll and WinRT.Runtime.dll. The list has both names, but in the folders for .NET 6 and 8, and ours are from the one
# for .NET 9. The terms also ask something of the people who use the program. What we have them agree to is still for the owner to decide,
# before the first release for Windows.
ELSEWHERE = {
    "Microsoft.Windows.SDK.NET.Ref": ("Microsoft-Windows-SDK.txt", "https://aka.ms/WinSDKLicenseURL\nhttps://learn.microsoft.com/en-us/legal/windows-sdk/redist"),
}


def nuget(app):
    """What `dotnet publish` put next to the app: Microsoft's packages, and .NET itself."""
    about = json.loads((app / "Tiptop Remote.deps.json").read_text(encoding="utf-8-sig"))["libraries"]
    kept = Path(os.environ.get("NUGET_PACKAGES") or Path.home() / ".nuget/packages")
    problems = []
    for key, one in sorted(about.items()):
        name, version = key.removeprefix("runtimepack.").split("/")
        # The first is this app. The others only help to build it.
        if one["type"] == "project" or "BuildTools" in name:
            continue
        name = INSIDE.get(name, name)
        # Tiptop.csproj leaves it out, but it can still be on the list.
        if name == "Microsoft.Web.WebView2" and not any(app.glob("**/*WebView2*.dll")):
            continue
        folder = kept / name.lower() / version
        if not folder.is_dir():
            problems.append(f"{name} {version}: it is in the app, but not in {kept}.")
            continue
        said = xml.parse(next(folder.glob("*.nuspec")))
        field = lambda name: next((element for element in said.iter() if element.tag.endswith("}" + name)), None)
        licence, link = field("license"), field("projectUrl")
        link = f"https://www.nuget.org/packages/{name}/{version}" if link is None else link.text
        if licence is not None and licence.get("type") == "expression":
            found = texts(name, licence.text, files_in(folder))
        elif licence is not None and name.startswith("Microsoft."):
            # Its own terms, unless it is one of the usual licences. The page shows both, but whether they fit is for a person to read.
            terms = (folder / licence.text).read_text(encoding="utf-8-sig", errors="replace")
            kinds = {kind for kind in FINE if kind in SIGNS and SIGNS[kind] in plain(terms)}
            # Its own terms can have a usual licence of somebody else inside. And every BSD-3 has the words of BSD-2.
            usual = [] if "softwarelicenseterms" in plain(terms) else sorted(kinds - ({"BSD-2-Clause"} if "BSD-3-Clause" in kinds else set()))
            files = {**files_in(folder), licence.text: terms}
            found = [(" AND ".join(usual) or "Microsoft’s terms" if file == licence.text else "Notice", text) for file, text in files.items()]
        elif name in ELSEWHERE:
            file, link = ELSEWHERE[name]
            found = [("Microsoft’s terms", (TEXTS / file).read_text(encoding="utf-8")), *(("Notice", text) for text in files_in(folder).values())]
        else:
            problems.append(f"{name} {version}: its licence isn't in the package. Somebody has to decide whether it fits.")
            continue
        yield f"{name} {version}", found, link
    # All of them at once, because each try is a whole run at GitHub.
    if problems:
        raise Missing("\n".join(problems))


def csharp_generator():
    """Like uniffi_bindgen, for the C# side."""
    script = (ROOT / "apps/windows/build.ps1").read_text(encoding="utf-8")
    version = re.search(r"\$generator = '([^']+)'", script)[1]
    yield f"uniffi-bindgen-cs {version}", [("MPL-2.0", STANDARD["MPL-2.0"].read_text(encoding="utf-8"))], f"https://github.com/NordSecurity/uniffi-bindgen-cs/tree/{version}"


# Google's sign-in, which isn't open source. Its packages only name the Android SDK licence and link to it.
GOOGLES = {"com.google.android.gms", "com.google.android.libraries.identity.googleid"}
# Under the same terms. Firebase's messages need them: only the places where other parts of Google's would plug in, with nothing in them.
PLUGS = {"com.google.firebase:firebase-iid-interop", "com.google.firebase:firebase-measurement-connector"}
# What would plug in there. Nothing in the app measures what people do.
MEASURES = r"com\.google\.firebase:firebase-analytics|com\.google\.android\.gms:play-services-measurement"


def libraries():
    """The Kotlin and Java libraries of the Android app, as Gradle puts them into it."""
    folder = ROOT / "apps/android"
    listed = subprocess.run(["./gradlew", "--no-daemon", "--offline", "--quiet", ":app:libraries"], cwd=folder, capture_output=True, encoding="utf-8")
    if listed.returncode:
        raise Missing("Gradle can't list the Android app's libraries:\n" + listed.stderr)
    found = re.findall(r"^library ([^:\s]+):([^:\s]+):(\S+) (.+)$", listed.stdout, re.M)
    if not found:
        raise Missing("Gradle lists no libraries of the Android app.")
    for group, name, version, file in sorted(found):
        yield from library(group, name, version, Path(file))


def library(group, name, version, file):
    """One of them: `file` is where Gradle keeps it, with what its maker says about it in the folder beside."""
    if re.match(MEASURES, f"{group}:{name}"):
        raise Missing(f"{group}:{name} measures what people do. It must not be in the app.")
    kept = file.parents[4]
    # The parts of one library have one licence, so they are one name on the page.
    title = f"{group} {version}"
    with zipfile.ZipFile(file) as inside:
        papers = [one for one in inside.namelist() if belongs(Path(one).name) and Path(one).suffix in ("", ".md", ".txt") and not one.endswith("/")]
        read = {one: inside.read(one) for one in papers}
        if (group, name) == ("androidx.datastore", "datastore-preferences-external-protobuf"):
            # Google's protobuf under another name. The package says which licence, but doesn't bring the text.
            read["LICENSE"] = (TEXTS / "protobuf.txt").read_bytes()
        parts = json.loads(inside.read("third_party_licenses.json")) if "third_party_licenses.json" in inside.namelist() else {}
    others = read.pop("third_party_licenses.txt", b"")
    said = " OR ".join(licences_in(kept, group, name, version))
    if group in GOOGLES or f"{group}:{name}" in PLUGS:
        yield title if group in GOOGLES else f"{name} {version}", [("Google’s terms", "Android Software Development Kit License")], "https://developer.android.com/studio/terms.html"
    else:
        yield title, texts(f"{group}:{name}", said, {Path(one).name: text.decode("utf-8", "replace") for one, text in read.items()}), ""
    for part, place in parts.items():
        yield part, given(others[place["start"] : place["start"] + place["length"]].decode("utf-8", "replace")), ""
    if (group, name) == ("net.java.dev.jna", "jna"):
        # It is inside JNA's own library for each processor, and the package doesn't say so.
        yield "libffi", [("MIT", (TEXTS / "libffi.txt").read_text(encoding="utf-8"))], ""


def licences_in(kept, group, name, version):
    """What its description says, or the one that this builds on. Several there mean that one may choose."""
    file = next((kept / group / name / version).glob("*/*.pom"), None)
    if file is None:
        raise Missing(f"{group}:{name} {version}: its description isn't in {kept}.")
    about = xml.parse(file).getroot()
    space = about.tag.partition("}")[0] + "}" if "}" in about.tag else ""
    if names := [one.findtext(f"{space}name", "").strip() for one in about.iter(f"{space}license")]:
        return ["Apache-2.0" if "apache" in one.lower() and "2.0" in one else re.sub(r"[\s()/]+", "-", one) for one in names]
    above = about.find(f"{space}parent")
    return [] if above is None else licences_in(kept, *(above.findtext(space + one).strip() for one in ("groupId", "artifactId", "version")))


def given(text):
    """The licence of something inside a library of somebody else, who already chose it."""
    if same := apache(text):
        return [("Apache-2.0", same[0]), *([("Notice", "\n".join(same[1]))] if same[1] else [])]
    kinds = [kind for kind, sign in SIGNS.items() if sign in plain(text)]
    # Every BSD-3 has the words of BSD-2.
    if "BSD-3-Clause" in kinds and "BSD-2-Clause" in kinds:
        kinds.remove("BSD-2-Clause")
    return [(kinds[0] if len(kinds) == 1 else "Notice", text)]


# The Mac app's updates. Its own text also has those of what is inside it. A new version: look at its LICENSE, and take it over to texts/.
SPARKLE = ("2.11.1", "7653e0fd5fedeac1951de8059ca891396f8b808c")


def swift():
    """What the Mac app has. Besides that, the Apple apps use only what belongs to the system. Whoever adds a package has to add it here too."""
    package = (ROOT / "packages/RemoteKit/Package.swift").read_text(encoding="utf-8")
    if ".package(" in package:
        raise Missing("packages/RemoteKit/Package.swift: it uses another package now, and this script doesn't read those yet.")
    for app in ("mac", "ios"):
        block = re.search(r"^packages:\n((?:  .*\n)+)", (ROOT / f"apps/{app}/project.yml").read_text(encoding="utf-8"), re.M)
        lines = [line.strip() for line in block[1].splitlines() if not line.strip().startswith(("RemoteKit:", "#"))]
        others = [line for line in lines if app != "mac" or not line.startswith("Sparkle:") or SPARKLE[1] not in line]
        if others:
            raise Missing(f"apps/{app}/project.yml: {others[0]}: this script doesn't know this package, or not this version.")
    text = (TEXTS / "Sparkle.txt").read_text(encoding="utf-8")
    return [(f"Sparkle {SPARKLE[0]}", [("MIT, with parts under BSD-2-Clause and Zlib", text)], "https://github.com/sparkle-project/Sparkle")]


AUTHOR = re.compile(r"^\W*(Portions )?Copyright\b|\([cC]\)|©|All rights reserved")
MARK = re.compile(r"\s*([-*•#>]|\(?[0-9a-zA-Z]{1,3}[.)]|\d+(\.\d+)+\.?)\s")


def joined(text):
    """Without the fixed line ends that would break badly on a phone. Words never change. Tables, authors and each point of a list
    keep their own lines."""
    paragraphs = []
    for block in re.split(r"\n\s*\n", "\n".join(line.rstrip() for line in text.expandtabs(4).splitlines())):
        lines = textwrap.dedent(block.strip("\n")).split("\n")
        widest = max(map(len, lines))
        indent = lambda line: len(line) - len(line.lstrip())
        done = [lines[0]]
        for before, line in zip(lines, lines[1:]):
            # It ended there because it was full: long, or the next word wouldn't have fitted.
            was_full = len(before) >= 60 or widest >= 45 and len(before) + 1 + len(line.split()[0]) > widest
            # Straight below, or below the words of a point that began one line above.
            is_below = indent(line) == indent(before) or bool(MARK.match(before)) and indent(line) == MARK.match(before).end()
            starts_words = re.match(r"\s*([^\W\d_]|[\"“‘'(\[<])", line) and not MARK.match(line)
            stays = before.endswith(":") or any(AUTHOR.search(one) or re.search(r"\S {3,}\S", one) or not re.search(r"\w", one) for one in (before, line))
            if was_full and is_below and starts_words and not stays:
                done[-1] += " " + line.strip()
            else:
                done.append(line)
        if not any(re.search(r"\S {3,}\S", line) for line in done):
            done = [line if MARK.match(line) else line.strip() for line in done]
        if any(line.strip() for line in done):
            paragraphs.append("\n".join(done))
    result = "\n\n".join(paragraphs)
    if result.split() != text.split():
        raise Missing("joining the lines changed a word of: " + text[:200])
    return result


# These ask for a link, or are read best at their makers'.
LINKED = {"MPL-2.0": "Used unchanged. The source:", "Microsoft’s terms": "Not open source. More about it:", "Google’s terms": "Not open source. More about it:"}


def page(packages):
    """`packages`: the name, its texts, and where its source is."""
    parts, sources = {}, {}
    for name, found, source in packages:
        for licence, text in found:
            # The same text in other lines is the same text.
            key = (licence, plain(text))
            names, _ = parts.setdefault(key, ([], text))
            if name not in names:
                names.append(name)
            if licence in LINKED and source not in sources.get(key, []):
                sources.setdefault(key, []).append(source)
    if not parts:
        return ""
    lines = ["This app contains software by others."]
    if any(name.startswith("jpeg-encoder ") for names, _ in parts.values() for name in names):
        lines.append(IJG_LINE)
    for key, (names, text) in parts.items():
        lines.append(f"@@ {', '.join(names)}\n{key[0]}")
        if key in sources:
            lines.append(LINKED[key[0]] + "\n" + "\n".join(sources[key]))
        lines.append(joined(text))
        assert "\n@@" not in lines[-1] and not lines[-1].startswith("@@")
    return "\n\n".join(lines) + "\n"


def write(name, sources, folder=None):
    """`sources`: lists of packages. One that breaks off doesn't keep the others from the page, so that one try shows everything."""
    packages, problems = [], []
    for source in sources:
        try:
            for package in source:
                packages.append(package)
        except Missing as problem:
            problems.append(str(problem))
    text, kept = page(packages), HERE / f"{name}.txt"
    if folder is None:
        if problems:
            raise Missing("\n".join(problems))
        kept.write_text(text, encoding="utf-8", newline="\n")
        return
    folder.mkdir(parents=True, exist_ok=True)
    (folder / kept.name).write_text(text, encoding="utf-8", newline="\n")
    if problems:
        raise Missing("\n".join([*problems, f"The page without these is in {folder}."]))
    if not kept.exists() or kept.read_text(encoding="utf-8") != text:
        raise Missing(f"licences/{kept.name} doesn't say what is in the app now. The right one is in {folder}.")


def main(platform="", *folders):
    folders = [Path(folder) for folder in folders]
    if platform == "windows":
        app, *out = folders
        write("windows", [engine(["x86_64-pc-windows-msvc"]), csharp_generator(), nuget(app)], *out)
        return
    write("mac", [swift()], *folders)
    if platform != "apple":
        write("android", [engine(["aarch64-linux-android", "x86_64-linux-android"]), libraries()], *folders)


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except Missing as problem:
        sys.exit(str(problem))
