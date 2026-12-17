package io.github.ccch1mneyyy.dsh_app.phone

import java.net.URLEncoder
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeParseException

/** A launchable app. */
data class PhoneAppIdentity(val packageName: String, val uid: Int) {
    init { require(packageName.isNotBlank() && uid >= 0) }
}

data class AppEntry(val label: String, val identity: PhoneAppIdentity) {
    val packageName: String get() = identity.packageName
}

/** The handler being requested, not proof of the foreground app or a completed operation. */
sealed interface SystemTarget {
    data class Known(val app: AppEntry) : SystemTarget
    data object UserChoice : SystemTarget
    /** PM could not name the handler; the Intent is sent as it is, after a one-time confirmation. */
    data object Unknown : SystemTarget
}

/** Android keeps the Intent private; Core checks its prepared target and explicit package for approval. */
interface SystemLaunch {
    val target: SystemTarget
    /** The fixed Intent's explicit package, when known; this does not certify a UID. */
    val packageName: String? get() = null
}

/** target is present only once a platform start was attempted, including a throwing start. */
class SysResult(val ok: Boolean, val message: String, val target: SystemTarget? = null,
    /** A returned platform start still needs the person to check its actual effect. */
    val requiresReview: Boolean = false) {
    val appLabel: String? get() = (target as? SystemTarget.Known)?.app?.label
}

/** System actions consumed by Core, implemented by Android and faked at the same boundary in tests. */
interface SystemApi {
    fun apps(): List<AppEntry>
    fun isInstalled(pkg: String): Boolean
    /** A named package can have notification settings without a launcher activity. */
    fun notificationSettingsPackage(pkg: String): AppEntry? = null
    fun prepareLaunch(app: AppEntry): Either<String, SystemLaunch>
    fun prepareUrl(url: String): Either<String, SystemLaunch>
    fun prepareIntent(spec: IntentSpec, selectedApp: AppEntry?): Either<String, SystemLaunch>
    fun directIntent(spec: IntentSpec): SysResult? = null
    fun launch(plan: SystemLaunch, dispatch: PhoneTasks.SystemDispatch): SysResult
    fun notify(title: String, text: String): SysResult
    fun clipboardSet(text: String): SysResult
    fun clipboardGet(): SysResult
    fun calendarList(start: LocalDate, until: LocalDate, zone: ZoneId): SysResult =
        SysResult(false, "CALENDAR_UNAVAILABLE")
}

/** PM adapter data. No package-name heuristic can identify every platform/OEM resolver. */
internal data class SystemHandler(val packageName: String, val component: String, val uid: Int)
internal sealed interface SystemResolution {
    data class Known(val handler: SystemHandler) : SystemResolution
    data object Choice : SystemResolution
}

/** Classifies PM facts during Android preparation. Null means the target identity is unknown. */
internal object SystemHandlers {
    /** ActivityInfo.enabled may still be the manifest flag for a runtime-enabled launcher alias. */
    fun componentEnabled(manifestEnabled: Boolean, readSetting: () -> Int): Boolean = try {
        when (readSetting()) {
            0 -> manifestEnabled // PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            1 -> true // PackageManager.COMPONENT_ENABLED_STATE_ENABLED
            else -> false // Explicitly disabled or unknown: never fall back to the manifest.
        }
    } catch (_: Exception) { false }

    fun valid(candidates: List<SystemHandler>, packageName: String?): Boolean =
        candidates.isNotEmpty() && candidates.all {
            it.packageName.isNotBlank() && it.component.isNotBlank() && it.uid >= 0 &&
                (packageName == null || it.packageName == packageName)
        } && candidates.groupBy { it.packageName to it.component }.values.all { group ->
            group.map { it.uid }.distinct().size == 1
        }

    fun resolve(candidates: List<SystemHandler>, resolved: SystemHandler?, packageName: String?, allowChoice: Boolean): SystemResolution? {
        if (!valid(candidates, packageName) || resolved == null || resolved.packageName.isBlank() ||
            resolved.component.isBlank() || resolved.uid < 0) return null
        if (resolved in candidates) return SystemResolution.Known(resolved)
        // A conflicting UID for the same component is not a reason to launch a chooser.
        if (candidates.any { it.packageName == resolved.packageName && it.component == resolved.component }) return null
        return if (allowChoice) SystemResolution.Choice else null
    }
}

