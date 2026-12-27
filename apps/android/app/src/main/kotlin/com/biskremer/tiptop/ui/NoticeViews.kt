package com.biskremer.tiptop.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.notices.Notices

/** Offers notifications, before Android asks. */
@Composable
internal fun OfferCard(notices: Notices) = Card("Turn on notifications", "So you know right away when a new device tries to join your account.") {
    BackHandler(onBack = notices::putOff)
    MainButton("Turn on", Modifier.padding(top = 6.dp), action = notices::accept)
    LinkButton("Not now", action = notices::putOff)
}

/** Somebody tapped the notification, and there is no request to show. */
@Composable
internal fun AfterTapCard(notices: Notices) {
    BackHandler(onBack = notices::endTap)
    // It stays while the card fades away.
    val last = remember { arrayOf(notices.card) }
    notices.card?.let { last[0] = it }
    when (last[0]) {
        Notices.Card.Moment -> Card("One moment") { Busy(); LinkButton("Cancel", action = notices::endTap) }
        Notices.Card.Nothing -> Card("Nothing needs you now", "It was answered on another device, or it ran out.") { MainButton("OK", Modifier.padding(top = 6.dp), action = notices::endTap) }
        Notices.Card.Offline -> Card("You’re offline", "If something still needs you, it shows here when you’re back online.") { MainButton("OK", Modifier.padding(top = 6.dp), action = notices::endTap) }
        null -> {}
    }
}

/** The switch is Android's, so that there is only one. */
@Composable
internal fun NoticesRow(notices: Notices) = SettingRow("New device requests", if (notices.worksHere) "Tiptop tells you on this $thisDevice" else "You only see them in Tiptop") {
    LinkButton(if (notices.worksHere) "Change…" else "Allow…", action = notices::change)
}
