package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PrivilegedInputReasonTest {

    @Test fun aNativeScrollPreflightCodeIdentifiesZeroWritesEvenWithoutTheOptionalAttemptBit() {
        assertTrue(BackgroundRuntime.stoppedBeforeWrite("inputNotDispatched", null, null))
        assertTrue(BackgroundRuntime.stoppedBeforeWrite("deadlineReached", false, null))
        assertFalse(BackgroundRuntime.stoppedBeforeWrite("inputNotDispatched", true, null))
        assertFalse(BackgroundRuntime.stoppedBeforeWrite("inputNotDispatched", null, true))
        assertFalse(BackgroundRuntime.stoppedBeforeWrite("inputRejected", null, null))
        assertFalse(BackgroundRuntime.stoppedBeforeWrite("deadlineReached", null, null))
    }
    @Test fun positiveReceiptsTakePrecedenceOverPreflightErrors() {
        for (code in listOf("inputNotDispatched", "staleSnapshot", "foregroundChanged", "targetMatchRefused")) {
            assertFalse(BackgroundRuntime.stoppedBeforeWrite(code, true, false))
            assertFalse(BackgroundRuntime.stoppedBeforeWrite(code, false, true))
            org.junit.Assert.assertEquals(Reasons.of("inputRejected"), Reasons.of(code, "detail", actionAttempted = true))
            assertTrue(Reasons.of(code, null, textAccepted = true, actionAttempted = false).contains("accepted the text request"))
        }
        assertTrue(BackgroundRuntime.stoppedBeforeWrite("staleSnapshot", null, null))
        assertFalse(BackgroundRuntime.stoppedBeforeWrite("foregroundChanged", null, null))
        assertFalse(BackgroundRuntime.stoppedBeforeWrite("targetMatchRefused", null, null))
    }

    @Test fun refusalBeforeDispatchExplicitlyAllowsAnotherAttempt() {
        val reason = Reasons.of("inputNotDispatched")
        assertTrue(reason, reason.contains("No background-screen input was sent"))
        assertTrue(reason, reason.contains("retry"))
        assertFalse(reason, reason.contains("may"))
    }

    @Test fun nativeTargetFailuresDescribeTheTargetInsteadOfAnUnavailableService() {
        for (code in listOf("targetChanged", "targetUnavailable")) {
            val reason = Reasons.of(code)
            assertTrue(reason, reason.contains("target"))
            assertTrue(reason, reason.contains("again"))
            assertFalse(reason, reason.contains("Background mode is temporarily unavailable"))
        }
    }

    // InputManager answers false for a dispatch timeout too, after the event may have landed (#288).
    @Test fun anUnconfirmedInputIsNotCalledRejected() {
        val reason = Reasons.of("inputRejected")
        assertFalse(reason, reason.contains("refused"))
        assertTrue(reason, reason.contains("may already have been sent"))
        assertTrue(reason, reason.contains("do not repeat"))
    }

    @Test fun acceptedTextThenChangedTargetDoesNotClaimThatNoInputHappened() {
        for (code in listOf("textTargetChanged", "preparedFocusChanged")) {
            val reason = Reasons.of(code, null, textAccepted = true)
            assertTrue(reason, reason.contains("accepted the text request"))
            assertTrue(reason, reason.contains("focus then changed"))
            assertTrue(reason, reason.contains("do not automatically repeat the input or submit"))
            assertFalse(reason, reason.contains("input did not continue"))
            assertFalse(reason, reason.contains("did not continue"))
        }
    }

    @Test fun changedPreparedFocusBeforeTheWriteExplicitlyRefusesInput() {
        val reason = Reasons.of("preparedFocusChanged", null, textAccepted = false)
        assertTrue(reason, reason.contains("Focus has changed"))
        assertTrue(reason, reason.contains("input or submit did not continue"))
        assertFalse(reason, reason.contains("accepted the text request"))
        assertFalse(reason, reason.contains("may"))
    }

    @Test fun acceptedTextKeepsUnverifiedStatusForReadbackCancellationAndSubmitFailure() {
        for (code in listOf("textReadbackMismatch", "cancelled", "inputRejected", "deviceUnavailable", null)) {
            val reason = Reasons.of(code, null, textAccepted = true)
            assertTrue(reason, reason.contains("accepted the text request"))
            assertTrue(reason, reason.contains("do not automatically repeat"))
            assertFalse(reason, reason.contains("succeeded"))
        }
        assertTrue(Reasons.of("textReadbackMismatch", null, true).contains("readback does not match"))
    }

    @Test fun identityFailurePreservesAcceptedTextWithoutReplayingOrClaimingSuccess() {
        for (code in listOf("targetIdentityChanged", "targetIdentityUnavailable", "foregroundChanged")) {
            val accepted = Reasons.of(code, null, textAccepted = true)
            assertTrue(accepted.contains("accepted the text request"))
            assertTrue(accepted.contains("do not automatically repeat"))
            assertFalse(accepted.contains("succeeded"))
            val unknown = Reasons.of(code)
            assertFalse(unknown.contains("never executed"))
            assertFalse(unknown.contains("closed"))
        }
    }

    @Test fun absentAcceptanceKeepsExistingFailureAndDetailSemantics() {
        val expected = mapOf(
            "textTargetChanged" to "The background-screen input field or focus has changed, so input did not continue (detail)",
            "textUnsupported" to "This input field does not support writing text directly (detail)",
            "deviceUnavailable" to "Background mode is temporarily unavailable; check authorization, the service, and device support (detail)",
            null to " (detail)",
        )
        for ((code, message) in expected) {
            org.junit.Assert.assertEquals(message, Reasons.of(code, "detail", textAccepted = false))
            assertFalse(Reasons.of(code, null, false).contains("accepted the text request"))
        }
    }

    @Test fun cleanupPendingAfterAcceptedTextNamesCleanupAndDoesNotInviteAnotherWrite() {
        val reason = Reasons.of("treeCleanupPending", "private detail", textAccepted = true)
        assertTrue(reason, reason.contains("accepted the text request"))
        assertTrue(reason, reason.contains("cleanup of the tree connection is unconfirmed"))
        assertTrue(reason, reason.contains("retry automatically"))
        assertTrue(reason, reason.contains("do not automatically repeat the input or submit"))
        assertFalse(reason, reason.contains("private detail"))
        assertFalse(reason, reason.contains("Observe again first"))
    }

    @Test fun cleanupPendingWithoutAcceptanceDoesNotClaimTheActionWasUnexecuted() {
        val reason = Reasons.of("treeCleanupPending")
        assertTrue(reason, reason.contains("retry automatically"))
        assertFalse(reason, reason.contains("accepted"))
        assertFalse(reason, reason.contains("never executed"))
    }

    // The generic message hides which step failed; a report can only name it through the detail (#342).
    @Test fun aGenericFailureNamesTheStepWhenItIsKnown() {
        assertTrue(Reasons.of("deviceUnavailable", "adb closed").endsWith(" (adb closed)"))
        assertFalse(Reasons.of("deviceUnavailable", null).contains("("))
        assertTrue(Reasons.withDetail("gate", "adb closed").endsWith(" (adb closed)"))
    }

    @Test fun anExactDeadlineReceiptCanDistinguishNoAttemptFromPriorFocus() {
        val before = Reasons.of("deadlineReached", null, actionAttempted = false)
        assertTrue(before, before.contains("had not started yet"))
        for (attempted in listOf(true, null)) {
            val partial = Reasons.of("deadlineReached", null, actionAttempted = attempted)
            assertTrue(partial, partial.contains("partial effect"))
            assertFalse(partial, partial.contains("had not started yet"))
            assertFalse(partial, partial.contains("accepted the text request"))
        }
    }

    @Test fun expiryBeforeSubmitPreservesTheAcceptedWriteWithoutClaimingSuccess() {
        val result = Reasons.of("deadlineReached", "private detail", textAccepted = true, actionAttempted = true)
        assertTrue(result, result.contains("accepted the text request"))
        assertTrue(result, result.contains("deadline"))
        assertTrue(result, result.contains("do not automatically repeat the input or submit"))
        assertFalse(result, result.contains("had not started yet"))
        assertFalse(result, result.contains("succeeded"))
        assertFalse(result, result.contains("private detail"))
    }
}
