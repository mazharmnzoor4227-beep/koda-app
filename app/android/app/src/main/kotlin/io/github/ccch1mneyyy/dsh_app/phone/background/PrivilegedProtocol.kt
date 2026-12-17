// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
package io.github.ccch1mneyyy.dsh_app.phone.background

import io.github.ccch1mneyyy.dsh_app.BuildConfig

import android.os.Bundle
import android.os.Parcel
import java.io.InputStream
import java.io.OutputStream

// The one request/response contract the privileged engine speaks, independent of how
// it is reached: a Shizuku Binder (IPrivilegedDisplay) or an adb `app_process` stdin/
// stdout stream (PrivilegedDisplayMain). Both carry the same [Bundle]; the engine
// ([PrivilegedDisplayCore]) only ever sees a Bundle in and a Bundle out. The engine
// accepts only this fixed verb set — no shell commands, paths or display ids from callers.

object Proto {
    const val REPLAY_NAVIGATION = "replayNavigation"
    const val OP_REPLAY_NAVIGATION = "replayNavigation"
    const val NAVIGATION = "navigation"
    // A running service whose revision differs is refused at connect and replaced (see the starters).
    const val REVISION = "dsh-vdisplay-12"

    // request keys
    const val OP = "op"
    const val OWNER = "owner"
    const val OWNER_SCOPE_VERSION = "ownerScopeVersion"
    const val SCOPE_LIMIT = "scopeLimit"
    const val SCOPE_ACCEPTED = "scopeAccepted"
    const val REQUEST_MUX_VERSION = "requestMuxVersion"
    const val MAX_IN_FLIGHT = "maxInFlight"
    const val PEER_INSTANCE = "peerInstance"
    const val REQUEST_ID = "requestId"
    const val CALL = "call"
    const val PKG = "pkg"
    const val TARGET_IDENTITY_VERSION = "targetIdentityVersion"
    const val BACKGROUND_OPEN_EVIDENCE = "backgroundOpenEvidenceVersion"
    const val TARGET_UID = "targetUid"
    const val VIEWPORT_VERSION = "viewportVersion"
    const val VIEWPORT_PRESET = "viewportPreset"
    const val SHORT_SIDE = "shortSide"
    const val ASPECT_W = "aspectW"
    const val ASPECT_H = "aspectH"
    const val ELEMENT = "element"
    const val EXPECT_ROLE = "expectRole"
    const val EXPECT_LABEL = "expectLabel"
    const val EXPECT_VIEW_ID = "expectViewId"
    /** Optional real native identity, independent of screenshot coordinate receipts. */
    const val ELEMENT_MATCH_VERSION = "elementMatchVersion"
    const val EXPECT_WINDOW_ID = "expectWindowId"
    const val EXPECT_BOUNDS = "expectBounds"
    const val EXPECT_KIND = "expectKind"
    const val EXPECT_CLASS_NAME = "expectClassName"
    const val EXPECT_CHECKED = "expectChecked"
    const val EXPECT_MATCH_COUNT = "expectMatchCount"
    const val EXPECT_CAPTURE_COMPLETE = "expectCaptureComplete"
    const val EXPECT_LABEL_HASH = "expectLabelHash"
    /** OP_OBSERVE only: match this native reference on the same read, without input authorization. */
    const val OBSERVE_TARGET_VERSION = "observeTargetVersion"
    const val OBSERVE_TARGET_RESULT = "observeTargetResult"
    const val OBSERVE_TARGET_INDEX = "observeTargetIndex"
    const val OBSERVE_TARGET_COUNT = "observeTargetCount"
    const val OBSERVE_TARGET_INCOMPLETE = "observeTargetIncomplete"
    const val OBSERVE_TARGET_PREVIOUS_COUNT = "observeTargetPreviousCount"
    const val OBSERVE_TARGET_REPLACED_LABEL = "observeTargetReplacedLabel"
    const val DISPATCH_SELECTOR = "dispatchSelector"
    const val DISPATCH_TARGET_AUTHORIZATION = "dispatchTargetAuthorization"
    /** The peer has selected this current target but has not dispatched any input. */
    const val DISPATCH_TARGET_RECHECK = "dispatchTargetRecheck"
    const val DISPATCH_TARGET_INDEX = "dispatchTargetIndex"
    const val DISPATCH_TARGET_FACTS = "dispatchTargetFacts"
    const val DISPATCH_TARGET_CANDIDATES = "dispatchTargetCandidates"
    const val DISPATCH_TARGET_AMBIGUOUS = "dispatchTargetAmbiguous"
    const val DISPATCH_TARGET_MISSING = "dispatchTargetMissing"
    const val TEXT = "text"
    const val SUBMIT = "submit"
    /** `text` only: submit consent depended on this same field remaining search. */
    const val REQUIRE_SEARCH_SUBMIT = "requireSearchSubmit"
    /** Prepared `text` only: G1 must retain the original target and it must remain focused. */
    const val REQUIRE_PREPARED_FOCUS = "requirePreparedFocus"
    /** One native text call awaiting ordinary submit consent; returned and consumed only once. */
    const val PENDING_SEARCH_SUBMIT = "pendingSearchSubmit"
    const val SEARCH_SUBMIT_INPUT_APPLIED = "searchSubmitInputApplied"
    const val SEARCH_SUBMIT_TARGET = "searchSubmitTarget"

