## test_csi_more_than_16_params.nim -- a CSI sequence with more than
## CSI_ARGS_MAX (16) parameters must not walk off the parser's array.
##
## libvterm keeps at most 16 parameters. The CSI_ARGS state used to
## advance its index on every ';' and ':' without comparing that index
## to the limit, so parameter 17 wrote past `args[]` and the process
## died with SIGSEGV (exit 139). Terminals keep the first 16 parameters,
## ignore the rest, and still dispatch the sequence. A colon
## sub-parameter occupies a slot the same way a semicolon parameter does.

import std/unicode
import nim_libvterm

const rows = 2
const cols = 10

proc sgr(params: openArray[int]; sep: char): string =
  result = "\x1b["
  for i, p in params:
    if i > 0:
      result.add(sep)
    result.add($p)
  result.add('m')

proc fresh(): Screen =
  newScreen(rows, cols)

proc describe(c: Color): string =
  ## Failure-message text for a colour. Reading `idx`, `r`, `g` or `b`
  ## on the wrong variant raises FieldDefect, which would hide the real
  ## assertion, so this reads only the fields of the active branch.
  case c.kind
  of ckDefault: "default"
  of ckIndexed: "indexed " & $c.idx
  of ckRgb: "rgb " & $c.r & "," & $c.g & "," & $c.b

proc assertText(s: Screen; text: string; where: string) =
  for i, ch in text:
    let got = s.cellAt(0, i).rune
    doAssert got == Rune(uint32(ch)),
      where & " col " & $i & " rune=" & $got

block observed_seventeen:
  ## The reported sequence. Seventeen parameters: underline, white
  ## foreground, grey background, bold, and one bold past the cap.
  const semicolons = "\x1b[4;38;2;255;255;255;48;2;60;60;60;1;1;1;1;1;1m"
  const colons = "\x1b[4:38:2:255:255:255:48:2:60:60:60:1:1:1:1:1:1m"
  var s = fresh()
  s.feed(semicolons & "Hi")
  assertText(s, "Hi", "17 semicolon")
  let cell = s.cellAt(0, 0)
  doAssert cell.underline == usSingle, "underline=" & $cell.underline
  doAssert caBold in cell.attrs, "attrs=" & $cell.attrs
  doAssert cell.fg == Color(kind: ckRgb, r: 255, g: 255, b: 255),
    "fg=" & describe(cell.fg)
  doAssert cell.bg == Color(kind: ckRgb, r: 60, g: 60, b: 60),
    "bg=" & describe(cell.bg)

  var colonScreen = fresh()
  colonScreen.feed(colons & "Hi")
  assertText(colonScreen, "Hi", "17 colon")
  doAssert colonScreen.cellAt(0, 0).underline == usSingle,
    "colon underline=" & $colonScreen.cellAt(0, 0).underline
  echo "observed 17-param SGR OK"

block sixteen_still_dispatches:
  ## The 16th parameter is inside the cap and is applied. Dropping it
  ## would be an off-by-one in the other direction.
  var params = newSeq[int](16)
  for i in 0 ..< 15:
    params[i] = 1
  params[15] = 31
  var s = fresh()
  s.feed(sgr(params, ';') & "A")
  let cell = s.cellAt(0, 0)
  doAssert cell.rune == Rune(uint32('A'))
  doAssert caBold in cell.attrs, "16 attrs=" & $cell.attrs
  doAssert cell.fg.kind == ckIndexed and cell.fg.idx == 1,
    "16 fg=" & describe(cell.fg)
  echo "16-param boundary OK"

block seventeenth_is_ignored:
  ## Fifteen bolds, then SGR 31, then SGR 0. Applying the 17th would
  ## reset the pen. Folding its digits into the 16th slot would replace
  ## 31 with 310 and the cell would not be red.
  var params = newSeq[int](17)
  for i in 0 ..< 15:
    params[i] = 1
  params[15] = 31
  params[16] = 0
  var s = fresh()
  s.feed(sgr(params, ';') & "Z")
  let cell = s.cellAt(0, 0)
  doAssert cell.rune == Rune(uint32('Z'))
  doAssert caBold in cell.attrs, "17 attrs=" & $cell.attrs
  doAssert cell.fg.kind == ckIndexed and cell.fg.idx == 1,
    "17 fg=" & describe(cell.fg)
  echo "17th parameter ignored OK"

block lengths_semicolon_and_colon:
  ## 17, 20 and 64 parameters, both separators. The screen still draws
  ## the text that follows. On ';', the prefix inside the cap stays:
  ## bold plus red, and the trailing resets are not applied.
  for n in [17, 20, 64]:
    var params = newSeq[int](n)
    for i in 0 ..< 15:
      params[i] = 1
    params[15] = 31
    for i in 16 ..< n:
      params[i] = 0
    for sep in [';', ':']:
      var s = fresh()
      let where = "n=" & $n & " sep=" & $sep
      s.feed(sgr(params, sep) & "OK")
      assertText(s, "OK", where)
      if sep == ';':
        let cell = s.cellAt(0, 0)
        doAssert caBold in cell.attrs, where & " attrs=" & $cell.attrs
        doAssert cell.fg.kind == ckIndexed and cell.fg.idx == 1,
          where & " fg=" & describe(cell.fg)
  echo "17/20/64 semicolon and colon forms OK"

block split_before_the_overflow_separator:
  ## The cap has to survive a feed() boundary. The first write ends on
  ## the 16th parameter; the second begins with the ';' of the 17th.
  var s = fresh()
  s.feed("\x1b[4;38;2;255;255;255;48;2;60;60;60;1;1;1;1;1")
  s.feed(";1mHi")
  assertText(s, "Hi", "split")
  let cell = s.cellAt(0, 0)
  doAssert cell.underline == usSingle, "split underline=" & $cell.underline
  doAssert caBold in cell.attrs, "split attrs=" & $cell.attrs
  doAssert cell.fg == Color(kind: ckRgb, r: 255, g: 255, b: 255),
    "split fg=" & describe(cell.fg)
  doAssert cell.bg == Color(kind: ckRgb, r: 60, g: 60, b: 60),
    "split bg=" & describe(cell.bg)
  echo "split feed OK"