/** The fixed `intent` kinds (no arbitrary Intents: they could carry any component or extra). */
sealed interface IntentSpec {
    data class Alarm(val hour: Int, val minute: Int, val message: String?, val days: List<Int>) : IntentSpec
    data class Timer(val seconds: Int, val message: String?) : IntentSpec
    data class Calendar(
        val title: String,
        val beginMs: Long,
        val endMs: Long,
        val allDay: Boolean,
        val location: String?,
        val description: String?,
    ) : IntentSpec
    data class Dial(val number: String) : IntentSpec
    data class SmsDraft(val number: String?, val text: String) : IntentSpec
    data class Share(val text: String, val app: String?) : IntentSpec
    data class Navigate(val destination: String?, val lat: Double?, val lng: Double?, val mode: String, val map: String?) : IntentSpec
    data class Settings(val page: String, val app: String?) : IntentSpec
    data class Torch(val enabled: Boolean) : IntentSpec
    data object Screenshot : IntentSpec
    data object Camera : IntentSpec
    data class Brightness(val level: Int) : IntentSpec
    data class Wifi(val enabled: Boolean?) : IntentSpec
    data class Bluetooth(val enabled: Boolean?) : IntentSpec
    data class Contacts(val query: String) : IntentSpec
    data class YoutubeSearch(val query: String) : IntentSpec
    data class WhatsappChat(val number: String?, val text: String?) : IntentSpec
    data class ChromeSearch(val query: String) : IntentSpec
    data class MapsSearch(val query: String) : IntentSpec
    data class PlayStoreSearch(val query: String) : IntentSpec

