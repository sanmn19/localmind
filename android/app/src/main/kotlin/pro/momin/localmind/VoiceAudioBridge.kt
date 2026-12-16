package pro.momin.localmind

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Native 16 kHz mono PCM16 microphone capture for the voice engine.
 *
 * `localmind/voice_audio` starts and stops capture; while running,
 * `localmind/voice_audio_frames` pushes fixed 20 ms frames (320 samples,
 * 640 little-endian bytes). Capture uses VOICE_COMMUNICATION so the platform
 * can apply its voice-processing path, plus [AcousticEchoCanceler] /
 * [NoiseSuppressor] when the device offers them.
 *
 * [VoiceCaptureService] is a dedicated microphone foreground service: it is
 * never shared with chat generation, so stop cannot tear down an unrelated
 * foreground session.
 */
class VoiceAudioBridge(context: Context, messenger: BinaryMessenger) :
    EventChannel.StreamHandler {

    companion object {
        private const val TAG = "LocalMindVoiceAudio"
        private const val METHOD_CHANNEL = "localmind/voice_audio"
        private const val EVENT_CHANNEL = "localmind/voice_audio_frames"
        private const val SAMPLE_RATE = 16000
        private const val FRAME_SAMPLES = 320
        private const val FRAME_BYTES = FRAME_SAMPLES * 2
        private const val ERROR_CODE = "voice_audio_unavailable"
    }

    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)

    private var eventSink: EventChannel.EventSink? = null
    private var audioRecord: AudioRecord? = null
    private var captureThread: Thread? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private var noiseSuppressor: NoiseSuppressor? = null

    /** Incremented whenever a capture session ends so queued frame posts and
     *  late failure callbacks from the previous session are ignored. */
    @Volatile
    private var captureSession = 0

    @Volatile
    private var running = false

    init {
        eventChannel.setStreamHandler(this)
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> start(result)
                "stop" -> stop(result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun start(result: MethodChannel.Result) {
        if (running) {
            result.success(null)
            return
        }

        // A failed read exits the capture loop without a stop call; clear any
        // stale record/effects before opening a new one.
        release()

        if (eventSink == null) {
            result.error(ERROR_CODE, "No voice audio frame sink is attached", null)
            return
        }

        if (ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.RECORD_AUDIO
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            fail(result, "RECORD_AUDIO permission has not been granted")
            return
        }

        try {
            VoiceCaptureService.startService(appContext)
        } catch (error: SecurityException) {
            fail(result, error.message ?: "The microphone service could not start.")
            return
        } catch (error: IllegalStateException) {
            fail(result, error.message ?: "The microphone service could not start.")
            return
        }

        val minBufferSize = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBufferSize <= 0) {
            fail(result, "AudioRecord is not available at 16 kHz mono PCM16")
            return
        }

        val record = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minBufferSize, FRAME_BYTES * 4)
            )
        } catch (error: SecurityException) {
            fail(result, error.message ?: "Microphone capture was not allowed.")
            return
        } catch (error: IllegalArgumentException) {
            fail(result, error.message ?: "Microphone capture could not be configured.")
            return
        }
        audioRecord = record

        if (record.state != AudioRecord.STATE_INITIALIZED) {
            fail(result, "AudioRecord failed to initialise")
            return
        }

        try {
            record.startRecording()
        } catch (error: IllegalStateException) {
            fail(result, error.message ?: "AudioRecord failed to start")
            return
        }
        if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            fail(result, "AudioRecord is not recording")
            return
        }

        enableEffects(record)
        captureSession++
        val session = captureSession
        running = true
        captureThread = Thread({ captureLoop(record, session) }, "LocalMindVoiceAudio").also {
            it.start()
        }
        result.success(null)
    }

    private fun stop(result: MethodChannel.Result) {
        release()
        VoiceCaptureService.stopService(appContext)
        result.success(null)
    }

    private fun captureLoop(record: AudioRecord, session: Int) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
        val readBuffer = ShortArray(FRAME_SAMPLES)
        val frame = ByteArray(FRAME_BYTES)
        var offset = 0

        while (running && captureSession == session) {
            val read = try {
                record.read(readBuffer, 0, FRAME_SAMPLES)
            } catch (error: IllegalStateException) {
                Log.w(TAG, "Microphone read failed: $error")
                -1
            }
            if (read < 0) {
                running = false
                mainHandler.post {
                    onCaptureFailure(session, "Microphone read failed (code $read)")
                }
                break
            }
            if (read == 0) continue

            for (i in 0 until read) {
                val sample = readBuffer[i].toInt()
                frame[offset++] = (sample and 0xFF).toByte()
                frame[offset++] = ((sample shr 8) and 0xFF).toByte()
                if (offset == FRAME_BYTES) {
                    val complete = frame.copyOf()
                    mainHandler.post {
                        // Drop frames from a session that has already ended.
                        if (running && captureSession == session) {
                            eventSink?.success(complete)
                        }
                    }
                    offset = 0
                }
            }
        }
    }

    private fun enableEffects(record: AudioRecord) {
        if (AcousticEchoCanceler.isAvailable()) {
            echoCanceler = AcousticEchoCanceler.create(record.audioSessionId)?.also {
                it.setEnabled(true)
            }
        }
        if (NoiseSuppressor.isAvailable()) {
            noiseSuppressor = NoiseSuppressor.create(record.audioSessionId)?.also {
                it.setEnabled(true)
            }
        }
    }

    private fun onCaptureFailure(session: Int, message: String) {
        if (session != captureSession) return
        Log.w(TAG, "Voice audio unavailable: $message")
        release()
        VoiceCaptureService.stopService(appContext)
        eventSink?.error(ERROR_CODE, message, null)
    }

    private fun fail(result: MethodChannel.Result, message: String) {
        Log.w(TAG, "Voice audio unavailable: $message")
        release()
        VoiceCaptureService.stopService(appContext)
        result.error(ERROR_CODE, message, null)
    }

    private fun release() {
        running = false
        captureSession++

        val record = audioRecord
        try {
            if (record?.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                record.stop()
            }
        } catch (_: IllegalStateException) {
            // Already stopped or released.
        }

        val thread = captureThread
        captureThread = null
        if (thread != null && thread != Thread.currentThread()) {
            try {
                thread.join(500)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }

        echoCanceler?.release()
        echoCanceler = null
        noiseSuppressor?.release()
        noiseSuppressor = null
        try {
            record?.release()
        } catch (_: Exception) {
            // The record is gone either way.
        }
        audioRecord = null
    }

    /** Releases capture and detaches the channels when the engine goes away. */
    fun dispose() {
        release()
        VoiceCaptureService.stopService(appContext)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }
}
