package com.biskremer.tiptop.ui

/** One paragraph of the page of licences. `above`: the free space over it. */
internal data class LicencePiece(val kind: Kind, val text: String, val above: Int) {
    enum class Kind { Name, Licence, Text }
}

/** The file that licences/licences.py writes, cut into the paragraphs of the page. */
internal fun readLicences(file: String): List<LicencePiece> = buildList {
    for (block in file.splitToSequence("\n\n")) {
        val text = block.trim('\n')
        if (text.isEmpty()) continue
        if (text.startsWith("@@ ")) {
            add(LicencePiece(LicencePiece.Kind.Name, text.substring(3).substringBefore('\n'), 36))
            add(LicencePiece(LicencePiece.Kind.Licence, text.substringAfter('\n'), 4))
        } else add(LicencePiece(LicencePiece.Kind.Text, text, if (isEmpty()) 0 else if (last().kind == LicencePiece.Kind.Licence) 12 else 10))
    }
}
