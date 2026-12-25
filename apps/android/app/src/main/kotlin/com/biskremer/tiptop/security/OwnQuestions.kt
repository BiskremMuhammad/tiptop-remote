package com.biskremer.tiptop.security

/** Windows of the system that are open because the app wanted them, such as the fingerprint for opening a computer. On the main thread. */
class OwnQuestions {
    class Ticket
    private val open = mutableSetOf<Ticket>()
    val isOpen get() = open.isNotEmpty()
    /** Called when the last one is over. */
    var ended: () -> Unit = {}

    fun begin() = Ticket().also(open::add)
    fun end(ticket: Ticket?) { if (open.remove(ticket) && open.isEmpty()) ended() }
    /** The app was left. None of them may keep it visible after that, also if an answer never comes. */
    fun forget() = open.clear()

    suspend fun <T> during(question: suspend () -> T): T {
        val ticket = begin()
        try { return question() } finally { end(ticket) }
    }
}
