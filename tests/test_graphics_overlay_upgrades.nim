## test_graphics_overlay_upgrades.nim -- verifies the upgraded extended-state
## overlay in `nim-libvterm`:
##   * Kitty `U=1` virtual placements + `U+10EEEE` Unicode placeholder cells
##     (row/col diacritics, 256-color & 24-bit FG `image_id`, omitted-diacritic
##     continuation, chunked `m=1`..`m=0`, `a=f` dirty-rect frame updates, `a=d`).
##   * Sixel `P1;P2;P3` aspect ratio & `"Pan;Pad;Ph;Pv` raster attributes
##     (`P1=9` square pixels) + horizontal strip-chunked multi-DCS frames.
##   * `DEC ?2026` balanced synchronized output tracking.

import std/[base64, options, unicode]
import nim_libvterm

const
  PlaceholderUtf8 = "\xF4\x8E\xBB\xAE"  # U+10EEEE
  Dia0 = "\xCC\x85"                     # U+0305 (index 0)
  Dia1 = "\xCC\x8D"                     # U+030D (index 1)
  Dia2 = "\xCC\x8E"                     # U+030E (index 2)

proc makeSolidRgba(w, h: int; r, g, b: byte): string =
  result = newString(w * h * 4)
  for i in 0 ..< w * h:
    result[i * 4 + 0] = char(r)
    result[i * 4 + 1] = char(g)
    result[i * 4 + 2] = char(b)
    result[i * 4 + 3] = char(255)