    companion object {
        /** Parses `intent` arguments; [Either.Left] is the message for the model. */
        fun parse(a: Args, zone: ZoneId): Either<String, IntentSpec> {
            // l10n:keep agent tool validation
            val kind = a.str("kind") ?: return Either.Left("intent requires kind: ${PhoneToolCatalog.INTENT_KINDS.joinToString(" / ")}")
            return when (kind) {
                "alarm" -> {
                    val hour = a.int("hour") ?: return Either.Left("alarm requires hour (0–23) and minute (0–59)")
                    val minute = a.int("minute") ?: 0
                    if (hour !in 0..23 || minute !in 0..59) return Either.Left("Invalid alarm time: hour 0–23, minute 0–59")
                    val days = a.intList("days") ?: emptyList()
                    if (days.any { it !in 1..7 }) return Either.Left("days must be 1–7 (Monday to Sunday)")
                    Either.Right(Alarm(hour, minute, a.str("message"), days.distinct().sorted()))
                }
                "timer" -> {
                    val s = a.int("seconds") ?: return Either.Left("timer requires seconds (1–86400)")
                    if (s !in 1..86400) return Either.Left("timer seconds must be between 1 and 86400")
                    Either.Right(Timer(s, a.str("message")))
                }
                "calendar" -> {
                    val title = a.str("title") ?: return Either.Left("calendar requires title and begin")
                    val beginText = a.str("begin") ?: return Either.Left("calendar requires begin, e.g. 2026-10-24T19:00")
                    val begin = parseTime(beginText, zone) ?: return Either.Left("Invalid begin format: use 2026-10-24T19:00 or 2026-10-24")
                    val allDay = a.bool("all_day") ?: begin.dateOnly
                    val end = a.str("end")?.let { parseTime(it, zone) ?: return Either.Left("Invalid end format: use 2026-10-24T20:00") }
                    val endMs = end?.ms ?: (begin.ms + if (allDay) 86_400_000L else 3_600_000L)
                    if (endMs < begin.ms) return Either.Left("end cannot be earlier than begin")
                    Either.Right(Calendar(title, begin.ms, endMs, allDay, a.str("location"), a.str("description")))
                }
                "dial" -> {
                    val n = a.str("number") ?: return Either.Left("dial requires number")
                    phoneNumber(n)?.let { Either.Right(Dial(it)) } ?: Either.Left("Phone number may only contain digits, +, -, spaces, and parentheses")
                }
                "sms_draft" -> {
                    val text = a.str("text") ?: return Either.Left("sms_draft requires text")
                    val n = a.str("number")
                    val num = n?.let { phoneNumber(it) ?: return Either.Left("Phone number may only contain digits, +, -, spaces, and parentheses") }
                    Either.Right(SmsDraft(num, text))
                }
                "share" -> {
                    val text = a.str("text") ?: return Either.Left("share requires text")
                    Either.Right(Share(text, a.str("app")))
                }
                "navigate" -> {
                    val dest = a.str("destination")
                    val lat = a.double("lat")
                    val lng = a.double("lng")
                    if ((lat == null) != (lng == null)) return Either.Left("lat and lng must be provided together")
                    if (lat != null && (lat !in -90.0..90.0 || lng!! !in -180.0..180.0)) return Either.Left("Coordinates out of range")
                    if (dest == null && lat == null) return Either.Left("navigate requires destination, or lat + lng")
                    val mode = a.str("mode") ?: "drive"
                    if (mode !in PhoneToolCatalog.NAV_MODES) return Either.Left("mode must be one of ${PhoneToolCatalog.NAV_MODES.joinToString(" / ")}")
                    val map = a.str("map")
                    if (map != null && map !in listOf("google", "amap", "baidu")) return Either.Left("map must be google, amap, or baidu")
                    Either.Right(Navigate(dest, lat, lng, mode, map))
                }
                "settings" -> {
                    val page = a.str("page") ?: return Either.Left("settings requires page: ${PhoneToolCatalog.SETTINGS_PAGES.joinToString(" / ")}")
                    if (page !in PhoneToolCatalog.SETTINGS_PAGES) {
                        return Either.Left("Unknown settings page. Available: ${PhoneToolCatalog.SETTINGS_PAGES.joinToString(" / ")}")
                    }
                    val app = if (page == "app_notifications") {
                        a.str("app") ?: return Either.Left("app_notifications requires app (package name or app name)")
                    } else null
                    Either.Right(Settings(page, app))
                }
                "torch" -> Either.Right(Torch(a.bool("enabled") ?: true))
                "screenshot" -> Either.Right(Screenshot)
                "camera" -> Either.Right(Camera)
                "brightness" -> {
                    val lvl = a.int("level") ?: return Either.Left("brightness requires level (0–255)")
                    Either.Right(Brightness(lvl.coerceIn(0, 255)))
                }
                "wifi" -> Either.Right(Wifi(a.bool("enabled")))
                "bluetooth" -> Either.Right(Bluetooth(a.bool("enabled")))
                "contacts" -> {
                    val q = a.str("query")?.trim()?.takeIf { it.isNotEmpty() } ?: return Either.Left("contacts requires query")
                    Either.Right(Contacts(q))
                }
                "youtube_search" -> {
                    val q = a.str("query")?.trim()?.takeIf { it.isNotEmpty() } ?: return Either.Left("youtube_search requires query")
                    Either.Right(YoutubeSearch(q))
                }
                "whatsapp_chat" -> {
                    val rawNum = a.str("number")?.trim()?.takeIf { it.isNotEmpty() }
                    val num = rawNum?.let { phoneNumber(it) ?: return Either.Left("Invalid WhatsApp phone number") }
                    val msg = a.str("text")?.trim()?.takeIf { it.isNotEmpty() }
                    Either.Right(WhatsappChat(num, msg))
                }
                "chrome_search" -> {
                    val q = a.str("query")?.trim()?.takeIf { it.isNotEmpty() } ?: return Either.Left("chrome_search requires query")
                    Either.Right(ChromeSearch(q))
                }
                "maps_search" -> {
                    val q = a.str("query")?.trim()?.takeIf { it.isNotEmpty() } ?: return Either.Left("maps_search requires query")
                    Either.Right(MapsSearch(q))
                }
                "play_store_search" -> {
                    val q = a.str("query")?.trim()?.takeIf { it.isNotEmpty() } ?: return Either.Left("play_store_search requires query")
                    Either.Right(PlayStoreSearch(q))
                }
                else -> Either.Left("Unsupported kind '$kind'. Must be one of: ${PhoneToolCatalog.INTENT_KINDS.joinToString(" / ")}")
            }
        }

        class Time(val ms: Long, val dateOnly: Boolean)

        /** `2026-10-24T19:00`, `2026-10-24 19:00[:ss]`, with an optional offset, or a bare date. */
        fun parseTime(text: String, zone: ZoneId): Time? {
            val t = text.trim().replace(' ', 'T')
            try {
                return Time(OffsetDateTime.parse(t).toInstant().toEpochMilli(), false)
            } catch (_: DateTimeParseException) {
            }
            try {
                return Time(LocalDateTime.parse(t).atZone(zone).toInstant().toEpochMilli(), false)
            } catch (_: DateTimeParseException) {
            }
            try {
                return Time(LocalDate.parse(t).atStartOfDay(zone).toInstant().toEpochMilli(), true)
            } catch (_: DateTimeParseException) {
            }
            return null
        }

        private val NUMBER = Regex("^\\+?[0-9][0-9 ()\\-]{1,30}$")

        fun phoneNumber(raw: String): String? {
            val n = raw.trim()
            return if (NUMBER.matches(n)) n.replace(" ", "") else null
        }
    }
}

