package com.pocketagentdesk.teleply

import android.graphics.Bitmap
import android.provider.Settings
import android.view.View
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h892dp-xxhdpi", application = android.app.Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GoldBarTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var view: View
    private val pull = GoldPull()
    private val scroll = ScrollState(0)
    private var names by mutableStateOf(List(6) { "档位 $it" })
    private var index by mutableIntStateOf(3)
    private var enabled by mutableStateOf(true)
    private val chosen = mutableListOf<Int>()
    private val reported = mutableListOf<Int?>()
    private val rail get() = compose.onNodeWithTag("rail")
    private val scale get() = compose.density.density

    private fun show() {
        compose.setContent {
            view = LocalView.current
            TeleplyTheme("light") {
                Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(20.dp)) {
                    Box(Modifier.homeSwipeRight(drag = { fail("The drawer moved") }) { fail("The drawer opened") }) {
                        ChampagneRail(names, index, "强度", enabled, 5, false, names.size == 7,
                            Modifier.testTag("rail"), pull, { reported.add(it) }) {
                            chosen.add(it)
                            index = it
                        }
                    }
                    Spacer(Modifier.height(1500.dp))
                }
            }
        }
        compose.waitForIdle()
    }

    private fun centerAt(expected: Float) {
        val knob = compose.onNodeWithTag("gold-knob", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val bounds = rail.fetchSemanticsNode().boundsInRoot
        assertEquals(372f, bounds.width / scale, .1f)
        assertEquals(expected, (knob.center.x - bounds.left) / scale, 1f)
    }

    @Test fun startsAtSelectedStop() {
        show()
        centerAt(18 + 3f / 5 * (372 - 36))
    }

    private fun drag() {
        rail.performTouchInput {
            down(Offset(219.6f * scale, centerY))
            moveBy(Offset(14 * scale, 0f))
            moveBy(Offset(67.2f * scale, 0f))
        }
        compose.runOnIdle {
            assertTrue(chosen.isEmpty())
            assertTrue(pull.held)
            assertEquals(4, reported.last())
            assertEquals(.8f + 14f / 336, pull.value, .001f)
        }
    }

    @Test fun followsFingerAndCommitsOnce() {
        show()
        drag()
        rail.performTouchInput { moveBy(Offset(3 * scale, 0f)) }
        compose.runOnIdle {
            assertEquals(.8f + 17f / 336, pull.value, .001f)
            assertEquals(1, reported.count { it == 4 })
        }
        rail.performTouchInput { up() }
        compose.runOnIdle {
            assertEquals(listOf(4), chosen)
            assertNull(reported.last())
            assertFalse(pull.held)
            assertEquals(.8f, pull.value, .001f)
        }
        centerAt(286.8f)
    }

    @Test fun goalArrivesWhileDragging() {
        show()
        drag()
        compose.runOnIdle { names = names + "一直做" }
        compose.runOnIdle {
            assertTrue(pull.held)
            assertEquals(5, reported.last())
        }
        rail.performTouchInput { moveTo(Offset(width - 5f, centerY)); up() }
        compose.runOnIdle { assertEquals(listOf(6), chosen) }
    }

    @Test fun pressingOutsideKnobPreviewsBeforeMotion() {
        show()
        rail.performTouchInput { down(Offset(102f * scale, centerY)) }
        compose.runOnIdle {
            assertEquals(.25f, pull.value, .001f)
            assertEquals(1, reported.last())
            assertTrue(chosen.isEmpty())
        }
        rail.performTouchInput { up() }
        compose.runOnIdle {
            assertEquals(listOf(1), chosen)
            assertEquals(.2f, pull.value, .001f)
        }
    }

    @Test fun disablingCancels() {
        show()
        drag()
        compose.runOnIdle { enabled = false }
        compose.runOnIdle {
            assertFalse(pull.held)
            assertNull(reported.last())
            assertTrue(chosen.isEmpty())
        }
        rail.performTouchInput { up() }
    }

    @Test fun preservesGrabAndCancelsOnSecondFinger() {
        show()
        rail.performTouchInput {
            down(Offset(234.6f * scale, centerY))
            moveBy(Offset(42f * scale, 0f))
        }
        compose.runOnIdle { assertEquals(.725f, pull.value, .001f) }
        rail.performTouchInput {
            down(1, center)
            up(1)
            up(0)
        }
        compose.runOnIdle {
            assertFalse(pull.held)
            assertEquals(.6f, pull.value, .001f)
            assertTrue(chosen.isEmpty())
        }
    }

    @Test fun tapLeftAndSetProgress() {
        show()
        rail.performTouchInput { click(Offset(2f, centerY)) }
        compose.runOnIdle { assertEquals(listOf(0), chosen) }
        rail.performSemanticsAction(SemanticsActions.SetProgress) { it(2f) }
        compose.runOnIdle { assertEquals(listOf(0, 2), chosen) }
    }

    @Test fun verticalGoesToScroll() {
        show()
        rail.performTouchInput { swipe(center, center - Offset(0f, 100 * scale), 300) }
        compose.runOnIdle {
            assertTrue(chosen.isEmpty())
            assertFalse(pull.held)
            assertTrue(scroll.value > 0)
        }
    }

    // Same native drawing as SampleStage.shot, with only the controls under test mounted.
    private fun picture() = compose.runOnIdle {
        val root = view.rootView
        Bitmap.createBitmap(root.width, root.height, Bitmap.Config.ARGB_8888).also { root.draw(android.graphics.Canvas(it)) }
    }

    @Test fun unknownIsBareTrack() {
        index = -1
        show()
        rail.assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "默认"))
        val center = rail.fetchSemanticsNode().boundsInWindow.center
        assertEquals(HomeInk.Light.track.toArgb(), picture().getPixel(center.x.toInt(), center.y.toInt()))
    }

    @Test fun reducedMotionJumpsAndShowsStillDust() {
        val resolver = RuntimeEnvironment.getApplication().contentResolver
        val key = Settings.Global.ANIMATOR_DURATION_SCALE
        val before = Settings.Global.getString(resolver, key)
        try {
            Settings.Global.putFloat(resolver, key, 0f)
            show()
            compose.mainClock.autoAdvance = false
            compose.runOnIdle {
                index = 4
                androidx.compose.runtime.snapshots.Snapshot.sendApplyNotifications()
            }
            compose.mainClock.advanceTimeByFrame()
            compose.runOnIdle { assertEquals(.8f, pull.value, 0f) }
            centerAt(286.8f)
            val frame = GoldBarDust.still(GoldLook(.8f.toDouble(), 6, 5, false, false), 372.0)
            val bounds = rail.fetchSemanticsNode().boundsInWindow
            val bitmap = picture()
            val bright = (0 until frame.dots).filter { frame.x[it] in 45f..260f && frame.radius[it] > .8f && frame.alpha[it] > .5f }
            assertTrue(bright.isNotEmpty())
            for (i in bright) {
                val x = bounds.left + (frame.x[i] - 20) * scale
                val y = bounds.top + (frame.y[i] - 16) * scale
                assertTrue(android.graphics.Color.blue(bitmap.getPixel(x.toInt(), y.toInt())) > 140)
            }
        } finally {
            compose.mainClock.autoAdvance = true
            Settings.Global.putString(resolver, key, before)
        }
    }

    @Test fun lightBars() = shot("light", false)
    @Test fun darkBars() = shot("dark", false)
    @Test fun lightHaze() = shot("light", true)
    @Test fun darkHaze() = shot("dark", true)

    private fun shot(theme: String, haze: Boolean) {
        compose.setContent {
            view = LocalView.current
            TeleplyTheme(theme) {
                CompositionLocalProvider(LocalGoldSteps provides 180) {
                    val ink = LocalTeleply.current.ink
                    Box(Modifier.fillMaxSize().background(ink.paper), contentAlignment = Alignment.Center) {
                        if (haze) {
                            val area = remember { GoldPlace(412.0, listOf(GoldBox(24.0, 187.0, 159.0, 211.0)), 12.0) }
                            Box(Modifier.fillMaxWidth().height(335.dp)) {
                                GoldGlow(pull, Modifier.align(Alignment.BottomCenter))
                                GoldHaze(pull, { area })
                                Text("示例模型   最高", Modifier.offset(24.dp, 187.dp), color = ink.text, fontSize = 17.sp)
                                ChampagneRail(names, 5, "强度", true, 5, false, false,
                                    Modifier.padding(horizontal = 18.dp).offset(y = 221.dp), pull) {}
                                Text("想做什么？", Modifier.offset(36.dp, 295.dp), color = ink.dim, fontSize = 17.sp)
                            }
                        } else {
                            Column(Modifier.width(372.dp), verticalArrangement = Arrangement.spacedBy(38.dp)) {
                                for (stop in 0..5) ChampagneRail(names, stop, "强度", true, 5, false, false) {}
                                val more = names + "一直做"
                                ChampagneRail(more, 6, "强度", true, 5, false, true) {}
                                ChampagneRail(more, 5, "强度", true, 5, true, true) {}
                                ChampagneRail(names, -1, "强度", true, 5, false, false) {}
                            }
                        }
                    }
                }
            }
        }
        val image = picture()
        val kind = if (haze) "haze" else "bar"
        File("build/ui-evidence/lane-$kind-$theme.png").apply { parentFile?.mkdirs() }.outputStream().use {
            image.compress(Bitmap.CompressFormat.PNG, 100, it)
        }
        image.recycle()
    }
}