block kitty_u1_placeholders_and_chunked_and_frames:
  var s = newScreen(10, 40)
  let raw = makeSolidRgba(4, 4, 200'u8, 40'u8, 80'u8)
  let b64 = base64.encode(raw)
  let half = b64.len div 2
  # Multi-chunk virtual U=1 upload with 24-bit image_id = 0x010203 = 66051
  let chunk1 = "\x1b_Ga=T,U=1,q=2,i=66051,f=32,s=4,v=4,c=3,r=2,z=-1,m=1;" &
               b64[0 ..< half] & "\x1b\\"
  let chunk2 = "\x1b_Gm=0;" & b64[half .. ^1] & "\x1b\\"
  s.feed(chunk1)
  doAssert s.images().len == 0, "m=1 chunk must not commit before m=0"
  s.feed(chunk2)

  let imgs = s.images()
  doAssert imgs.len == 1
  let refOpt = s.kittyImageById(66051'u32)
  doAssert refOpt.isSome
  let imgRef = refOpt.get
  let img = s.imageData(imgRef)
  doAssert img.format == ifKitty
  doAssert img.isVirtual
  doAssert img.kittyImageId == 66051'u32
  doAssert img.zIndex == -1
  doAssert img.placement.width == 3 and img.placement.height == 2
  doAssert img.frameCount == 1
  # Virtual upload does not stamp cursor cell (0,0) directly
  doAssert s.imageAt(0, 0).isNone

  # Place 3x2 grid of U+10EEEE placeholders at row=2, col=4 using 24-bit FG
  # (R=1, G=2, B=3 -> 0x010203 = 66051) + omitted diacritic on col 2!
  let grid =
    "\x1b[3;5H\x1b[38;2;1;2;3m" &
    PlaceholderUtf8 & Dia0 & Dia0 &
    PlaceholderUtf8 & Dia0 & Dia1 &
    PlaceholderUtf8 &
    "\x1b[39m" &
    "\x1b[4;5H\x1b[38;2;1;2;3m" &
    PlaceholderUtf8 & Dia1 & Dia0 &
    PlaceholderUtf8 & Dia1 & Dia1 &
    PlaceholderUtf8 & Dia1 & Dia2 &
    "\x1b[39m"
  s.feed(grid)

  let p00 = s.kittyPlaceholderAt(2, 4)
  doAssert p00.isSome
  doAssert p00.get.imageId == 66051'u32
  doAssert p00.get.imageRow == 0 and p00.get.imageCol == 0
  doAssert p00.get.imageRef == uint32(imgRef)
  doAssert s.imageAt(2, 4).isSome and s.imageAt(2, 4).get == imgRef

  # Omitted diacritic at (2, 6) inherits row=0, col=2!
  let p02 = s.kittyPlaceholderAt(2, 6)
  doAssert p02.isSome
  doAssert p02.get.imageRow == 0 and p02.get.imageCol == 2
  doAssert p02.get.imageId == 66051'u32

  let p12 = s.kittyPlaceholderAt(3, 6)
  doAssert p12.isSome
  doAssert p12.get.imageRow == 1 and p12.get.imageCol == 2

  # In-place animation frame dirty-rect update (`a=f`): patch (x=2, y=2, 2x2) to green
  let curBefore = s.cursorPosition()
  let patch = makeSolidRgba(2, 2, 0'u8, 255'u8, 0'u8)
  let af = "\x1b_Ga=f,q=2,i=66051,f=32,s=2,v=2,r=2,x=2,y=2,X=1;" &
           base64.encode(patch) & "\x1b\\"
  s.feed(af)
  doAssert s.cursorPosition() == curBefore, "a=f must not move cursor"
  let updated = s.imageData(imgRef)
  doAssert updated.frameCount == 2
  doAssert updated.lastFrameNum == 2
  # Unpatched pixel (0,0) stays original (200, 40, 80)
  doAssert updated.pixels[0] == 200'u8 and updated.pixels[1] == 40'u8
  # Patched pixel (2,2) is now green (0, 255, 0)
  let off22 = (2 * 4 + 2) * 4
  doAssert updated.pixels[off22 + 0] == 0'u8 and updated.pixels[off22 + 1] == 255'u8

  # Delete by ID (`a=d,d=i,i=66051`)
  s.feed("\x1b_Ga=d,d=i,i=66051,q=2\x1b\\")
  doAssert s.kittyImageById(66051'u32).isNone
  doAssert s.kittyPlaceholderAt(2, 4).isNone
  doAssert s.imageAt(2, 4).isNone

block sixel_p9_square_pixels_and_strip_chunked_dcs:
  var s = newScreen(12, 40)
  # Emit 3 horizontal strips positioned at col=2, rows 1, 2, 3 with P1=9;P2=0
  let strip1 = "\x1b[2;3H\x1bP9;0q\"1;1;8;6#0;2;100;0;0#0!8~\x1b\\"
  let strip2 = "\x1b[3;3H\x1bP9;0q\"1;1;8;6#0;2;0;100;0#0!8~\x1b\\"
  let strip3 = "\x1b[4;3H\x1bP9;0q\"1;1;8;6#0;2;0;0;100#0!8~\x1b\\"
  s.feed(strip1 & strip2 & strip3)

  let strips = s.sixelStrips()
  doAssert strips.len == 3, "expected 3 Sixel strips, got " & $strips.len
  for idx, st in strips:
    doAssert st.p1 == 9, "expected P1=9 square pixels"
    doAssert st.p2 == 0
    doAssert st.pan == 1 and st.pad == 1
    doAssert st.width == 8 and st.height == 6
    doAssert st.col == 2
    doAssert st.row == 1 + idx
  let img3 = s.imageData(ImageRef(strips[2].imageRef))
  doAssert img3.sixelP1 == 9
  doAssert img3.sixelPan == 1 and img3.sixelPad == 1
  doAssert img3.sixelStripCount == 3
  doAssert img3.pixels[2] == 255'u8  # blue

block dec_2026_balanced_tracking:
  var s = newScreen(4, 20)
  doAssert s.synchronizedOutputBalanced()
  s.feed("\x1b[?2026hhello\x1b[?2026l")
  let st1 = s.synchronizedOutputStats()
  doAssert not st1.active
  doAssert st1.beginCount == 1 and st1.endCount == 1
  doAssert st1.unmatchedEnds == 0
  doAssert st1.balanced

  # Mid-frame active -> not balanced yet
  s.feed("\x1b[?2026hmid")
  doAssert s.synchronizedOutput()
  doAssert not s.synchronizedOutputBalanced()
  s.feed("\x1b[?2026l")
  doAssert s.synchronizedOutputBalanced()
  doAssert s.synchronizedOutputStats().beginCount == 2

  # Stray unmatched end -> permanently flags unmatchedEnds > 0
  s.feed("\x1b[?2026l")
  let stBad = s.synchronizedOutputStats()
  doAssert stBad.unmatchedEnds == 1
  doAssert not stBad.balanced

echo "test_graphics_overlay_upgrades OK"

proc placeholderAt(s: Screen; row, col: int): KittyPlaceholderCell =
  let p = s.kittyPlaceholderAt(row, col)
  doAssert p.isSome, "no placeholder at (" & $row & "," & $col & ")"
  p.get

block placeholder_image_id_from_foreground:
  ## The image id is the foreground colour: 256-colour index, or 24-bit RGB
  ## in either the `;` or the `:` form; a third diacritic supplies the most
  ## significant byte; the default foreground means id 0.
  var s = newScreen(6, 20)
  s.feed("\x1b[38;5;42m")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0)
  doAssert placeholderAt(s, 0, 0).imageId == 42'u32,
    "38;5;42 -> " & $placeholderAt(s, 0, 0).imageId

  s.feed("\x1b[2;1H\x1b[38:2:1:2:3m")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0)
  doAssert placeholderAt(s, 1, 0).imageId == 0x010203'u32,
    "38:2:1:2:3 -> " & $placeholderAt(s, 1, 0).imageId

  s.feed("\x1b[3;1H\x1b[38;5;3m")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0 & Dia1)
  doAssert placeholderAt(s, 2, 0).imageId == ((1'u32 shl 24) or 3'u32),
    "MSB diacritic -> " & $placeholderAt(s, 2, 0).imageId

  s.feed("\x1b[4;1H\x1b[38;5;42m\x1b[39m")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0)
  doAssert placeholderAt(s, 3, 0).imageId == 0'u32,
    "after SGR 39 -> " & $placeholderAt(s, 3, 0).imageId

  echo "test_graphics_overlay_upgrades placeholder image id OK"

block placeholder_placement_id_from_underline_color:
  var s = newScreen(4, 20)
  s.feed("\x1b[38;5;3m\x1b[58:5:7m")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0)
  let p = placeholderAt(s, 0, 0)
  doAssert p.imageId == 3'u32
  doAssert p.placementId == 7'u32, "placementId=" & $p.placementId

  echo "test_graphics_overlay_upgrades placeholder placement id OK"

