## test_dec_2026_synchronized_output.nim -- DEC mode 2026 synchronized
## output. libvterm itself drops this CSI; we capture it via the
## state-layer fallback.

import nim_libvterm

block:
  var s = newScreen(2, 40)
  doAssert not s.synchronizedOutput()

  s.feed("\x1b[?2026h")
  doAssert s.synchronizedOutput(),
    "expected sync-output to be true after CSI ?2026 h"

  s.feed("\x1b[?2026l")
  doAssert not s.synchronizedOutput()

  echo "test_dec_2026_synchronized_output OK"

block:
  ## An end without a matching begin makes the stream unbalanced even when
  ## the begin/end counts later even out.
  var s = newScreen(2, 40)
  doAssert s.synchronizedOutputBalanced()
  s.feed("\x1b[?2026l") # stray end
  s.feed("\x1b[?2026h\x1b[?2026h\x1b[?2026l") # begin, begin, end
  let st = s.synchronizedOutputStats()
  doAssert not st.active
  doAssert st.beginCount == 2 and st.endCount == 2, $st
  doAssert st.unmatchedEnds == 1, $st
  doAssert not st.balanced, $st
  doAssert not s.synchronizedOutputBalanced()

  echo "test_dec_2026_synchronized_output unmatched end OK"
