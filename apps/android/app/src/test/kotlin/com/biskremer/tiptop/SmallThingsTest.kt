package com.biskremer.tiptop

import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.ui.DeviceLook.Finish
import com.biskremer.tiptop.ui.DeviceLook.Kind
import com.biskremer.tiptop.ui.Lit
import com.biskremer.tiptop.ui.Page
import com.biskremer.tiptop.ui.back
import com.biskremer.tiptop.ui.lettersOf
import com.biskremer.tiptop.ui.with
import java.io.File
import java.net.InetAddress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SmallThingsTest {
    @Test fun `a computer's hint becomes a look, and anything unknown is refused`() {
        assertEquals(DeviceLook(Kind.Laptop, "pro", Finish.Sand), DeviceLook.from("laptop-pro"))
        assertEquals("tower-cube-olive", DeviceLook.from("tower-cube-olive")?.id)
        assertEquals(Finish.Bronze, DeviceLook.from("desktop-wide-pink")?.finish)
        for (bad in listOf(null, "", "laptop", "phone-pro", "laptop-cube", "../x")) assertNull(bad, DeviceLook.from(bad))
    }

    @Test fun `there is a picture for every look and every step of its turn`() {
        val pictures = File("../../mac/Resources/Devices").list()!!.toSet()
        for (kind in Kind.entries) for (shape in kind.shapes.keys) for (finish in Finish.entries) {
            val id = DeviceLook(kind, shape, finish).id
            assertTrue(id, "s-$id.webp" in pictures && (0..15).all { "$id-%02d.webp".format(it) in pictures })
        }
    }

    @Test fun `picking a look ends when the last computer is gone`() {
        assertEquals(Page.Home, Page.Look.with(hasComputer = false))
        for (page in Page.entries) assertEquals(page, page.with(hasComputer = true))
        assertEquals(Page.Settings, Page.Settings.with(hasComputer = false))
        for (page in Page.entries) assertEquals(if (page == Page.Licences) Page.Settings else Page.Home, page.back)
    }

    /** The older list names none. */
    @Test fun `there is a picture for every bar that the list of screens names`() {
        val pictures = File("../../mac/Resources/Devices")
        val every = HostSystem.entries.flatMap { listOf(Lit(null, it), Lit(null, it, hasLightBar = false)) }
        for (bar in Regex("\"bar\": *\"([^\"]+)\"").findAll(pictures.resolve("screens.json").readText()))
            for (lit in every) assertTrue(lit.bar(bar.groupValues[1]), pictures.resolve(lit.bar(bar.groupValues[1])).exists())
    }

    @Test fun `an address that works everywhere comes first`() {
        fun best(vararg all: String) = Finder.best(all.map(InetAddress::getByName))
        assertEquals("192.168.1.4", best("fe80::1", "2001:db8::1", "192.168.1.4"))
        assertEquals("2001:db8:0:0:0:0:0:1", best("fe80::1", "2001:db8::1"))
        assertNull(best())
    }

    @Test fun `without a picture there are letters`() {
        assertEquals("AM", lettersOf("Alex van der morgan"))
        assertEquals("S", lettersOf(" sam "))
        assertEquals("😀B", lettersOf("😀x Bo"))
        for (none in listOf(null, "", "  ")) assertNull(lettersOf(none))
    }
}
