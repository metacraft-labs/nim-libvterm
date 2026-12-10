## nim_libvterm/extended_state.nim -- the extended-state overlay.
##
## libvterm covers the SGR/cursor/scroll-region/alt-screen core cleanly,
## but it deliberately ignores a handful of modern terminal protocols
## that production TUIs (and the test infrastructure built on them) need
## to observe. This module bridges the gap.
##
## Coverage
## --------
## Decoded inline:
##   * OSC 7  -- working-directory tracking
##   * OSC 8  -- hyperlinks (per-cell hyperlink_id grid)
##   * OSC 9  -- xterm "growl" notifications
##   * OSC 99 -- Kitty-style notification protocol
##   * DEC 2026 -- synchronized output (CSI ? 2026 h/l)
##   * CSI 4 : N m -- extended underline styles (curly / dotted / dashed)
##   * CSI > 4 ; Pn m -- modify-other-keys
##   * CSI ? 1016 h/l -- mouse pixel-position protocol selector
##   * CSI t -- window manipulation (recorded; not actuated)
##   * CSI > / < / = / ? ... u -- Kitty keyboard progressive enhancement
##
## Image protocols (Sixel / Kitty graphics / iTerm2 OSC 1337) are tracked
## here at the *registry* level: each `apc`/`dcs`/OSC 1337 sighting
## allocates an `ImageRef` and records its placement, but pixel decoding
## is deferred to a follow-up. Consumers get an `ImageRef` and can call
## `imageData(ref)` -- they will see `format = ifPlaceholder` and an
## empty `pixels` field until the decoders land.
##
## Public-API rules (charter)
## --------------------------
## * Public types are value `object`s.
## * `=copy`/`=destroy` are user-visible -- we let the compiler synthesise
##   them so the owning seqs/strings/tables are freed automatically. We
##   do NOT define a custom `=destroy` (a destructor with body `discard`
##   would suppress the default and leak every heap-backed field).
## * No raw `ptr` exposed. (The hyperlink/image grids are flat `seq[uint32]`
##   stored in `ExtendedState`.)
## * `cast` is not used anywhere in this module.

import std/[options, tables, strutils]
import ./image_types
import ./decoders/iterm2 as iterm2dec
import ./decoders/sixel as sixeldec
import ./decoders/kitty as kittydec

export image_types

# ---------------------------------------------------------------------------
# Public value types
# ---------------------------------------------------------------------------

type
  Hyperlink* = object
    id*: uint32
    uri*: string
    params*: string  ## Raw `params` string of an OSC 8 (e.g. "id=foo")

  Notification* = object
    title*: string
    body*: string
    metadata*: string

  ExtUnderlineState* = enum
    esuNone, esuDotted, esuDashed

  ExtColorKind* = enum
    ## Storage discriminant for the per-cell extended underline-color
    ## grid. `eckDefault` is the sentinel "no explicit underline color"
    ## value (consumers fall back to the foreground); `eckIndexed` is a
    ## 256-color palette index; `eckRgb` is 24-bit truecolor.
    eckDefault, eckIndexed, eckRgb

  ExtColor* = object
    ## Per-cell underline color storage. We mirror the public `Color`
    ## type but keep it inside this module so `extended_state` does not
    ## depend on `screen`. Conversion to the public `Color` happens in
    ## `screen.cellAt`. `eckDefault` is the sentinel (foreground).
    case kind*: ExtColorKind
    of eckDefault: discard
    of eckIndexed: idx*: uint8
    of eckRgb:
      r*, g*, b*: uint8

  KittyKeyFlag* = enum
    kkfDisambiguate
    kkfReportEvents
    kkfReportAlternates
    kkfReportAllKeys
    kkfReportText

  MouseProtocol* = enum
    mpNone, mpX10, mpUtf8, mpSgr, mpUrxvt, mpPixel

  WindowOpKind* = enum
    woResize, woMove, woRaise, woLower, woGetTitle, woGetIcon, woGetSize, woOther

  WindowOp* = object
    kind*: WindowOpKind
    args*: seq[int]

  ExtendedState* = object
    ## The full overlay state for one Screen instance.
    notificationCap: int
    notificationsList: seq[Notification]
    cwd: string
    syncOutput: bool
    syncOutputBeginCount: int
    syncOutputEndCount: int
    syncOutputUnmatchedEnds: int
    extUnderlinePen: ExtUnderlineState
    extUnderlineColorPen: ExtColor
    extFgColorPen: ExtColor
    kittyStacks: array[bool, seq[set[KittyKeyFlag]]]
      ## Kitty keyboard enhancement stacks, indexed by `kittyOnAlt`: the
      ## protocol gives the main and alternate screens independent stacks.
    kittyOnAlt: bool
      ## Whether DEC mode 1047 / 1049 last selected the alternate screen.
      ## Tracked from the same CSI pre-scan as the `u` sequences, so a
      ## push that follows `CSI ? 1049 h` in one `feed` lands on the
      ## alternate stack even though libvterm has not consumed the switch yet.
    modifyKeysLevel: int
    mouseProto: MouseProtocol
    windowOpLog: seq[WindowOp]

    # Per-cell extended-underline grid. libvterm's 2-bit underline field
    # natively covers off / single / double / curly (CSI 4 / 4:0 / 4:1 /
    # 4:2 / 4:3) -- we read those back via `attrUnderline` in `cellAt`.
    # The 4:4 (dotted) and 4:5 (dashed) codes are NOT in libvterm's
    # 2-bit field, so we track them in this grid: stamped cell-by-cell
    # by `screen.nim`'s `feed()` chunked walker, which queries
    # libvterm's cursor before and after each text run and paints the
    # touched cells with the current `extUnderlinePen`.
    extUnderlineGridRows: int
    extUnderlineGridCols: int
    extUnderlineGrid: seq[uint8]

    # Per-cell extended-underline-color grid. Stamped by the same chunked
    # walker that maintains `extUnderlineGrid`, but tracks the active
    # underline color set via `CSI 58` / cleared via `CSI 59`. The grid
    # is a flat byte buffer, 4 bytes per cell:
    #   [0] kind: 0=default, 1=indexed, 2=rgb
    #   [1] r (rgb) / idx (indexed) / unused (default)
    #   [2] g (rgb) / unused otherwise
    #   [3] b (rgb) / unused otherwise
    # We picked the inline byte layout (rather than `seq[ExtColor]`) so
    # the grid stays dense and resize-cheap, matching the
    # `extUnderlineGrid` byte buffer.
    extUnderlineColorGridRows: int
    extUnderlineColorGridCols: int
    extUnderlineColorGrid: seq[uint8]

    # OSC 8 hyperlink table
    hyperlinkTable: Table[uint32, Hyperlink]
    nextHyperlinkId: uint32
    activeHyperlink: uint32   ## "pen" current value
    hyperlinkUriBuf: string   ## buffered while OSC 8 streams in chunks
    hyperlinkParamsBuf: string
    hyperlinkInProgress: bool

    # Per-cell hyperlink grid: hyperGrid[row * cols + col] = hyperlink_id.
    #
    # Population strategy: when OSC 8 opens a link, the screen.nim caller
    # snapshots the libvterm cursor position and passes it into
    # `handleOsc` -- we store it in `linkOpenRow/linkOpenCol`. When OSC 8
    # closes the link (empty URI), the caller again passes the current
    # cursor; we fill `hyperGrid[openRow][openCol .. closeCol-1]` (or
    # multi-row equivalent if the link wrapped). This is precise so long
    # as OSC 8 brackets text contiguously, which is the canonical use.
    hyperGridRows: int
    hyperGridCols: int
    hyperGrid: seq[uint32]
    linkOpenRow: int
    linkOpenCol: int
    linkOpenValid: bool

    # Image registry
    imageTable: Table[uint32, Image]
    nextImageId: uint32
    imageGridRows: int
    imageGridCols: int
    imageGrid: seq[uint32]
    kittyIdToRef: Table[uint32, uint32]
    kittyChunkActive: bool
    kittyChunkHeader: Table[string, string]
    kittyChunkBuf: string
    kittyChunkRow: int
    kittyChunkCol: int
    placeholderGridRows: int
    placeholderGridCols: int
    placeholderGrid: seq[KittyPlaceholderCell]
    sixelStripsLog: seq[SixelStripRecord]

    # OSC 9 / 99 buffering (these are `final`-only; we collect across
    # fragments and flush on the final fragment).
    osc9Buf: string
    osc99Buf: string

    # OSC 8 fragment buffer + state for a streaming OSC.
    osc8Buf: string

    # OSC 7 fragment buffer
    osc7Buf: string

    # OSC 1337 (iTerm2) buffer
    osc1337Buf: string

    # DCS (Sixel) ingestion buffer + command-byte capture from the DCS
    # command bytes. libvterm's `dcs` callback receives the command-byte
    # run (everything between `\x1bP` and the final byte INCLUSIVE) plus
    # the data fragments separately. We buffer the data until `final`,
    # then route by `dcsFinalByte`.
    dcsBuf: string
    dcsCommandBuf: string
    dcsFinalByte: char
    dcsActive: bool

    # APC (Kitty graphics) ingestion buffer. Kitty graphics announces via
    # `\x1b_G<header>;<data>\x1b\\`; the APC payload is the entire
    # `G<header>;<data>` run. We buffer fragments until `final`, then
    # decode + register.
    apcBuf: string
    apcActive: bool

