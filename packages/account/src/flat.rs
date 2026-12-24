/// Whether this is one flat JSON object in the strict form that `ACCOUNT.md` asks of entries and records.
///
/// JSON readers differ in what they forgive: how deep it nests, a name used twice, odd letters in a name. An entry
/// that one device takes and another refuses would freeze the account for good, and only a device key is needed to
/// write one. So this looks at the bytes by hand, the same way on every platform, before any reader does.
/// `packages/RemoteKit/Sources/RemoteKit/FlatJSON.swift` is its twin: change them together.
pub fn is_flat(json: &[u8]) -> bool {
    std::str::from_utf8(json).is_ok() && Reader { json, at: 0 }.object().is_some()
}

struct Reader<'a> {
    json: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn object(&mut self) -> Option<()> {
        self.expect(b"{")?;
        let mut names = vec![];
        loop {
            self.expect(b"\"")?;
            let name = self.run(u8::is_ascii_alphabetic);
            if name.is_empty() || names.contains(&name) {
                return None;
            }
            names.push(name);
            self.expect(b"\":")?;
            self.value()?;
            match self.next()? {
                b',' => {}
                b'}' => return (self.at == self.json.len()).then_some(()),
                _ => return None,
            }
        }
    }

    fn value(&mut self) -> Option<()> {
        match self.next()? {
            b'"' => self.text(),
            b't' => self.expect(b"rue"),
            b'f' => self.expect(b"alse"),
            b'n' => self.expect(b"ull"),
            b'-' => self.number().filter(|digits| *digits != b"0").map(drop),
            b'0'..=b'9' => {
                self.at -= 1;
                self.number().map(drop)
            }
            _ => None,
        }
    }

    /// A whole number that fits 64 bits whatever its digits are.
    fn number(&mut self) -> Option<&'a [u8]> {
        let digits = self.run(u8::is_ascii_digit);
        let right = digits == b"0" || (1..=18).contains(&digits.len()) && digits[0] != b'0';
        right.then_some(digits)
    }

    /// The rest of a text, after its first quote.
    fn text(&mut self) -> Option<()> {
        loop {
            match self.next()? {
                b'"' => return Some(()),
                b'\\' => match self.next()? {
                    b'"' | b'\\' | b'/' | b'b' | b'f' | b'n' | b'r' | b't' => {}
                    b'u' => {
                        let (first, second) = (self.next()?, self.next()?);
                        let digits = [first, second, self.next()?, self.next()?];
                        // Half a character. Readers don't agree on what to make of one.
                        let half = matches!(first, b'd' | b'D') && !matches!(second, b'0'..=b'7');
                        if half || !digits.iter().all(u8::is_ascii_hexdigit) {
                            return None;
                        }
                    }
                    _ => return None,
                },
                0..=0x1f => return None,
                _ => {}
            }
        }
    }

    fn next(&mut self) -> Option<u8> {
        let byte = *self.json.get(self.at)?;
        self.at += 1;
        Some(byte)
    }

    fn expect(&mut self, bytes: &[u8]) -> Option<()> {
        self.json[self.at..]
            .starts_with(bytes)
            .then(|| self.at += bytes.len())
    }

    fn run(&mut self, fits: fn(&u8) -> bool) -> &'a [u8] {
        let json = &self.json[self.at..];
        let run = &json[..json.iter().take_while(|byte| fits(byte)).count()];
        self.at += run.len();
        run
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_strict_form_passes() {
        for right in [
            r#"{"a":1}"#,
            r#"{"a":"","bC":-12,"c":0,"d":true,"e":false,"f":null}"#,
            r#"{"a":"\"\\\/\b\f\n\r\t\u0000\ud7ff\uE000é🖥"}"#,
            r#"{"a":999999999999999999}"#,
        ] {
            assert!(is_flat(right.as_bytes()), "{right}");
        }
        for wrong in [
            "",
            "{",
            "{}",
            "[]",
            "1",
            "{\"a\":1",
            r#"{"a":1}x"#,
            r#"{"a":1,}"#,
            r#"{,"a":1}"#,
            r#"{"a":}"#,
            r#"{"a"}"#,
            r#" {"a":1}"#,
            r#"{"a":1} "#,
            r#"{"a": 1}"#,
            "{\"a\":1}\n",
            r#"{"a":1,"a":1}"#,
            r#"{"":1}"#,
            r#"{"a1":1}"#,
            r#"{"\u0061":1}"#,
            r#"{"a":[]}"#,
            r#"{"a":{}}"#,
            r#"{"a":1.0}"#,
            r#"{"a":1e2}"#,
            r#"{"a":-0}"#,
            r#"{"a":-}"#,
            r#"{"a":01}"#,
            r#"{"a":+1}"#,
            r#"{"a":1000000000000000000}"#,
            r#"{"a":tru}"#,
            r#"{"a":NaN}"#,
            r#"{"a":'b'}"#,
            r#"{"a":"\x"}"#,
            r#"{"a":"\u12g4"}"#,
            r#"{"a":"\ud800"}"#,
            r#"{"a":"\uDBFF\uDFFF"}"#,
            r#"{"a":"b}"#,
            "{\"a\":\"\n\"}",
            "{\"device\u{212a}ey\":1}",
            "\u{feff}{\"a\":1}",
        ] {
            assert!(!is_flat(wrong.as_bytes()), "{wrong}");
        }
        assert!(!is_flat(b"{\"a\":\"\xff\"}"));
    }
}
