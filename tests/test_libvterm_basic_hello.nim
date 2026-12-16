## test_libvterm_basic_hello.nim -- trivial round-trip into the real libvterm.
##
## Spec ref (codetracer-specs `Front-Ends/IsoNim/isonim-tui.milestones.org`,
## section "L2: nim-libvterm", real-stack tests):
##   feed("hello\\n") -> contents() row 0 starts with "hello".

import std/unicode
import nim_libvterm
import ./test_helpers

block:
  var s = newScreen(24, 80)
  s.feed("hello\n")
  let row0 = rowAsString(s, 0)
  doAssert row0 == "hello", "row0='" & row0 & "'"
  doAssert s.cellAt(0, 0).rune == Rune(uint32('h')), "cell[0,0]"
  doAssert s.cellAt(0, 4).rune == Rune(uint32('o')), "cell[0,4]"
  doAssert s.containsText("hello")
  echo "test_libvterm_basic_hello OK"

block region_and_contents_cover_the_edges:
  ## `contents()` spans every column, including the last one, and
  ## `region` returns exactly the requested rectangle.
  var s = newScreen(3, 10)
  s.feed("abcdefghij") # fills row 0 to the last column
  s.feed("\x1b[2;1HKLMNOPQRST")
  doAssert s.containsText("abcdefghij"), "contents=" & s.contents()
  doAssert s.containsText("KLMNOPQRST"), "contents=" & s.contents()
  doAssert s.region(0, 0, 10, 1) == "abcdefghij"
  doAssert s.region(0, 9, 1, 1) == "j"
  doAssert s.region(1, 0, 1, 1) == "K"
  doAssert s.region(0, 2, 3, 2) == "cde\nMNO", "region=" & s.region(0, 2, 3, 2)
  # Out-of-range or empty rectangles are clamped, not errors.
  doAssert s.region(0, 8, 5, 1) == "ij"
  doAssert s.region(0, 0, 0, 1) == ""

  # The empty needle is contained in every screen, even an empty one.
  doAssert s.containsText("")
  var empty = newScreen(2, 2)
  doAssert empty.containsText("")
  doAssert not empty.containsText("a")

  echo "test_libvterm_basic_hello region OK"