# ---------------------------------------------------------------------------
# Lifetime
# ---------------------------------------------------------------------------

proc newExtendedState*(): ExtendedState =
  result.notificationCap = 1024
  result.kittyStacks = [@[{}], @[{}]]
  result.mouseProto = mpNone
  result.nextHyperlinkId = 1
  result.nextImageId = 1
  result.activeHyperlink = 0
  result.hyperGridRows = 0
  result.hyperGridCols = 0
  result.hyperGrid = @[]
  result.imageGridRows = 0
  result.imageGridCols = 0
  result.imageGrid = @[]
  result.kittyIdToRef = initTable[uint32, uint32]()
  result.kittyChunkHeader = initTable[string, string]()

# NB: We deliberately do NOT define an explicit `=destroy` for
# `ExtendedState`. The compiler-synthesised destructor recurses into
# every owning field (seqs, strings, tables) and frees them. An explicit
# `=destroy` with body `discard` would SUPPRESS the synthesised
# destructor, leaking every heap-backed field on drop. There is no
# non-Nim resource here that would justify overriding the default.

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

proc ensureGrid(grid: var seq[uint32]; rowsP, colsP: var int;
                rows, cols: int) =
  if rowsP == rows and colsP == cols and grid.len == rows * cols: return
  rowsP = rows
  colsP = cols
  grid = newSeq[uint32](rows * cols)

proc getGridCell(grid: seq[uint32]; rows, cols, row, col: int): uint32 =
  if row < 0 or row >= rows or col < 0 or col >= cols: return 0
  if grid.len < rows * cols: return 0
  grid[row * cols + col]

# ---------------------------------------------------------------------------
# OSC handling
# ---------------------------------------------------------------------------
#
# `handleOsc` is called from screen.nim's parser-layer OSC thunk. The
# `initial` and `final` flags tell us whether this fragment starts a new
# OSC and whether it terminates one -- libvterm fragments long OSCs.

proc enqueueNotification(e: var ExtendedState; n: Notification) =
  e.notificationsList.add n
  if e.notificationsList.len > e.notificationCap:
    let drop = e.notificationsList.len - e.notificationCap
    var trimmed = newSeqOfCap[Notification](e.notificationCap)
    for i in drop ..< e.notificationsList.len:
      trimmed.add e.notificationsList[i]
    e.notificationsList = move(trimmed)

proc parseOsc7(payload: string): string =
  ## OSC 7 payload is `file://host/abs/path`. Strip the scheme and host.
  if payload.startsWith("file://"):
    let rest = payload[7 .. ^1]
    let slash = rest.find('/')
    if slash >= 0:
      return rest[slash .. ^1]
    return ""
  payload

proc registerHyperlink(e: var ExtendedState; uri: string;
                      params: string): uint32 =
  if uri.len == 0: return 0
  for id, h in e.hyperlinkTable:
    if h.uri == uri and h.params == params:
      return id
  let id = e.nextHyperlinkId
  inc e.nextHyperlinkId
  e.hyperlinkTable[id] = Hyperlink(id: id, uri: uri, params: params)
  return id

proc setGridRange(e: var ExtendedState; r0, c0, r1, c1: int; id: uint32) =
  ## Fill `hyperGrid` from (r0, c0) inclusive to (r1, c1) exclusive,
  ## row by row. Multi-row ranges fill the trailing portion of r0,
  ## any full intermediate rows, and the leading portion of r1.
  if e.hyperGrid.len == 0: return
  let rows = e.hyperGridRows
  let cols = e.hyperGridCols
  if rows <= 0 or cols <= 0: return
  if r0 < 0 or r0 >= rows: return
  var row = r0
  var col = c0
  while row < rows:
    let endCol = if row == r1: c1 else: cols
    var c = col
    while c < endCol:
      if c >= 0 and c < cols:
        e.hyperGrid[row * cols + c] = id
      inc c
    if row >= r1: break
    inc row
    col = 0

proc dispatchOsc8(e: var ExtendedState; payload: string;
                  curRow, curCol: int) =
  # Format: OSC 8 ; params ; URI
  #
  # `curRow`/`curCol` is the libvterm cursor position at the moment this
  # OSC fires. On link OPEN we snapshot it into `linkOpenRow/Col`; on
  # link CLOSE we use it as the `(r1, c1)` end-exclusive bound when
  # filling the grid.
  let firstSemi = payload.find(';')
  if firstSemi < 0:
    if e.linkOpenValid and e.activeHyperlink != 0:
      setGridRange(e, e.linkOpenRow, e.linkOpenCol, curRow, curCol,
                   e.activeHyperlink)
    e.activeHyperlink = 0
    e.linkOpenValid = false
    return
  let params = payload[0 ..< firstSemi]
  let uri = if firstSemi + 1 <= payload.high: payload[firstSemi + 1 .. ^1] else: ""
  if uri.len == 0:
    if e.linkOpenValid and e.activeHyperlink != 0:
      setGridRange(e, e.linkOpenRow, e.linkOpenCol, curRow, curCol,
                   e.activeHyperlink)
    e.activeHyperlink = 0
    e.linkOpenValid = false
  else:
    e.activeHyperlink = registerHyperlink(e, uri, params)
    e.linkOpenRow = curRow
    e.linkOpenCol = curCol
    e.linkOpenValid = true

proc dispatchOsc9(e: var ExtendedState; body: string) =
  enqueueNotification(e, Notification(title: "", body: body, metadata: ""))

proc dispatchOsc99(e: var ExtendedState; payload: string) =
  ## Kitty OSC 99 -- format is `metadata;body`, where metadata is a
  ## semicolon-free key/value run keyed by colons. We keep it minimal:
  ## split on the first ';' and treat the LHS as metadata, RHS as body.
  let i = payload.find(';')
  if i < 0:
    enqueueNotification(e, Notification(title: "", body: payload, metadata: ""))
  else:
    enqueueNotification(e, Notification(
      title: "", body: payload[i + 1 .. ^1], metadata: payload[0 ..< i]))

proc dispatchOsc7(e: var ExtendedState; payload: string) =
  e.cwd = parseOsc7(payload)

proc dispatchOsc1337(e: var ExtendedState; payload: string) =
  ## Recognise iTerm2 inline-image announcements (`File=...:...`). We
  ## attempt to decode the inner image; if decoding fails or the inner
  ## format is deferred (PNG/JPEG/GIF) we still register the sighting
  ## with `format = ifITerm2` and `pixels` empty, so consumers can
  ## telemetrically observe the iTerm2 escape even when we can't paint
  ## it. Other OSC 1337 payloads (set-mark, set-cursor-shape, etc.) are
  ## silently ignored.
  if not payload.startsWith("File="): return
  let id = e.nextImageId
  inc e.nextImageId
  var img: Image
  try:
    img = iterm2dec.decodeIterm2(payload)
  except CatchableError:
    img = Image(format: ifITerm2, rawSize: payload.len)
  e.imageTable[id] = img

# ---------------------------------------------------------------------------
# Image-footprint helpers
# ---------------------------------------------------------------------------
#
# Image protocols announce a pixel-size image; we record cell-grid
# placement so callers can paint the cells covered. Lacking real font
# metrics at L2, we use a conventional 8×16 px cell (the same default
# the xterm/foot/wezterm consoles use as a sensible mid-DPI baseline).

const cellWidthPx = 8
const cellHeightPx = 16

proc imageFootprint(widthPx, heightPx: int): tuple[cols, rows: int] =
  ## ceil-divide into cells. Pixel-only images (0×0) collapse to one
  ## cell so the registry still gets a placement.
  let w = if widthPx <= 0: 0 else: (widthPx + cellWidthPx - 1) div cellWidthPx
  let h = if heightPx <= 0: 0 else: (heightPx + cellHeightPx - 1) div cellHeightPx
  (max(w, 1), max(h, 1))

