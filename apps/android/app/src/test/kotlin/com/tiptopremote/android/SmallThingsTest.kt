package com.tiptopremote.android

import com.tiptopremote.android.account.SignIn
import com.tiptopremote.android.ui.DeviceLook
import com.tiptopremote.android.ui.DeviceLook.Finish
import com.tiptopremote.android.ui.DeviceLook.Kind
import java.io.File
import java.net.InetAddress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

    @Test fun `an address that works everywhere comes first`() {
        fun best(vararg all: String) = Finder.best(all.map(InetAddress::getByName))
        assertEquals("192.168.1.4", best("fe80::1", "2001:db8::1", "192.168.1.4"))
        assertEquals("2001:db8:0:0:0:0:0:1", best("fe80::1", "2001:db8::1"))
        assertNull(best())
    }

    @Test fun `the test sign-in needs a private address`() {
        for (yes in listOf("http://10.0.2.2:8080", "http://192.168.1.9", "http://127.0.0.1:1", "http://localhost:8080", "http://[::1]:8080")) assertTrue(yes, SignIn.isPrivate(yes))
        for (no in listOf("", "https://api.example.com", "http://8.8.8.8", "http://10.example.com", "nonsense")) assertFalse(no, SignIn.isPrivate(no))
    }
}
