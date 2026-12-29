package com.pocketagentdesk.teleply

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner

internal class GoldSpeakAnchor {
    var bounds = Rect.Zero
    var root = Rect.Zero
    var request: MenuRequest? = null
    var held: GoldSpeakSession? = null
}

/**
 * Apply after clickable on the conversation surface. [menu]: what a finger that lifts without a word gets, asked for when the
 * hold begins, with the row's place in root coordinates; it may say null, there is nothing to offer. Without [menu] a silent
 * hold opens the conversation to type, as before. [opened]: the words went there.
 */
internal fun Modifier.goldSpeak(item: DeskItem, vm: ReaderViewModel, menu: ((Rect) -> MenuRequest?)? = null,
                                opened: () -> Unit = {}): Modifier = composed {
    val menus = LocalMenuHost.current
    val offer by rememberUpdatedState(menu)
    val onOpen by rememberUpdatedState(opened)
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val haptic = LocalHapticFeedback.current
    val keyboard = LocalSoftwareKeyboardController.current
    val ime = WindowInsets.ime
    val density = LocalDensity.current
    val latest by rememberUpdatedState(item)
    val anchor = remember(vm, item.key) { GoldSpeakAnchor() }
    val manager = vm.goldSpeak
    fun target() = latest.speakTarget(vm.state.value, vm.desk.state.value.record(latest.key))
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        vm.notice(if (granted) "好了，按住就能说" else "没有麦克风权限，可在系统设置里打开，或继续打字")
    }
    DisposableEffect(owner, anchor) {
        fun stop() { anchor.request = null; anchor.held?.cancel(); anchor.held = null }
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_PAUSE) stop() }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer); stop() }
    }
    manager.session?.let { session ->
        if (session.host === anchor) {
            GoldSpeakOverlay(session, if (session.released) Rect.Zero else anchor.bounds)
            DisposableEffect(session, anchor) {
                onDispose { if (session.host === anchor) session.host = null }
            }
        } else if (session.host == null && session.released) {
            // The original lazy row left the screen. Keep retry/cancel reachable on a single host.
            SideEffect { if (session.host == null) session.host = anchor }
        }
    }

    onGloballyPositioned { anchor.bounds = it.boundsInWindow(); anchor.root = it.boundsInRoot() }
        .semantics {
            val speak = CustomAccessibilityAction("说一句") {
                val where = target() ?: return@CustomAccessibilityAction false
                if (manager.session != null) return@CustomAccessibilityAction false
                manager.review(where)
                true
            }
            customActions = if (menu == null) listOf(speak) else listOf(speak,
                CustomAccessibilityAction(homeText("更多操作", "More actions")) {
                    val request = offer?.invoke(anchor.root) ?: return@CustomAccessibilityAction false
                    menus?.show(request) ?: return@CustomAccessibilityAction false
                    true
                })
        }
        .goldSpeakGesture(anchor, {
            val makeMenu = offer
            if (makeMenu != null) {
                if (manager.session != null || !owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                    return@goldSpeakGesture false
                }
                val request = makeMenu(anchor.root)
                if (ime.getBottom(density) > 0) keyboard?.hide()
                else target()?.let { where ->
                    if (!vm.state.value.fixture &&
                        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                        val prefs = context.getSharedPreferences(FoldPrefs, Context.MODE_PRIVATE)
                        if (!prefs.getBoolean("gold.mic.asked", false)) {
                            prefs.edit().putBoolean("gold.mic.asked", true).apply()
                            permission.launch(Manifest.permission.RECORD_AUDIO)
                            return@goldSpeakGesture true
                        }
                    } else {
                        anchor.held = manager.start(context, where, anchor, request != null, onOpen)
                    }
                }
                anchor.request = request
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                return@goldSpeakGesture true
            }

            val where = target() ?: return@goldSpeakGesture false
            if (manager.session != null || !owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                return@goldSpeakGesture false
            }
            when {
                ime.getBottom(density) > 0 -> keyboard?.hide()
                !vm.state.value.fixture &&
                    ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED ->
                    permission.launch(Manifest.permission.RECORD_AUDIO)
                else -> {
                    anchor.held = manager.start(context, where, anchor) ?: return@goldSpeakGesture false
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                }
            }
            true
        }, { armed ->
            anchor.held?.voice?.let {
                if (it.cancelArmed != armed) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                it.cancelArmed = armed
            }
        }, { keep ->
            val held = anchor.held
            anchor.held = null
            val request = anchor.request
            anchor.request = null
            when {
                !keep -> held?.cancel()
                held != null && held.offers == null -> held.release()
                held != null && manager.session !== held -> Unit
                held != null && !held.silent -> held.release()
                else -> {
                    held?.cancel()
                    if (request != null) menus?.show(request)
                }
            }
        })
}

internal fun Modifier.goldSpeakGesture(
    key: Any, begin: () -> Boolean, arm: (Boolean) -> Unit, end: (Boolean) -> Unit,
) = pointerInput(key) {
    awaitEachGesture {
        // On Main a nested button has already claimed down. Until the timeout we consume nothing.
        val down = awaitFirstDown()
        val slop = minOf(viewConfiguration.touchSlop, 10.dp.toPx())
        val interrupted = withTimeoutOrNull(330L) {
            while (true) {
                val changes = awaitPointerEvent().changes
                val change = changes.singleOrNull() ?: break
                if (change.id != down.id || !change.pressed || change.isConsumed ||
                    (change.position - down.position).getDistance() >= slop) break
                if (awaitPointerEvent(PointerEventPass.Final).changes.any { it.isConsumed }) break
            }
            true
        }
        if (interrupted == true || !begin()) return@awaitEachGesture
        var keep = false
        try {
            while (true) {
                val changes = awaitPointerEvent(PointerEventPass.Initial).changes
                val change = changes.singleOrNull()
                val cancelled = change == null || change.id != down.id || change.isConsumed
                changes.forEach { it.consume() }
                if (cancelled) break
                val armed = down.position.y - change.position.y >= 70.dp.toPx()
                arm(armed)
                if (!change.pressed) { keep = !armed; break }
            }
        } finally { end(keep) }
    }
}