    /** `text` only: the person allowed password / code inputs (absent, as from an older app: no). */
    const val ALLOW_SECRET = "allowSecret"
    const val LONG = "long"
    const val DIR = "dir"
    const val WANT_IMAGE = "image"
    const val DETAIL = "detail"
    /** Private auxiliary tap only; integer 1 requests revalidation on its existing fresh tree. */
    const val LOCAL_DISMISS = "localDismiss"
    /** Absolute elapsedRealtime in the same device boot, never a duration to restart at receipt. */
    const val ACTION_DEADLINE_ELAPSED_MS = "actionDeadlineElapsedMs"

    // ops
    const val OP_PREVIEW = "preview"
    const val PREVIEW_VERSION = "previewVersion"
    const val PREVIEW_ENABLED = "previewEnabled"
    const val PREVIEW_AFTER_SEQUENCE = "previewAfterSequence"
    const val PREVIEW_STATE = "previewState"
    const val PREVIEW_GENERATION = "previewGeneration"
    const val PREVIEW_SEQUENCE = "previewSequence"
    const val PREVIEW_REASON = "previewReason"
    const val PREVIEW_BYTES = "previewBytes"
    const val PREVIEW_WIDTH = "previewWidth"
    const val PREVIEW_HEIGHT = "previewHeight"

