import tempfile
import unittest
from pathlib import Path

import licences
from licences import Missing, STANDARD, chosen, page, texts

MIT = "Copyright (c) {}\n\nPermission is hereby granted, free of charge, to any person obtaining a copy"

ISC = "Permission to use, copy, modify, and/or distribute this software for any purpose is granted. (c) F"


class Licences(unittest.TestCase):
    def folder(self, **files):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for name, text in files.items():
            (folder / name.replace("_", "-")).write_text(text)
        return folder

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
            texts("somebody", "MIT", self.folder(README="MIT, see the internet"))
        # Another licence's text isn't enough.
        with self.assertRaisesRegex(Missing, "no text of ISC"):
            texts("somebody", "MIT AND ISC", self.folder(LICENSE=MIT.format("A")))

    def test_the_same_text_is_there_once_and_every_author_stays(self):
        apache = STANDARD["Apache-2.0"].read_text()
        named = apache.replace("[yyyy] [name of copyright owner]", "2020 Somebody").replace("   ", " ")
        folders = {
            "a": self.folder(LICENSE_APACHE=apache, LICENSE_MIT=MIT.format("A")),
            "b": self.folder(LICENSE_APACHE=named, NOTICE="Thanks to C"),
            "d": self.folder(LICENSE=MIT.format("D")),
            "e": self.folder(LICENSE=MIT.format("E")),
        }
        kinds = {"a": "MIT OR Apache-2.0", "b": "Apache-2.0", "d": "MIT", "e": "MIT"}
        result = page("Title", [(name, "1", *texts(name, kinds[name], folder), "") for name, folder in folders.items()])
        self.assertEqual(result.count("END OF TERMS AND CONDITIONS"), 1)
        for text in ["2020 Somebody", "Thanks to C", "(c) D", "(c) E", "a, b"]:
            self.assertIn(text, result)
        self.assertNotIn("(c) A", result, "Apache was chosen")

    def test_a_second_licence_in_the_same_file_stays(self):
        both = STANDARD["Apache-2.0"].read_text() + "\n\n" + ISC
        for expression in ["ISC AND (Apache-2.0 OR ISC)", "Apache-2.0"]:
            self.assertIn(ISC, "".join(texts("one", expression, self.folder(LICENSE=both))[1]))

    def test_the_jpeg_line(self):
        line = "This software is based in part on the work of the Independent JPEG Group"
        self.assertIn(line, page("", [("jpeg-encoder", "1", "IJG", ["text"], "")]))
        self.assertNotIn(line, page("", [("other", "1", "MIT", ["text"], "")]))


if __name__ == "__main__":
    unittest.main()
