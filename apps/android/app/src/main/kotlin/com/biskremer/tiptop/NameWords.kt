package com.biskremer.tiptop

import java.text.Normalizer

/** A name that somebody else gave, without what can't be seen. The same rule as in the engine, counted in whole characters. */
fun cleanName(name: String): String {
    val seen = name.codePoints().filter { !Character.isISOControl(it) && Character.getType(it) != Character.FORMAT.toInt() }.limit(48).toArray()
    return String(seen, 0, seen.size).trim()
}

/** Whether two names look the same to a person. An announced name may have spaces for its dots. Only for comparing: what is shown and saved keeps them. */
internal fun isSameName(one: String, other: String): Boolean {
    fun plain(name: String) = Normalizer.normalize(cleanName(name).replace('.', ' ').trim(), Normalizer.Form.NFC)
    return plain(one) == plain(other)
}

/** Only while the system asks. */
internal fun biometricTitle(name: String) = "${BIOMETRIC.replaceFirstChar(Char::uppercase)} to open ${isolated(name)}"

internal fun codeTitle(name: String) = "Does ${isolated(name)} show this code?"

/** `picked`: the name on the page. `saved`: the one the computer gives over the encrypted connection. Empty when they are the same. */
internal fun pickedNote(picked: String, saved: String) = if (isSameName(picked, saved)) "" else "You picked ${isolated(picked)}. It will be saved as ${isolated(saved)}."