/** Deep-link builders for `intent kind=navigate` (高德 URI API / 百度 / geo:). */
object NavUris {
    const val AMAP = "com.autonavi.minimap"
    const val BAIDU = "com.baidu.BaiduMap"

    fun enc(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    fun amap(n: IntentSpec.Navigate): String = buildString {
        append("amapuri://route/plan/?sourceApplication=DSH")
        n.destination?.let { append("&dname=").append(enc(it)) }
        if (n.lat != null && n.lng != null) append("&dlat=").append(n.lat).append("&dlon=").append(n.lng)
        append("&dev=0&t=").append(
            when (n.mode) {
                "transit" -> 1
                "walk" -> 2
                "ride" -> 3
                else -> 0
            },
        )
    }

    fun baidu(n: IntentSpec.Navigate): String {
        val dest = if (n.lat != null && n.lng != null) {
            "latlng:${n.lat},${n.lng}" + (n.destination?.let { "|name:$it" } ?: "")
        } else {
            n.destination ?: ""
        }
        val mode = when (n.mode) {
            "transit" -> "transit"
            "walk" -> "walking"
            "ride" -> "riding"
            else -> "driving"
        }
        return "baidumap://map/direction?destination=${enc(dest)}&coord_type=gcj02&mode=$mode&src=${enc(SafetyRules.OWN_PACKAGE)}"
    }

    fun geo(n: IntentSpec.Navigate): String = if (n.lat != null && n.lng != null) {
        "geo:${n.lat},${n.lng}?q=${n.lat},${n.lng}" + (n.destination?.let { "(${enc(it)})" } ?: "")
    } else {
        "geo:0,0?q=${enc(n.destination ?: "")}"
    }
}

/** Which URLs `open` may hand to the system: no `intent:` (arbitrary components), no local files. */
object UrlPolicy {
    private val SCHEME = Regex("^([A-Za-z][A-Za-z0-9+.\\-]*):")
    private val BLOCKED = setOf("intent", "file", "content", "javascript", "data", "android-app", "about", "chrome", "jar", "vnd.youtube.launch")

    fun check(url: String): String? {
        // l10n:keep agent tool validation
        if (url.length > 4000) return "链接太长"
        // l10n:keep agent tool validation
        if (url.any { it.isWhitespace() || it < ' ' }) return "链接里不能有空白字符（需要的话先做 URL 编码）"
        // l10n:keep agent tool validation
        val scheme = SCHEME.find(url)?.groupValues?.get(1)?.lowercase() ?: return "链接要带协议，例如 https:// 或 amapuri://"
        // l10n:keep agent tool validation
        if (scheme in BLOCKED) return "不支持 $scheme: 链接"
        return null
    }
}

/** Finds an app by package or name. */
object AppMatch {
    sealed interface Result {
        class Found(val app: AppEntry) : Result
        class Ambiguous(val candidates: List<AppEntry>) : Result
        object NotFound : Result
    }

    private fun norm(s: String) = s.lowercase().replace(" ", "")

