## test_libvterm_resize_round_trip.nim -- resize() changes dimensions and
## subsequent feeds wrap correctly.

import std/[options, unicode]
import nim_libvterm

block:
  var s = newScreen(24, 80)
  doAssert s.size() == (rows: 24, cols: 80)

  s.resize(50, 200)
  doAssert s.size() == (rows: 50, cols: 200)

  # After a resize, subsequent feeds should still work and respect the
  # new column count. Write 100 'A's at row 5; they should all fit on one
  # line because cols=200.
  s.feed("\x1b[6;1H")  # CUP to row 6 col 1 (1-based -> 5,0 in 0-based)
  let n = 100
  var bulk = ""
  for _ in 0 ..< n: bulk.add 'A'
  s.feed(bulk)

  for c in 0 ..< n:
    doAssert s.cellAt(5, c).rune == Rune(uint32('A')),
      "cellAt(5, " & $c & ") missing 'A'"
  # Cell at col n (0-based) should be empty.
  doAssert s.cellAt(5, n).rune == Rune(0)

  echo "test_libvterm_resize_round_trip OK"

block overlay_follows_a_grow:
  ## After growing the screen, the extended-state overlay covers the new
  ## area too: a hyperlink and a dotted underline written in rows/columns
  ## that did not exist before the resize are still reported per cell once
  ## the link is closed.
  var s = newScreen(2, 10)
  s.resize(6, 30)
  s.feed("\x1b[5;21H") # row 4, col 20: outside the original 2x10 grid
  s.feed("\x1b]8;;https://example.com/grown\x1b\\link\x1b]8;;\x1b\\")
  s.feed("\x1b[6;21H\x1b[4:4mdots\x1b[4:0m")
  for c in 20 .. 23:
    let h = s.hyperlinkAt(4, c)
    doAssert h.isSome and h.get.uri == "https://example.com/grown",
      "hyperlink missing at (4," & $c & ")"
    doAssert s.cellAt(5, c).underline == usDotted,
      "underline at (5," & $c & ")=" & $s.cellAt(5, c).underline
  doAssert s.hyperlinkAt(4, 24).isNone
  doAssert s.cellAt(5, 24).underline == usNone

  echo "test_libvterm_resize_round_trip overlay grow OK"

block same_size_resize_keeps_overlay:
  ## Resizing to the current size changes nothing: closed hyperlinks and
  ## image placements survive it.
  var s = newScreen(4, 20)
  s.feed("\x1b]8;;https://example.com/keep\x1b\\keep\x1b]8;;\x1b\\")
  s.feed("\x1b[3;1H\x1bPq#1;2;0;0;100#1~~~~\x1b\\")
  doAssert s.imageAt(2, 0).isSome
  s.resize(4, 20)
  doAssert s.hyperlinkAt(0, 0).isSome, "hyperlink lost by a same-size resize"
  doAssert s.imageAt(2, 0).isSome, "image lost by a same-size resize"

  echo "test_libvterm_resize_round_trip same-size OK"
