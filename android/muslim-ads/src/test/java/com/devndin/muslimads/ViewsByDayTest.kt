package com.devndin.muslimads

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ViewsByDayTest {
    @Test
    fun epochDays() {
        assertEquals(0L, ViewsByDay.epochDay(1970, 1, 1))
        assertEquals(20437L, ViewsByDay.epochDay(2025, 12, 15))
        assertEquals(ViewsByDay.epochDay(2024, 2, 29) + 1, ViewsByDay.epochDay(2024, 3, 1))
        assertEquals(ViewsByDay.epochDay(2026, 12, 31) + 1, ViewsByDay.epochDay(2027, 1, 1))
        assertEquals(ViewsByDay.epochDay(2026, 12, 15), ViewsByDay.parseDay("2026-12-15"))
        assertNull(ViewsByDay.parseDay("2026-13-01"))
        assertNull(ViewsByDay.parseDay("26-12-15"))
    }

    @Test
    fun emptyIsEmptyObject() {
        assertEquals("{}", ViewsByDay.encode(ViewsByDay.parse(null), "2026-12-15").toString())
        assertEquals("{}", ViewsByDay.encode(ViewsByDay.parse("not json"), "2026-12-15").toString())
    }

    @Test
    fun encodesTodayFirstAndTrimsTrailingZeros() {
        val log = ViewsByDay.parse("""{"a":{"2026-12-15":2,"2026-12-13":1},"b":{"2026-12-14":3}}""")
        val out = ViewsByDay.encode(log, "2026-12-15")
        assertEquals("[2,0,1]", out.getJSONArray("a").toString())
        assertEquals("[0,3]", out.getJSONArray("b").toString())
    }

    @Test
    fun keepsThirtyDaysOnly() {
        val log = ViewsByDay.parse("""{"a":{"2026-11-16":1,"2026-11-15":5},"b":{"2026-11-01":4},"c":{"2026-12-16":1}}""")
        val out = ViewsByDay.encode(log, "2026-12-15")
        // 2026-11-16 is index 29, the last one kept; 2026-11-15 (index 30) is gone.
        assertEquals(30, out.getJSONArray("a").length())
        assertEquals(1, out.getJSONArray("a").getInt(29))
        assertTrue(!out.has("b")) // nothing left in 30 days
        assertTrue(!out.has("c")) // a day in the future (clock moved back)
    }

    @Test
    fun recordCountsAndMovesFirst() {
        var log = ViewsByDay.parse("""{"a":{"2026-12-15":1},"b":{"2026-12-15":1}}""")
        log = ViewsByDay.record(log, "b", "2026-12-15")
        log = ViewsByDay.record(log, "c", "2026-12-15")
        assertEquals(listOf("c", "b", "a"), log.keys.toList())
        assertEquals(2, log["b"]!!["2026-12-15"])
        // Round trip through storage.
        val back = ViewsByDay.parse(ViewsByDay.serialize(log))
        assertEquals(2, back["b"]!!["2026-12-15"])
        assertEquals(1, back["c"]!!["2026-12-15"])
    }

    @Test
    fun atMostHundredAdsMostRecentFirst() {
        var log = ViewsByDay.parse(null)
        for (i in 0 until 120) log = ViewsByDay.record(log, "old$i", "2026-12-01")
        log = ViewsByDay.record(log, "new", "2026-12-15")
        assertEquals(100, log.size)
        assertEquals("new", log.keys.first())
        assertEquals(100, ViewsByDay.encode(log, "2026-12-15").length())
        assertTrue(!log.containsKey("old0")) // the oldest recorded go first
    }

    @Test
    fun recordDropsOldDays() {
        var log = ViewsByDay.parse("""{"a":{"2026-10-01":3}}""")
        log = ViewsByDay.record(log, "b", "2026-12-15")
        assertEquals(listOf("b"), log.keys.toList())
    }
}
