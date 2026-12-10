## test_osc8_hyperlink.nim -- OSC 8 hyperlink registration AND per-cell
## hyperlink_id attribution.
##
## Spec ref: =\x1b]8;;https://example.com\x1b\\Click\x1b]8;;\x1b\\= -- the
## "Click" cells should reference the URL via Cell.hyperlinkId; cells
## outside the link must have hyperlinkId == 0.

import std/[options, unicode]
import nim_libvterm

block:
  var s = newScreen(2, 40)
  let url = "https://example.com"

  # OSC 8 ; ; URL ST  Click  OSC 8 ; ; ST
  s.feed("\x1b]8;;" & url & "\x1b\\Click\x1b]8;;\x1b\\")

  # Registry has the URL.
  let all = s.hyperlinks()
  doAssert all.len >= 1, "no hyperlink registered"
  var found = false
  var theId = HyperlinkId(0)
  for h in all:
    if h.uri == url:
      found = true
      theId = HyperlinkId(h.id)
      break
  doAssert found, "URL not found in registry: " & $all
  doAssert uint32(theId) != 0

  # Cells over "Click" should be glyph-positioned.
  doAssert s.cellAt(0, 0).rune == Rune(uint32('C'))
  doAssert s.cellAt(0, 4).rune == Rune(uint32('k'))

  # All five "Click" cells must carry hyperlinkId == theId.
  for c in 0 .. 4:
    let cell = s.cellAt(0, c)
    doAssert cell.hyperlinkId == theId,
      "cell (0," & $c & ") missing hyperlinkId, got " & $cell.hyperlinkId

  # The hyperlinkAt(row, col) accessor returns the registered Hyperlink.
  let opt = s.hyperlinkAt(0, 2)
  doAssert opt.isSome
  doAssert opt.get.uri == url

  # Feed text after the closing OSC 8: those cells must NOT have a hyperlink.
  s.feed(" tail")
  doAssert s.cellAt(0, 6).rune == Rune(uint32('t'))
  for c in 5 .. 10:
    let cell = s.cellAt(0, c)
    doAssert cell.hyperlinkId == HyperlinkId(0),
      "cell (0," & $c & ") should have no hyperlink, got " & $cell.hyperlinkId

  echo "test_osc8_hyperlink OK"

block registry_identity:
  ## The registry keys a hyperlink on (uri, params): reopening the same
  ## link reuses its entry, while the same URI with different params (an
  ## OSC 8 `id=`) is a separate hyperlink. Params are kept verbatim.
  var s = newScreen(2, 40)
  s.feed("\x1b]8;;https://a.example\x1b\\a\x1b]8;;\x1b\\ ")
  s.feed("\x1b]8;;https://a.example\x1b\\b\x1b]8;;\x1b\\")
  doAssert s.hyperlinks().len == 1,
    "same link registered twice: " & $s.hyperlinks()
  doAssert s.cellAt(0, 0).hyperlinkId == s.cellAt(0, 2).hyperlinkId

  s.feed("\x1b]8;id=x1;https://a.example\x1b\\c\x1b]8;;\x1b\\")
  doAssert s.hyperlinks().len == 2, "params ignored: " & $s.hyperlinks()
  let c = s.hyperlinkAt(0, 3)
  doAssert c.isSome
  doAssert c.get.uri == "https://a.example"
  doAssert c.get.params == "id=x1", "params=" & c.get.params
  doAssert s.cellAt(0, 3).hyperlinkId != s.cellAt(0, 0).hyperlinkId

  echo "test_osc8_hyperlink registry identity OK"

block link_spanning_rows:
  ## A link whose text wraps keeps covering the continuation row from its
  ## first column once the link is closed.
  var s = newScreen(3, 10)
  s.feed("\x1b[1;7H\x1b]8;;https://wrap.example\x1b\\abcdef\x1b]8;;\x1b\\")
  for (r, c) in [(0, 6), (0, 9), (1, 0), (1, 1)]:
    let h = s.hyperlinkAt(r, c)
    doAssert h.isSome and h.get.uri == "https://wrap.example",
      "no hyperlink at (" & $r & "," & $c & ")"
  doAssert s.hyperlinkAt(1, 2).isNone
  doAssert s.hyperlinkAt(0, 5).isNone

  echo "test_osc8_hyperlink wrap OK"

block split_across_feeds:
  var s = newScreen(2, 40)
  s.feed("\x1b]8;;https://split.exa")
  s.feed("mple/x\x1b\\go\x1b]8;;\x1b\\")
  let h = s.hyperlinkAt(0, 0)
  doAssert h.isSome
  doAssert h.get.uri == "https://split.example/x", "uri=" & h.get.uri

  echo "test_osc8_hyperlink split OK"
