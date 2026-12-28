import json
import os
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

from licences import Missing, STANDARD, TEXTS, chosen, joined, library, nuget, page, texts, write

MIT = "Copyright (c) {}\n\nPermission is hereby granted, free of charge, to any person obtaining a copy"

ISC = "Permission to use, copy, modify, and/or distribute this software for any purpose is granted. (c) F"


class Licences(unittest.TestCase):
    def folder(self):
        return Path(self.enterContext(tempfile.TemporaryDirectory()))

    def test_choosing(self):
        for expression, expected in {
            "MIT OR Apache-2.0": {"Apache-2.0"},
            "MIT/Apache-2.0": {"Apache-2.0"},
            "Unlicense OR MIT": {"MIT"},
            "LGPL-2.1-or-later OR Apache-2.0": {"Apache-2.0"},
            "(MIT OR Apache-2.0) AND IJG": {"Apache-2.0", "IJG"},
            "ISC AND (Apache-2.0 OR ISC)": {"ISC"},
            "Apache-2.0 WITH LLVM-exception OR MIT": {"MIT"},
        }.items():
            self.assertEqual(chosen("one", expression), expected, expression)

    def test_a_licence_that_nobody_allowed_stops_it(self):
        for expression in ["GPL-3.0-only", "LGPL-2.1-or-later", "MIT AND GPL-2.0-only", "MPL-2.0", "", None]:
            with self.assertRaisesRegex(Missing, "somebody"):
                chosen("somebody", expression)
        self.assertEqual(chosen("uniffi", "MPL-2.0"), {"MPL-2.0"})

    def test_a_missing_text_stops_it(self):
        with self.assertRaisesRegex(Missing, "somebody.*no text of MIT"):
            texts("somebody", "MIT", {})
        # Another licence's text isn't enough.
        with self.assertRaisesRegex(Missing, "no text of ISC"):
            texts("somebody", "MIT AND ISC", {"LICENSE": MIT.format("A")})

    def test_the_same_text_is_there_once_and_every_author_stays(self):
        apache = STANDARD["Apache-2.0"].read_text()
        named = apache.replace("[yyyy] [name of copyright owner]", "2020 Somebody").replace("   ", " ")
        packages = {
            "a": {"LICENSE-APACHE": apache, "LICENSE-MIT": MIT.format("A")},
            "b": {"LICENSE-APACHE": named, "NOTICE": "Thanks to C"},
            "d": {"LICENSE": MIT.format("D")},
            "e": {"LICENSE": MIT.format("E")},
        }
        kinds = {"a": "MIT OR Apache-2.0", "b": "Apache-2.0", "d": "MIT", "e": "MIT"}
        result = page([(name, texts(name, kinds[name], files), "") for name, files in packages.items()])
        self.assertEqual(result.count("END OF TERMS AND CONDITIONS"), 1)
        for text in ["2020 Somebody", "Thanks to C", "(c) D", "(c) E", "@@ a, b\nApache-2.0\n\n"]:
            self.assertIn(text, result)
        self.assertNotIn("(c) A", result, "Apache was chosen")

    def test_a_second_licence_in_the_same_file_stays(self):
        both = STANDARD["Apache-2.0"].read_text() + "\n\n" + ISC
        for expression in ["ISC AND (Apache-2.0 OR ISC)", "Apache-2.0"]:
            self.assertIn(ISC, str(texts("one", expression, {"LICENSE": both})))

    def test_the_jpeg_line(self):
        line = "This software is based in part on the work of the Independent JPEG Group"
        self.assertIn(line, page([("jpeg-encoder 1", [("IJG", "text")], "")]))
        self.assertNotIn(line, page([("other 1", [("MIT", "text")], "")]))

    def test_joining_never_changes_a_word(self):
        for text in [STANDARD["Apache-2.0"].read_text(), (TEXTS / "MPL-2.0.txt").read_text()]:
            result = joined(text)
            self.assertEqual(result.split(), text.split())
            self.assertLess(result.count("\n"), text.count("\n") * 0.7)
        # At any width, also in a list.
        words = "Permission is hereby granted, free of charge, to any person obtaining a copy of this software and its files".split()
        for width in range(50, 90):
            for first, rest in [("", ""), ("  ", "  "), ("1. ", "   "), (" * ", "   ")]:
                lines = [first]
                for word in words:
                    if len(lines[-1]) + len(word) > width:
                        lines[-1] = lines[-1].rstrip()
                        lines.append(rest)
                    lines[-1] += word + " "
                self.assertEqual(joined("\n".join(lines)).strip(), (first + " ".join(words)).strip(), (width, first))

    def test_authors_lists_and_tables_keep_their_lines(self):
        long = "a line of a licence that is long enough to be joined with the next"
        for text in [
            "Copyright (c) 2016-2021 Somebody with a very long name. All rights reserved.\nCopyright (c) 2022 Somebody else",
            f"{long}\nCopyright 2020 Somebody",
            "Copyright 2020 Somebody with a name that is long enough to fill a line\nand others",
            f"- {long}\n- {long}",
            f"1. {long}\n2. {long}",
            f"(a) {long}\n(b) {long}",
            f"{long}:\n{long}",
            f"{'=' * 70}\nBoringSSL\n{'=' * 70}\nnext",
            f"file.c          MIT          {long}\nother.c         ISC          {long}",
            f"{long}\n\n{long}",
            "Short\nlines",
        ]:
            self.assertEqual(joined(text), text)

    def test_microsofts_packages(self):
        kept, app = self.folder(), self.folder()
        self.enterContext(mock.patch.dict(os.environ, NUGET_PACKAGES=str(kept)))

        def published(name, licence, kind="package", **files):
            (app / "Tiptop Remote.deps.json").write_text(json.dumps({"libraries": {"Tiptop Remote/1": {"type": "project"}, f"{name}/1.2": {"type": kind}}}))
            folder = kept / name.removeprefix("runtimepack.").lower() / "1.2"
            folder.mkdir(parents=True)
            (folder / "one.nuspec").write_text(f'<package xmlns="http://a"><metadata><id>x</id>{licence}</metadata></package>')
            for file, text in files.items():
                (folder / f"{file}.txt").write_text(text)
            return list(nuget(app))

        by_name = '<license type="expression">MIT</license>'
        in_file = '<license type="file">license.txt</license>'
        [(name, found, _)] = published("runtimepack.Microsoft.NETCore.App", by_name, "runtimepack", LICENSE=MIT.format("N"), THIRD_PARTY_NOTICES="Z")
        self.assertEqual((name, [kind for kind, _ in found]), ("Microsoft.NETCore.App 1.2", ["MIT", "Notice"]))
        [(_, found, _)] = published("Microsoft.WinUI", in_file, license="You may hand it out", NOTICE="Y")
        self.assertIn(("Microsoft’s terms", "You may hand it out"), found)
        [(_, found, _)] = published("Microsoft.Usual", in_file, license=MIT.format("M"))
        self.assertEqual([kind for kind, _ in found], ["MIT"])
        [(_, found, _)] = published("Microsoft.Own", in_file, license="MICROSOFT SOFTWARE LICENSE TERMS\n" + MIT.format("M"))
        self.assertEqual([kind for kind, _ in found], ["Microsoft’s terms"])
        self.assertEqual(published("Microsoft.Windows.SDK.BuildTools", in_file, license="No"), [])
        [sdk] = published("runtimepack.Microsoft.Windows.SDK.NET.Ref", "<licenseUrl>https://a</licenseUrl>", "runtimepack")
        text = page([sdk])
        for part in ["Microsoft.Windows.SDK.NET.Ref 1.2\nMicrosoft’s terms", "aka.ms/WinSDKLicenseURL\nhttps://learn", "\n\nREDIST.TXT Files. You may copy"]:
            self.assertIn(part, text)
        dll = "Microsoft.Web.WebView2.Core.Projection"
        self.assertEqual(published(dll, in_file, "reference", license="No"), [], "Its DLLs aren't in the app")
        for name, licence in [("Somebody.Else", in_file), ("Microsoft.Old", "<licenseUrl>https://a</licenseUrl>")]:
            with self.assertRaisesRegex(Missing, name):
                published(name, licence, license="Theirs")

    def test_androids_libraries(self):
        kept = self.folder()

        def described(group, name, version, about):
            folder = kept / group / name / version / "a1"
            folder.mkdir(parents=True)
            (folder / "one.pom").write_text(f'<project xmlns="http://a">{about}</project>')
            return kept / group / name / version / "b2" / "one.aar"

        def made(group, name, *licences, above="", **files):
            file = described(group, name, "1.2", above + "<licenses>" + "".join(f"<license><name>{one}</name></license>" for one in licences) + "</licenses>")
            file.parent.mkdir()
            with zipfile.ZipFile(file, "w") as inside:
                for path, text in files.items():
                    inside.writestr(path.replace("__", "."), text)
            return list(library(group, name, "1.2", file))

        [(name, [(kind, text)], _)] = made("a.b", "one", "The Apache Software License, Version 2.0")
        self.assertEqual((name, kind), ("a.b 1.2", "Apache-2.0"))
        self.assertIn("END OF TERMS", text)
        described("a.b", "all", "3", "<licenses><license><name>Apache License, Version 2.0</name></license></licenses>")
        parent = "<parent><groupId>a.b</groupId><artifactId>all</artifactId><version>3</version></parent>"
        self.assertEqual(made("a.b", "two", above=parent)[0][1][0][0], "Apache-2.0")
        # One may choose, and what it has inside itself is there too.
        own, inside = made("net.java.dev.jna", "jna", "LGPL-2.1-or-later", "Apache-2.0")
        self.assertEqual((own[1][0][0], inside[0]), ("Apache-2.0", "libffi"))
        others = "x\n" + MIT.format("ü") + "\nand more"
        start, length = 2, len(MIT.format("ü").encode())
        parts = json.dumps({"Thing": {"start": start, "length": length}})
        google, thing = made("com.google.android.gms", "base", "Android Software Development Kit License", third_party_licenses__json=parts, third_party_licenses__txt=others)
        self.assertEqual(thing, ("Thing", [("MIT", MIT.format("ü"))], ""))
        self.assertIn("Google’s terms\n\nNot open source. More about it:\nhttps://", page([google]))
        # Only these two of Firebase's may be closed, and the page names them.
        for plug in ["firebase-iid-interop", "firebase-measurement-connector"]:
            [(name, [(kind, _)], _)] = made("com.google.firebase", plug, "Android Software Development Kit License")
            self.assertEqual((name, kind), (f"{plug} 1.2", "Google’s terms"))
        with self.assertRaisesRegex(Missing, "firebase-new"):
            made("com.google.firebase", "firebase-new", "Android Software Development Kit License")
        for group, name in [("com.google.firebase", "firebase-analytics"), ("com.google.firebase", "firebase-analytics-ktx"), ("com.google.android.gms", "play-services-measurement"), ("com.google.android.gms", "play-services-measurement-api")]:
            with self.assertRaisesRegex(Missing, "measures"):
                made(group, name, "Apache-2.0")
        for group, licences in [("somebody", ["GNU General Public License"]), ("nobody", [])]:
            with self.assertRaisesRegex(Missing, group):
                made(group, "one", *licences)

    def test_a_page_that_is_out_of_date_stops_it(self):
        with mock.patch("licences.HERE", self.folder()):
            old, new = [[("a 1", [("MIT", "text")], "")]], [[("a 2", [("MIT", "text")], "")]]
            write("windows", old)
            write("windows", old, self.folder())
            fresh = self.folder()
            with self.assertRaisesRegex(Missing, "windows.txt"):
                write("windows", new, fresh)
            self.assertIn("a 2", (fresh / "windows.txt").read_text())

    def test_what_is_missing_does_not_hide_the_rest(self):
        def broken(name):
            yield f"{name} 1", [("MIT", f"text of {name}")], ""
            raise Missing(f"no licence next to {name}")

        with mock.patch("licences.HERE", self.folder()) as here:
            for folder in [self.folder(), None]:
                with self.assertRaisesRegex(Missing, "next to a\n.*next to b"):
                    write("windows", [broken("a"), broken("b")], folder)
                if folder:
                    self.assertRegex((folder / "windows.txt").read_text(), "(?s)text of a.*text of b")
            self.assertEqual(list(here.iterdir()), [], "Never kept like that")


if __name__ == "__main__":
    unittest.main()