    fun resolve(apps: List<AppEntry>, query: String): Result {
        val q = query.trim()
        if (q.isEmpty()) return Result.NotFound
        apps.firstOrNull { it.packageName == q }?.let { return Result.Found(it) }
        val nq = norm(q)
        val exact = apps.filter { norm(it.label) == nq }
        if (exact.size == 1) return Result.Found(exact[0])
        if (exact.size > 1) return Result.Ambiguous(exact)
        val partial = apps.filter { norm(it.label).contains(nq) || (nq.length >= 2 && nq.contains(norm(it.label)) && norm(it.label).length >= 2) }
        return when (partial.size) {
            0 -> Result.NotFound
            1 -> Result.Found(partial[0])
            else -> Result.Ambiguous(partial.take(8))
        }
    }

    private val packageName = Regex("[A-Za-z][A-Za-z0-9_]*(?:[.][A-Za-z][A-Za-z0-9_]*)+|android")

    internal fun notificationSubject(apps: List<AppEntry>, query: String, installed: (String) -> AppEntry?): Result {
        val q = query.trim()
        if (!packageName.matches(q)) return resolve(apps, q)
        val entry = apps.firstOrNull { it.packageName == q } ?: installed(q)
        if (entry != null) return Result.Found(entry)
        val label = norm(q)
        return resolve(apps.filter { norm(it.label) == label }, q)
    }

    fun filter(apps: List<AppEntry>, query: String?): List<AppEntry> {
        val q = query?.trim()?.takeIf { it.isNotEmpty() }?.let { norm(it) } ?: return apps
        return apps.filter { norm(it.label).contains(q) || it.packageName.lowercase().contains(q) }
    }
}

sealed interface Either<out L, out R> {
    class Left<L>(val value: L) : Either<L, Nothing>
    class Right<R>(val value: R) : Either<Nothing, R>
}

/** Lenient typed access to tool arguments (models send "7" for 7 and 7.0 for 7). */
class Args(internal val map: Map<String, Any?>) {
    fun has(key: String) = map[key] != null
    /** Presence differs from the existing non-null has(): explicit null must not request AUTO. */
    fun provided(key: String) = map.containsKey(key)
    /** Disclosure choices require an actual JSON boolean, not a coerced string or number. */
    fun strictBool(key: String) = map[key] as? Boolean
    /** Focus input preserves the actual JSON string; existing type coercion is unchanged. */
    fun strictText(key: String) = map[key] as? String
    fun strictInt(key: String): Int? = when (val value = map[key]) {
        is Int -> value
        is Long -> value.toInt().takeIf { it.toLong() == value }
        else -> null
    }
    fun onlyKeys(vararg keys: String) = map.keys.all { it in keys }

    fun str(key: String): String? = when (val v = map[key]) {
        is String -> v.trim().takeIf { it.isNotEmpty() }
        is Number, is Boolean -> v.toString()
        else -> null
    }

    /** The raw string, untrimmed (text to type). */
    fun text(key: String): String? = when (val v = map[key]) {
        is String -> v
        is Number -> v.toString()
        else -> null
    }

    fun int(key: String): Int? = when (val v = map[key]) {
        is Long -> v.toInt().takeIf { it.toLong() == v }
        is Int -> v
        is Double -> if (v == Math.rint(v) && Math.abs(v) < Int.MAX_VALUE) v.toInt() else null
        is String -> v.trim().removePrefix("[").removeSuffix("]").toIntOrNull()
        else -> null
    }

    fun double(key: String): Double? = when (val v = map[key]) {
        is Number -> v.toDouble()
        is String -> v.trim().toDoubleOrNull()
        else -> null
    }

    fun bool(key: String): Boolean? = when (val v = map[key]) {
        is Boolean -> v
        is String -> when (v.trim().lowercase()) {
            "true", "1", "yes" -> true
            "false", "0", "no" -> false
            else -> null
        }
        is Number -> v.toInt() != 0
        else -> null
    }

    fun intList(key: String): List<Int>? {
        val v = map[key] ?: return null
        val list = v as? List<*> ?: return listOfNotNull(Args(mapOf("x" to v)).int("x"))
        return list.mapNotNull { Args(mapOf("x" to it)).int("x") }
    }
}
