## test_modify_other_keys.nim -- xterm modify-other-keys CSI > 4 ; N m.

import nim_libvterm

block:
  var s = newScreen(2, 40)
  doAssert s.modifyOtherKeys() == 0
  s.feed("\x1b[>4;2m")
  doAssert s.modifyOtherKeys() == 2
  s.feed("\x1b[>4;0m")
  doAssert s.modifyOtherKeys() == 0
  echo "test_modify_other_keys OK"

block:
  ## Only resource 4 (modifyOtherKeys) is tracked; XTMODKEYS for the other
  ## resources (1 = cursor keys, 2 = function keys) leaves it alone.
  var s = newScreen(2, 40)
  s.feed("\x1b[>4;1m")
  doAssert s.modifyOtherKeys() == 1
  s.feed("\x1b[>1;2m\x1b[>2;3m")
  doAssert s.modifyOtherKeys() == 1, "got " & $s.modifyOtherKeys()
  echo "test_modify_other_keys other resources OK"

block:
  ## XTMODKEYS with the value omitted resets the resource to its initial
  ## value (xterm ctlseqs: "If the second parameter is omitted, the
  ## resource is reset to its initial value."). modifyOtherKeys starts at
  ## 0, so `CSI > 4 m` -- and `CSI > 4 ; m`, whose value is empty -- turn
  ## it back to 0. The same form for another resource (`CSI > 1 m`) resets
  ## that resource and leaves modifyOtherKeys alone.
  var s = newScreen(2, 40)
  s.feed("\x1b[>4;2m")
  doAssert s.modifyOtherKeys() == 2
  s.feed("\x1b[>4m")
  doAssert s.modifyOtherKeys() == 0, "got " & $s.modifyOtherKeys()
  s.feed("\x1b[>4;1m")
  s.feed("\x1b[>1m")
  doAssert s.modifyOtherKeys() == 1, "got " & $s.modifyOtherKeys()
  s.feed("\x1b[>4;m")
  doAssert s.modifyOtherKeys() == 0, "got " & $s.modifyOtherKeys()
  echo "test_modify_other_keys omitted value resets OK"
