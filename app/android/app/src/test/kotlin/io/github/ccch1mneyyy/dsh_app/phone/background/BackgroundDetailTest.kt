package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BackgroundDetailTest {
    @Test fun explicitDetailKeepsAButtonBeyondTheCompactPrefixWithItsOriginalIdAndBounds() {
        val elements = (1..160).map(::element)
        val count = BackgroundTree.detailPrefixCount(elements)
        assertEquals(160, count)
        val text = render(elements.take(count))
        assertTrue(text.contains("[121] 按钮 行121 @[0,121,720,122]"))
        assertEquals(121, elements.take(count)[120].id)
    }

    @Test fun utf8BudgetIncludesCoordinatesRegionsNotesAndMultibyteLabels() {
        val elements = (1..600).map { element(it).copy(
            label = "测😀".repeat(20), sensitive = true,
            region = if (it % 2 == 0) Region.TOP else Region.BOTTOM,
            states = listOf("已聚焦", "已选", "已勾选", "不可用", "可滚动", "密码·不可代填"),
        ) }
        val count = BackgroundTree.detailPrefixCount(elements)
        assertTrue(count in 1..599)
        val text = render(elements.take(count), overflow = elements.size - count, complete = false)
        assertTrue(text.toByteArray(Charsets.UTF_8).size <= BackgroundTree.DETAIL_TEXT_BYTES)
        assertTrue(text.contains("${600 - count} more of the elements read this time are not listed"))
        assertTrue(text.contains("number of unread nodes unknown"))
        assertFalse(text.contains("[${count + 1}]"))
    }

    @Test fun deepIndentationConsumesTheTextBudgetWithoutRenumberingOrSplittingALine() {
        val elements = (1..600).map { element(it).copy(indent = 599) }
        val count = BackgroundTree.detailPrefixCount(elements)
        assertTrue(count in 1..119)
        val text = render(elements.take(count), overflow = 600 - count)
        assertTrue(text.toByteArray(Charsets.UTF_8).size <= BackgroundTree.DETAIL_TEXT_BYTES)
        assertTrue(text.contains("[$count] 按钮"))
        assertFalse(text.contains("[${count + 1}]"))
    }

    @Test fun oversizedFingerprintStopsThePrefixInsteadOfTruncatingOrSkippingItsIdentity() {
        val elements = listOf(element(1), element(2).copy(viewId = "x".repeat(4097)), element(3))
        assertEquals(1, BackgroundTree.detailPrefixCount(elements))
        assertEquals(4097, elements[1].viewId!!.length)
    }

    @Test fun largeViewIdsConsumeTheWireBudgetEvenWhenTheRenderedLabelsAreShort() {
        val elements = (1..600).map { element(it).copy(viewId = "界".repeat(4096)) }
        val count = BackgroundTree.detailPrefixCount(elements)
        assertTrue(count in 1..10)
        assertEquals((1..count).toList(), elements.take(count).map { it.id })
    }

    @Test fun reachingTraversalLimitDoesNotImplyScanOrSerializationCompleteness() {
        val elements = (1..601).map { element(it).copy(label = "", bounds = null) }
        assertEquals(600, BackgroundTree.detailPrefixCount(elements))
        val text = render(elements.take(600), complete = false)
        assertTrue(text.contains("number of unread nodes unknown"))
        // Even a known finished scan cannot imply that an unknown serialized prefix is complete.
        for (complete in listOf(true, null)) {
            val rendered = BackgroundTree.render("b-2147483648", "测😀".repeat(20), true, false,
                elements.take(1), background = true, poorTree = true, detailed = true, treeComplete = complete)
            assertTrue(rendered.contains("number of omitted read elements unknown"))
            assertFalse(rendered.contains("all read elements listed"))
        }
    }

    @Test fun compactMissingMetadataStaysUnknownWithoutInventingCoordinates() {
        val text = BackgroundTree.render("b1", "app", true, false,
            listOf(element(1).copy(bounds = null)), background = true, poorTree = false)
        assertFalse(text.contains("@["))
        assertFalse(text.contains("unread"))
        assertFalse(text.contains("not listed"))
        assertTrue(text.endsWith("(tree scan unknown; number of omitted read elements unknown)"))
    }

    @Test fun compactRendererCombinesNativeAndHostOmissionsWithoutInventingAnUnknownTotal() {
        val shown = (1..120).map { element(it).copy(bounds = null) }
        for ((native, host, expected) in listOf(
            Triple(480, 0, "(tree scan complete; 480 more read elements not listed)"),
            Triple(0, 1, "(tree scan complete; 1 more read elements not listed)"),
            Triple(3, 1, "(tree scan complete; 4 more read elements not listed)"),
            Triple(null, 1, "(tree scan complete; at least 1 read elements not listed, total unknown)"),
        )) {
            val text = BackgroundTree.render("b1", "app", true, false, shown,
                background = true, poorTree = false, overflow = native, treeComplete = true,
                omittedByHost = host)
            assertTrue(text, text.endsWith(expected))
            assertTrue(text.contains("[1] 按钮 行1"))
            assertTrue(text.contains("[120] 按钮 行120"))
            assertFalse(text.contains("[121]"))
        }
    }

    private fun element(id: Int) = Element(id, "按钮", "行$id", Region.MIDDLE,
        bounds = ElementBounds(0, id, 720, id + 1))

    private fun render(elements: List<Element>, overflow: Int = 0, complete: Boolean? = true) =
        BackgroundTree.render("b-2147483648", "测😀".repeat(20), true, false, elements,
            background = true, poorTree = true, overflow = overflow, detailed = true, treeComplete = complete) +
            "\n(This page contains sensitive input or the control tree was not fully read, so the screenshot was omitted; the redacted text information can still be used)"
}