    const val OP_PROBE = "probe"
    const val OP_SELF_CHECK_PROBE = "selfCheckProbe"
    const val SELF_CHECK_PROBE_VERSION = "selfCheckProbeVersion"
    const val SELF_CHECK_DISPLAY_READY = "selfCheckDisplayReady"
    const val OP_SELF_CHECK_TARGET_CREATE = "selfCheckTargetCreate"
    const val OP_SELF_CHECK_TARGET_READ = "selfCheckTargetRead"
    const val OP_SELF_CHECK_TARGET_TAP = "selfCheckTargetTap"
    const val SELF_CHECK_TARGET_VERSION = "selfCheckTargetVersion"
    const val SELF_CHECK_TARGET_C2_VERSION = "selfCheckTargetC2Version"
    const val OP_SELF_CHECK_TARGET_TEXT_ASCII = "selfCheckTargetTextAscii"
    const val OP_SELF_CHECK_TARGET_TEXT_ZH = "selfCheckTargetTextZh"
    const val OP_SELF_CHECK_TARGET_CAPTURE = "selfCheckTargetCapture"
    const val OP_SELF_CHECK_TARGET_CONTINUITY = "selfCheckTargetContinuity"
    const val TEXT_MATCHED = "textMatched"
    const val FRAME_MATCHED = "frameMatched"
    const val MAIN_VECTOR_RESULT = "mainVectorResult"
    const val GLOBAL_FOCUS_RESULT = "globalFocusResult"
    const val SELF_CHECK_FINAL_MAIN = "selfCheckFinalMain"
    const val RELEASE_NONCE = "releaseNonce"
    const val FINAL_MAIN_VECTOR = "finalMainVector"
    const val FINAL_GLOBAL_FOCUS = "finalGlobalFocus"
    const val TARGET_RUN = "targetRun"
    const val STEP_NONCE = "stepNonce"
    const val TARGET_MATCHED = "targetMatched"
    const val INITIAL_COUNTER_MATCHED = "initialCounterMatched"
    const val ACTION_ATTEMPTED = "actionAttempted"
    const val COUNTER_MATCHED = "counterMatched"
    const val OP_CREATE = "create"
    const val OP_LAUNCH = "launch"
    const val OP_OBSERVE = "observe"
    // Optional local summary only; independent of image delivery.
    const val LOCAL_VISUAL = "localVisual"
    const val AFTER_LOCAL_VISUAL = "afterLocalVisual"
    /** Opt-in: the App runs the shared waiter instead of the peer's fixed post-action sleep. */
    const val RUNTIME_WAIT = "runtimeWait"
    /** Ordinary element actions only: reuse their existing native tree for a passive diagnostic. */
    const val CAPTURE_DISPATCH_OBSERVATION = "captureDispatchObservation"
    const val DISPATCH_OBSERVATION = "dispatchObservation"
    const val DISPATCH_OBSERVATION_VERSION = "dispatchObservationVersion"
    const val DISPATCH_CLIPPED_SOURCE_TARGET = "dispatchClippedSourceTarget"
    const val DISPATCH_CLIPPED_SOURCES = "dispatchClippedSources"
    const val DISPATCH_HAS_SECRETS = "dispatchHasSecrets"
    const val DISPATCH_READ_PACKAGES = "dispatchReadPackages"
    const val AFTER_VISUAL = "afterVisual"
    const val VISUAL_CHANGE = "visualChange"
    const val COORDINATE_SCOPE_VERSION = "coordinateScopeVersion"
    const val COORDINATE_SCOPE_KNOWN = "coordinateScopeKnown"
    const val COORDINATE_TARGETS_VERSION = "coordinateTargetsVersion"
    const val COORDINATE_TARGET_INDICES = "coordinateTargetIndices"
    const val COORDINATE_TARGET_BOUNDS = "coordinateTargetBounds"
    const val COORDINATE_SENSITIVE_INDICES = "coordinateSensitiveIndices"
    const val COORDINATE_SENSITIVE_BOUNDS = "coordinateSensitiveBounds"
    const val COORDINATE_SENSITIVE_WORDS = "coordinateSensitiveWords"
    const val BACKGROUND_COORDINATES = "backgroundCoordinates"
    const val COORDINATE_OBSERVATION = "coordinateObservation"
    const val COORDINATE_WIDTH = "coordinateWidth"
    const val COORDINATE_HEIGHT = "coordinateHeight"
    // Response-only same-request native tree captured before coordinate injection.
    const val COORDINATE_BEFORE = "coordinateBefore"
    const val COORDINATE_BEFORE_VERSION = "coordinateBeforeVersion"
    const val OP_COORDINATE = "coordinate"
    const val GESTURE = "gesture"
    const val X = "x"
    const val Y = "y"
    const val X2 = "x2"
    const val Y2 = "y2"
    const val DURATION_MS = "durationMs"
    const val OP_TAP = "tap"
    const val OP_SCROLL = "scroll"
    const val OP_KEY = "key"
    const val OP_TEXT = "text"
    const val RELEASE_RECEIPT = "releaseReceipt"
    const val TASK_SCOPE_EMPTY = "taskScopeEmpty"
    const val OP_RELEASE = "release"
    const val OP_HANDOFF_TO_MAIN = "handoffToMain"
    const val HANDOFF_STATE = "handoffState"
    const val OP_DESTROY = "destroy"
    const val OP_COLLECT_SYSTEM_IME = "collectSystemIme"
    const val IME_PID = "imePid"
    const val IME_REQUESTED_AT = "imeRequestedAt"

