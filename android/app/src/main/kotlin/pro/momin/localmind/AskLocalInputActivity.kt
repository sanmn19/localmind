package pro.momin.localmind

import android.app.Activity
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import android.widget.EditText
import android.widget.LinearLayout

/**
 * Transparent input bubble for the Ask Local overlay card. The system
 * keyboard binds to focused windows only, and a TYPE_APPLICATION_OVERLAY
 * window can never hold it without stealing OS-wide focus — so in-card
 * typing goes through THIS real activity window: a small translucent
 * surface with an EditText; on send/back the text lands back on the card
 * via the card channel and the bubble closes.
 */
class AskLocalInputActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        active = this
        window.setLayout(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT
        )
        val input = EditText(this).apply {
            setText(intent.getStringExtra(EXTRA_INITIAL_TEXT) ?: "")
            hint = getString(R.string.ask_local_input_hint)
            setSingleLine(true)
            inputType = android.text.InputType.TYPE_CLASS_TEXT or
                android.text.InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            imeOptions = android.view.inputmethod.EditorInfo.IME_ACTION_SEND
            setPadding(36, 28, 36, 28)
        }
        val send = android.widget.TextView(this).apply {
            text = getString(R.string.ask_local_input_send)
            setPadding(24, 28, 24, 28)
            setOnClickListener { deliverAndFinish(input.text.toString()) }
        }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(0xF2FAFAFA.toInt())
            setPadding(24, 16, 24, 16)
            addView(
                input,
                LinearLayout.LayoutParams(
                    0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f
                )
            )
            addView(send)
        }
        setContentView(row)
        window.setSoftInputMode(
            WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or
                WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN
        )
        input.requestFocus()
        input.setOnEditorActionListener { _, actionId, _ ->
            // Enter/IME-Send commits the typed text to the card.
            if (actionId == android.view.inputmethod.EditorInfo.IME_ACTION_SEND ||
                actionId == android.view.inputmethod.EditorInfo.IME_ACTION_DONE ||
                actionId == android.view.inputmethod.EditorInfo.IME_ACTION_GO
            ) {
                deliverAndFinish(input.text.toString())
                true
            } else {
                false
            }
        }
    }

    private fun deliverAndFinish(text: String) {
        AskLocalOverlayWindow.deliverCardInput(text)
        finish()
    }

    override fun onBackPressed() {
        finish()
    }

    override fun onStop() {
        super.onStop()
        // This is a transient input surface for the overlay card. If another
        // activity/app comes forward (or the card/bubble was already
        // dismissed), this transparent row must not linger over the app
        // underneath and swallow its touches.
        if (!isChangingConfigurations) finish()
    }

    override fun onDestroy() {
        if (active === this) active = null
        super.onDestroy()
    }

    companion object {
        const val EXTRA_INITIAL_TEXT = "askLocalInitialText"

        @Volatile
        private var active: AskLocalInputActivity? = null

        /** Finish whichever input row is open, from any thread. */
        fun finishActive() {
            val activity = active
            active = null
            if (activity == null) return
            val finish = Runnable {
                try {
                    activity.finish()
                } catch (_: Exception) {
                }
            }
            if (Looper.myLooper() == Looper.getMainLooper()) {
                finish.run()
            } else {
                Handler(Looper.getMainLooper()).post(finish)
            }
        }
    }
}
