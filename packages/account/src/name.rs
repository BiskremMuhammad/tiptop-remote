/// A name that came from somebody else or was typed: at most 48 characters, nothing invisible, no spaces around it. `None` when nothing is left.
/// The same rule as `asDeviceName` in Swift.
pub fn clean_name(name: &str) -> Option<String> {
    let visible: String = (name.chars())
        .filter(|c| !is_invisible(*c))
        .take(48)
        .collect();
    let is_space = |c| {
        matches!(
            c,
            ' ' | '\u{A0}' | '\u{1680}' | '\u{2000}'
                ..='\u{200A}' | '\u{202F}' | '\u{205F}' | '\u{3000}'
        )
    };
    let clean = visible.trim_matches(is_space);
    (!clean.is_empty()).then(|| clean.into())
}

/// Unicode's control and format characters (Cc and Cf), which include everything that changes text direction.
fn is_invisible(c: char) -> bool {
    c.is_control()
        || matches!(c,
            '\u{AD}' | '\u{600}'..='\u{605}' | '\u{61C}' | '\u{6DD}' | '\u{70F}' | '\u{890}'..='\u{891}' | '\u{8E2}'
            | '\u{180E}' | '\u{200B}'..='\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2060}'..='\u{2064}' | '\u{2066}'..='\u{206F}'
            | '\u{FEFF}' | '\u{FFF9}'..='\u{FFFB}' | '\u{110BD}' | '\u{110CD}' | '\u{13430}'..='\u{1343F}' | '\u{1BCA0}'..='\u{1BCA3}'
            | '\u{1D173}'..='\u{1D17A}' | '\u{E0001}' | '\u{E0020}'..='\u{E007F}')
}