    /** Auto-restore accessibility: grants [APP_PACKAGE] WRITE_SECURE_SETTINGS in [USER]; nothing else is grantable. */
    const val OP_GRANT_SECURE_SETTINGS = "grantSecureSettings"
    const val USER = "user"
    const val APP_PACKAGE = BuildConfig.APPLICATION_ID

    const val INJECT_OK = "injectOk"
    /** Gate only, with INJECT_OK false: the failing injection's [ERROR] code. Older cores omit it. */
    const val INJECT_ERROR = "injectError"
    /** With [ERROR] deviceUnavailable: the failing step's exception type, never its message. Older cores omit it. */
    const val ERROR_DETAIL = "errorDetail"

    // response keys
    const val OK = "ok"
    const val ERROR = "error"
    const val DISPLAY_ID = "displayId"
    const val UID = "uid"
    const val SECURE = "secure"
    /** Optional observation after an accepted action; no image or element content accompanies it. */
    const val FRAME_NOT_READY = "frameNotReady"
    const val POOR = "poorTree"
    const val PORTRAIT = "portrait"
    const val KEYBOARD_UP = "keyboardUp"
    const val IMAGE_OMITTED = "imageOmitted"
    /** Capture produced no usable image; the same observation still has native elements. */
    const val IMAGE_UNAVAILABLE = "imageUnavailable"
    const val APP_LABEL = "appLabel"
    const val FG_PKG = "foregroundPkg"
    // The app the task opened (request), and where it is when it is not the one on top (reply:
    // a TargetIdentity.Placement wire value).
    const val OPENED_PKG = "openedPkg"
    const val SHOWN_NOTE = "shownNote"
    const val ACCEPTED = "accepted"
    const val READBACK = "readback"
    const val COUNT = "n"
    // parallel element arrays (index i ↔ element id i+1)
    const val A_ROLE = "role"
    const val A_LABEL = "label"
    const val A_LABEL_HASH = "labelHash"
    const val A_CLASS_NAME = "nativeClassName"
    const val A_MATCH_COUNT = "matchCount"
    const val A_INPUT_LABEL = "inputLabel"
    const val A_VIEW_ID = "viewId"
    const val A_STATES = "states"       // states joined by \u0001
    const val A_FLAGS = "flags"         // bit0 password, 1 secret, 2 editable, 3 clickable,
    //                                     4 longClickable, 5 scrollable, 6 sensitiveWord, 7 focused
    const val A_REGION = "region"       // 0 top, 1 middle, 2 bottom
    const val A_INDENT = "indent"
    /** Optional observation fields. Absence on older peers means unknown; bounds remain detail-only. */
    const val A_BOUNDS = "bounds" // flattened left, top, right, bottom for each emitted element
    const val A_WINDOW_ID = "nativeWindowId"
    const val A_NATIVE_BOUNDS = "nativeBounds"
    /** -1 is not checkable; 0/1 are the actual native unchecked/checked state. */
    const val A_CHECKED = "nativeChecked"
    const val ELEMENT_OVERFLOW = "elementOverflow" // read primary elements minus emitted prefix
    const val TREE_COMPLETE = "treeComplete" // bounded accessibility/privacy scan only
    const val NATIVE_READ = "nativeRead" // optional local traversal coverage, not image/coordinate evidence

    const val FLAG_PASSWORD = 1
    const val FLAG_SECRET = 1 shl 1
    const val FLAG_EDITABLE = 1 shl 2
    const val FLAG_CLICKABLE = 1 shl 3
    const val FLAG_LONGCLICK = 1 shl 4
    const val FLAG_SCROLLABLE = 1 shl 5
    const val FLAG_SENSITIVE = 1 shl 6
    const val FLAG_FOCUSED = 1 shl 7
    /** Positive raw description check, emitted only from a complete single window without secrets. */
    const val FLAG_DISMISS_DESCRIPTION_SAFE = 1 shl 8
    const val FLAG_SEARCH_FIELD = 1 shl 9
}

