package io.github.ccch1mneyyy.dsh_app.phone

import java.time.ZoneId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue

class PhoneVoiceSafetyAndIntentTest {
    private val tasks = PhoneTasks(clock = { 1000L })

    private fun gate(policies: PhonePolicies, voice: Boolean): SafetyGate = SafetyGate(
        policies = { policies },
        tasks = tasks,
        gate = { null },
        voiceSession = { voice },
    )

    @Test
    fun ordinaryVoiceNavigationSkipsFirstInAppAndWhatsappEveryWrite() {
        val g = gate(PhonePolicies(confirmMode = ConfirmMode.ASK, voiceAllowOrdinarySteps = true), voice = true)
        val searchTarget = TargetInfo(
            screenId = "s1",
            elementId = 3,
            packageName = "com.whatsapp",
            appLabel = "WhatsApp",
            role = "button",
            label = "Search",
        )
        assertEquals(
            SafetyGate.Verdict.Allow,
            g.checkWrite(WriteKind.TAP, searchTarget, "com.whatsapp", "WhatsApp"),
        )
        val ytTarget = TargetInfo(
            screenId = "s2",
            elementId = 5,
            packageName = "com.google.android.youtube",
            appLabel = "YouTube",
            role = "button",
            label = "Purple song",
        )
        assertEquals(
            SafetyGate.Verdict.Allow,
            g.checkWrite(WriteKind.TAP, ytTarget, "com.google.android.youtube", "YouTube"),
        )
    }

    @Test
    fun voiceModeStillConfirmsSendCallDeleteAndPayAndBlocksBanks() {
        val g = gate(PhonePolicies(confirmMode = ConfirmMode.ASK, voiceAllowOrdinarySteps = true), voice = true)
        val sendBtn = TargetInfo(
            screenId = "s1",
            elementId = 8,
            packageName = "com.whatsapp",
            appLabel = "WhatsApp",
            role = "button",
            label = "Send",
            viewId = "com.whatsapp:id/send",
        )
        assertIs<SafetyGate.Verdict.Confirm>(
            g.checkWrite(WriteKind.TAP, sendBtn, "com.whatsapp", "WhatsApp"),
        )
        val bankBtn = TargetInfo(
            screenId = "s3",
            elementId = 1,
            packageName = "pk.com.telenor.phoenix",
            appLabel = "Easypaisa",
            role = "button",
            label = "Next",
        )
        assertIs<SafetyGate.Verdict.Refuse>(
            g.checkWrite(WriteKind.TAP, bankBtn, "pk.com.telenor.phoenix", "Easypaisa"),
        )
    }

    @Test
    fun askEveryAppPolicyPreservesFirstInAppPromptInVoiceSession() {
        val g = gate(PhonePolicies(confirmMode = ConfirmMode.ASK, voiceAllowOrdinarySteps = false), voice = true)
        val ytTarget = TargetInfo(
            screenId = "s2",
            elementId = 5,
            packageName = "com.google.android.youtube",
            appLabel = "YouTube",
            role = "button",
            label = "Search",
        )
        assertIs<SafetyGate.Verdict.Confirm>(
            g.checkWrite(WriteKind.TAP, ytTarget, "com.google.android.youtube", "YouTube"),
        )
    }

    @Test
    fun newFastDeepLinkIntentKindsParseCleanly() {
        val zone = ZoneId.of("Asia/Karachi")
        val yt = IntentSpec.parse(Args(mapOf("kind" to "youtube_search", "query" to "Purple song")), zone)
        assertTrue(yt is Either.Right && yt.value is IntentSpec.YoutubeSearch)

        val wa = IntentSpec.parse(Args(mapOf("kind" to "whatsapp_chat", "number" to "+923001234567", "text" to "Salam")), zone)
        assertTrue(wa is Either.Right && wa.value is IntentSpec.WhatsappChat)

        val chrome = IntentSpec.parse(Args(mapOf("kind" to "chrome_search", "query" to "Karachi weather")), zone)
        assertTrue(chrome is Either.Right && chrome.value is IntentSpec.ChromeSearch)

        val maps = IntentSpec.parse(Args(mapOf("kind" to "maps_search", "query" to "Clifton Beach")), zone)
        assertTrue(maps is Either.Right && maps.value is IntentSpec.MapsSearch)

        val play = IntentSpec.parse(Args(mapOf("kind" to "play_store_search", "query" to "Spotify")), zone)
        assertTrue(play is Either.Right && play.value is IntentSpec.PlayStoreSearch)
    }
}
