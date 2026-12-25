package org.omarchypad.shell.wing

import android.content.Context
import android.content.SharedPreferences

/**
 * Top-level operating mode for OPad on Android foldables & tablets.
 *
 * - [WING]: Monitor 2 paired with an iPad OPad host (default on launch).
 * - [STANDALONE]: Full independent OPad desktop (100% preserved existing shell).
 */
enum class DisplayMode(val prefValue: String, val label: String) {
    WING("wing", "Wing Mode"),
    STANDALONE("standalone", "Standalone OPad");

    fun toggled(): DisplayMode = when (this) {
        WING -> STANDALONE
        STANDALONE -> WING
    }

    companion object {
        const val PREF_KEY = "display_mode"
        const val PREFS_NAME = "opad_prefs"

        fun fromPref(raw: String?): DisplayMode = when (raw?.trim()?.lowercase()) {
            "standalone" -> STANDALONE
            "wing", null, "" -> WING
            else -> WING
        }
    }
}

class DisplayModeStore(private val prefs: SharedPreferences) {
    constructor(context: Context) : this(
        context.getSharedPreferences(DisplayMode.PREFS_NAME, Context.MODE_PRIVATE),
    )

    fun load(): DisplayMode = DisplayMode.fromPref(prefs.getString(DisplayMode.PREF_KEY, null))

    fun save(mode: DisplayMode) {
        prefs.edit().putString(DisplayMode.PREF_KEY, mode.prefValue).apply()
    }

    fun toggle(): DisplayMode {
        val next = load().toggled()
        save(next)
        return next
    }
}
