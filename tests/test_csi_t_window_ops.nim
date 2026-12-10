## test_csi_t_window_ops.nim -- CSI t window manipulation captured in
## windowOps log.

import nim_libvterm

block:
  var s = newScreen(2, 40)
  doAssert s.windowOps().len == 0

  s.feed("\x1b[8;30;100t")  # resize to 100x30
  let ops = s.windowOps()
  doAssert ops.len == 1
  doAssert ops[0].kind == woResize
  doAssert ops[0].args == @[30, 100]

  # CSI 21 t = "report icon-name title"
  s.feed("\x1b[21t")
  doAssert s.windowOps().len == 2
  doAssert s.windowOps()[1].kind == woGetTitle

  echo "test_csi_t_window_ops OK"

block:
  ## Each XTWINOPS code maps to its kind, with the remaining parameters as
  ## args; an unrecognised code is `woOther` and keeps the code as args[0].
  var s = newScreen(2, 40)
  s.feed("\x1b[1t\x1b[2t\x1b[3;10;20t\x1b[14t\x1b[18t\x1b[20t\x1b[22;0t")
  let ops = s.windowOps()
  doAssert ops.len == 7, $ops
  doAssert ops[0].kind == woRaise, $ops[0] # de-iconify
  doAssert ops[1].kind == woLower, $ops[1] # iconify
  doAssert ops[2].kind == woMove and ops[2].args == @[10, 20], $ops[2]
  doAssert ops[3].kind == woGetSize, $ops[3] # size in pixels
  doAssert ops[4].kind == woGetSize, $ops[4] # size in characters
  doAssert ops[5].kind == woGetIcon, $ops[5]
  doAssert ops[6].kind == woOther and ops[6].args == @[22, 0], $ops[6]

  echo "test_csi_t_window_ops kinds OK"
