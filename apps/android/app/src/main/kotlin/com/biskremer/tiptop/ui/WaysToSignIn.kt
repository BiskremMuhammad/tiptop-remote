package com.biskremer.tiptop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.R
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.Trouble
import kotlinx.coroutines.delay

/** The ways to sign in to this account, for one visit to the settings. Only the server's word, so an old answer is never shown and nothing else depends on it. */
internal class WaysToSignIn(private val account: Account) {
    /** Null: not known now. Then nothing is shown. */
    var ways by mutableStateOf<List<Account.Way>?>(null); private set
    var takingOff by mutableStateOf<String?>(null); private set
    var problem by mutableStateOf<String?>(null); private set
    /** For a screen reader. */
    var said by mutableStateOf(""); private set

    suspend fun read() { ways = ask() }
    fun forget() { ways = null }

    private suspend fun ask(): List<Account.Way>? {
        val found = account.signIns()
        // The page has its own words for being offline, and nobody asked for this.
        if (found == null) account.problemSeen()
        return found?.ifEmpty { null }
    }

    suspend fun takeOff(provider: String) {
        if (takingOff != null) return
        takingOff = provider; problem = null; said = ""
        try {
            if (account.takeOffSignIn(provider)) return isOff(provider)
            val trouble = account.trouble ?: return   // they changed their mind
            val words = account.problem
            account.problemSeen()
            if (trouble == Trouble.Known) { problem = words; return }
            val now = ask()
            if (trouble != Trouble.MadeAccount && now != null && now.none { it.provider == provider }) return isOff(provider)
            ways = now
            problem = if (trouble == Trouble.MadeAccount) "${wayName(provider)} made this account, so it stays." else "That didn’t work. Try again."
        } finally { takingOff = null }
    }

    private fun isOff(provider: String) { ways = ways?.filter { it.provider != provider }; said = "${wayName(provider)} is off your account" }
}

internal enum class Standing { Made, On, Off }

/** Always both that this app knows: a way can go without its owner doing it, and a missing row isn't noticed. The one that made the account comes first. */
internal fun wayRows(ways: List<Account.Way>) = listOf("google", "apple").map { provider ->
    val way = ways.find { it.provider == provider }
    provider to if (way == null) Standing.Off else if (way.made) Standing.Made else Standing.On
}.sortedBy { it.second != Standing.Made }

/** `others`: the ways that stay. */
internal fun takeOffNote(others: List<Account.Way>) =
    "Devices added with it stay. Remove any you don’t know." + (others.firstNotNullOfOrNull { wayName(it.provider) }?.let { " From now on, sign in with $it on every device." } ?: "")

@Composable
internal fun WaysPanel(account: Account, signIns: WaysToSignIn, ask: (AccountQuestion) -> Unit) {
    // Each time the page opens, and again when the connection is back.
    LaunchedEffect(signIns, account.isConnected) { if (account.isConnected) signIns.read() else signIns.forget() }
    AnimatedVisibility(signIns.ways != null, enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) {
        val ways = signIns.ways ?: return@AnimatedVisibility
        Panel("Ways to sign in") {
            wayRows(ways).forEachIndexed { index, (provider, standing) ->
                key(provider) {
                    if (index > 0) Line()
                    WayRow(provider, standing, signIns.takingOff) { ask(AccountQuestion.TakeOff(provider, takeOffNote(ways.filter { it.provider != provider }))) }
                }
            }
            if (signIns.said.isNotEmpty()) Box(Modifier.size(1.dp).semantics { liveRegion = LiveRegionMode.Polite; contentDescription = signIns.said })
        }
    }
}

@Composable
private fun WayRow(provider: String, standing: Standing, takingOff: String?, takeOff: () -> Unit) = Row(
    Modifier.fillMaxWidth().heightIn(min = if (standing == Standing.On) 56.dp else 64.dp).padding(vertical = 4.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
) {
    val isApple = provider == "apple"
    val ink = if (standing == Standing.Off) Theme.colors.soft else Theme.colors.text
    Image(painterResource(if (isApple) R.drawable.apple else R.drawable.google), null, Modifier.size(20.dp), colorFilter = if (isApple || standing == Standing.Off) ColorFilter.tint(ink) else null)
    // 12 from the lines, as in SettingRow.
    Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
        Text(wayName(provider).orEmpty(), weight = FontWeight.Medium, color = ink)
        if (standing != Standing.On) Text(if (standing == Standing.Made) "Made this account" else "Not on this account", size = Theme.small, color = Theme.colors.soft)
    }
    AnimatedVisibility(standing == Standing.On, enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) {
        var isSlow by remember(takingOff) { mutableStateOf(false) }
        if (takingOff == provider) LaunchedEffect(Unit) { delay(1000); isSlow = true }
        if (isSlow) Busy(Modifier.padding(end = 12.dp))
        else LinkButton("Take off", Modifier.semantics { contentDescription = "Take ${wayName(provider)} off" }, enabled = takingOff == null, action = takeOff)
    }
}

/** After a while, so that what mostly takes no time doesn't flash. */
@Composable
internal fun AfterASecond(content: @Composable () -> Unit) {
    var shows by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { delay(1000); shows = true }
    AnimatedVisibility(shows, enter = fadeIn(tween(250))) { Column(horizontalAlignment = Alignment.CenterHorizontally) { content() } }
}
