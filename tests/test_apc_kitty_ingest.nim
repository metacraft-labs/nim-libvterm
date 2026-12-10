## test_apc_kitty_ingest.nim -- end-to-end APC (Kitty graphics) ingestion
## test.
##
## Drives a complete Kitty graphics APC sequence (`\x1b_G<header>;<base64>
## \x1b\\`) through the public `Screen.feed()` API. Asserts the screen
## registers exactly one image whose decoded RGBA pixels match the
## expected buffer -- proving the parser->state-fallback->Nim
## handler->decoder pipeline is wired end-to-end for Kitty `f=32`.

import std/[base64, options]
import nim_libvterm

const W = 4
const H = 4

proc buildRgba(): seq[byte] =
  ## Same checkerboard fixture used by `test_decode_kitty_rgba.nim`.
  result = newSeq[byte](W * H * 4)
  for y in 0 ..< H:
    for x in 0 ..< W:
      let p = (y * W + x) * 4
      if ((x + y) and 1) == 0:
        result[p + 0] = 255  # red
        result[p + 1] = 0
        result[p + 2] = 0
        result[p + 3] = 255
      else:
        result[p + 0] = 0    # green
        result[p + 1] = 255
        result[p + 2] = 0
        result[p + 3] = 255

block kitty_f32_through_apc:
  let raw = buildRgba()
  var asString = newString(raw.len)
  for i in 0 ..< raw.len:
    asString[i] = char(raw[i])
  let b64 = base64.encode(asString)

  # Kitty graphics APC envelope:
  #   `\x1b_G<header>;<data>\x1b\\`
  # Header is comma-separated key=value: a=T (transmit-and-display),
  # f=32 (RGBA), s=4, v=4 (4x4 image), i=1 (image id).
  let payload = "\x1b_Ga=T,f=32,s=4,v=4,i=1;" & b64 & "\x1b\\"

  var s = newScreen(10, 40)
  doAssert s.images().len == 0
  s.feed(payload)

  let imgs = s.images()
  doAssert imgs.len == 1, "expected one image, got " & $imgs.len

  let img = s.imageData(imgs[0])
  doAssert img.format == ifKitty, "format=" & $img.format
  doAssert img.width == W
  doAssert img.height == H
  doAssert img.pixels.len == W * H * 4

  # First pixel: (0,0) -- red.
  doAssert img.pixels[0] == 255
  doAssert img.pixels[1] == 0
  doAssert img.pixels[2] == 0
  doAssert img.pixels[3] == 255

  # Last pixel: (3,3) -- (x+y)=6 even -> red.
  let lastOff = (3 * W + 3) * 4
  doAssert img.pixels[lastOff + 0] == 255
  doAssert img.pixels[lastOff + 1] == 0
  doAssert img.pixels[lastOff + 2] == 0
  doAssert img.pixels[lastOff + 3] == 255

  # Image registers a placement at the cursor; cell (0,0) maps back.
  let ref0 = s.imageAt(0, 0)
  doAssert ref0.isSome
  doAssert ref0.get == imgs[0]

block kitty_f24_rgb_through_apc:
  ## f=24 is raw RGB; decoder should expand to RGBA with alpha=255.
  var raw = newSeq[byte](2 * 2 * 3)
  raw[0] = 255; raw[1] = 0;   raw[2] = 0    # red
  raw[3] = 0;   raw[4] = 255; raw[5] = 0    # green
  raw[6] = 0;   raw[7] = 0;   raw[8] = 255  # blue
  raw[9] = 255; raw[10] = 255; raw[11] = 255  # white
  var asStr = newString(raw.len)
  for i in 0 ..< raw.len: asStr[i] = char(raw[i])
  let b64 = base64.encode(asStr)
  let payload = "\x1b_Ga=T,f=24,s=2,v=2,i=2;" & b64 & "\x1b\\"

  var s = newScreen(10, 40)
  s.feed(payload)
  let imgs = s.images()
  doAssert imgs.len == 1
  let img = s.imageData(imgs[0])
  doAssert img.format == ifKitty
  doAssert img.width == 2
  doAssert img.height == 2
  doAssert img.pixels.len == 16
  doAssert img.pixels[0] == 255 and img.pixels[1] == 0 and
           img.pixels[2] == 0 and img.pixels[3] == 255
  # Last (white).
  doAssert img.pixels[12] == 255 and img.pixels[13] == 255 and
           img.pixels[14] == 255 and img.pixels[15] == 255

echo "test_apc_kitty_ingest OK"

proc kittyPixel(id: int; extra = ""): string =
  ## One opaque 1x1 RGBA Kitty image with id `id`, transmitted and placed.
  "\x1b_Ga=T,f=32,s=1,v=1,i=" & $id & extra & ";" &
    base64.encode("\xff\x00\x00\xff") & "\x1b\\"

block transmit_only_registers:
  ## `a=t` (transmit without displaying) still makes the image known by id.
  var s = newScreen(10, 40)
  s.feed("\x1b_Ga=t,f=32,s=1,v=1,i=21;" & base64.encode("\x00\xff\x00\xff") & "\x1b\\")
  let r = s.kittyImageById(21)
  doAssert r.isSome, "a=t did not register image 21"
  doAssert s.imageData(r.get).width == 1

  echo "test_apc_kitty_ingest a=t OK"

