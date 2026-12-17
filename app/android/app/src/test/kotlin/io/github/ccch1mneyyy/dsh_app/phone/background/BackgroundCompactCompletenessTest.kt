package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized

@RunWith(Parameterized::class)
class BackgroundCompactCompletenessTest(
    private val complete: Boolean?,
    private val nativeOverflow: Int?,
    private val expected: String,
) {
    @Test fun compactOutputSeparatesScanEvidenceFromKnownSerializationOmissions() {
        val elements = listOf(
            Element(1, "按钮", "保留A", Region.MIDDLE),
            Element(2, "文本", "保留B", Region.MIDDLE),
        )
        // Omitted argument models absent metadata without a test-only sentinel.
        val text = if (nativeOverflow == null) {
            BackgroundTree.render("b1", "Demo", true, false, elements,
                background = true, poorTree = false, detailed = false, treeComplete = complete)
        } else {
            BackgroundTree.render("b1", "Demo", true, false, elements,
                background = true, poorTree = false, overflow = nativeOverflow,
                detailed = false, treeComplete = complete)
        }
        assertTrue(text, text.endsWith(expected))
        assertTrue(text.contains("[1] 按钮 保留A"))
        assertTrue(text.contains("[2] 文本 保留B"))
    }

    @Test fun detailedOutputCarriesTheSameScanAndOmissionEvidenceForPrelaunch() {
        val elements = (1..5).map { id ->
            Element(id, "按钮", "Item $id", Region.MIDDLE,
                bounds = ElementBounds(0, id * 10, 100, id * 10 + 10))
        }
        val text = BackgroundTree.render("b2", "Maps", true, false, elements,
            background = true, poorTree = false, overflow = nativeOverflow,
            detailed = true, treeComplete = complete)
        assertTrue(text, text.lineSequence().any { it == expected })
        assertTrue(text.contains("[1] 按钮 Item 1 @[0,10,100,20]"))
        assertTrue(text.contains("[5] 按钮 Item 5 @[0,50,100,60]"))
        if (nativeOverflow != null && nativeOverflow > 0) {
            assertTrue(text.contains("$nativeOverflow more of the elements read this time are not listed"))
        }
        if (complete == false) assertTrue(text.contains("number of unread nodes unknown"))
    }

    companion object {
        @JvmStatic @Parameterized.Parameters(name = "scan={0}, nativeOverflow={1}")
        fun cases(): List<Array<Any?>> = listOf(
            arrayOf<Any?>(true, null, "(tree scan complete; number of omitted read elements unknown)"),
            arrayOf<Any?>(true, 0, "(tree scan complete; all read elements listed)"),
            arrayOf<Any?>(true, 3, "(tree scan complete; 3 more read elements not listed)"),
            arrayOf<Any?>(false, null, "(tree scan incomplete; number of omitted read elements unknown)"),
            arrayOf<Any?>(false, 0, "(tree scan incomplete; all read elements listed)"),
            arrayOf<Any?>(false, 3, "(tree scan incomplete; 3 more read elements not listed)"),
            arrayOf<Any?>(null, null, "(tree scan unknown; number of omitted read elements unknown)"),
            arrayOf<Any?>(null, 0, "(tree scan unknown; all read elements listed)"),
            arrayOf<Any?>(null, 3, "(tree scan unknown; 3 more read elements not listed)"),
        )
    }
}
