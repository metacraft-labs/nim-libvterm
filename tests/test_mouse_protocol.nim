## test_mouse_protocol.nim -- mouse protocol selectors (1006 SGR, 1015
## URXVT, 1016 pixel-position).

import nim_libvterm

block:
  var s = newScreen(2, 40)
  doAssert s.mouseProtocol() == mpNone

  s.feed("\x1b[?1006h")
  doAssert s.mouseProtocol() == mpSgr

  s.feed("\x1b[?1016h")
  doAssert s.mouseProtocol() == mpPixel

  s.feed("\x1b[?1016l")
  doAssert s.mouseProtocol() == mpSgr  # falls back

  echo "test_mouse_protocol OK"

block:
  ## Each encoding mode selects its protocol, and resetting a mode only
  ## clears the protocol when that mode is the one in effect.
  var s = newScreen(2, 40)
  s.feed("\x1b[?1005h")
  doAssert s.mouseProtocol() == mpUtf8, $s.mouseProtocol()
  s.feed("\x1b[?1005l")
  doAssert s.mouseProtocol() == mpNone, $s.mouseProtocol()

  s.feed("\x1b[?1015h")
  doAssert s.mouseProtocol() == mpUrxvt, $s.mouseProtocol()
  s.feed("\x1b[?1006l") # not the active mode: no effect
  doAssert s.mouseProtocol() == mpUrxvt, $s.mouseProtocol()
  s.feed("\x1b[?1015l")
  doAssert s.mouseProtocol() == mpNone, $s.mouseProtocol()

  echo "test_mouse_protocol encodings OK"
