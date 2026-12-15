package com.devndin.muslimads

import android.content.Context
import android.util.AttributeSet
import android.widget.FrameLayout
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.ComposeView

/**
 * [MuslimAd] for View-based layouts. In XML: `app:muslimAdSlot="accueil"` and `app:muslimAdFormat="320x50"`
 * (optional `app:muslimAdPreload="true"`), with `layout_width="match_parent"` and `layout_height="wrap_content"`.
 * Needs a `ComponentActivity` (`AppCompatActivity` is one) for its lifecycle.
 */
public class MuslimAdView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : FrameLayout(context, attrs, defStyleAttr) {
    public var slot: String by mutableStateOf("")
    public var format: String by mutableStateOf("")
    public var preload: Boolean by mutableStateOf(false)

    init {
        context.obtainStyledAttributes(attrs, R.styleable.MuslimAdView, defStyleAttr, 0).apply {
            try {
                slot = getString(R.styleable.MuslimAdView_muslimAdSlot).orEmpty()
                format = getString(R.styleable.MuslimAdView_muslimAdFormat).orEmpty()
                preload = getBoolean(R.styleable.MuslimAdView_muslimAdPreload, false)
            } finally {
                recycle()
            }
        }
        addView(ComposeView(context).apply {
            setContent { if (slot.isNotEmpty() && format.isNotEmpty()) MuslimAd(slot, format, preload = preload) }
        })
    }
}