/** Stable reason codes → one short English sentence for the model (after Phase's set). */
object Reasons {
    fun of(code: String?, detail: String?, textAccepted: Boolean = false, actionAttempted: Boolean? = null): String {
        // Only this native matching failure supplies a complete, already masked sentence.
        if (code == "targetMatchRefused" && !textAccepted && actionAttempted == false && detail != null) return detail
        if (textAccepted) {
            // l10n:keep agent input receipt
            if (code == "treeCleanupPending") return "The input field accepted the text request, but cleanup of the tree connection is unconfirmed. Cleanup will retry automatically the next time the background screen is read; do not automatically repeat the input or submit."
            val after = when (code) {
                // l10n:keep agent input receipt
                "textTargetChanged", "preparedFocusChanged" -> "the input field or focus then changed"
                // l10n:keep agent input receipt
                "textReadbackMismatch" -> "the readback does not match what was expected"
                // l10n:keep agent input receipt
                "textSearchChanged" -> "the input field is no longer a search field, so no keyboard submit was sent"
                "textSubmitUnconfirmed" -> "a keyboard submit was attempted in the original input field, but the system did not confirm it" // l10n:keep agent input receipt
                // l10n:keep agent input receipt
                "deadlineReached" -> "the deadline was reached before the following steps"
                // l10n:keep agent input receipt
                else -> "the following verification or submit was not confirmed"
            }
            // No text/readback is included, and an accepted request is not a verified write.
            // l10n:keep agent input receipt
            return "The input field accepted the text request, but $after. Observe again first; do not automatically repeat the input or submit."
        }
        if (actionAttempted == true && code in setOf("staleSnapshot", "foregroundChanged", "targetMatchRefused", "inputNotDispatched"))
            return of("inputRejected")
        if (code == "deadlineReached") {
            // Focus alone can have happened even when SET_TEXT was never accepted.
            // l10n:keep agent action receipt
            return if (actionAttempted != false) "The deadline has been reached and further steps have stopped; earlier steps may already have had a partial effect, so check first and do not retry automatically."
                // l10n:keep agent action receipt
                else "The deadline has been reached; this step had not started yet."
        }
        return withDetail(of(code), detail)
    }

    fun withDetail(reason: String, detail: String?): String = reason + detail?.let { " ($it)" }.orEmpty()