proc registerImagePlacement(e: var ExtendedState; img: var Image;
                            curRow, curCol: int;
                            stampGrid: bool = true;
                            explicitCols: int = 0;
                            explicitRows: int = 0): uint32 =
  ## Stamp `img.placement` from the cursor + computed cell footprint and
  ## optionally paint the image-grid so `imageAt(row, col)` returns the right ref.
  ## Caller must have set `img.format`, `img.width`, `img.height` before
  ## calling. Returns the freshly-allocated image id.
  let id = e.nextImageId
  inc e.nextImageId
  let foot = imageFootprint(img.width, img.height)
  let colsFoot = if explicitCols > 0: explicitCols else: foot.cols
  let rowsFoot = if explicitRows > 0: explicitRows else: foot.rows
  img.placement = ImagePlacement(row: curRow, col: curCol,
                                 width: colsFoot, height: rowsFoot)
  e.imageTable[id] = img
  if not stampGrid or e.imageGrid.len == 0: return id
  let rows = e.imageGridRows
  let cols = e.imageGridCols
  if rows <= 0 or cols <= 0: return id
  for r in curRow ..< min(curRow + rowsFoot, rows):
    for c in curCol ..< min(curCol + colsFoot, cols):
      if r >= 0 and c >= 0:
        e.imageGrid[r * cols + c] = id
  id

# ---------------------------------------------------------------------------
# DCS (Sixel) handling
# ---------------------------------------------------------------------------
#
# `\x1bP <params> q <data> \x1b\\`. libvterm's `dcs` fallback fires with
#   * `command` = the bytes between `\x1bP` and the final byte INCLUSIVE,
#     so for sixel it always ends with `'q'`.
#   * `frag` = chunks of `<data>`; `final=true` on the last chunk.
# We buffer `<data>` and route on the captured final byte.

proc parseDcsParams(cmd: string): tuple[p1, p2, p3: int] =
  ## Parse Sixel DCS command bytes `<P1>;<P2>;<P3>q` into `(p1, p2, p3)`.
  if cmd.len <= 1: return (0, 0, 0)
  let body = cmd[0 ..< cmd.len - 1]  # strip final 'q'
  var vals: array[3, int]
  var idx = 0
  var cur = 0
  var sawDigit = false
  for ch in body:
    if ch >= '0' and ch <= '9':
      cur = cur * 10 + (ord(ch) - ord('0'))
      sawDigit = true
    elif ch == ';':
      if idx < 3:
        vals[idx] = (if sawDigit: cur else: 0)
      inc idx
      cur = 0
      sawDigit = false
  if sawDigit and idx < 3:
    vals[idx] = cur
  (vals[0], vals[1], vals[2])

proc dispatchSixel(e: var ExtendedState; commandStr, payload: string;
                   curRow, curCol: int) =
  let (p1, p2, p3) = parseDcsParams(commandStr)
  var img: Image
  try:
    img = sixeldec.decodeSixel(payload)
  except CatchableError:
    img = Image(format: ifSixel, rawSize: payload.len)
  img.sixelP1 = p1
  img.sixelP2 = p2
  img.sixelP3 = p3
  # Count contiguous horizontal strips in a multi-DCS frame (same col,
  # advancing row).
  var stripCount = 1
  if e.sixelStripsLog.len > 0:
    let prev = e.sixelStripsLog[^1]
    if prev.col == curCol and curRow > prev.row:
      if e.imageTable.hasKey(prev.imageRef):
        stripCount = e.imageTable[prev.imageRef].sixelStripCount + 1
  img.sixelStripCount = stripCount
  let refId = registerImagePlacement(e, img, curRow, curCol)
  e.sixelStripsLog.add SixelStripRecord(
    row: curRow,
    col: curCol,
    p1: p1,
    p2: p2,
    p3: p3,
    pan: img.sixelPan,
    pad: img.sixelPad,
    width: img.width,
    height: img.height,
    imageRef: refId
  )

proc handleDcs*(e: var ExtendedState; command: cstring; commandlen: int;
                str: cstring; nbytes: int;
                initial, final: bool;
                curRow, curCol: int) =
  ## Called from screen.nim's DCS state-fallback thunk. Buffers data
  ## fragments until `final` and routes by the DCS final byte.
  if initial:
    e.dcsBuf.setLen(0)
    e.dcsCommandBuf.setLen(0)
    e.dcsActive = true
    e.dcsFinalByte = '\0'
    if commandlen > 0 and command != nil:
      e.dcsCommandBuf.setLen(commandlen)
      copyMem(e.dcsCommandBuf[0].addr, command, commandlen)
      # Final byte is the last char of `command`.
      e.dcsFinalByte = e.dcsCommandBuf[commandlen - 1]
  if nbytes > 0 and str != nil:
    let oldLen = e.dcsBuf.len
    e.dcsBuf.setLen(oldLen + nbytes)
    copyMem(e.dcsBuf[oldLen].addr, str, nbytes)
  if final:
    if e.dcsActive and e.dcsFinalByte == 'q':
      dispatchSixel(e, e.dcsCommandBuf, e.dcsBuf, curRow, curCol)
    e.dcsBuf.setLen(0)
    e.dcsCommandBuf.setLen(0)
    e.dcsActive = false
    e.dcsFinalByte = '\0'

# ---------------------------------------------------------------------------
# APC (Kitty graphics) handling + Official 297 Kitty Diacritics Table
# ---------------------------------------------------------------------------
#
# `\x1b_G<key>=<value>,<key>=<value>,...;<base64-payload>\x1b\\`.
# Supports single-shot & multi-chunk (`m=1`..`m=0`) uploads, `U=1` virtual
# placements, `a=f` animation frame / dirty-rect updates, `a=d` deletions,
# and `U+10EEEE` Unicode placeholder cell tracking.

