## test_image_registry.nim -- image-registry framework.
##
## Pixel decoders (Sixel, Kitty graphics, iTerm2) are deferred -- see
## the milestone status. The framework still records image-escape
## sightings via OSC 1337 so consumers compile against the API.

import std/[base64, options]
import nim_libvterm

block:
  var s = newScreen(5, 40)
  doAssert s.images().len == 0

  # iTerm2 OSC 1337 inline image (placeholder data; we only register).
  s.feed("\x1b]1337;File=name=foo.png;inline=1:AAAA\x07")
  let imgs = s.images()
  doAssert imgs.len == 1, "expected one image, got " & $imgs.len

  let data = s.imageData(imgs[0])
  doAssert data.format == ifITerm2, "format=" & $data.format
  # Pixels are not decoded yet (decoders deferred).
  doAssert data.pixels.len == 0

  echo "test_image_registry OK"

block non_image_sequences_register_nothing:
  ## Only OSC 1337 `File=`, Sixel DCS (`q`) and Kitty APC (`G`) register
  ## images; other OSC 1337 commands, other DCS and other APC strings are
  ## not images.
  var s = newScreen(5, 40)
  s.feed("\x1b]1337;SetMark\x07\x1b]1337;CurrentDir=/tmp\x07")
  s.feed("\x1bP=1s\x1b\\") # iTerm2 begin-sync DCS
  s.feed("\x1b_Xa=T,f=32,s=1,v=1,i=9;AAAAAA==\x1b\\") # APC, not Kitty `G`
  doAssert s.images().len == 0, "registered " & $s.images().len & " images"
  doAssert s.imageAt(0, 0).isNone

  echo "test_image_registry non-image sequences OK"

block unknown_ref:
  var s = newScreen(5, 40)
  let d = s.imageData(ImageRef(4242))
  doAssert d.format == ifPlaceholder, "format=" & $d.format
  doAssert d.pixels.len == 0

  echo "test_image_registry unknown ref OK"

block footprint_rounds_up_to_whole_cells:
  ## A 10x20 px image covers ceil(10/8) x ceil(20/16) = 2x2 cells.
  var s = newScreen(5, 40)
  var raw = newString(10 * 20 * 4)
  for i in 0 ..< raw.len: raw[i] = char(255)
  s.feed("\x1b_Ga=T,f=32,s=10,v=20,i=3;" & base64.encode(raw) & "\x1b\\")
  let r = s.kittyImageById(3)
  doAssert r.isSome
  let p = s.imageData(r.get).placement
  doAssert p.width == 2 and p.height == 2, "placement=" & $p
  for (row, col) in [(0, 0), (0, 1), (1, 0), (1, 1)]:
    doAssert s.imageAt(row, col) == r, "missing at " & $(row, col)
  doAssert s.imageAt(0, 2).isNone
  doAssert s.imageAt(2, 0).isNone

  echo "test_image_registry footprint OK"
