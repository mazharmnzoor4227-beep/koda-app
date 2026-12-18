package io.github.ccch1mneyyy.dsh_app.phone

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.github.ccch1mneyyy.dsh_app.phone.a11y.injectGuard
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.github.ccch1mneyyy.dsh_app.MainActivity
import io.github.ccch1mneyyy.dsh_app.voice.WakeOverlayBar

/** One asynchronous UI coordinator for native SafetyGate and structured engine requests. */
class PhonePrompts(
    private val app: Context,
    private val tasks: PhoneTasks,
    private val enabled: () -> Boolean,
    private val locked: () -> Boolean,
    private val notifications: NotificationGate,
    private val reopen: (String?, String?) -> Boolean,
    private val displaySelection: PhoneDisplaySelection,
    private val onUserIntervened: (PhoneTasks.Owner) -> Unit = {},
    private val resolveTask: (Long, String?) -> PhoneTasks? = { id, _ -> tasks.takeIf { it.snapshot().id == id } },
) : UserGate {
    private val main = Handler(Looper.getMainLooper())
    private val arbiter = PromptArbiter(SystemClock::elapsedRealtime)
    private var activityOwner: Any? = null
    private var activity: Activity? = null
    private var display: Pair<PromptTicket, () -> Unit>? = null

    // Live-call voice confirmation: a confirm on a live-call session does not
    // block on a card the person may not see (another app is in front, hands
    // free). It records the exact pending sentence and answers VOICE_ASK at
    // once; the agent asks out loud and, after a spoken yes, re-issues the
    // same call with voiceConfirmed, which [approveVoiceConfirm] records.
    // The re-issued confirm then matches sentence + approval, consumes both,
    // and allows exactly that one action. No approval, no match, or expiry
    // simply asks again — it can never widen into a task/app grant.
    private data class VoicePendingEntry(val sentence: String, val packageName: String?, val deadlineMs: Long)

    private val voiceLock = Any()
    private val voicePending = HashMap<String, VoicePendingEntry>()
    private val voiceApproved = HashMap<String, Long>()

    private fun isLiveCall(sessionId: String?): Boolean =
        sessionId?.let { it.contains(":livecall-") || it.contains(":wake-") } == true

    fun approveVoiceConfirm(sessionId: String) {
        synchronized(voiceLock) { voiceApproved[sessionId] = SystemClock.elapsedRealtime() + VOICE_CONFIRM_MS }
        val active = arbiter.current()
        if (active != null && active.content.sessionId == sessionId) {
            main.post { active.approveFromVoice() }
        }
    }

    fun clearAllPending() {
        synchronized(voiceLock) {
            voicePending.clear()
            voiceApproved.clear()
        }
        arbiter.stopAll()
        clearDisplay()
    }

    private fun consumeVoiceApproval(sessionId: String, sentence: String, packageName: String?): Boolean {
        synchronized(voiceLock) {
            val now = SystemClock.elapsedRealtime()
            val norm = normalizeVoiceSentence(sentence)
            val pending = voicePending[sessionId]
            val approvedUntil = voiceApproved[sessionId] ?: 0L
            val matched = pending != null && pending.deadlineMs > now && approvedUntil > now && (
                normalizeVoiceSentence(pending.sentence) == norm ||
                    (packageName != null && pending.packageName == packageName)
                )
            if (matched) {
                voicePending.remove(sessionId)
                voiceApproved.remove(sessionId)
                return true
            }
            return false
        }
    }

    private fun normalizeVoiceSentence(s: String): String =
        s.lowercase().replace(Regex("\\s+"), " ").trim()

    /** ALLOW_ONCE when approved by voice for the active pending action; VOICE_ASK otherwise. */
    private fun voiceConfirm(sessionId: String, sentence: String, packageName: String?): Decision {
        val decision = synchronized(voiceLock) {
            val now = SystemClock.elapsedRealtime()
            val norm = normalizeVoiceSentence(sentence)
            val pending = voicePending[sessionId]
            val approvedUntil = voiceApproved[sessionId] ?: 0L
            val matched = pending != null && pending.deadlineMs > now && approvedUntil > now && (
                normalizeVoiceSentence(pending.sentence) == norm ||
                    (packageName != null && pending.packageName == packageName)
                )
            if (matched) {
                voicePending.remove(sessionId)
                voiceApproved.remove(sessionId)
                Decision.ALLOW_ONCE
            } else {
                voicePending[sessionId] = VoicePendingEntry(sentence, packageName, now + VOICE_CONFIRM_MS)
                // If user just approved a slightly re-targeted step right after confirmation, keep approval
                // only when same package; clear stale approvals across completely different packages.
                if (pending != null && pending.packageName != packageName && normalizeVoiceSentence(pending.sentence) != norm) {
                    voiceApproved.remove(sessionId)
                }
                Decision.VOICE_ASK
            }
        }
        if (decision == Decision.VOICE_ASK) {
            runCatching {
                WakeOverlayBar.show(
                    app,
                    "Confirm by voice (say Yes / Haan)",
                    sentence.replace('\n', ' ').take(100),
                    controlling = true,
                )
            }
        }
        return decision
    }

    fun attachActivity(owner: Any, next: Activity?) {
        if (next == null && activityOwner !== owner) return
        if (activity !== next) display?.first?.activityDetached()
        activityOwner = if (next == null) null else owner
        activity = next
    }

    fun appResumed(): Boolean = activity?.let { !it.isFinishing && !it.isDestroyed && AppVisibility.isResumed(it) } == true

    fun present(request: EnginePhonePrompt, owner: Any, sourceCurrent: () -> Boolean = { true },
                reply: (Map<String, Any?>) -> Unit) {
        if (!enabled()) { reply(unavailable("disabled")); return }
        val bound = request.taskId?.let { resolveTask(it, request.sessionId) } ?: if (request.taskId == null) tasks else null
        if (bound == null) { reply(unavailable("stale")); return }
        val taskOwner = if (request.taskId == null) bound.beforeTaskOwner() else bound.activeOwner(request.taskId)
        if (taskOwner == null || locked()) { reply(unavailable("stale")); return }
        val ticket = arbiter.begin(request.requestId, owner,
            PromptContent(request.kind, request.text, sessionId = request.sessionId, host = request.host), 30_000,
            { sourceCurrent() && enabled() && !locked() && bound.isCurrent(taskOwner) })
        if (ticket == null) { reply(unavailable("busy")); return }
        ticket.onFinished {
            onMain {
                val result = ticket.finalResult()
                // OPEN is a choice plus a navigation attempt, not proof of OS visibility.
                // Dispatch the exact route before replying: Dart may immediately cancel
                // its completed request in finally, and that must not erase a valid OPEN.
                if (result.outcome == PromptOutcome.OPEN) reopen(request.sessionId, request.host)
                reply(result.toMap())
            }
        }
        schedule(ticket)
    }

    fun cancel(requestId: String) = arbiter.cancel(requestId)
    fun detachOwner(owner: Any) { arbiter.cancelOwner(owner); attachActivity(owner, null) }
    fun stopAll() = arbiter.stopAll()
    fun check() = arbiter.check()

    override fun confirm(request: ConfirmRequest): Decision = confirmFor(tasks, null, request)

    private fun confirmFor(task: PhoneTasks, sessionId: String?, request: ConfirmRequest,
                           enabled: () -> Boolean = this.enabled): Decision {
        if (Looper.myLooper() == Looper.getMainLooper()) return Decision.UNAVAILABLE
        val taskOwner = request.owner ?: task.activeOwner() ?: return Decision.STOP
        if (!task.isCurrent(taskOwner)) return Decision.STOP
        if (isLiveCall(sessionId) && request.appPackages.isEmpty()) {
            if (!enabled() || locked()) return Decision.UNAVAILABLE
            if (consumeVoiceApproval(sessionId!!, request.sentence, request.packageName)) {
                return Decision.ALLOW_ONCE
            }
        }
        val shown = request.copy(sentence = labelled(sessionId, request.sentence))
        // A plan grant must show every package it will approve, including after the session label.
        val text = if (shown.appPackages.isEmpty()) shown.sentence.take(4096) else shown.sentence
        val ticket = arbiter.begin(null, task,
            PromptContent(PromptKind.NATIVE_CONFIRM, text, shown, sessionId = sessionId), request.timeoutMs.coerceIn(1, 120_000),
            { enabled() && !locked() && task.isCurrent(taskOwner) }) ?: return Decision.UNAVAILABLE
        if (isLiveCall(sessionId)) {
            runCatching {
                WakeOverlayBar.show(
                    app,
                    "Approval needed — tap Allow or say Yes",
                    request.sentence.replace('\n', ' ').take(100),
                    controlling = true,
                )
            }
        }
        schedule(ticket)
        val result = ticket.await()
        if (result.outcome == PromptOutcome.UNAVAILABLE && isLiveCall(sessionId) && request.appPackages.isEmpty()) {
            if (!enabled() || locked()) return Decision.UNAVAILABLE
            return voiceConfirm(sessionId!!, request.sentence, request.packageName)
        }
        // Revocation/lock is not a user STOP. Reuse the worker interruption path.
        if (result.outcome == PromptOutcome.STOPPED && result.reason != null) throw InterruptedException()
        return when (result.outcome) {
            PromptOutcome.ALLOW_ONCE -> Decision.ALLOW_ONCE
            PromptOutcome.ALLOW_APP -> Decision.ALLOW_APP_FOR_TASK
            PromptOutcome.ALLOW_VISUAL -> Decision.ALLOW_VISUAL_FOR_TASK
            PromptOutcome.REJECT -> { onUserIntervened(taskOwner); Decision.DENY }
            PromptOutcome.STOPPED -> { onUserIntervened(taskOwner); Decision.STOP }
            PromptOutcome.UNAVAILABLE -> Decision.UNAVAILABLE
            PromptOutcome.TIMEOUT -> Decision.TIMEOUT
            else -> Decision.DENY
        }
    }

    override fun handoff(reason: String, timeoutMs: Long): HandoffResult = handoff(reason, timeoutMs, null)

    override fun handoff(reason: String, timeoutMs: Long, cause: HandoffCause?): HandoffResult =
        handoffFor(tasks, null, reason, timeoutMs, cause, tasks.activeOwner())

    override fun handoff(reason: String, timeoutMs: Long, cause: HandoffCause?, owner: PhoneTasks.Owner): HandoffResult =
        handoff(reason, timeoutMs, cause, owner, null)

    override fun handoff(reason: String, timeoutMs: Long, cause: HandoffCause?, owner: PhoneTasks.Owner, takeover: HandoffTakeover?): HandoffResult =
        handoffFor(tasks, null, reason, timeoutMs, cause, owner, takeover = takeover)

    private fun handoffFor(task: PhoneTasks, sessionId: String?, reason: String, timeoutMs: Long, cause: HandoffCause?, owner: PhoneTasks.Owner?,
                           enabled: () -> Boolean = this.enabled, takeover: HandoffTakeover? = null): HandoffResult {
        if (Looper.myLooper() == Looper.getMainLooper()) return HandoffResult.UNAVAILABLE
        val taskOwner = owner ?: return HandoffResult.UNAVAILABLE
        if (!task.isCurrent(taskOwner)) return HandoffResult.UNAVAILABLE
        // Live call with no accessibility overlay: a handoff card would land
        // in a notification or yank KODA to the front and block the call for
        // minutes. Fail fast so the agent speaks the reason instead. With
        // the overlay, the card shows over the other app and Continue works.
        if (isLiveCall(sessionId) && PhoneRegistry.overlayGate == null) return HandoffResult.UNAVAILABLE
        val ticket = arbiter.begin(null, task, PromptContent(PromptKind.HANDOFF, labelled(sessionId, reason).take(4096), cause = cause, sessionId = sessionId,
                takeover = PhoneControl.peek()?.takeOverCandidate(takeover)),
            timeoutMs.coerceIn(1, 600_000), { enabled() && !locked() && task.isCurrent(taskOwner) }) ?: return HandoffResult.UNAVAILABLE
        schedule(ticket)
        val result = ticket.await()
        // Revocation/lock is not a user STOP. Reuse the worker interruption path.
        if (result.outcome == PromptOutcome.STOPPED && result.reason != null) throw InterruptedException()
        return when (result.outcome) {
            PromptOutcome.CONTINUE -> { onUserIntervened(taskOwner); HandoffResult.CONTINUE }
            PromptOutcome.STOPPED -> { onUserIntervened(taskOwner); HandoffResult.STOP }
            PromptOutcome.TIMEOUT -> HandoffResult.TIMEOUT
            PromptOutcome.DISMISSED -> HandoffResult.DISMISSED
            else -> HandoffResult.UNAVAILABLE
        }
    }

    /** A chat's id says which conversation asks; her `companion:` run id is no chat and means nothing to the person. */
    private fun labelled(sessionId: String?, text: String) =
        if (sessionId == null || sessionId.startsWith("companion:")) text else "[$sessionId]\n$text"

    /** One UI arbiter, but every native ticket retains its own task and conversation. */
    fun scoped(task: PhoneTasks, sessionId: String?, enabled: () -> Boolean = this.enabled): UserGate = object : UserGate {
        override fun confirm(request: ConfirmRequest): Decision = confirmFor(task, sessionId, request, enabled)
        override fun handoff(reason: String, timeoutMs: Long): HandoffResult =
            handoffFor(task, sessionId, reason, timeoutMs, null, task.activeOwner(), enabled)
        override fun handoff(reason: String, timeoutMs: Long, cause: HandoffCause?, owner: PhoneTasks.Owner): HandoffResult =
            handoff(reason, timeoutMs, cause, owner, null)

        override fun handoff(reason: String, timeoutMs: Long, cause: HandoffCause?, owner: PhoneTasks.Owner, takeover: HandoffTakeover?): HandoffResult =
            handoffFor(task, sessionId, reason, timeoutMs, cause, owner, enabled, takeover)
        override fun status(text: String?) = status(text, displaySelection.currentGuard(task))
        override fun status(text: String?, ifCurrent: (() -> Unit) -> Boolean) =
            publishStatus(text, displaySelection.scoped(task, ifCurrent))
        override fun close(ifCurrent: (() -> Unit) -> Unit) = closeTask(task, ifCurrent)
    }

    fun stopTask(task: PhoneTasks) = arbiter.cancelOwner(task)

    override fun status(text: String?) = status(text, displaySelection.currentGuard(tasks))

    override fun status(text: String?, ifCurrent: (() -> Unit) -> Boolean) =
        publishStatus(text, displaySelection.scoped(tasks, ifCurrent))

    private fun publishStatus(text: String?, ifCurrent: (() -> Unit) -> Boolean) {
        notifications.status(text, ifCurrent)
        PhoneRegistry.overlayGate?.status(text, ifCurrent)
    }

    override fun close(ifCurrent: (() -> Unit) -> Unit) = closeTask(tasks, ifCurrent)

    private fun closeTask(task: PhoneTasks, ifCurrent: (() -> Unit) -> Unit) {
        val captured = arbiter.current()?.takeIf { it.owner === task }
        onMain {
            var accepted = false
            ifCurrent { accepted = true }
            // A ticket, not a reusable task reference; callbacks/UI run outside the task lock.
            if (accepted) captured?.stop()
        }
    }

    private fun schedule(ticket: PromptTicket) {
        val tick = object : Runnable {
            override fun run() {
                if (!ticket.live) return
                main.postDelayed(this, minOf(250, ticket.remainingMs).coerceAtLeast(1))
            }
        }
        ticket.onFinished {
            onMain {
                main.removeCallbacks(tick)
                if (display?.first === ticket) clearDisplay()
            }
        }
        onMain {
            if (!ticket.live) return@onMain
            tick.run()
            val overlay = PhoneRegistry.overlayGate as? PhonePromptPresenter
            if (overlay != null && show(ticket, PromptSurface.OVERLAY, overlay::showPrompt)) return@onMain
            if (show(ticket, PromptSurface.NOTIFICATION, notifications::showPrompt)) return@onMain
            // During a live voice call or wake-word task, never launch MainActivity over the foreground app.
            if (isLiveCall(ticket.content.sessionId)) {
                ticket.unavailable()
                return@onMain
            }
            showApp(ticket)
        }
    }

    private fun show(ticket: PromptTicket, surface: PromptSurface, presenter: (PromptPresentation) -> (() -> Unit)?): Boolean {
        if (!ticket.live) return false
        clearDisplay()
        val p = ticket.attempt(surface) ?: return false
        val handle = runCatching { presenter(p) }.getOrNull()
        if (handle == null) { p.retire(); return false }
        if (!p.live) { handle(); return false }
        display = ticket to handle
        notifications.showWaiting(p)
        return true
    }

    private fun showApp(ticket: PromptTicket, alreadyLaunching: Boolean = false) {
        if (!ticket.live) return
        val host = activity
        if (host != null && appResumed()) {
            if (!show(ticket, PromptSurface.APP) { PhonePromptUi.showDialog(host, it) }) ticket.unavailable()
            return
        }
        if (!alreadyLaunching && !reopen(ticket.content.sessionId, ticket.content.host)) {
            ticket.unavailable(); return
        }
        val deadline = minOf(ticket.deadline, SystemClock.elapsedRealtime() + 3_000)
        val wait = object : Runnable {
            override fun run() {
                if (!ticket.live) return
                val next = activity
                if (next != null && appResumed()) {
                    if (!show(ticket, PromptSurface.APP) { PhonePromptUi.showDialog(next, it) }) ticket.unavailable()
                } else if (SystemClock.elapsedRealtime() >= deadline) ticket.unavailable()
                else main.postDelayed(this, 100)
            }
        }
        main.postDelayed(wait, 100)
        ticket.onFinished { main.removeCallbacks(wait) }
    }

    /** Activity PendingIntent, not a receiver/service launching an Activity on a notification tap. */
    fun handleOpenIntent(intent: Intent): Boolean {
        if (intent.action != ACTION_OPEN) return false
        val nonce = intent.getStringExtra(EXTRA_NONCE) ?: return true
        val ticket = arbiter.current() ?: return true
        val p = ticket.presentation(nonce) ?: return true
        if (!p.live || !p.shown || injectGuard.blocksNotificationChoice()) return true
        if (ticket.content.kind == PromptKind.REVIEW) p.choose(PromptChoice.OPEN)
        else {
            p.retire()
            clearDisplay()
            showApp(ticket, alreadyLaunching = true)
        }
        return true
    }

    private fun clearDisplay() {
        val old = display
        display = null
        old?.second?.let { runCatching { it() } }
    }

    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block)
    }

    companion object {
        private const val VOICE_CONFIRM_MS = 180_000L
        private const val ACTION_OPEN = "io.github.ccch1mneyyy.dsh_app.phone.OPEN_PROMPT"
        private const val EXTRA_NONCE = "phone_prompt_nonce"
        fun unavailable(reason: String) = PromptResult(PromptOutcome.UNAVAILABLE, PromptSurface.NONE, reason).toMap()
        fun openIntent(app: Context, p: PromptPresentation): Intent = Intent(app, MainActivity::class.java)
            .setAction(ACTION_OPEN).setData(Uri.parse("dsh-phone-prompt://request/${p.nonce}"))
            .putExtra(EXTRA_NONCE, p.nonce)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
    }
}