const KittyRowColDiacritics: array[297, uint32] = [
  0x0305'u32, 0x030D'u32, 0x030E'u32, 0x0310'u32, 0x0312'u32, 0x033D'u32, 0x033E'u32, 0x033F'u32,
  0x0346'u32, 0x034A'u32, 0x034B'u32, 0x034C'u32, 0x0350'u32, 0x0351'u32, 0x0352'u32, 0x0357'u32,
  0x035B'u32, 0x0363'u32, 0x0364'u32, 0x0365'u32, 0x0366'u32, 0x0367'u32, 0x0368'u32, 0x0369'u32,
  0x036A'u32, 0x036B'u32, 0x036C'u32, 0x036D'u32, 0x036E'u32, 0x036F'u32, 0x0483'u32, 0x0484'u32,
  0x0485'u32, 0x0486'u32, 0x0487'u32, 0x0592'u32, 0x0593'u32, 0x0594'u32, 0x0595'u32, 0x0597'u32,
  0x0598'u32, 0x0599'u32, 0x059C'u32, 0x059D'u32, 0x059E'u32, 0x059F'u32, 0x05A0'u32, 0x05A1'u32,
  0x05A8'u32, 0x05A9'u32, 0x05AB'u32, 0x05AC'u32, 0x05AF'u32, 0x05C4'u32, 0x0610'u32, 0x0611'u32,
  0x0612'u32, 0x0613'u32, 0x0614'u32, 0x0615'u32, 0x0616'u32, 0x0617'u32, 0x0657'u32, 0x0658'u32,
  0x0659'u32, 0x065A'u32, 0x065B'u32, 0x065D'u32, 0x065E'u32, 0x06D6'u32, 0x06D7'u32, 0x06D8'u32,
  0x06D9'u32, 0x06DA'u32, 0x06DB'u32, 0x06DC'u32, 0x06DF'u32, 0x06E0'u32, 0x06E1'u32, 0x06E2'u32,
  0x06E4'u32, 0x06E7'u32, 0x06E8'u32, 0x06EB'u32, 0x06EC'u32, 0x0730'u32, 0x0732'u32, 0x0733'u32,
  0x0735'u32, 0x0736'u32, 0x073A'u32, 0x073D'u32, 0x073F'u32, 0x0740'u32, 0x0741'u32, 0x0743'u32,
  0x0745'u32, 0x0747'u32, 0x0749'u32, 0x074A'u32, 0x07EB'u32, 0x07EC'u32, 0x07ED'u32, 0x07EE'u32,
  0x07EF'u32, 0x07F0'u32, 0x07F1'u32, 0x07F3'u32, 0x0816'u32, 0x0817'u32, 0x0818'u32, 0x0819'u32,
  0x081B'u32, 0x081C'u32, 0x081D'u32, 0x081E'u32, 0x081F'u32, 0x0820'u32, 0x0821'u32, 0x0822'u32,
  0x0823'u32, 0x0825'u32, 0x0826'u32, 0x0827'u32, 0x0829'u32, 0x082A'u32, 0x082B'u32, 0x082C'u32,
  0x082D'u32, 0x0951'u32, 0x0953'u32, 0x0954'u32, 0x0F82'u32, 0x0F83'u32, 0x0F86'u32, 0x0F87'u32,
  0x135D'u32, 0x135E'u32, 0x135F'u32, 0x17DD'u32, 0x193A'u32, 0x1A17'u32, 0x1A75'u32, 0x1A76'u32,
  0x1A77'u32, 0x1A78'u32, 0x1A79'u32, 0x1A7A'u32, 0x1A7B'u32, 0x1A7C'u32, 0x1B6B'u32, 0x1B6D'u32,
  0x1B6E'u32, 0x1B6F'u32, 0x1B70'u32, 0x1B71'u32, 0x1B72'u32, 0x1B73'u32, 0x1CD0'u32, 0x1CD1'u32,
  0x1CD2'u32, 0x1CDA'u32, 0x1CDB'u32, 0x1CE0'u32, 0x1DC0'u32, 0x1DC1'u32, 0x1DC3'u32, 0x1DC4'u32,
  0x1DC5'u32, 0x1DC6'u32, 0x1DC7'u32, 0x1DC8'u32, 0x1DC9'u32, 0x1DCB'u32, 0x1DCC'u32, 0x1DD1'u32,
  0x1DD2'u32, 0x1DD3'u32, 0x1DD4'u32, 0x1DD5'u32, 0x1DD6'u32, 0x1DD7'u32, 0x1DD8'u32, 0x1DD9'u32,
  0x1DDA'u32, 0x1DDB'u32, 0x1DDC'u32, 0x1DDD'u32, 0x1DDE'u32, 0x1DDF'u32, 0x1DE0'u32, 0x1DE1'u32,
  0x1DE2'u32, 0x1DE3'u32, 0x1DE4'u32, 0x1DE5'u32, 0x1DE6'u32, 0x1DFE'u32, 0x20D0'u32, 0x20D1'u32,
  0x20D4'u32, 0x20D5'u32, 0x20D6'u32, 0x20D7'u32, 0x20DB'u32, 0x20DC'u32, 0x20E1'u32, 0x20E7'u32,
  0x20E9'u32, 0x20F0'u32, 0x2CEF'u32, 0x2CF0'u32, 0x2CF1'u32, 0x2DE0'u32, 0x2DE1'u32, 0x2DE2'u32,
  0x2DE3'u32, 0x2DE4'u32, 0x2DE5'u32, 0x2DE6'u32, 0x2DE7'u32, 0x2DE8'u32, 0x2DE9'u32, 0x2DEA'u32,
  0x2DEB'u32, 0x2DEC'u32, 0x2DED'u32, 0x2DEE'u32, 0x2DEF'u32, 0x2DF0'u32, 0x2DF1'u32, 0x2DF2'u32,
  0x2DF3'u32, 0x2DF4'u32, 0x2DF5'u32, 0x2DF6'u32, 0x2DF7'u32, 0x2DF8'u32, 0x2DF9'u32, 0x2DFA'u32,
  0x2DFB'u32, 0x2DFC'u32, 0x2DFD'u32, 0x2DFE'u32, 0x2DFF'u32, 0xA66F'u32, 0xA67C'u32, 0xA67D'u32,
  0xA6F0'u32, 0xA6F1'u32, 0xA8E0'u32, 0xA8E1'u32, 0xA8E2'u32, 0xA8E3'u32, 0xA8E4'u32, 0xA8E5'u32,
  0xA8E6'u32, 0xA8E7'u32, 0xA8E8'u32, 0xA8E9'u32, 0xA8EA'u32, 0xA8EB'u32, 0xA8EC'u32, 0xA8ED'u32,
  0xA8EE'u32, 0xA8EF'u32, 0xA8F0'u32, 0xA8F1'u32, 0xAAB0'u32, 0xAAB2'u32, 0xAAB3'u32, 0xAAB7'u32,
  0xAAB8'u32, 0xAABE'u32, 0xAABF'u32, 0xAAC1'u32, 0xFE20'u32, 0xFE21'u32, 0xFE22'u32, 0xFE23'u32,
  0xFE24'u32, 0xFE25'u32, 0xFE26'u32, 0x10A0F'u32, 0x10A38'u32, 0x1D185'u32, 0x1D186'u32, 0x1D187'u32,
  0x1D188'u32, 0x1D189'u32, 0x1D1AA'u32, 0x1D1AB'u32, 0x1D1AC'u32, 0x1D1AD'u32, 0x1D242'u32, 0x1D243'u32,
  0x1D244'u32
]

func lookupKittyDiacritic*(cp: uint32): int =
  ## Map a Kitty combining diacritic codepoint to its 0-based row/col index,
  ## or -1 if not a Kitty placeholder diacritic.
  var lo: int = 0
  var hi: int = int(KittyRowColDiacritics.high)
  while lo <= hi:
    let mid = (lo + hi) shr 1
    let v = KittyRowColDiacritics[mid]
    if v == cp: return mid
    elif v < cp: lo = mid + 1
    else: hi = mid - 1
  -1

proc parseKittyHeader(header: string): Table[string, string] =
  ## Header is a comma-separated `key=value` list (no spaces).
  result = initTable[string, string]()
  var i = 0
  while i < header.len:
    var j = i
    while j < header.len and header[j] != '=':
      inc j
    if j >= header.len: break
    let key = header[i ..< j]
    inc j
    var k = j
    while k < header.len and header[k] != ',':
      inc k
    let val = header[j ..< k]
    result[key] = val
    i = k + 1

proc kittyHeaderInt(header: Table[string, string]; key: string;
                    default: int): int =
  if not header.hasKey(key): return default
  try: parseInt(header[key]) except CatchableError: default

proc kittyHeaderUint32(header: Table[string, string]; key: string;
                       default: uint32): uint32 =
  if not header.hasKey(key): return default
  try: uint32(parseBiggestUInt(header[key])) except CatchableError: default

