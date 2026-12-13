package app.nearwire.nearwire

import android.content.Context
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.util.concurrent.Executors

internal object NativeFileStreams {
    private val storage = Executors.newSingleThreadExecutor()
    private val streams = mutableMapOf<Int, InputStream>()
    private var nextStreamId = 0

    fun read(context: Context, call: MethodCall): Any? = when (call.method) {
        "openRead" -> {
            val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
            check(uri.scheme == "content") { "Choose a file from the Android picker." }
            val input = context.contentResolver.openInputStream(uri) ?: error("Android could not open this file.")
            try {
                var remaining = requireNotNull(call.argument<Number>("offset")).toLong()
                require(remaining >= 0)
                while (remaining > 0) {
                    val skipped = input.skip(remaining)
                    if (skipped > 0) remaining -= skipped
                    else {
                        if (input.read() == -1) error("The selected file changed.")
                        remaining--
                    }
                }
                (++nextStreamId).also { streams[it] = input }
            } catch (error: Exception) {
                input.close()
                throw error
            }
        }
        "read" -> {
            val stream = streams[call.argument<Int>("id")] ?: error("This file is closed.")
            val buffer = ByteArray(1024 * 1024)
            val count = stream.read(buffer)
            if (count < 0) null else if (count == buffer.size) buffer else buffer.copyOf(count)
        }
        else -> {
            streams.remove(call.argument<Int>("id"))?.close()
            null
        }
    }

    fun work(result: MethodChannel.Result, operation: () -> Any?) {
        storage.execute {
            try {
                result.success(operation())
            } catch (error: Exception) {
                result.error("storage", error.message ?: "Android could not access the selected files.", null)
            }
        }
    }

    fun clear() {
        storage.execute {
            streams.values.forEach { runCatching { it.close() } }
            streams.clear()
        }
    }
}
