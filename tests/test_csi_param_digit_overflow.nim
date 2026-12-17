## test_csi_param_digit_overflow.nim -- a CSI parameter with a very long
## digit run must saturate, not overflow.
##
## libvterm's parser and the wrapper's CSI pre-scan (`parseCsiArgs` in
## screen.nim) both accumulate parameter digits. Unbounded, a run of 19
## or more digits overflowed the wrapper's `clong` and the process died
## with OverflowDefect. In parser.c the same input was signed overflow,
## and any value of 2^31 or more set CSI_ARG_FLAG_MORE, so SGR read the
## next parameter as a sub-parameter. Both now saturate at
## CSI_ARG_MISSING - 1 (2^31 - 2), as Vim's copy of libvterm does.

import std/[strutils, unicode]
import nim_libvterm

proc fresh(): Screen =
  newScreen(2, 10)

proc describe(c: Color): string =
  ## Failure-message text that reads only the active variant's fields.
  case c.kind
  of ckDefault: "default"
  of ckIndexed: "indexed " & $c.idx
  of ckRgb: "rgb " & $c.r & "," & $c.g & "," & $c.b

const red = Color(kind: ckIndexed, idx: 1)

block long_digit_runs_do_not_crash:
  ## 26 nines overflow a 64-bit accumulator. The saturated value is an
  ## unknown SGR code, so it is ignored, and the parameter after it is
  ## still applied.
  for digits in ["9".repeat(26), "1".repeat(19), "9".repeat(200)]:
    var s = fresh()
    s.feed("\x1b[" & digits & ";31mX")
    let cell = s.cellAt(0, 0)
    doAssert cell.rune == Rune(uint32('X')), "rune=" & $cell.rune
    doAssert cell.fg == red,
      $digits.len & " digits: fg=" & describe(cell.fg)
  echo "long digit runs OK"

block value_past_2_pow_31_is_not_a_sub_parameter:
  ## 2147483652 is 2^31 + 4. Unclamped, libvterm read it as SGR 4 with
  ## the MORE flag, took the 31 that follows as the underline style, and
  ## the cell came out underlined and not red.
  var s = fresh()
  s.feed("\x1b[2147483652;31mX")
  let cell = s.cellAt(0, 0)
  doAssert cell.fg == red, "fg=" & describe(cell.fg)
  doAssert cell.underline == usNone, "underline=" & $cell.underline
  echo "2^31 + 4 is not SGR 4: OK"

block wrapper_prescan_agrees:
  ## The same value through the wrapper's own pre-scan. Unclamped, it
  ## read 2^31 + 4 as `4:` and the 4 after it as the underline style
  ## (dotted). Saturated, the 4 is a plain SGR 4: single underline.
  var s = fresh()
  s.feed("\x1b[2147483652;4mX")
  let cell = s.cellAt(0, 0)
  doAssert cell.underline == usSingle, "underline=" & $cell.underline
  echo "pre-scan agrees with libvterm OK"

block saturation_boundary:
  ## 2^31 - 2 is the largest value kept as is; one more digit saturates
  ## to it. A large count to a cursor movement shows the value stayed
  ## positive and clamps to the screen edge.
  for digits in ["2147483646", "2147483647", "21474836460"]:
    var s = fresh()
    s.feed("\x1b[" & digits & "C")
    doAssert s.cursorPosition().col == 9,
      digits & ": col=" & $s.cursorPosition().col
  echo "saturation boundary OK"