    fun of(code: String?): String = when (code) {
        // l10n:keep agent resource protocol
        "scopeUnsupported" -> "The selected background service does not support task resource ownership; update and explicitly reconnect. No new resource request was sent"
        // l10n:keep agent resource protocol
        "scopeBusy", "scopeCapacity" -> "Background resources are in use or being cleaned up; wait for the original task to finish before starting"
        // l10n:keep agent resource protocol
        "scopeModeMismatch" -> "The background service is still in the original compatibility mode; clean up and close the channel first, then explicitly reconnect"
        // l10n:keep agent resource protocol
        "scopeIdentityUnavailable" -> "The ownership of the background reply is unconfirmed; keep the original task and try cleanup, and do not resend the action"
        // l10n:keep agent background protocol
        "viewportUnsupported" -> "The current privileged side does not support a landscape viewport; update or reconnect and retry. The app was not opened"
        // l10n:keep agent background protocol
        "viewportConflict" -> "The current background screen's viewport differs from the new setting; end or hand back the background screen first, then create a new one. The current viewport was not changed"
        null -> ""
        // l10n:keep privileged protocol
        "identityChanged" -> "The privileged channel identity has changed; start the task again"
        // l10n:keep privileged protocol
        "permissionRequired", "channelDisabled" -> "Background mode is not enabled, or authorization has been revoked"
        // l10n:keep privileged protocol
        "systemOperationDenied" -> "The system refused the background-screen operation"
        // l10n:keep privileged protocol
        "launchDenied" -> "The system refused to launch this app on the background screen"
        // l10n:keep privileged protocol
        "launchCancelled" -> "The request to launch the app on the background screen was cancelled; it was not retried automatically"
        // l10n:keep privileged protocol
        "notLaunchable" -> "This app has no launchable interface"
        // l10n:keep privileged protocol
        "launchUnconfirmed" -> "Opening on the background screen was requested, but no app interface appeared there within 4 seconds; read the background screen again to check, or open it once more"
        // l10n:keep privileged protocol
        "displayUnsupported" -> "This system does not support the required separate-focus virtual display; the main screen was not used instead"
        // l10n:keep privileged protocol
        "taskScreenRetained" -> "The background screen has been kept and not yet released; the user can take over on the main screen."
        // l10n:keep privileged protocol
        "displayReleaseFailed" -> "No complete receipt for releasing the background-screen resources was received"
        // l10n:keep privileged protocol
        "displayMissing" -> "This task has no background screen yet; launch the target app first"
        // l10n:keep privileged protocol
        "displayTargetChanged" -> "The foreground task on the background screen does not belong to the target app; no further action was taken"
        // l10n:keep agent target identity
        "targetIdentityUnsupported" -> "The current background service does not support target-app identity verification; update and reconnect. No new launch request was dispatched"
        // l10n:keep agent target identity
        "targetIdentityChanged" -> "The target app's identity has changed, so further steps have stopped. Reopen the app or end the task first; do not automatically repeat the input or action just made"
        // l10n:keep agent target identity
        "targetIdentityUnavailable" -> "The target app's identity could not be confirmed, so further steps have stopped. Reopen the app or end the task first; whether the earlier action completed needs checking, so do not retry automatically"
        // l10n:keep agent target identity
        "foregroundChanged" -> "The app on the background screen has changed, so this was not executed. Read the background screen again first, then act on the new interface"
        // l10n:keep agent target identity
        "targetLeftDisplay" -> "The app has left the background screen and is now on the main screen (it may already be running there, or may not support running on the background screen). Operate on the main screen instead, or ask the user to close this app on the main screen first and then open it again"
        // l10n:keep privileged protocol
        "secureWindow" -> "This page is protected (payment or password); hand it back to the user to complete on the main screen"
        // l10n:keep privileged protocol
        "frameNotReady" -> "The frame is not ready yet; later, only read the screen again, and do not replay the action just made"
        // l10n:keep privileged protocol
        "staleSnapshot" -> "The background-screen snapshot has expired; observe again before acting"
        // l10n:keep native target receipt
        "targetMatchRefused" -> "The target has changed, so this was not executed; look at the new screen and choose again."
        // l10n:keep native target receipt
        "dispatchTargetRecheck" -> "The current target needs its original authorization rechecked, so this has not been executed yet."
        // l10n:keep native target receipt
        "dispatchTargetUnverified" -> "The background channel returned no target-check result, so this action cannot be confirmed; update and reconnect, then observe, and do not automatically repeat the action."
        // l10n:keep privileged protocol
        "elementMissing" -> "That element is no longer on the background screen's current interface"
        // l10n:keep privileged protocol
        "textUnsupported" -> "This input field does not support writing text directly"
        // l10n:keep privileged protocol
        "textConnectionUnavailable" -> "The background-screen text input service is unavailable"
        // l10n:keep privileged protocol
        "treeCleanupPending" -> "Cleanup of the background-screen tree connection is unconfirmed; it will retry automatically the next time the background screen is read. Do not automatically repeat the action just made"
        // l10n:keep privileged protocol
        "preparedFocusChanged" -> "Focus has changed, so input or submit did not continue; check the new screen."
        // l10n:keep privileged protocol
        "textFocusMissing" -> "There is no focused input field on the background screen"
        // l10n:keep privileged protocol
        "textTargetChanged" -> "The background-screen input field or focus has changed, so input did not continue"
        // l10n:keep privileged protocol
        "textSearchChanged" -> "The background-screen input field is no longer a search field, so nothing was entered or submitted. Observe again and confirm the submit"
        // l10n:keep privileged protocol
        "textRequiresManual" -> "This input field needs the user to enter text manually"
        // l10n:keep privileged protocol
        "textReadbackMismatch" -> "The text was submitted, but the input field's content does not match what was expected"
        // l10n:keep privileged protocol
        "inputApiUnavailable" -> "This system has no usable background-screen input interface, so tapping and typing are not possible"
        // l10n:keep privileged protocol
        "inputRejected" -> "The background-screen input result could not be confirmed; the action may already have been sent, so observe again and do not repeat the action"
        // l10n:keep agent screen result
        "inputNotDispatched" -> "No background-screen input was sent; you can choose again from the new screen and retry"
        // l10n:keep agent screen result
        "targetChanged" -> "The background-screen target has changed, so nothing further was done; choose again from the new screen"
        // l10n:keep agent screen result
        "targetUnavailable" -> "The background-screen target cannot be read right now; read the screen again before acting"
        // l10n:keep privileged protocol
        "screenshotFailed" -> "No background-screen frame was obtained; you can observe again. Do not replay an action already dispatched"
        // l10n:keep privileged protocol
        "treeUnavailable" -> "The background-screen control tree could not be read; observe again"
        // l10n:keep privileged protocol
        "locked" -> "The device is locked, so background-screen operation has stopped"
        // l10n:keep privileged protocol
        "invalidArguments" -> "Invalid background-screen action arguments"
        // l10n:keep privileged protocol
        "cancelled" -> "Background-screen operation has stopped; an action already dispatched does not mean it was undone"
        // l10n:keep agent action receipt
        "deadlineReached" -> "The deadline has been reached, so operation has stopped"
        // l10n:keep privileged protocol
        "timeout" -> "The background-screen operation timed out; an action already dispatched does not mean it was undone"
        // l10n:keep privileged protocol
        else -> "Background mode is temporarily unavailable; check authorization, the service, and device support"
    }
}

