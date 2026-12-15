package com.devndin.muslimads

import org.json.JSONArray
import org.json.JSONObject

/**
 * How many times each ad was shown, per local day: stored as `{ad: {"YYYY-MM-DD": n}}`, sent as
 * `{ad: [today, yesterday, …]}`. Lets the server apply each advertiser's daily, weekly and monthly cap.
 * Pure: the day comes from the caller. Maps are kept most recently seen first.
 */
internal object ViewsByDay {
    const val DAYS = 30
    const val MAX_ADS = 100

    /** Days since 1970-01-01 of a proleptic Gregorian date (no java.time below API 26). */
    fun epochDay(year: Int, month: Int, day: Int): Long {
        val y = (if (month <= 2) year - 1 else year).toLong()
        val era = y.floorDiv(400L) // Kotlin's, not Math.floorDiv (API 24)
        val yoe = y - era * 400
        val doy = (153 * (month + if (month > 2) -3 else 9) + 2) / 5 + day - 1
        val doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /** `YYYY-MM-DD` to an epoch day, or null when malformed. */
    fun parseDay(s: String): Long? {
        if (s.length != 10 || s[4] != '-' || s[7] != '-') return null
        val y = s.substring(0, 4).toIntOrNull() ?: return null
        val m = s.substring(5, 7).toIntOrNull() ?: return null
        val d = s.substring(8, 10).toIntOrNull() ?: return null
        if (m !in 1..12 || d !in 1..31) return null
        return epochDay(y, m, d)
    }

    /** Reads the stored JSON; anything unreadable starts from zero. */
    fun parse(raw: String?): LinkedHashMap<String, LinkedHashMap<String, Int>> {
        val log = LinkedHashMap<String, LinkedHashMap<String, Int>>()
        if (raw.isNullOrEmpty()) return log
        val root = try {
            JSONObject(raw)
        } catch (_: Exception) {
            return log
        }
        for (ad in root.keys()) {
            val days = root.optJSONObject(ad) ?: continue
            val counts = LinkedHashMap<String, Int>()
            for (day in days.keys()) {
                val n = days.optInt(day, 0)
                if (n > 0 && parseDay(day) != null) counts[day] = n
            }
            if (counts.isNotEmpty()) log[ad] = counts
        }
        return log
    }

    /** Drops days outside the last 30 (and in the future), empty ads, and all but the 100 most recent ads. */
    fun prune(log: Map<String, Map<String, Int>>, today: String): LinkedHashMap<String, LinkedHashMap<String, Int>> {
        val t = parseDay(today) ?: return LinkedHashMap()
        val kept = ArrayList<Triple<String, Long, LinkedHashMap<String, Int>>>()
        for ((ad, days) in log) {
            val counts = LinkedHashMap<String, Int>()
            var latest = Long.MIN_VALUE
            for ((day, n) in days) {
                val d = parseDay(day) ?: continue
                if (n <= 0 || t - d !in 0 until DAYS) continue
                counts[day] = n
                if (d > latest) latest = d
            }
            if (counts.isNotEmpty()) kept += Triple(ad, latest, counts)
        }
        // Stable sort: ads seen the same day keep their order (most recent first).
        kept.sortByDescending { it.second }
        val out = LinkedHashMap<String, LinkedHashMap<String, Int>>()
        for ((ad, _, counts) in kept.take(MAX_ADS)) out[ad] = counts
        return out
    }

    /** One more view of [ad] on [today]; the ad moves first. */
    fun record(log: Map<String, Map<String, Int>>, ad: String, today: String): LinkedHashMap<String, LinkedHashMap<String, Int>> {
        val counts = LinkedHashMap(log[ad].orEmpty())
        counts[today] = (counts[today] ?: 0) + 1
        val next = LinkedHashMap<String, Map<String, Int>>()
        next[ad] = counts
        for ((k, v) in log) if (k != ad) next[k] = v
        return prune(next, today)
    }

    /** The request field: arrays today-first, trailing zeros trimmed; `{}` when nothing was seen. */
    fun encode(log: Map<String, Map<String, Int>>, today: String): JSONObject {
        val t = parseDay(today) ?: return JSONObject()
        val out = JSONObject()
        for ((ad, days) in prune(log, today)) {
            val counts = IntArray(DAYS)
            for ((day, n) in days) counts[(t - parseDay(day)!!).toInt()] += n
            val last = counts.indexOfLast { it > 0 }
            if (last >= 0) out.put(ad, JSONArray(counts.take(last + 1)))
        }
        return out
    }

    fun serialize(log: Map<String, Map<String, Int>>): String {
        val root = JSONObject()
        for ((ad, days) in log) root.put(ad, JSONObject(days as Map<*, *>))
        return root.toString()
    }
}
