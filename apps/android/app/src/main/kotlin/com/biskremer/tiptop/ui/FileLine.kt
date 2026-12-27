package com.biskremer.tiptop.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.isolated
import com.biskremer.tiptop.screen.SharedFiles
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState

/** One line about files: what is moving, how it ended, or what can be saved. Nothing when there is nothing to say. */
@Composable
fun FileLine(files: SharedFiles, modifier: Modifier, save: (SharedFiles.Copied) -> Unit) {
    val now = files.moving.firstOrNull()
    val ended = files.ended
    val note = files.note
    val copied = files.copied
    when {
        now != null -> Pill(modifier, hasButton = true) {
            Ring(if (now.total > 0u) now.bytes.toFloat() / now.total.toFloat() else 0f)
            Said("${if (now.isSending) "Sending" else "Saving"} ${name(now)}", Modifier.weight(1f, fill = false))
            Box(Modifier.size(48.dp).tap(CircleShape, label = "Stop") { files.stop(now.id) }, Alignment.Center) { Icon(Icon.Close, 16.dp, Theme.colors.soft) }
        }
        files.preparing > 0 -> Pill(modifier) { Busy(Modifier.size(16.dp)); Said(if (files.preparing > 1) "Getting ${files.preparing} files ready" else "Getting the file ready") }
        ended != null -> Pill(modifier) {
            when (val state = ended.state) {
                is FileState.Stopped -> Said("${name(ended)}: ${SharedFiles.explain(state.why)}", isProblem = true)
                else -> {
                    val links = ended.leftOut.toInt()
                    val without = if (links > 1) ", without $links links inside" else if (links == 1) ", without a link inside" else ""
                    Said("${name(ended)} ${if (ended.count > 1u) "are" else "is"} in Downloads${if (ended.isSending) " on ${files.computer}" else ""}$without")
                }
            }
        }
        note != null -> Pill(modifier) { Said(note, isProblem = true) }
        copied != null -> Pill(modifier.tap(CircleShape) { save(copied) }) { Said("Save ${if (copied.count > 1) "${copied.count} copied files" else "“${copied.name}”"} here", isProblem = true) }
    }
}

/** Some sentences begin with it. */
internal fun name(progress: FileProgress) = if (progress.count > 1u) "${progress.count} items" else "“${isolated(progress.name)}”"

@Composable
private fun Said(text: String, modifier: Modifier = Modifier, isProblem: Boolean = false) =
    Text(text, modifier, size = Theme.small, color = if (isProblem) Theme.colors.accent else Theme.colors.text, lines = 2)

@Composable
private fun Pill(modifier: Modifier, hasButton: Boolean = false, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) = Row(
    modifier.widthIn(max = 420.dp).lifted(CircleShape).background(Theme.colors.panel, CircleShape).heightIn(min = 48.dp).padding(start = 18.dp, end = if (hasButton) 2.dp else 18.dp),
    Arrangement.spacedBy(10.dp), Alignment.CenterVertically, content = content,
)

@Composable
private fun Ring(part: Float) {
    val (line, done) = Theme.colors.line to Theme.colors.accent
    Canvas(Modifier.size(16.dp).padding(1.dp)) {
        val stroke = Stroke(2.5.dp.toPx(), cap = StrokeCap.Round)
        drawArc(line, 0f, 360f, false, style = stroke)
        drawArc(done, -90f, 360f * part.coerceIn(0f, 1f), false, style = stroke)
    }
}
