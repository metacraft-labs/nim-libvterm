## test_osc7_cwd.nim -- OSC 7 CWD parses to working-directory string.
##
## Spec ref: `\\x1b]7;file://host/home/user\\x1b\\` ->
## `screen.workingDirectory() == "/home/user"`.

import nim_libvterm

block:
  var s = newScreen(2, 40)
  s.feed("\x1b]7;file://host/home/user\x1b\\")
  doAssert s.workingDirectory() == "/home/user",
    "cwd=" & s.workingDirectory()

  # Update -- a second OSC 7 should overwrite.
  s.feed("\x1b]7;file://host/tmp\x1b\\")
  doAssert s.workingDirectory() == "/tmp"

  # Bare-string fallback (some shells emit OSC 7 with just a path).
  s.feed("\x1b]7;/var/tmp\x1b\\")
  doAssert s.workingDirectory() == "/var/tmp"

  echo "test_osc7_cwd OK"

block:
  # Empty host (`file:///path`, what most shells emit) keeps the full path.
  var s = newScreen(2, 40)
  s.feed("\x1b]7;file:///home/user/src\x1b\\")
  doAssert s.workingDirectory() == "/home/user/src",
    "cwd=" & s.workingDirectory()

  # A file URI with a host but no path names no directory.
  s.feed("\x1b]7;file://hostonly\x1b\\")
  doAssert s.workingDirectory() == "", "cwd=" & s.workingDirectory()

  # An OSC 7 split across two feeds is reassembled.
  s.feed("\x1b]7;file://host/ho")
  s.feed("me/split\x1b\\")
  doAssert s.workingDirectory() == "/home/split", "cwd=" & s.workingDirectory()

  echo "test_osc7_cwd edge cases OK"
