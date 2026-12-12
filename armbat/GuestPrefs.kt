package dev.armbat

import android.content.SharedPreferences
import android.util.Xml
import java.io.File
import java.io.FileOutputStream

/**
 * SharedPreferences of a guest, kept as a plain file in the guest's own tree
 * (armbat/android/data/<package>/shared_prefs/<name>.xml) instead of the
 * private folder of this application.
 *
 * Why: a file in the shared tree can be copied out and back with a file
 * manager, so a save that a game keeps in its preferences can be backed up and
 * restored. The file uses the same XML layout the platform writes.
 *
 * The file is looked at again whenever its size or time changed, so a copy put
 * in place from outside is seen at once, even by a process that is already
 * running. Every change is written out at once.
 */
class FilePrefs(
    private val file: File,
    seed: () -> Map<String, Any?>,
) : SharedPreferences {

    private val lock = Any()
    private var map = HashMap<String, Any?>()
    private var stamp = ""
    private val listeners = java.util.concurrent.CopyOnWriteArrayList<SharedPreferences.OnSharedPreferenceChangeListener>()

    init {
        file.parentFile?.mkdirs()
        if (file.isFile) {
            reload()
        } else {
            // First use here: take over what the guest had in the private folder.
            runCatching { map.putAll(seed()) }
            if (map.isNotEmpty()) {
                write()
            }
        }
    }

    private fun mark(): String = "${file.lastModified()}:${file.length()}"

    private fun reload() {
        val loaded = HashMap<String, Any?>()
        if (file.isFile) {
            runCatching { parse(file, loaded) }
        }
        map = loaded
        stamp = mark()
    }

    /** Re-reads the file when something else changed it. Call with the lock held. */
    private fun sync() {
        if (mark() != stamp) {
            reload()
        }
    }

    private fun write() {
        val tmp = File(file.parentFile, file.name + ".tmp")
        try {
            FileOutputStream(tmp).use { out ->
                val xml = Xml.newSerializer()
                xml.setOutput(out, "utf-8")
                xml.startDocument("utf-8", true)
                xml.startTag(null, "map")
                for ((key, value) in map) {
                    when (value) {
                        is Int -> number(xml, "int", key, value.toString())
                        is Long -> number(xml, "long", key, value.toString())
                        is Float -> number(xml, "float", key, value.toString())
                        is Boolean -> number(xml, "boolean", key, value.toString())
                        is String -> {
                            xml.startTag(null, "string")
                            xml.attribute(null, "name", key)
                            xml.text(value)
                            xml.endTag(null, "string")
                        }
                        is Set<*> -> {
                            xml.startTag(null, "set")
                            xml.attribute(null, "name", key)
                            for (item in value) {
                                xml.startTag(null, "string")
                                xml.text(item.toString())
                                xml.endTag(null, "string")
                            }
                            xml.endTag(null, "set")
                        }
                        else -> Unit
                    }
                }
                xml.endTag(null, "map")
                xml.endDocument()
                out.flush()
            }
            if (!tmp.renameTo(file)) {
                file.delete()
                tmp.renameTo(file)
            }
            stamp = mark()
        } catch (e: Exception) {
            tmp.delete()
        }
    }

    private fun number(xml: org.xmlpull.v1.XmlSerializer, tag: String, key: String, value: String) {
        xml.startTag(null, tag)
        xml.attribute(null, "name", key)
        xml.attribute(null, "value", value)
        xml.endTag(null, tag)
    }

    private fun parse(source: File, into: HashMap<String, Any?>) {
        source.inputStream().use { input ->
            val parser = Xml.newPullParser()
            parser.setInput(input, "utf-8")
            var event = parser.eventType
            while (event != org.xmlpull.v1.XmlPullParser.END_DOCUMENT) {
                if (event == org.xmlpull.v1.XmlPullParser.START_TAG) {
                    val tag = parser.name
                    val name = parser.getAttributeValue(null, "name")
                    val value = parser.getAttributeValue(null, "value")
                    when (tag) {
                        "int" -> if (name != null && value != null) into[name] = value.toInt()
                        "long" -> if (name != null && value != null) into[name] = value.toLong()
                        "float" -> if (name != null && value != null) into[name] = value.toFloat()
                        "boolean" -> if (name != null && value != null) into[name] = value.toBoolean()
                        "string" -> if (name != null) into[name] = parser.nextText()
                        "set" -> if (name != null) {
                            val items = HashSet<String>()
                            var inner = parser.next()
                            while (!(inner == org.xmlpull.v1.XmlPullParser.END_TAG && parser.name == "set")) {
                                if (inner == org.xmlpull.v1.XmlPullParser.START_TAG && parser.name == "string") {
                                    items.add(parser.nextText())
                                }
                                inner = parser.next()
                            }
                            into[name] = items
                        }
                    }
                }
                event = parser.next()
            }
        }
    }

    override fun getAll(): MutableMap<String, *> = synchronized(lock) {
        sync()
        HashMap(map)
    }

    override fun getString(key: String?, defValue: String?): String? = synchronized(lock) {
        sync()
        (map[key] as? String) ?: defValue
    }

    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? = synchronized(lock) {
        sync()
        (map[key] as? Set<String>)?.let { HashSet(it) } ?: defValues
    }

    override fun getInt(key: String?, defValue: Int): Int = synchronized(lock) {
        sync()
        (map[key] as? Int) ?: defValue
    }

    override fun getLong(key: String?, defValue: Long): Long = synchronized(lock) {
        sync()
        (map[key] as? Long) ?: defValue
    }

    override fun getFloat(key: String?, defValue: Float): Float = synchronized(lock) {
        sync()
        (map[key] as? Float) ?: defValue
    }

    override fun getBoolean(key: String?, defValue: Boolean): Boolean = synchronized(lock) {
        sync()
        (map[key] as? Boolean) ?: defValue
    }

    override fun contains(key: String?): Boolean = synchronized(lock) {
        sync()
        map.containsKey(key)
    }

    override fun edit(): SharedPreferences.Editor = Edit()

    override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {
        if (listener != null) listeners.addIfAbsent(listener)
    }

    override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {
        if (listener != null) listeners.remove(listener)
    }

    private object Removed

    private inner class Edit : SharedPreferences.Editor {
        private val changes = HashMap<String, Any?>()
        private var clear = false

        override fun putString(key: String?, value: String?): SharedPreferences.Editor {
            if (key != null) changes[key] = value ?: Removed
            return this
        }

        override fun putStringSet(key: String?, values: MutableSet<String>?): SharedPreferences.Editor {
            if (key != null) changes[key] = values?.let { HashSet(it) } ?: Removed
            return this
        }

        override fun putInt(key: String?, value: Int): SharedPreferences.Editor {
            if (key != null) changes[key] = value
            return this
        }

        override fun putLong(key: String?, value: Long): SharedPreferences.Editor {
            if (key != null) changes[key] = value
            return this
        }

        override fun putFloat(key: String?, value: Float): SharedPreferences.Editor {
            if (key != null) changes[key] = value
            return this
        }

        override fun putBoolean(key: String?, value: Boolean): SharedPreferences.Editor {
            if (key != null) changes[key] = value
            return this
        }

        override fun remove(key: String?): SharedPreferences.Editor {
            if (key != null) changes[key] = Removed
            return this
        }

        override fun clear(): SharedPreferences.Editor {
            clear = true
            return this
        }

        override fun commit(): Boolean {
            val touched = ArrayList<String>()
            synchronized(lock) {
                sync()
                if (clear) {
                    touched.addAll(map.keys)
                    map.clear()
                }
                for ((key, value) in changes) {
                    if (value === Removed) {
                        if (map.remove(key) != null) touched.add(key)
                    } else {
                        if (map[key] != value) touched.add(key)
                        map[key] = value
                    }
                }
                write()
            }
            for (key in touched) {
                for (listener in listeners) {
                    listener.onSharedPreferenceChanged(this@FilePrefs, key)
                }
            }
            return true
        }

        // Written at once: a copy of the file taken right after is up to date.
        override fun apply() {
            commit()
        }
    }

    companion object {
        private val open = HashMap<String, FilePrefs>()

        /** The one instance for a file, as the platform hands out one per name. */
        @Synchronized
        fun of(file: File, seed: () -> Map<String, Any?>): FilePrefs =
            open.getOrPut(file.path) { FilePrefs(file, seed) }
    }
}
