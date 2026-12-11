## test_osc9_notification.nim -- OSC 9 + OSC 99 notification capture +
## bounded queue.

import nim_libvterm
import nim_libvterm/extended_state

block:
  var s = newScreen(2, 40)
  s.feed("\x1b]9;Build complete\x07")
  doAssert s.notifications().len == 1
  doAssert s.notifications()[0].body == "Build complete"

  # OSC 99 -- metadata;body
  s.feed("\x1b]99;d=critical;Disk full\x07")
  doAssert s.notifications().len == 2
  doAssert s.notifications()[1].body == "Disk full"
  doAssert s.notifications()[1].metadata == "d=critical"

  echo "test_osc9_notification basic OK"

block:
  ## Bounded queue: feeding 2000 OSC 9 notifications should retain only
  ## the most recent 1024 (the default cap), with the oldest 976 dropped.
  var s = newScreen(2, 40)
  for i in 0 ..< 2000:
    s.feed("\x1b]9;n" & $i & "\x07")
  let notes = s.notifications()
  doAssert notes.len == 1024,
    "expected 1024 retained notifications, got " & $notes.len
  # Oldest retained is body "n976"; newest is "n1999".
  doAssert notes[0].body == "n976",
    "oldest retained should be n976, got " & notes[0].body
  doAssert notes[^1].body == "n1999",
    "newest should be n1999, got " & notes[^1].body
  # Spot-check ordering at midpoint.
  doAssert notes[500].body == "n" & $(976 + 500)

  echo "test_osc9_notification bounded-queue OK"

block:
  ## OSC 99 without a `;` carries a body only; OSC 9 / 99 split across
  ## feeds arrive as one notification with the whole text.
  var s = newScreen(2, 40)
  s.feed("\x1b]99;just a body\x07")
  doAssert s.notifications().len == 1
  doAssert s.notifications()[0].body == "just a body",
    "body=" & s.notifications()[0].body
  doAssert s.notifications()[0].metadata == ""

  s.feed("\x1b]9;first ha")
  s.feed("lf, second half\x07")
  doAssert s.notifications().len == 2
  doAssert s.notifications()[1].body == "first half, second half",
    "body=" & s.notifications()[1].body

  s.feed("\x1b]99;i=1:d=0;split bo")
  s.feed("dy\x07")
  doAssert s.notifications().len == 3
  doAssert s.notifications()[2].metadata == "i=1:d=0",
    "metadata=" & s.notifications()[2].metadata
  doAssert s.notifications()[2].body == "split body",
    "body=" & s.notifications()[2].body

  echo "test_osc9_notification no-metadata/split OK"
