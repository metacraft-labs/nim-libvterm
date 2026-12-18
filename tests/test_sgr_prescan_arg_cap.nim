## test_sgr_prescan_arg_cap.nim -- the CSI pre-scan must share libvterm's
## CSI_ARGS_MAX (16) parameter cap.
##
## vendored parser.c stores at most 16 CSI parameters. A ':' sub-parameter
## occupies a slot the same way a ';' parameter does, and a separator that
## would open a 17th slot does not set CSI_ARG_FLAG_MORE on the last stored
## parameter. `parseCsiArgs` used to collect every parameter, so the
## extended-SGR walker applied underline style (`4:N`) and underline colour
## (`58:...`) from slots libvterm had ignored. The cell then merged the two
## readings: dotted or coloured from the wrapper, plain from libvterm.
## Foreground (`38:...`) is libvterm's own and was already ignored past the
## cap.
##
## Each block feeds a real byte sequence to a fresh small screen, writes
## `X`, and reads the first cell.

import std/[strutils, unicode]
import nim_libvterm

const rows = 2
const cols = 4

proc fresh(): Screen =
  newScreen(rows, cols)

proc describe(c: Color): string =
  ## Failure-message text that reads only the active variant's fields.
  case c.kind
  of ckDefault: "default"
  of ckIndexed: "indexed " & $c.idx
  of ckRgb: "rgb " & $c.r & "," & $c.g & "," & $c.b

proc cellX(s: Screen): Cell =
  result = s.cellAt(0, 0)
  doAssert result.rune == Rune(uint32('X')), "rune=" & $result.rune

block dotted_past_the_cap_is_ignored:
  ## ESC [ 1; x16 4:4 m. The dotted style is parameters 17 and 18.
  var s = fresh()
  s.feed("\x1b[" & "1;".repeat(16) & "4:4mX")
  let c = cellX(s)
  doAssert caBold in c.attrs, "attrs=" & $c.attrs
  doAssert c.underline == usNone, "underline=" & $c.underline
  doAssert c.extUnderline == usNone, "extUnderline=" & $c.extUnderline
  echo "dotted past the cap ignored OK"

block underline_colour_past_the_cap_is_ignored:
  ## ESC [ 4; 1; x15 58:5:196 m. The leading 4 is inside the cap, so the
  ## cell is singly underlined. 58:5:196 is parameters 17-19.
  var s = fresh()
  s.feed("\x1b[4;" & "1;".repeat(15) & "58:5:196mX")
  let c = cellX(s)
  doAssert c.underline == usSingle, "underline=" & $c.underline
  doAssert caBold in c.attrs, "attrs=" & $c.attrs
  doAssert c.underlineColor == colDefault,
    "underlineColor=" & describe(c.underlineColor)
  echo "underline colour past the cap ignored OK"

block foreground_past_the_cap_stays_ignored:
  ## ESC [ 1; x16 38:5:2 m. Foreground belongs to libvterm, which already
  ## drops parameter 17. The pre-scan must not paint a colour libvterm
  ## dropped.
  var s = fresh()
  s.feed("\x1b[" & "1;".repeat(16) & "38:5:2mX")
  let c = cellX(s)
  doAssert caBold in c.attrs, "attrs=" & $c.attrs
  doAssert c.fg == colDefault, "fg=" & describe(c.fg)
  echo "foreground past the cap ignored OK"

block style_on_the_last_slot_keeps_no_sub_parameter:
  ## ESC [ 1; x15 4:4 m. The 4 occupies slot 16. The style sub-parameter
  ## is slot 17, and the ':' that would open it must not mark the 4 as
  ## MORE. libvterm therefore applies a plain single underline.
  var s = fresh()
  s.feed("\x1b[" & "1;".repeat(15) & "4:4mX")
  let c = cellX(s)
  doAssert c.underline == usSingle, "underline=" & $c.underline
  doAssert c.extUnderline == usNone, "extUnderline=" & $c.extUnderline
  echo "style sub-parameter past the last slot ignored OK"

block style_filling_the_cap_is_applied:
  ## ESC [ 1; x14 4:4 m. Slots 15 and 16 are the 4 and its sub-parameter,
  ## both inside the cap, so the cell is dotted.
  var s = fresh()
  s.feed("\x1b[" & "1;".repeat(14) & "4:4mX")
  let c = cellX(s)
  doAssert c.underline == usDotted, "underline=" & $c.underline
  doAssert c.extUnderline == usDotted, "extUnderline=" & $c.extUnderline
  echo "style filling the cap applied OK"

block colour_sub_parameters_past_the_cap_are_ignored:
  ## ESC [ 1; x14 58:5:196 m. 58 and 5 fill slots 15 and 16; the index
  ## 196 is slot 17 and must not colour the underline.
  var s = fresh()
  s.feed("\x1b[" & "1;".repeat(14) & "58:5:196mX")
  let c = cellX(s)
  doAssert c.underlineColor == colDefault,
    "underlineColor=" & describe(c.underlineColor)
  echo "colour sub-parameter past the cap ignored OK"

block colour_filling_the_cap_is_applied:
  ## ESC [ 1; x13 58:5:196 m. 58, 5 and 196 are slots 14-16.
  var s = fresh()
  s.feed("\x1b[" & "1;".repeat(13) & "58:5:196mX")
  let c = cellX(s)
  doAssert c.underlineColor == Color(kind: ckIndexed, idx: 196),
    "underlineColor=" & describe(c.underlineColor)
  echo "colour filling the cap applied OK"

block colon_that_does_not_fit_does_not_set_more:
  ## A previous 58:5:196 colours the underline. The next SGR puts 58 in
  ## slot 16 and 5:1 past the cap. parser.c stores that 58 with the MORE
  ## flag clear, which the walker treats as a bare 58 and resets. Leaving
  ## MORE set would keep the old colour or apply index 1.
  var s = fresh()
  s.feed("\x1b[58:5:196mA\x1b[" & "1;".repeat(15) & "58:5:1mX")
  let a = s.cellAt(0, 0)
  let x = s.cellAt(0, 1)
  doAssert a.rune == Rune(uint32('A')), "rune=" & $a.rune
  doAssert x.rune == Rune(uint32('X')), "rune=" & $x.rune
  doAssert a.underlineColor == Color(kind: ckIndexed, idx: 196),
    "A underlineColor=" & describe(a.underlineColor)
  doAssert x.underlineColor == colDefault,
    "X underlineColor=" & describe(x.underlineColor)
  echo "overflowing colon leaves MORE clear OK"

block dotted_inside_the_cap:
  var s = fresh()
  s.feed("\x1b[4:4mX")
  let c = cellX(s)
  doAssert c.underline == usDotted, "underline=" & $c.underline
  doAssert c.extUnderline == usDotted, "extUnderline=" & $c.extUnderline
  echo "control 4:4 dotted OK"

block underline_colour_inside_the_cap:
  var s = fresh()
  s.feed("\x1b[4;58:5:196mX")
  let c = cellX(s)
  doAssert c.underline == usSingle, "underline=" & $c.underline
  doAssert c.underlineColor == Color(kind: ckIndexed, idx: 196),
    "underlineColor=" & describe(c.underlineColor)
  echo "control 4;58:5:196 colour OK"
