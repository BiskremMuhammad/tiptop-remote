package com.biskremer.tiptop

/**
 * Which `MainActivity` counts. After Back, up to Android 11, a new one can be in front before the old one has stopped. The app was left
 * then too, so that is said once, at the change. What the old one says later is about nothing that anybody sees.
 */
class CurrentPage(private val left: () -> Unit) {
    private var page: Any? = null
    private var isVisible = false

    fun isIt(page: Any) = page === this.page
    fun begins(page: Any) {
        if (isVisible) left()
        this.page = page
        isVisible = false
    }
    /** An old one can also come back, once the new one is gone. Then it counts again. */
    fun visible(page: Any) {
        if (!isIt(page)) begins(page)
        isVisible = true
    }
    fun stopped(page: Any) {
        if (!isIt(page) || !isVisible) return
        isVisible = false
        left()
    }
    fun ended(page: Any) { if (isIt(page)) this.page = null }
}