block placeholder_position_tracking:
  ## Placeholder cells land where the terminal draws them: one row-only
  ## diacritic continues the previous column, a space advances the cursor,
  ## CR returns to column 0, CR LF moves to the next row, and the last
  ## column wraps.
  var s = newScreen(4, 6)
  s.feed("\x1b[38;5;9m")
  s.feed(PlaceholderUtf8 & Dia0 & PlaceholderUtf8 & Dia0)
  doAssert placeholderAt(s, 0, 1).imageRow == 0
  doAssert placeholderAt(s, 0, 1).imageCol == 1,
    "row-only diacritic col=" & $placeholderAt(s, 0, 1).imageCol

  s.feed("\x1b[2;1H")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0 & " " & PlaceholderUtf8)
  doAssert s.kittyPlaceholderAt(1, 1).isNone
  doAssert placeholderAt(s, 1, 2).imageCol == 0, "after a space"

  s.feed("\x1b[3;3H")
  s.feed(PlaceholderUtf8 & Dia0 & Dia0 & "\r" & PlaceholderUtf8 & Dia1 & Dia1)
  doAssert placeholderAt(s, 2, 0).imageRow == 1, "after CR"
  doAssert placeholderAt(s, 2, 2).imageRow == 0
  doAssert s.kittyPlaceholderAt(2, 3).isNone

  s.feed("\x1b[1;5H")
  s.feed(PlaceholderUtf8 & Dia2 & Dia0 & "\r\n" & PlaceholderUtf8 & Dia2 & Dia1)
  doAssert placeholderAt(s, 0, 4).imageRow == 2
  doAssert placeholderAt(s, 1, 0).imageRow == 2, "after CR LF"
  doAssert placeholderAt(s, 1, 0).imageCol == 1

  # A placeholder in the last column is followed by one at the start of
  # the next row.
  var w = newScreen(3, 4)
  w.feed("\x1b[38;5;9m\x1b[1;4H")
  w.feed(PlaceholderUtf8 & Dia1 & Dia0 & PlaceholderUtf8 & Dia1 & Dia1)
  doAssert placeholderAt(w, 0, 3).imageCol == 0
  doAssert placeholderAt(w, 1, 0).imageCol == 1, "wrapped placeholder"

  echo "test_graphics_overlay_upgrades placeholder positions OK"

block placeholder_after_bare_lf_keeps_column:
  ## A bare LF moves down one row and keeps the column (libvterm's LF,
  ## newline mode being off); only CR returns to column 0. So the
  ## placeholder after it is drawn on the next row in the cursor's column,
  ## and must be recorded in that cell, not at the start of the row.
  var s = newScreen(4, 10)
  s.feed("\x1b[38;5;9m")
  s.feed("ab" & PlaceholderUtf8 & "\n" & PlaceholderUtf8)
  # Where libvterm drew the two placeholders.
  doAssert s.cellAt(0, 2).rune == Rune(0x10EEEE)
  doAssert s.cellAt(1, 3).rune == Rune(0x10EEEE)
  doAssert placeholderAt(s, 0, 2).imageId == 9'u32
  doAssert placeholderAt(s, 1, 3).imageId == 9'u32, "after a bare LF"
  doAssert s.kittyPlaceholderAt(1, 0).isNone,
    "a bare LF must not move the placeholder to column 0"

  echo "test_graphics_overlay_upgrades placeholder after a bare LF OK"
