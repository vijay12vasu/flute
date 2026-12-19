package com.flute.app

import org.schabi.newpipe.extractor.NewPipe
import org.schabi.newpipe.extractor.ServiceList
import org.schabi.newpipe.extractor.StreamingService
import org.schabi.newpipe.extractor.downloader.Downloader
import org.schabi.newpipe.extractor.downloader.Request
import org.schabi.newpipe.extractor.downloader.Response
import org.schabi.newpipe.extractor.search.SearchInfo
import org.schabi.newpipe.extractor.stream.AudioStream
import org.schabi.newpipe.extractor.stream.StreamInfo
import org.schabi.newpipe.extractor.stream.StreamInfoItem
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/**
 * Lightweight bridge to TeamNewPipe's NewPipeExtractor (`v0.27.1`) using
 * [HttpURLConnection] (zero extra HTTP client dependencies) for fast search and
 * direct audio-only stream resolution across YouTube, YT Music, SoundCloud, and
 * Bandcamp.
 */
object NewPipeBridge {
    private val executor = Executors.newCachedThreadPool()
    @Volatile
    private var initialized = false

    private fun ensureInitialized() {
        if (initialized) return
        synchronized(this) {
            if (!initialized) {
                NewPipe.init(UrlConnectionDownloader())
                initialized = true
            }
        }
    }

    fun searchAsync(
        query: String,
        serviceKey: String = "youtube",
        limit: Int = 15,
        onComplete: (List<Map<String, Any?>>) -> Unit,
    ) {
        executor.execute {
            val results = mutableListOf<Map<String, Any?>>()
            try {
                ensureInitialized()
                val service: StreamingService = when (serviceKey.lowercase()) {
                    "soundcloud" -> ServiceList.SoundCloud
                    "bandcamp" -> ServiceList.Bandcamp
                    else -> ServiceList.YouTube
                }
                val contentFilters = when (serviceKey.lowercase()) {
                    "ytmusic_songs" -> listOf("music_songs")
                    "ytmusic_videos" -> listOf("music_videos")
                    else -> emptyList()
                }
                val info = SearchInfo.getInfo(
                    service,
                    service.searchQHFactory.fromQuery(query, contentFilters, ""),
                )
                for (item in info.relatedItems) {
                    if (item is StreamInfoItem) {
                        val durMs = if (item.duration > 0) item.duration * 1000L else null
                        if (durMs != null && (durMs < 30_000L || durMs > 900_000L)) {
                            continue
                        }
                        val thumb = item.thumbnails.maxByOrNull { it.width }?.url
                        results.add(
                            mapOf(
                                "id" to item.url,
                                "url" to item.url,
                                "title" to item.name,
                                "artist" to item.uploaderName,
                                "durationMs" to durMs,
                                "artworkUrl" to thumb,
                                "service" to serviceKey.lowercase(),
                            ),
                        )
                        if (results.size >= limit) break
                    }
                }
            } catch (_: Throwable) {
                // Return empty list gracefully on network/extractor failure.
            }
            onComplete(results)
        }
    }

    fun extractAudioStreamAsync(
        urlOrId: String,
        preferLowBitrate: Boolean = false,
        preferUltraLowBitrate: Boolean = false,
        onComplete: (Map<String, Any?>?) -> Unit,
    ) {
        executor.execute {
            var resolved: Map<String, Any?>? = null
            try {
                ensureInitialized()
                val targetUrl = if (urlOrId.startsWith("http://") || urlOrId.startsWith("https://")) {
                    urlOrId
                } else {
                    "https://www.youtube.com/watch?v=$urlOrId"
                }
                val service = when {
                    targetUrl.contains("soundcloud.com", ignoreCase = true) -> ServiceList.SoundCloud
                    targetUrl.contains("bandcamp.com", ignoreCase = true) -> ServiceList.Bandcamp
                    else -> ServiceList.YouTube
                }
                val streamInfo = StreamInfo.getInfo(service, targetUrl)
                val durMs = if (streamInfo.duration > 0) streamInfo.duration * 1000L else null
                if (durMs != null && durMs < 30_000L) {
                    onComplete(null)
                    return@execute
                }
                val audioOnly: List<AudioStream> = streamInfo.audioStreams
                    .filter { !it.content.isNullOrBlank() }
                    .sortedWith(
                        compareBy<AudioStream> { stream ->
                            if (preferUltraLowBitrate) 0 else if (preferLowBitrate && stream.averageBitrate in 1..32) 0 else 1
                        }.thenBy { stream ->
                            val isMp4 = stream.format?.mimeType?.contains("mp4", ignoreCase = true) == true
                            if (isMp4) 0 else 1
                        }.thenBy { stream ->
                            if (preferLowBitrate || preferUltraLowBitrate) stream.averageBitrate else -stream.averageBitrate
                        },
                    )
                val chosen = audioOnly.firstOrNull()
                if (chosen != null) {
                    val thumb = streamInfo.thumbnails.maxByOrNull { it.width }?.url
                    resolved = mapOf(
                        "url" to chosen.content,
                        "bitrate" to chosen.averageBitrate,
                        "mimeType" to (chosen.format?.mimeType ?: "audio/mp4"),
                        "durationMs" to durMs,
                        "title" to streamInfo.name,
                        "artist" to streamInfo.uploaderName,
                        "artworkUrl" to thumb,
                    )
                }
            } catch (_: Throwable) {
                resolved = null
            }
            onComplete(resolved)
        }
    }

    private class UrlConnectionDownloader : Downloader() {
        override fun execute(request: Request): Response {
            val url = URL(request.url())
            val conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = request.httpMethod()
                connectTimeout = 1800
                readTimeout = 1800
                instanceFollowRedirects = true
                setRequestProperty(
                    "User-Agent",
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36",
                )
                for ((key, values) in request.headers()) {
                    for (value in values) {
                        addRequestProperty(key, value)
                    }
                }
                val body = request.dataToSend()
                if (body != null && body.isNotEmpty()) {
                    doOutput = true
                    outputStream.use { it.write(body) }
                }
            }
            try {
                val code = conn.responseCode
                val message = conn.responseMessage ?: ""
                val stream = if (code >= 400) conn.errorStream else conn.inputStream
                val responseBody = if (stream != null) {
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(8192)
                    stream.use { s ->
                        while (true) {
                            val read = s.read(buf)
                            if (read <= 0) break
                            out.write(buf, 0, read)
                        }
                    }
                    out.toString("UTF-8")
                } else {
                    ""
                }
                val responseHeaders = conn.headerFields
                    .filterKeys { it != null }
                    .mapKeys { it.key!! }
                return Response(
                    code,
                    message,
                    responseHeaders,
                    responseBody,
                    conn.url.toString(),
                )
            } finally {
                conn.disconnect()
            }
        }
    }
}
