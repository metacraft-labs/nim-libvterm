## test_state_mirror_pull_after_push.nim -- for every VTermProp libvterm
## fires via the screen-layer settermprop callback, the Nim wrapper
## exposes a pull-style getter.

import nim_libvterm

block:
  var s = newScreen(5, 20)

  # OSC 0 sets both icon-name and title; OSC 2 sets title only.
  s.feed("\x1b]2;Window Title\x1b\\")
  doAssert s.title() == "Window Title", "title=" & s.title()

  s.feed("\x1b]1;Icon Name\x1b\\")
  doAssert s.iconName() == "Icon Name", "iconName=" & s.iconName()

  # DECSCUSR (CSI Ps SP q) -- cursor shape.
  s.feed("\x1b[3 q")  # 3 = underline blink (one of the BLOCK_BLINK,
                       # BLOCK_STEADY, UNDERLINE_BLINK, ... values).
  # libvterm normalises shape to the 3-value enum (BLOCK / UNDERLINE / BAR).
  # Whatever it picks, it should fire the property and we should mirror it.
  # We don't assert a specific value here -- the assertion is that we can
  # READ the property pull-style.
  let _ = s.cursorShape()

  # DEC mode 25 -> cursor visibility
  s.feed("\x1b[?25l")
  doAssert not s.cursorVisible(), "cursor should be invisible"
  s.feed("\x1b[?25h")
  doAssert s.cursorVisible()

  # DEC mode 1004 -> focus reporting on/off
  s.feed("\x1b[?1004h")
  doAssert s.focusReportEnabled()

  echo "test_state_mirror_pull_after_push OK"

block initial_cursor_state:
  ## A fresh screen reports the cursor the way a reset terminal shows it:
  ## a visible block.
  var s = newScreen(5, 20)
  doAssert s.cursorVisible(), "a fresh screen's cursor should be visible"
  doAssert s.cursorShape() == csBlock,
    "a fresh screen's cursor should be a block, got " & $s.cursorShape()

  echo "test_state_mirror_pull_after_push initial cursor OK"

block decscusr_shape_and_blink:
  ## DECSCUSR (CSI Ps SP q): 1/2 block, 3/4 underline, 5/6 bar; odd values
  ## blink, even values are steady.
  var s = newScreen(5, 20)
  s.feed("\x1b[4 q")
  doAssert s.cursorShape() == csUnderline, "4 -> " & $s.cursorShape()
  doAssert not s.cursorBlink(), "4 is a steady cursor"
  s.feed("\x1b[5 q")
  doAssert s.cursorShape() == csBar, "5 -> " & $s.cursorShape()
  doAssert s.cursorBlink(), "5 is a blinking cursor"
  s.feed("\x1b[6 q")
  doAssert s.cursorShape() == csBar, "6 -> " & $s.cursorShape()
  doAssert not s.cursorBlink(), "6 is a steady cursor"
  s.feed("\x1b[3 q")
  doAssert s.cursorShape() == csUnderline, "3 -> " & $s.cursorShape()
  doAssert s.cursorBlink(), "3 is a blinking cursor"
  s.feed("\x1b[2 q")
  doAssert s.cursorShape() == csBlock, "2 -> " & $s.cursorShape()
  doAssert not s.cursorBlink(), "2 is a steady cursor"

  # DEC mode 12 toggles blinking without touching the shape.
  s.feed("\x1b[?12h")
  doAssert s.cursorBlink()
  doAssert s.cursorShape() == csBlock
  s.feed("\x1b[?12l")
  doAssert not s.cursorBlink()

  echo "test_state_mirror_pull_after_push DECSCUSR OK"

block reverse_video_and_focus_toggle_both_ways:
  var s = newScreen(5, 20)
  doAssert not s.reverseVideo()
  s.feed("\x1b[?5h") # DECSCNM: reverse video on
  doAssert s.reverseVideo()
  s.feed("\x1b[?5l")
  doAssert not s.reverseVideo()

  s.feed("\x1b[?1004h")
  doAssert s.focusReportEnabled()
  s.feed("\x1b[?1004l")
  doAssert not s.focusReportEnabled(), "CSI ?1004 l must turn focus reports off"

  echo "test_state_mirror_pull_after_push reverse/focus OK"

block one_character_title:
  var s = newScreen(5, 20)
  s.feed("\x1b]2;x\x1b\\")
  doAssert s.title() == "x", "title=" & s.title()
  s.feed("\x1b]1;y\x1b\\")
  doAssert s.iconName() == "y", "iconName=" & s.iconName()

  echo "test_state_mirror_pull_after_push one-character title OK"
