package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.notices.NoticeAccount
import com.biskremer.tiptop.notices.NoticeAccount.Answer
import com.biskremer.tiptop.notices.NoticeMemory
import com.biskremer.tiptop.notices.NoticeSystem
import com.biskremer.tiptop.notices.NoticeSystem.Permission
import com.biskremer.tiptop.notices.Notices
import com.biskremer.tiptop.notices.SystemNotices
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** For the demo: neither Android nor Google is asked anything. */
object PretendNotices {
    /** `scene`: `offer`, `allowed` or `refused`, the cards after a tap `moment`, `nothing` and `offline`, or `rings`: a real notification after 5 seconds, if Android allows them. */
    fun make(scene: String, account: Account, app: TiptopApp, scope: CoroutineScope): Notices {
        lateinit var notices: Notices
        val system = object : NoticeSystem {
            override val canCome = true
            override var permission = if (scene == "refused") Permission.Refused else Permission.Allowed
            override val isInFront get() = app.isInUse
            override fun ask() = false
            override fun openSettings() {}
            override fun listen(on: Boolean) {}
            override suspend fun register(): Boolean { delay(300); notices.gotAddress("demo"); return true }
            override suspend fun forget() = true
            override fun clear() {}
        }
        val memory = object : NoticeMemory {
            override var isOn = scene == "allowed"
            override var owesForgetting = false
            override var wasAsked = true
            override var wasOffered = scene != "offer"
            override fun turnOn() { isOn = true }
            override fun turnOff() { isOn = false; owesForgetting = true }
            override fun forgotten() { owesForgetting = false }
        }
        notices = Notices(pretend(account), system, memory, scope)
        notices.start()
        notices.card = when (scene) { "moment" -> Notices.Card.Moment; "nothing" -> Notices.Card.Nothing; "offline" -> Notices.Card.Offline; else -> null }
        if (scene == "rings") scope.launch { SystemNotices.makeChannel(app); delay(5000); SystemNotices.show(app) }
        return notices
    }

    private fun pretend(account: Account) = object : NoticeAccount {
        override val isActive get() = account.phase == Account.Phase.Active
        override val isConnected get() = account.isConnected
        override val stay = 0L
        override val requestId get() = account.request?.id
        override var lastLooked: Long? = null
        override fun lookAgain() { lastLooked = System.currentTimeMillis() }
        override suspend fun setAddress(address: String) = Answer.Yes
        override suspend fun dropAddress() = Answer.Yes
    }
}
