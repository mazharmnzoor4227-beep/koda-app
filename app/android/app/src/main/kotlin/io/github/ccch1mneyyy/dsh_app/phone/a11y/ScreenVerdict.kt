package io.github.ccch1mneyyy.dsh_app.phone.a11y

/**
 * What an action may honestly say about the screen after it.
 *
 * The one rule: **缺少观测依据不等于界面没变**。Empty fingerprints on both sides, or a screen
 * whose content is filtered (see [TreeCapture] `unreadableWindowTitle`), mean "cannot verify" —
 * saying 「没有明显变化」 there makes the model retry an action that already worked, and saying
 * 「可能已经到头了」 after a scroll makes it give up on a list it never reached the end of.
 */
internal object ScreenVerdict {
    const val UNCHANGED = "No obvious change on screen."
    const val SCROLL_END = "Content did not change; possibly already at the end."
    // l10n:keep agent screen result
    const val UNVERIFIABLE = "(Action submitted, but the result cannot be verified: not enough readable content, possibly limited by the sensitive-view policy.)"
    // vivo's calculator: its display EditText always reads "" while the digits change on screen.
    // l10n:keep agent screen result
    const val UNSEEN_CHANGE = "(The readable text did not change, but this app just reported a UI update: some displays (like a calculator readout) cannot be read by screen reading, " +
        "so do not assume it had no effect. Verify with a screenshot if possible; otherwise continue the plan and ask the user to verify at the end. Do not repeat this step directly.)"
    const val KEYBOARD_HIDDEN = "Keyboard hidden."
    const val KEYBOARD_SHOWN = "Keyboard shown."

    /**
     * The sentence to append after 「已点击…」/「已返回…」. Empty when the tree changed (or the
     * window insets did) and both screens are readable: the new screen speaks for itself.
     *
     * @param comparable both before and after had readable elements to compare
     * @param changed observed content, app/window identity, bounds or keyboard state differ
     * @param keyboard what happened to the IME, when that is what changed
     * @param scrolled the action was a scroll, so "unchanged" would read as "end of list"
     * @param appReported the front app sent content/text-change events after the action
     */
    fun note(comparable: Boolean, changed: Boolean, keyboard: String?, scrolled: Boolean, appReported: Boolean = false): String = when {
        !comparable -> listOfNotNull(keyboard, UNVERIFIABLE).joinToString("")
        keyboard != null -> keyboard
        changed -> ""
        // A list's rows are in the tree, so a scroll with the same tree did not move it, whatever
        // else (a playing video, a clock) the app redrew meanwhile.
        scrolled -> SCROLL_END
        appReported -> UNSEEN_CHANGE
        else -> UNCHANGED
    }

    data class Effect(val note: String, val screenChanged: Boolean?)

    fun effect(observations: ActionObservations, current: ScreenObservation, numberedTap: Boolean,
               ok: Boolean, scrolled: Boolean, appReported: Boolean,
               admittedTap: ScreenObservation? = observations.beforeDispatch): Effect {
        // A retained number binds the target; its page may have changed before the tap.
        val before = if (numberedTap) admittedTap else observations.published
        val comparable = before != null && current.comparableTo(before)
        val changed = before != null && current.changedFrom(before)
        val keyboard = before?.let(current::keyboardChange)
        val note = if (ok) note(comparable, changed, keyboard, scrolled, appReported)
            else unconfirmedActionNote(comparable, changed, keyboard)
        return Effect(note, screenChanged(comparable, changed, appReported))
    }

    /** What the step trace may record: an unseen change is neither "changed" nor "unchanged". */
    fun screenChanged(comparable: Boolean, changed: Boolean, appReported: Boolean): Boolean? = when {
        !comparable -> null
        changed -> true
        appReported -> null
        else -> false
    }
}

/** No completed-request receipt: unchanged content is not evidence that scrolling reached its end. */
internal fun unconfirmedActionNote(comparable: Boolean, changed: Boolean, keyboard: String?): String =
    keyboard ?: if (comparable && changed) "" else
        "(This result is still unconfirmed; check the screen first and do not retry automatically.)" // l10n:keep agent result