/** Length-prefixed frames for the adb stream transport. Pure java.io, JVM-testable. */
object Frames {
    const val MAX = 8 * 1024 * 1024

    /** Written once before the first frame so the reader can skip leading shell/stderr noise. */
    val MAGIC = byteArrayOf('D'.code.toByte(), 'S'.code.toByte(), 'H'.code.toByte(), 'V'.code.toByte())

    /** Reads and discards input until [MAGIC] is matched; false at end of stream. */
    fun syncToMagic(input: InputStream): Boolean {
        var matched = 0
        while (matched < MAGIC.size) {
            val b = input.read()
            if (b < 0) return false
            matched = if (b.toByte() == MAGIC[matched]) matched + 1
            else if (b.toByte() == MAGIC[0]) 1 else 0
        }
        return true
    }

    fun write(out: OutputStream, payload: ByteArray) {
        require(payload.size <= MAX) { "frame too large" }
        val n = payload.size
        out.write(byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()))
        out.write(payload)
        out.flush()
    }

    /** Blocks for a full frame; null at clean end of stream. */
    fun read(input: InputStream): ByteArray? {
        val header = readFully(input, 4) ?: return null
        val n = ((header[0].toInt() and 0xff) shl 24) or ((header[1].toInt() and 0xff) shl 16) or
            ((header[2].toInt() and 0xff) shl 8) or (header[3].toInt() and 0xff)
        if (n < 0 || n > MAX) throw java.io.IOException("bad frame length $n")
        return readFully(input, n) ?: throw java.io.IOException("truncated frame")
    }

    private fun readFully(input: InputStream, n: Int): ByteArray? {
        val buf = ByteArray(n)
        var off = 0
        while (off < n) {
            val r = input.read(buf, off, n - off)
            if (r < 0) return if (off == 0) null else throw java.io.IOException("truncated")
            off += r
        }
        return buf
    }
}

/** Bundle ↔ bytes via Parcel (Android only). Requests/responses hold primitives, String[] and byte[]. */
object Bundles {
    fun marshal(bundle: Bundle): ByteArray {
        val parcel = Parcel.obtain()
        try {
            parcel.writeBundle(bundle)
            return parcel.marshall()
        } finally {
            parcel.recycle()
        }
    }

    fun unmarshal(bytes: ByteArray): Bundle {
        val parcel = Parcel.obtain()
        try {
            parcel.unmarshall(bytes, 0, bytes.size)
            parcel.setDataPosition(0)
            return parcel.readBundle(Bundles::class.java.classLoader) ?: Bundle()
        } finally {
            parcel.recycle()
        }
    }
}
