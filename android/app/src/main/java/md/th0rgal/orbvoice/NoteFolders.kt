package md.th0rgal.orbvoice

internal object NoteFolders {
    fun valid(path: String) = path.split('/').all {
        it.isNotBlank() && !it.startsWith('.') && !it.endsWith(".tmp") && '\\' !in it
    }

    fun document(folder: String, id: String): String {
        val parent = if (valid(folder)) "$folder/" else ""
        return "scribe/$parent$id.md"
    }

    fun parent(path: String) = path.substringBeforeLast('/', "")

    fun children(paths: Collection<String>, current: String): List<String> {
        val prefix = if (current.isEmpty()) "" else "$current/"
        return paths.asSequence().filter { valid(it) && it.startsWith(prefix) }
            .map { it.removePrefix(prefix).substringBefore('/') }
            .distinct().sortedWith(String.CASE_INSENSITIVE_ORDER).toList()
    }
}