proc commitKittyCommand(e: var ExtendedState; header: Table[string, string];
                        dataStr: string; curRow, curCol: int) =
  let action = if header.hasKey("a"): header["a"] else: "T"
  let kittyId = kittyHeaderUint32(header, "i", 0'u32)

  if action == "d":
    let dMode = if header.hasKey("d"): header["d"] else: "a"
    if (dMode == "i" or dMode == "I") and kittyId != 0'u32:
      if e.kittyIdToRef.hasKey(kittyId):
        let refId = e.kittyIdToRef[kittyId]
        e.kittyIdToRef.del(kittyId)
        for idx in 0 ..< e.imageGrid.len:
          if e.imageGrid[idx] == refId:
            e.imageGrid[idx] = 0'u32
        for idx in 0 ..< e.placeholderGrid.len:
          if e.placeholderGrid[idx].imageId == kittyId:
            e.placeholderGrid[idx] = KittyPlaceholderCell()
    elif dMode == "a" or dMode == "A":
      e.kittyIdToRef.clear()
      for idx in 0 ..< e.imageGrid.len:
        let rid = e.imageGrid[idx]
        if rid != 0'u32 and e.imageTable.hasKey(rid) and
           e.imageTable[rid].format == ifKitty:
          e.imageGrid[idx] = 0'u32
      for idx in 0 ..< e.placeholderGrid.len:
        e.placeholderGrid[idx] = KittyPlaceholderCell()
    return

  if action == "f":
    # Animation frame / dirty-rect update on an existing Kitty image.
    if kittyId == 0'u32 or not e.kittyIdToRef.hasKey(kittyId):
      return
    let refId = e.kittyIdToRef[kittyId]
    if not e.imageTable.hasKey(refId):
      return
    let format = kittyHeaderInt(header, "f", 32)
    let sw = kittyHeaderInt(header, "s", e.imageTable[refId].width)
    let sh = kittyHeaderInt(header, "v", e.imageTable[refId].height)
    let dx = max(0, kittyHeaderInt(header, "x", 0))
    let dy = max(0, kittyHeaderInt(header, "y", 0))
    let frameNum = max(1, kittyHeaderInt(header, "r", e.imageTable[refId].frameCount + 1))
    try:
      let patch = kittydec.decodeKittyRgba(dataStr, format, sw, sh)
      var target = e.imageTable[refId]
      if target.pixels.len == target.width * target.height * 4 and
         patch.pixels.len == patch.width * patch.height * 4:
        for py in 0 ..< patch.height:
          let ty = dy + py
          if ty >= target.height: break
          for px in 0 ..< patch.width:
            let tx = dx + px
            if tx >= target.width: break
            let srcOff = (py * patch.width + px) * 4
            let dstOff = (ty * target.width + tx) * 4
            target.pixels[dstOff + 0] = patch.pixels[srcOff + 0]
            target.pixels[dstOff + 1] = patch.pixels[srcOff + 1]
            target.pixels[dstOff + 2] = patch.pixels[srcOff + 2]
            target.pixels[dstOff + 3] = patch.pixels[srcOff + 3]
      inc target.frameCount
      target.lastFrameNum = frameNum
      e.imageTable[refId] = target
    except CatchableError:
      var target = e.imageTable[refId]
      inc target.frameCount
      target.lastFrameNum = frameNum
      e.imageTable[refId] = target
    return

  if action != "T" and action != "t" and action != "":
    return

  let format = kittyHeaderInt(header, "f", 32)
  let width = kittyHeaderInt(header, "s", 0)
  let height = kittyHeaderInt(header, "v", 0)
  let isVirtual = kittyHeaderInt(header, "U", 0) == 1
  let colsCell = kittyHeaderInt(header, "c", 0)
  let rowsCell = kittyHeaderInt(header, "r", 0)
  let zIdx = kittyHeaderInt(header, "z", 0)
  let placementId = kittyHeaderUint32(header, "p", 0'u32)

  var img: Image
  try:
    img = kittydec.decodeKittyRgba(dataStr, format, width, height)
  except CatchableError:
    img = Image(format: ifKitty, width: width, height: height,
                rawSize: dataStr.len)
  img.kittyImageId = kittyId
  img.kittyPlacementId = placementId
  img.isVirtual = isVirtual
  img.zIndex = zIdx
  img.frameCount = 1
  img.lastFrameNum = 1

  # Virtual (`U=1`) placements do NOT paint the cursor cell directly; they bind
  # to `U+10EEEE` Unicode placeholder cells by `kittyImageId`.
  let refId = registerImagePlacement(e, img, curRow, curCol,
                                     stampGrid = not isVirtual,
                                     explicitCols = colsCell,
                                     explicitRows = rowsCell)
  if kittyId != 0'u32:
    e.kittyIdToRef[kittyId] = refId

proc dispatchKittyGraphics(e: var ExtendedState; payload: string;
                           curRow, curCol: int) =
  ## Kitty graphics APC payload format: `G<header>;<data>` (leading `G` stripped).
  ## Handles multi-chunk `m=1`..`m=0` transfers transparently.
  let semi = payload.find(';')
  let headerStr = if semi < 0: payload else: payload[0 ..< semi]
  let dataStr = if semi < 0: "" else: payload[semi + 1 .. ^1]
  let header = parseKittyHeader(headerStr)
  let more = kittyHeaderInt(header, "m", 0)

  if not e.kittyChunkActive:
    if more == 1:
      e.kittyChunkActive = true
      e.kittyChunkHeader = header
      e.kittyChunkBuf = dataStr
      e.kittyChunkRow = curRow
      e.kittyChunkCol = curCol
    else:
      commitKittyCommand(e, header, dataStr, curRow, curCol)
  else:
    e.kittyChunkBuf.add dataStr
    if more == 0:
      let r = e.kittyChunkRow
      let c = e.kittyChunkCol
      var hdr = initTable[string, string]()
      for k, v in e.kittyChunkHeader:
        hdr[k] = v
      let fullData = e.kittyChunkBuf & ""
      e.kittyChunkActive = false
      e.kittyChunkBuf = ""
      e.kittyChunkHeader = initTable[string, string]()
      commitKittyCommand(e, hdr, fullData, r, c)

proc handleApc*(e: var ExtendedState; str: cstring; nbytes: int;
                initial, final: bool;
                curRow, curCol: int) =
  ## Called from screen.nim's APC state-fallback thunk.
  if initial:
    e.apcBuf.setLen(0)
    e.apcActive = true
  if nbytes > 0 and str != nil:
    let oldLen = e.apcBuf.len
    e.apcBuf.setLen(oldLen + nbytes)
    copyMem(e.apcBuf[oldLen].addr, str, nbytes)
  if final:
    if e.apcActive and e.apcBuf.len > 0 and e.apcBuf[0] == 'G':
      dispatchKittyGraphics(e, e.apcBuf[1 .. ^1], curRow, curCol)
    e.apcBuf.setLen(0)
    e.apcActive = false

proc handleOsc*(e: var ExtendedState; command: int;
                str: cstring; nbytes: int;
                initial, final: bool;
                curRow, curCol: int) =
  ## Called from screen.nim's parser-OSC thunk. Buffers until `final`
  ## and dispatches by command. `curRow`/`curCol` is the libvterm
  ## cursor position at the moment the OSC fires; needed by OSC 8 to
  ## attribute hyperlinks to specific cells.
  if command < 0: return
  var s = newString(nbytes)
  if nbytes > 0 and str != nil:
    copyMem(s[0].addr, str, nbytes)
  case command
  of 7:
    if initial: e.osc7Buf.setLen(0)
    e.osc7Buf.add s
    if final:
      dispatchOsc7(e, e.osc7Buf)
      e.osc7Buf.setLen(0)
  of 8:
    if initial: e.osc8Buf.setLen(0)
    e.osc8Buf.add s
    if final:
      dispatchOsc8(e, e.osc8Buf, curRow, curCol)
      e.osc8Buf.setLen(0)
  of 9:
    if initial: e.osc9Buf.setLen(0)
    e.osc9Buf.add s
    if final:
      dispatchOsc9(e, e.osc9Buf)
      e.osc9Buf.setLen(0)
  of 99:
    if initial: e.osc99Buf.setLen(0)
    e.osc99Buf.add s
    if final:
      dispatchOsc99(e, e.osc99Buf)
      e.osc99Buf.setLen(0)
  of 1337:
    if initial: e.osc1337Buf.setLen(0)
    e.osc1337Buf.add s
    if final:
      dispatchOsc1337(e, e.osc1337Buf)
      e.osc1337Buf.setLen(0)
  else:
    discard

# ---------------------------------------------------------------------------
# CSI handling
# ---------------------------------------------------------------------------
#
# We see CSI sequences via the parser-layer hook BEFORE libvterm dispatches
# them to the state layer. We always return 0 to let libvterm continue;
# the only goal here is to record extended-protocol state in our overlay.

proc handleSgrArgs(e: var ExtendedState; args: openArray[clong]) =
  ## Walk SGR args looking for CSI 4 : N m runs and CSI 58/59 m
  ## underline-color runs. libvterm handles the underline:0/1/2/3 forms
  ## itself (in its own 2-bit field) and is unaware of CSI 58 / 59.
  ##
  ## Supported underline-color shapes:
  ##   * `58 : 2 : <colorspace> : R : G : B`  -- truecolor RGB. The
  ##     colorspace parameter (slot after `2`) is ignored: real-world
  ##     emitters send either an empty slot (`58:2::R:G:B`) or `0`
  ##     (`58:2:0:R:G:B`) and the value is purely informational.
  ##   * `58 : 5 : N`  -- 256-color palette index.
  ##   * `59`          -- reset underline color to default (foreground).
  ##
  ## A leading `0` (full SGR reset) clears both the style and color
  ## pens, matching `CSI 0 m` semantics. A bare `CSI m` is that same
  ## reset -- an omitted SGR parameter is 0 (ECMA-48 8.3.117), and
  ## libvterm resets its own pen for it -- but it arrives here with no
  ## args at all, so it is handled as `[0]` before the loop.
  if args.len == 0:
    handleSgrArgs(e, [clong(0)])
    return
  var i = 0
  while i < args.len:
    let raw = args[i].uint32
    let value = int(raw and not (uint32(1) shl 31))
    let hasMore = (raw and (uint32(1) shl 31)) != 0
    if value == 0:
      e.extUnderlinePen = esuNone
      e.extUnderlineColorPen = ExtColor(kind: eckDefault)
      e.extFgColorPen = ExtColor(kind: eckDefault)
      inc i
      continue
    if value == 39:
      e.extFgColorPen = ExtColor(kind: eckDefault)
      inc i
      continue
    if value == 38:
      if hasMore:
        # Colon-delimited `38:2::R:G:B` or `38:5:N`
        var run: seq[int] = @[value]
        inc i
        while i < args.len:
          let t = args[i].uint32
          run.add int(t and not (uint32(1) shl 31))
          inc i
          if (t and (uint32(1) shl 31)) == 0: break
        if run.len >= 2:
          if run[1] == 2 and run.len >= 5:
            e.extFgColorPen = ExtColor(
              kind: eckRgb,
              r: uint8(run[run.len - 3] and 0xFF),
              g: uint8(run[run.len - 2] and 0xFF),
              b: uint8(run[run.len - 1] and 0xFF)
            )
          elif run[1] == 5 and run.len >= 3:
            e.extFgColorPen = ExtColor(kind: eckIndexed,
                                       idx: uint8(run[2] and 0xFF))
        continue
      elif i + 1 < args.len:
        let form = int(args[i + 1].uint32 and not (uint32(1) shl 31))
        if form == 5 and i + 2 < args.len:
          let idx = uint8(int(args[i + 2].uint32 and not (uint32(1) shl 31)) and 0xFF)
          e.extFgColorPen = ExtColor(kind: eckIndexed, idx: idx)
          i += 3
          continue
        elif form == 2 and i + 4 < args.len:
          let r = uint8(int(args[i + 2].uint32 and not (uint32(1) shl 31)) and 0xFF)
          let g = uint8(int(args[i + 3].uint32 and not (uint32(1) shl 31)) and 0xFF)
          let b = uint8(int(args[i + 4].uint32 and not (uint32(1) shl 31)) and 0xFF)
          e.extFgColorPen = ExtColor(kind: eckRgb, r: r, g: g, b: b)
          i += 5
          continue
      inc i
      continue
    if value == 4 and hasMore and i + 1 < args.len:
      let sub = int(args[i + 1].uint32 and not (uint32(1) shl 31))
      case sub
      of 0: e.extUnderlinePen = esuNone
      of 4: e.extUnderlinePen = esuDotted
      of 5: e.extUnderlinePen = esuDashed
      else: discard
      # Skip past the entire colon-run by walking to the next non-MORE arg.
      inc i
      while i < args.len and (args[i].uint32 and (uint32(1) shl 31)) != 0:
        inc i
      inc i  # consume the final non-MORE token
    elif value == 24:
      e.extUnderlinePen = esuNone
      inc i
    elif value == 59:
      # `CSI 59 m` -- reset underline color to default. If this token
      # carries the MORE bit (rare; the spec doesn't define
      # sub-params for 59), drain the following colon-continuation
      # tokens defensively.
      e.extUnderlineColorPen = ExtColor(kind: eckDefault)
      inc i
      if hasMore:
        while i < args.len and
              (args[i].uint32 and (uint32(1) shl 31)) != 0:
          inc i
        if i < args.len: inc i
    elif value == 58 and hasMore:
      # `CSI 58 : 2 : <space> : R : G : B`  or  `CSI 58 : 5 : N`.
      # Walk the entire colon-run (every token with the MORE bit set,
      # plus the final non-MORE token), peel off the form selector
      # (`2` or `5`), then build the color from the remaining slots.
      var run: seq[int] = @[]
      run.add value
      inc i
      while i < args.len:
        let t = args[i].uint32
        run.add int(t and not (uint32(1) shl 31))
        inc i
        if (t and (uint32(1) shl 31)) == 0: break
      # `run` now holds [58, form, ...payload...]. The payload depends
      # on `form`:
      #   form == 2 -> [colorspace?, R, G, B] OR [R, G, B] depending on
      #                whether the emitter included an explicit
      #                colorspace token. We ignore the colorspace value
      #                and pick the LAST three tokens as RGB so the
      #                parser tolerates both shapes.
      #   form == 5 -> [N] -- single palette index.
      if run.len >= 2:
        let form = run[1]
        if form == 2 and run.len >= 5:
          let r = uint8(run[run.len - 3] and 0xff)
          let g = uint8(run[run.len - 2] and 0xff)
          let b = uint8(run[run.len - 1] and 0xff)
          e.extUnderlineColorPen = ExtColor(kind: eckRgb, r: r, g: g, b: b)
        elif form == 5 and run.len >= 3:
          let idx = uint8(run[2] and 0xff)
          e.extUnderlineColorPen = ExtColor(kind: eckIndexed, idx: idx)
        # Other forms (e.g. CMYK 58:3, CIE 58:4) fall through unchanged
        # -- they're vanishingly rare and not in our minimum coverage.
    elif value == 58:
      # Bare `CSI 58 m` (no sub-params) is undefined; treat as reset.
      e.extUnderlineColorPen = ExtColor(kind: eckDefault)
      inc i
    else:
      inc i

proc decodeWindowOp(args: openArray[clong]): WindowOp =
  if args.len == 0: return WindowOp(kind: woOther)
  let kind = int(args[0].uint32 and not (uint32(1) shl 31))
  var rest = newSeq[int](max(0, args.len - 1))
  for j in 1 ..< args.len:
    rest[j - 1] = int(args[j].uint32 and not (uint32(1) shl 31))
  case kind
  of 1:  WindowOp(kind: woRaise, args: rest)
  of 2:  WindowOp(kind: woLower, args: rest)
  of 3:  WindowOp(kind: woMove, args: rest)
  of 4, 8: WindowOp(kind: woResize, args: rest)
  of 11: WindowOp(kind: woRaise, args: rest)  # report mapped state
  of 14, 18: WindowOp(kind: woGetSize, args: rest)
  of 20: WindowOp(kind: woGetIcon, args: rest)
  of 21: WindowOp(kind: woGetTitle, args: rest)
  else:  WindowOp(kind: woOther, args: @[kind] & rest)

const KittyStackDepth = 8
  ## Entries per Kitty keyboard stack, the bottom entry included. The
  ## protocol asks for a bound without fixing one; kitty itself keeps 8.

proc parseKittyKbFlags(value: int): set[KittyKeyFlag] =
  if (value and 0x1) != 0: result.incl kkfDisambiguate
  if (value and 0x2) != 0: result.incl kkfReportEvents
  if (value and 0x4) != 0: result.incl kkfReportAlternates
  if (value and 0x8) != 0: result.incl kkfReportAllKeys
  if (value and 0x10) != 0: result.incl kkfReportText

proc handleCsi*(e: var ExtendedState; leader: string;
                args: openArray[clong]; intermed: string; command: char) =
  # DEC private modes (leader == "?"): mouse 1016, sync output 2026
  if leader == "?" and (command == 'h' or command == 'l'):
    let setMode = command == 'h'
    for raw in args:
      let v = int(raw.uint32 and not (uint32(1) shl 31))
      case v
      of 2026:
        if setMode:
          e.syncOutput = true
          inc e.syncOutputBeginCount
        else:
          if not e.syncOutput:
            inc e.syncOutputUnmatchedEnds
          e.syncOutput = false
          inc e.syncOutputEndCount
      of 1047, 1049:
        # The modes libvterm switches screens on (it ignores mode 47).
        e.kittyOnAlt = setMode
      of 1016:
        if setMode: e.mouseProto = mpPixel
        elif e.mouseProto == mpPixel: e.mouseProto = mpSgr
      of 1006:
        if setMode: e.mouseProto = mpSgr
        elif e.mouseProto == mpSgr: e.mouseProto = mpNone
      of 1005:
        if setMode: e.mouseProto = mpUtf8
        elif e.mouseProto == mpUtf8: e.mouseProto = mpNone
      of 1015:
        if setMode: e.mouseProto = mpUrxvt
        elif e.mouseProto == mpUrxvt: e.mouseProto = mpNone
      else: discard
    return

  # SGR -- intercept underline:N substyles
  if leader == "" and command == 'm' and intermed == "":
    handleSgrArgs(e, args)
    return

  # Modify-other-keys: CSI > 4 ; N m
  if leader == ">" and command == 'm' and args.len >= 2:
    let p = int(args[0].uint32 and not (uint32(1) shl 31))
    let n = int(args[1].uint32 and not (uint32(1) shl 31))
    if p == 4:
      e.modifyKeysLevel = n
    return

  # CSI t -- window manipulation
  if leader == "" and command == 't' and intermed == "":
    e.windowOpLog.add decodeWindowOp(args)
    return

  # Kitty keyboard progressive enhancement
  # (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#progressive-enhancement):
  #   CSI > flags u          -- push `flags` (default 0).
  #   CSI < number u         -- pop `number` entries (default 1).
  #   CSI = flags ; mode u   -- modify the current entry: mode 1 (the
  #                              default) sets it to `flags`, 2 sets the
  #                              bits in `flags`, 3 clears them.
  #   CSI ? u                -- query. The terminal answers `CSI ? flags u`;
  #                              `Screen` has no reply channel, so we don't.
  #
  # The stack layout mirrors kitty's own implementation: there is always a
  # bottom entry (the flags in force before any push, `{}` initially), so
  # `=` with nothing pushed modifies the bottom entry. A pop that reaches
  # past the bottom entry empties the stack, which resets all flags. A push
  # onto a full stack evicts the oldest entry.
  if command == 'u' and intermed == "":
    template stack: untyped = e.kittyStacks[e.kittyOnAlt]
    let first =
      if args.len >= 1: int(args[0].uint32 and not (uint32(1) shl 31)) else: 0
    case leader
    of ">":
      if stack.len >= KittyStackDepth:
        stack.delete(0)
      stack.add parseKittyKbFlags(first)
    of "<":
      let n = max(1, first)
      if n >= stack.len:
        stack = @[{}]
      else:
        stack.setLen(stack.len - n)
    of "=":
      let flags = parseKittyKbFlags(first)
      let mode =
        if args.len >= 2: int(args[1].uint32 and not (uint32(1) shl 31)) else: 1
      case mode
      of 0, 1: stack[^1] = flags  # 0: the mode was left empty
      of 2: stack[^1] = stack[^1] + flags
      of 3: stack[^1] = stack[^1] - flags
      else: discard
    else: discard
    return

# ---------------------------------------------------------------------------
# Cell-grid plumbing
# ---------------------------------------------------------------------------
#
# The hyperlink + image grids need to be re-sized whenever the parent
# Screen resizes. The Screen module calls these.

proc resizeGrids*(e: var ExtendedState; rows, cols: int) =
  ensureGrid(e.hyperGrid, e.hyperGridRows, e.hyperGridCols, rows, cols)
  ensureGrid(e.imageGrid, e.imageGridRows, e.imageGridCols, rows, cols)
  if e.placeholderGridRows != rows or e.placeholderGridCols != cols or
     e.placeholderGrid.len != rows * cols:
    e.placeholderGridRows = rows
    e.placeholderGridCols = cols
    e.placeholderGrid = newSeq[KittyPlaceholderCell](rows * cols)
  # Extended-underline grid: same shape, but stores ExtUnderlineState as
  # a uint8 (0=esuNone, 1=esuDotted, 2=esuDashed) so the grid is a
  # contiguous byte buffer.
  if e.extUnderlineGridRows != rows or e.extUnderlineGridCols != cols or
     e.extUnderlineGrid.len != rows * cols:
    e.extUnderlineGridRows = rows
    e.extUnderlineGridCols = cols
    e.extUnderlineGrid = newSeq[uint8](rows * cols)
  # Extended-underline-color grid: 4 bytes per cell (kind + r/idx + g + b).
  if e.extUnderlineColorGridRows != rows or
     e.extUnderlineColorGridCols != cols or
     e.extUnderlineColorGrid.len != rows * cols * 4:
    e.extUnderlineColorGridRows = rows
    e.extUnderlineColorGridCols = cols
    e.extUnderlineColorGrid = newSeq[uint8](rows * cols * 4)

proc stampExtUnderlineCell*(e: var ExtendedState; row, col: int) =
  ## Stamp one cell of the extended-underline grid with the current pen.
  ## Called by screen.nim's chunked feed walker for each cell touched by
  ## a glyph emission within a fixed-pen run.
  if e.extUnderlineGrid.len == 0: return
  let rows = e.extUnderlineGridRows
  let cols = e.extUnderlineGridCols
  if rows <= 0 or cols <= 0: return
  if row < 0 or row >= rows or col < 0 or col >= cols: return
  let v = case e.extUnderlinePen
    of esuNone:   0'u8
    of esuDotted: 1'u8
    of esuDashed: 2'u8
  e.extUnderlineGrid[row * cols + col] = v

proc extUnderlineCellAt*(e: ExtendedState; row, col: int): ExtUnderlineState =
  ## Per-cell extended-underline lookup. Returns the pen value that was
  ## active when the cell was last stamped by the chunked feed walker.
  ## Cells that have never been touched return `esuNone`.
  if e.extUnderlineGrid.len == 0: return esuNone
  let rows = e.extUnderlineGridRows
  let cols = e.extUnderlineGridCols
  if rows <= 0 or cols <= 0: return esuNone
  if row < 0 or row >= rows or col < 0 or col >= cols: return esuNone
  case e.extUnderlineGrid[row * cols + col]
  of 1'u8: esuDotted
  of 2'u8: esuDashed
  else:    esuNone

proc stampExtUnderlineColorCell*(e: var ExtendedState; row, col: int) =
  ## Stamp one cell of the extended-underline-color grid with the current
  ## color pen. Mirrors `stampExtUnderlineCell`. Called by the chunked
  ## feed walker for each cell touched by a glyph emission within a
  ## fixed-pen run.
  if e.extUnderlineColorGrid.len == 0: return
  let rows = e.extUnderlineColorGridRows
  let cols = e.extUnderlineColorGridCols
  if rows <= 0 or cols <= 0: return
  if row < 0 or row >= rows or col < 0 or col >= cols: return
  let base = (row * cols + col) * 4
  case e.extUnderlineColorPen.kind
  of eckDefault:
    e.extUnderlineColorGrid[base] = 0'u8
    e.extUnderlineColorGrid[base + 1] = 0'u8
    e.extUnderlineColorGrid[base + 2] = 0'u8
    e.extUnderlineColorGrid[base + 3] = 0'u8
  of eckIndexed:
    e.extUnderlineColorGrid[base] = 1'u8
    e.extUnderlineColorGrid[base + 1] = e.extUnderlineColorPen.idx
    e.extUnderlineColorGrid[base + 2] = 0'u8
    e.extUnderlineColorGrid[base + 3] = 0'u8
  of eckRgb:
    e.extUnderlineColorGrid[base] = 2'u8
    e.extUnderlineColorGrid[base + 1] = e.extUnderlineColorPen.r
    e.extUnderlineColorGrid[base + 2] = e.extUnderlineColorPen.g
    e.extUnderlineColorGrid[base + 3] = e.extUnderlineColorPen.b

proc extUnderlineColorCellAt*(e: ExtendedState; row, col: int): ExtColor =
  ## Per-cell extended-underline-color lookup. Returns the color pen
  ## that was active when the cell was last stamped. Cells that have
  ## never been touched (or stamped while the pen was at default)
  ## return an `eckDefault` ExtColor.
  if e.extUnderlineColorGrid.len == 0: return ExtColor(kind: eckDefault)
  let rows = e.extUnderlineColorGridRows
  let cols = e.extUnderlineColorGridCols
  if rows <= 0 or cols <= 0: return ExtColor(kind: eckDefault)
  if row < 0 or row >= rows or col < 0 or col >= cols:
    return ExtColor(kind: eckDefault)
  let base = (row * cols + col) * 4
  case e.extUnderlineColorGrid[base]
  of 1'u8:
    ExtColor(kind: eckIndexed, idx: e.extUnderlineColorGrid[base + 1])
  of 2'u8:
    ExtColor(kind: eckRgb,
             r: e.extUnderlineColorGrid[base + 1],
             g: e.extUnderlineColorGrid[base + 2],
             b: e.extUnderlineColorGrid[base + 3])
  else:
    ExtColor(kind: eckDefault)

proc currentHyperlinkAt*(e: ExtendedState; row, col: int): uint32 =
  ## Cell-grid hyperlink lookup. The grid is populated when OSC 8
  ## brackets close: `dispatchOsc8` records the cursor at OSC 8 open and
  ## fills `[openRow][openCol .. closeCol-1]` (or the multi-row
  ## equivalent) on close. The `activeHyperlink` fallback is intentional:
  ## while a link is OPEN but unclosed the grid hasn't been written yet,
  ## so consumers asking about a cell mid-stream still get the right
  ## answer.
  let g = getGridCell(e.hyperGrid, e.hyperGridRows, e.hyperGridCols, row, col)
  if g != 0: return g
  e.activeHyperlink

proc currentHyperlink*(e: ExtendedState): uint32 = e.activeHyperlink

proc hyperlinkById*(e: ExtendedState; id: uint32): Option[Hyperlink] =
  if id == 0: return none(Hyperlink)
  if e.hyperlinkTable.hasKey(id): some(e.hyperlinkTable[id])
  else: none(Hyperlink)

proc hyperlinks*(e: ExtendedState): seq[Hyperlink] =
  for id, h in e.hyperlinkTable: result.add h

proc imageRefAt*(e: ExtendedState; row, col: int): uint32 =
  getGridCell(e.imageGrid, e.imageGridRows, e.imageGridCols, row, col)

proc images*(e: ExtendedState): seq[uint32] =
  for id, _ in e.imageTable: result.add id

proc imageData*(e: ExtendedState; r: uint32): Image =
  if e.imageTable.hasKey(r): e.imageTable[r] else: Image(format: ifPlaceholder)

# ---------------------------------------------------------------------------
# Pull-style queries
# ---------------------------------------------------------------------------

proc decodeUtf8One(bytes: openArray[byte]; pos: int):
    tuple[cp: uint32, step: int] =
  if pos >= bytes.len: return (0'u32, 0)
  let b0 = bytes[pos]
  if (b0 and 0x80'u8) == 0'u8:
    return (uint32(b0), 1)
  elif (b0 and 0xE0'u8) == 0xC0'u8 and pos + 1 < bytes.len:
    let cp = ((uint32(b0) and 0x1F'u32) shl 6) or (uint32(bytes[pos + 1]) and 0x3F'u32)
    return (cp, 2)
  elif (b0 and 0xF0'u8) == 0xE0'u8 and pos + 2 < bytes.len:
    let cp = ((uint32(b0) and 0x0F'u32) shl 12) or
             ((uint32(bytes[pos + 1]) and 0x3F'u32) shl 6) or
             (uint32(bytes[pos + 2]) and 0x3F'u32)
    return (cp, 3)
  elif (b0 and 0xF8'u8) == 0xF0'u8 and pos + 3 < bytes.len:
    let cp = ((uint32(b0) and 0x07'u32) shl 18) or
             ((uint32(bytes[pos + 1]) and 0x3F'u32) shl 12) or
             ((uint32(bytes[pos + 2]) and 0x3F'u32) shl 6) or
             (uint32(bytes[pos + 3]) and 0x3F'u32)
    return (cp, 4)
  (uint32(b0), 1)

proc extColorToKittyId24(c: ExtColor): uint32 =
  case c.kind
  of eckDefault: 0'u32
  of eckIndexed: uint32(c.idx)
  of eckRgb: (uint32(c.r) shl 16) or (uint32(c.g) shl 8) or uint32(c.b)

proc scanKittyPlaceholders*(e: var ExtendedState; bytes: openArray[byte];
                            lo, hi: int; startRow, startCol: int) =
  ## Scan a fixed-pen text slice `bytes[lo ..< hi]` for Kitty Unicode
  ## placeholder clusters (`U+10EEEE` + 0..3 row/col/MSB diacritics).
  ## Populates `placeholderGrid` and binds matching `imageGrid` cells to
  ## the registered virtual `U=1` image!
  if hi <= lo or e.placeholderGrid.len == 0: return
  # Fast reject: scan for U+10EEEE lead byte 0xF4 0x8E 0xBB 0xAE
  var found = false
  var k = lo
  while k + 3 < hi:
    if bytes[k] == 0xF4'u8 and bytes[k + 1] == 0x8E'u8 and
       bytes[k + 2] == 0xBB'u8 and bytes[k + 3] == 0xAE'u8:
      found = true
      break
    inc k
  if not found: return

  let rows = e.placeholderGridRows
  let cols = e.placeholderGridCols
  if rows <= 0 or cols <= 0: return

  let baseId24 = extColorToKittyId24(e.extFgColorPen)
  let placementId = extColorToKittyId24(e.extUnderlineColorPen)
  var curRow = startRow
  var curCol = startCol
  var havePrev = false
  var prevImgId = 0'u32
  var prevImgRow = 0
  var prevImgCol = 0

  var i = lo
  while i < hi:
    if bytes[i] == 0x1B'u8:
      # Skip embedded escape sequences (APC/DCS/OSC/CSI) within the chunk.
      if i + 1 < hi:
        let nxt = bytes[i + 1]
        if nxt == byte('_') or nxt == byte('P') or nxt == byte(']'):
          i += 2
          while i < hi:
            if bytes[i] == 0x07'u8:
              inc i
              break
            if bytes[i] == 0x1B'u8 and i + 1 < hi and bytes[i + 1] == byte('\\'):
              i += 2
              break
            inc i
          continue
        elif nxt == byte('['):
          i += 2
          while i < hi and (bytes[i] < 0x40'u8 or bytes[i] > 0x7E'u8):
            inc i
          if i < hi: inc i
          continue
      inc i
      continue
    if bytes[i] == byte('\n'):
      inc curRow
      curCol = 0
      havePrev = false
      inc i
      continue
    if bytes[i] == byte('\r'):
      curCol = 0
      havePrev = false
      inc i
      continue
    let (cp, step) = decodeUtf8One(bytes, i)
    if step <= 0: break
    i += step
    if cp == 0x10EEEE'u32:
      # Collect up to 3 consecutive Kitty diacritics.
      var dias: array[3, int] = [-1, -1, -1]
      var dCount = 0
      while dCount < 3 and i < hi:
        let (dcp, dstep) = decodeUtf8One(bytes, i)
        if dstep <= 0: break
        let idx = lookupKittyDiacritic(dcp)
        if idx < 0: break
        dias[dCount] = idx
        inc dCount
        i += dstep

      var msb = 0'u32
      var imgRow = 0
      var imgCol = 0
      if dCount >= 3:
        imgRow = dias[0]
        imgCol = dias[1]
        msb = uint32(dias[2])
      elif dCount == 2:
        imgRow = dias[0]
        imgCol = dias[1]
      elif dCount == 1:
        imgRow = dias[0]
        if havePrev and prevImgRow == imgRow:
          imgCol = prevImgCol + 1
        else:
          imgCol = 0
      else:
        if havePrev:
          imgRow = prevImgRow
          imgCol = prevImgCol + 1
        else:
          imgRow = 0
          imgCol = 0

      let fullId = (msb shl 24) or baseId24
      let refId = e.kittyIdToRef.getOrDefault(fullId, 0'u32)
      if curRow >= 0 and curRow < rows and curCol >= 0 and curCol < cols:
        let cellIdx = curRow * cols + curCol
        e.placeholderGrid[cellIdx] = KittyPlaceholderCell(
          imageId: fullId,
          placementId: placementId,
          imageRow: imgRow,
          imageCol: imgCol,
          imageRef: refId,
          valid: true
        )
        if refId != 0'u32 and cellIdx < e.imageGrid.len:
          e.imageGrid[cellIdx] = refId
      havePrev = true
      prevImgId = fullId
      prevImgRow = imgRow
      prevImgCol = imgCol
      inc curCol
      if curCol >= cols:
        curCol = 0
        inc curRow
    elif cp >= 0x20'u32:
      havePrev = false
      inc curCol
      if curCol >= cols:
        curCol = 0
        inc curRow

proc kittyPlaceholderAt*(e: ExtendedState; row, col: int): Option[KittyPlaceholderCell] =
  if e.placeholderGrid.len == 0: return none(KittyPlaceholderCell)
  if row < 0 or row >= e.placeholderGridRows or
     col < 0 or col >= e.placeholderGridCols:
    return none(KittyPlaceholderCell)
  let c = e.placeholderGrid[row * e.placeholderGridCols + col]
  if c.valid: some(c) else: none(KittyPlaceholderCell)

proc kittyImageRefById*(e: ExtendedState; kittyId: uint32): Option[uint32] =
  if kittyId != 0'u32 and e.kittyIdToRef.hasKey(kittyId):
    some(e.kittyIdToRef[kittyId])
  else:
    none(uint32)

proc sixelStrips*(e: ExtendedState): seq[SixelStripRecord] =
  e.sixelStripsLog

proc synchronizedOutputStats*(e: ExtendedState): SyncOutputStats =
  SyncOutputStats(
    active: e.syncOutput,
    beginCount: e.syncOutputBeginCount,
    endCount: e.syncOutputEndCount,
    unmatchedEnds: e.syncOutputUnmatchedEnds,
    balanced: (not e.syncOutput) and
              (e.syncOutputBeginCount == e.syncOutputEndCount) and
              (e.syncOutputUnmatchedEnds == 0)
  )

proc synchronizedOutputBalanced*(e: ExtendedState): bool =
  (not e.syncOutput) and
  (e.syncOutputBeginCount == e.syncOutputEndCount) and
  (e.syncOutputUnmatchedEnds == 0)

proc workingDirectory*(e: ExtendedState): string = e.cwd
proc notifications*(e: ExtendedState): seq[Notification] = e.notificationsList
proc synchronizedOutput*(e: ExtendedState): bool = e.syncOutput
proc kittyKeyboardFlags*(e: ExtendedState): set[KittyKeyFlag] =
  ## The current entry of the active screen's Kitty keyboard stack.
  e.kittyStacks[e.kittyOnAlt][^1]
proc modifyOtherKeys*(e: ExtendedState): int = e.modifyKeysLevel
proc mouseProtocol*(e: ExtendedState): MouseProtocol = e.mouseProto
proc windowOps*(e: ExtendedState): seq[WindowOp] = e.windowOpLog
proc extUnderlineAt*(e: ExtendedState): ExtUnderlineState = e.extUnderlinePen

proc syncOutputUpdate*(e: var ExtendedState; v: bool) = e.syncOutput = v
proc mouseProtocolUpdate*(e: var ExtendedState; m: MouseProtocol) =
  e.mouseProto = m

proc setNotificationCap*(e: var ExtendedState; cap: int) =
  doAssert cap > 0
  e.notificationCap = cap
  if e.notificationsList.len > cap:
    let drop = e.notificationsList.len - cap
    var trimmed = newSeqOfCap[Notification](cap)
    for i in drop ..< e.notificationsList.len:
      trimmed.add e.notificationsList[i]
    e.notificationsList = move(trimmed)
