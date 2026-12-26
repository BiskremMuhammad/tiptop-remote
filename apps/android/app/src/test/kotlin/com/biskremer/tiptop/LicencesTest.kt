package com.biskremer.tiptop

import com.biskremer.tiptop.ui.LicencePiece
import com.biskremer.tiptop.ui.LicencePiece.Kind
import com.biskremer.tiptop.ui.readLicences
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LicencesTest {
    @Test fun `names, licences and paragraphs`() = assertEquals(
        listOf(
            LicencePiece(Kind.Text, "Others", 0), LicencePiece(Kind.Text, "Thanks", 10),
            LicencePiece(Kind.Name, "a 1, b 2", 36), LicencePiece(Kind.Licence, "MIT", 4), LicencePiece(Kind.Text, "One\ntwo", 12), LicencePiece(Kind.Text, "  three", 10),
            LicencePiece(Kind.Name, "c", 36), LicencePiece(Kind.Licence, "ISC", 4), LicencePiece(Kind.Text, "four", 12),
        ),
        readLicences("Others\n\nThanks\n\n@@ a 1, b 2\nMIT\n\nOne\ntwo\n\n\n  three\n\n@@ c\nISC\n\nfour\n"),
    )

    @Test fun `the page that is in the app`() {
        val pieces = readLicences(generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "licences/android.txt") }.first { it.exists() }.readText())
        val names = pieces.filter { it.kind == Kind.Name }.joinToString { it.text }
        for (name in listOf("jpeg-encoder", "Rust standard library", "androidx.compose.ui", "org.jetbrains.kotlin ", "net.java.dev.jna", "libffi", "com.google.android.gms")) assertTrue(name, name in names)
        assertTrue(pieces.any { "Independent JPEG Group" in it.text })
        assertTrue("A paragraph that is too long to be drawn quickly", pieces.all { it.text.length < 8000 })
    }
}