block transmit_only_is_not_placed:
  ## `a=t` transmits without displaying: no cell shows the image, whether it
  ## comes in one piece or in chunks (the first chunk carries the action).
  ## `a=T`, the same upload with display, lands at the cursor.
  let pixel = base64.encode("\x00\xff\x00\xff")
  var s = newScreen(10, 40)
  s.feed("\x1b[3;5H\x1b_Ga=t,f=32,s=1,v=1,i=22;" & pixel & "\x1b\\")
  s.feed("\x1b[6;9H\x1b_Ga=t,f=32,s=1,v=1,i=23,m=1;" & pixel[0 ..< 4] & "\x1b\\")
  s.feed("\x1b_Gm=0;" & pixel[4 .. ^1] & "\x1b\\")
  doAssert s.kittyImageById(22).isSome and s.kittyImageById(23).isSome,
    "a=t did not register images 22 and 23"
  for row in 0 ..< 10:
    for col in 0 ..< 40:
      doAssert s.imageAt(row, col).isNone, "a=t placed image " &
        $s.imageAt(row, col).get & " at (" & $row & "," & $col & ")"

  s.feed("\x1b[3;5H\x1b_Ga=T,f=32,s=1,v=1,i=24;" & pixel & "\x1b\\")
  doAssert s.kittyImageById(24).isSome
  doAssert s.imageAt(2, 4) == s.kittyImageById(24),
    "a=T did not place image 24 at the cursor (2,4)"

  echo "test_apc_kitty_ingest a=t not placed OK"

block delete_by_id_and_all:
  ## `a=d` with d=I removes one image's placements; d=A removes every Kitty
  ## placement but leaves other protocols' images on screen.
  var s = newScreen(10, 40)
  s.feed(kittyPixel(1))
  s.feed("\x1b[3;1H" & kittyPixel(2))
  s.feed("\x1b[5;1H\x1bPq#1;2;0;0;100#1~~\x1b\\")
  doAssert s.imageAt(0, 0).isSome and s.imageAt(2, 0).isSome and
    s.imageAt(4, 0).isSome

  s.feed("\x1b_Ga=d,d=I,i=1\x1b\\")
  doAssert s.imageAt(0, 0).isNone, "d=I left image 1 on screen"
  doAssert s.kittyImageById(1).isNone
  doAssert s.imageAt(2, 0).isSome, "d=I removed another image"

  s.feed("\x1b_Ga=d,d=A\x1b\\")
  doAssert s.imageAt(2, 0).isNone, "d=A left a Kitty image on screen"
  doAssert s.kittyImageById(2).isNone
  doAssert s.imageAt(4, 0).isSome, "d=A removed a Sixel image"

  # The default delete (d=a) also spares non-Kitty images.
  var t = newScreen(10, 40)
  t.feed(kittyPixel(5))
  t.feed("\x1b[5;1H\x1bPq#1;2;0;0;100#1~~\x1b\\")
  t.feed("\x1b_Ga=d\x1b\\")
  doAssert t.imageAt(0, 0).isNone
  doAssert t.imageAt(4, 0).isSome, "a=d removed a Sixel image"

  echo "test_apc_kitty_ingest delete OK"

block chunked_upload_is_placed_at_the_cursor:
  var s = newScreen(10, 40)
  let b64 = base64.encode("\xff\x00\x00\xff")
  s.feed("\x1b[4;3H\x1b_Ga=T,f=32,s=1,v=1,i=30,m=1;" & b64[0 ..< 4] & "\x1b\\")
  s.feed("\x1b_Gm=0;" & b64[4 .. ^1] & "\x1b\\")
  let r = s.kittyImageById(30)
  doAssert r.isSome
  doAssert s.imageAt(3, 2) == r, "chunked image not at the cursor (3,2)"
  doAssert s.imageAt(0, 0).isNone
  let p = s.imageData(r.get).placement
  doAssert p.row == 3 and p.col == 2, "placement=" & $p

  echo "test_apc_kitty_ingest chunked placement OK"

block frame_without_number_appends:
  ## `a=f` without `r=` adds a new frame, numbered after the last one.
  var s = newScreen(10, 40)
  s.feed(kittyPixel(40))
  let patch = base64.encode("\x00\x00\xff\xff")
  s.feed("\x1b_Ga=f,i=40,f=32,s=1,v=1;" & patch & "\x1b\\")
  var img = s.imageData(s.kittyImageById(40).get)
  doAssert img.frameCount == 2 and img.lastFrameNum == 2,
    "frames=" & $img.frameCount & " last=" & $img.lastFrameNum
  doAssert img.pixels[0 .. 3] == @[0'u8, 0, 255, 255]
  s.feed("\x1b_Ga=f,i=40,f=32,s=1,v=1;" & patch & "\x1b\\")
  img = s.imageData(s.kittyImageById(40).get)
  doAssert img.frameCount == 3 and img.lastFrameNum == 3,
    "frames=" & $img.frameCount & " last=" & $img.lastFrameNum

  echo "test_apc_kitty_ingest a=f numbering OK"
