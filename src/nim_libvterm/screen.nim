## nim_libvterm/screen.nim -- public Screen API.
##
## Wraps a `VTerm` instance with value semantics, RAII cleanup, and a
## cell-grid query surface. The extended-state overlay (titles, hyperlinks,
## CWD, notifications, etc.) is layered into the same `Screen` value via a
## sibling module (`extended_state`) -- they are deliberately co-located so
## a single `Screen` object captures every observation about the parsed
## terminal stream.
##
## Public-API rules (charter)
## --------------------------
## * Public types are value `object` -- never `ref object`.
## * `=copy` is disabled on `Screen`. Callers move via `=sink` or pass `var`.
## * Destruction releases `vterm_free` deterministically at the owning
##   `Screen`'s scope exit under every memory manager. Which *type* carries
##   the hook differs between arc/orc and refc -- see the
##   `when defined(gcDestructors)` block for why.
## * No raw `ptr` is exposed. The libvterm instance lives behind the private
##   `OwnedVTerm` wrapper inside the equally private `ScreenInner`.
## * `cast` is forbidden in the public API. Internally this module uses
##   exactly three `cast[...]` sites at the FFI boundary, each commented
##   inline:
##     1. `innerOf` -- `cast[ptr ScreenInner](pointer)` recovers the
##        Nim self-pointer from libvterm's `user` callback argument.
##     2. `feed` -- `cast[cstring](unsafeAddr bytes[0])` adapts an
##        `openArray[byte]` to libvterm's `vterm_input_write` cstring.
##     3. `region` -- `cast[cstring](buf[0].addr)` writes into a Nim
##        `string` buffer via libvterm's `vterm_screen_get_text`.
##
## Memory model
## ------------
## libvterm callbacks fire on the same OS thread as `vterm_input_write`.
## The wrapper allocates one heap block (`ScreenInner`) per `Screen` and
## hands its address to libvterm as the C `user` pointer. Each thunk casts
## the pointer back to `ptr ScreenInner`. The block lives until the last
## `Screen` referring to it dies, which guarantees lifetime > callback
## firing.
##
## We could in principle keep `ScreenInner` inline inside the `Screen`
## value, but that would make `=sink` painful (libvterm would hold a
## stale pointer when `Screen` moves). Heap-allocating `ScreenInner`
## once at construction time and pinning it for the screen's life is the
## standard pattern; it is the *only* heap allocation introduced by this
## library on top of libvterm's own allocations.
##
## That block is a **traced** allocation (`new`), not raw `alloc0` memory.
## This is load-bearing, not a style choice: `ScreenInner` embeds
## `ExtendedState`, whose per-cell grids, hyperlink/image tables and OSC
## fragment buffers are ordinary GC-managed `seq`/`string`/`Table`
## objects. Under `--mm:refc` the collector keeps such objects alive only
## if the memory holding the reference is itself traced. `alloc0` memory
## is not traced, so every buffer inside `ExtendedState` was an
## unreachable root: the mark phase swept the grid while the plain-`int`
## `rows`/`cols` beside it stayed valid, and the next `cellAt` indexed a
## freed buffer with in-range-looking coordinates. arc/orc never traced
## anything and so never noticed, which is why this reproduced on the
## refc matrix cells only -- in debug *and* release, ruling out an
## optimisation artifact.
##
## Consequence for the destructor hooks: see the `when defined(gcDestructors)`
## block below, which explains why the release path lives on different
## types under arc/orc and refc.
##
## Threading: a `Screen` must be created, fed and destroyed on one thread.
## That was already true before the block became traced -- `ExtendedState`'s
## buffers have always been ordinary GC memory, which under `--mm:refc` is
## thread-local -- so the `new` does not narrow what callers may do. The
## callback contract (libvterm calls back on the `vterm_input_write`
## thread) is what makes the requirement natural.

import std/[options, strutils, unicode]
import ./ffi
import ./extended_state

export extended_state

# ---------------------------------------------------------------------------
# Public value types
# ---------------------------------------------------------------------------

type
  ColorKind* = enum
    ckDefault, ckIndexed, ckRgb

  Color* = object
    ## Color value -- either default / indexed-256 / 24-bit RGB.
    case kind*: ColorKind
    of ckDefault: discard
    of ckIndexed: idx*: uint8
    of ckRgb:
      r*, g*, b*: uint8

  CellAttr* = enum
    ## Boolean SGR attributes that do not have their own typed field.
    caBold, caItalic, caBlink, caReverse, caConceal, caStrike

  UnderlineStyle* = enum
    ## libvterm's 2-bit underline field is `off / single / double / curly`.
    ## Dotted and dashed (CSI 4:4 / 4:5) come from the extended-state
    ## overlay's parser-layer interception and live in `Cell.extUnderline`.
    usNone, usSingle, usDouble, usCurly, usDotted, usDashed

  CursorShape* = enum
    csBlock, csUnderline, csBar

  MouseTracking* = enum
    ## Which pointer events the application asked the terminal to report
    ## (DEC private modes 1000, 1002, 1003; libvterm's VTERM_PROP_MOUSE).
    mtNone   ## no reports
    mtClick  ## 1000: presses, releases and the wheel
    mtDrag   ## 1002: also motion while a button is held
    mtMove   ## 1003: also motion with no button held

  HyperlinkId* = distinct uint32
  ImageRef* = distinct uint32

  Cell* = object
    ## A single screen cell. `rune` may be `0` for blank cells.
    rune*: Rune
    fg*: Color
    bg*: Color
    attrs*: set[CellAttr]
    underline*: UnderlineStyle
    extUnderline*: UnderlineStyle ## Set by the extended-state overlay when
                                  ## a CSI 4:N m sequence selected dotted/dashed.
    underlineColor*: Color        ## CSI 58 / 59 underline color. `kind ==
                                  ## ckDefault` means "use foreground"
                                  ## (consumers can branch on
                                  ## `cell.underlineColor.kind != ckDefault`).
    width*: int                   ## 0 (continuation), 1, or 2 (wide)
    hyperlinkId*: HyperlinkId     ## 0 if no active hyperlink
    imageRef*: ImageRef           ## 0 if cell is not part of an image

  OwnedVTerm = object
    ## Sole owner of one raw libvterm instance.
    ##
    ## This wrapper exists so `ScreenInner` needs no hand-written
    ## `=destroy`. On Nim 2.2.4 a user-defined destructor on an object
    ## type *suppresses* the compiler-generated destruction of that
    ## object's fields, so hand-writing one for `ScreenInner` would mean
    ## re-listing -- and never once forgetting -- every heap-backed field
    ## it owns. Wrapping the single resource the compiler cannot manage
    ## keeps that list empty and makes the type safe to extend.
    p: ptr VTerm

  ScreenInner = object
    ## Heap-pinned per-screen scratch struct that libvterm's C callbacks
    ## see via the user-data pointer.
    ##
    ## We never expose this type publicly. It exists in screen.nim instead
    ## of ffi.nim because it embeds the public `ExtendedState` type.
    ##
    ## Allocated with `new`, never `alloc0` -- see the "Memory model"
    ## note in the module header. `extended` alone owns eight `seq`s,
    ## two `Table`s and eight `string`s; all of them are invisible to the
    ## refc collector if this block is not itself traced.
    vt: OwnedVTerm
    rows, cols: int
    extended: ExtendedState

    # libvterm stores the callbacks struct *pointer* it receives -- it
    # does not copy. We pin them inside ScreenInner so the storage lives
    # exactly as long as the libvterm instance does.
    screenCallbacks: VTermScreenCallbacks
    stateFallbacks: VTermStateFallbacks

    # Push-mirror cache for VTermProps libvterm fires via `settermprop`.
    title: string
    iconName: string
    cursorShape: CursorShape
    cursorBlink: bool
    cursorVisible: bool
    altScreenActive: bool
    reverseVideo: bool
    focusReportEnabled: bool
    mouseProtocolNum: int

    pending: seq[byte]
      ## An INCOMPLETE sequence at the end of the last `feed` -- a multi-byte
      ## UTF-8 character or a control sequence without its final byte --
      ## held back until the bytes that finish it arrive. See `utf8HoldBack`
      ## and `csiHoldBack` below for the defects this exists to avoid; the
      ## short version is that libvterm keeps SEVERAL UTF-8 decoder instances
      ## and chooses between them per text run, so a character split across
      ## two `vterm_input_write` calls can be decoded by two different ones
      ## and lost by both, and that `feedChunk` reads the SGRs libvterm
      ## cannot represent (the underline colour) only from a whole CSI.

  Screen* = object
    ## Owning handle for one libvterm instance + extended state.
    ##
    ## Charter rules: `Screen` itself is a value `object`, not a `ref`;
    ## `=copy` is disabled; destruction releases the libvterm instance.
    ## All accessor procs take `Screen` (or `var Screen`) by value/ref;
    ## none escape the address of the inner block.
    inner: ref ScreenInner
      ## Traced owner of the pinned inner block. `ref` (not `ptr`) is what
      ## makes the `ExtendedState` buffers reachable for `--mm:refc`'s mark
      ## phase; the raw address handed to libvterm is `addr inner[]`, which
      ## Nim never relocates.

proc `==`*(a, b: HyperlinkId): bool {.borrow.}
proc `==`*(a, b: ImageRef): bool {.borrow.}
proc `$`*(h: HyperlinkId): string {.borrow.}
proc `$`*(r: ImageRef): string {.borrow.}

const colDefault* = Color(kind: ckDefault)
  ## Sentinel "default color" -- equal to a freshly-zero-initialised
  ## `Color` value. Consumers reading `Cell.underlineColor` can compare
  ## against this to detect "no explicit underline color was set" (in
  ## which case the underline should be drawn in the foreground colour
  ## per the CSI 58/59 specification).

proc `==`*(a, b: Color): bool =
  if a.kind != b.kind: return false
  case a.kind
  of ckDefault: true
  of ckIndexed: a.idx == b.idx
  of ckRgb:     a.r == b.r and a.g == b.g and a.b == b.b

# ---------------------------------------------------------------------------
# Internal: callback thunks
# ---------------------------------------------------------------------------
#
# Each thunk recovers the Nim self-pointer from the C `user` argument via
# the *only* `cast` sites in this module. Both casts are local, the
# argument always non-nil (we always set it via the libvterm setter), and
# the target type matches what we wrote into the user-data slot.

proc innerOf(user: pointer): ptr ScreenInner {.inline.} =
  # CHARTER-JUSTIFIED CAST 1/2: recover the Nim self-pointer that we
  # installed via vterm_state_set_callbacks(state, &cb, addr inner^).
  # libvterm guarantees this round-trip; the input is the same word we
  # passed and the type is fixed by the wrapper.
  cast[ptr ScreenInner](user)

proc settermPropThunk(nativeProp: VTermProp; val: ptr VTermValue;
                      user: pointer): cint {.cdecl.} =
  let prop = cint(nativeProp)
  let inner = innerOf(user)
  if val == nil: return 0
  if prop == VTERM_PROP_CURSORVISIBLE:
    inner.cursorVisible = valBool(val)
  elif prop == VTERM_PROP_CURSORBLINK:
    inner.cursorBlink = valBool(val)
  elif prop == VTERM_PROP_ALTSCREEN:
    inner.altScreenActive = valBool(val)
  elif prop == VTERM_PROP_TITLE:
    let s = valStr(val)
    if s.str != nil:
      let nbytes = fragLen(s)
      var buf = newString(nbytes)
      if nbytes > 0:
        copyMem(buf[0].addr, s.str, nbytes)
      if buf.len > 0:
        inner.title = buf
  elif prop == VTERM_PROP_ICONNAME:
    let s = valStr(val)
    if s.str != nil:
      let nbytes = fragLen(s)
      var buf = newString(nbytes)
      if nbytes > 0:
        copyMem(buf[0].addr, s.str, nbytes)
      if buf.len > 0:
        inner.iconName = buf
  elif prop == VTERM_PROP_REVERSE:
    inner.reverseVideo = valBool(val)
  elif prop == VTERM_PROP_CURSORSHAPE:
    case valNumber(val)
    of VTERM_PROP_CURSORSHAPE_BLOCK: inner.cursorShape = csBlock
    of VTERM_PROP_CURSORSHAPE_UNDERLINE: inner.cursorShape = csUnderline
    of VTERM_PROP_CURSORSHAPE_BAR_LEFT: inner.cursorShape = csBar
    else: discard
  elif prop == VTERM_PROP_MOUSE:
    inner.mouseProtocolNum = valNumber(val)
  elif prop == VTERM_PROP_FOCUSREPORT:
    inner.focusReportEnabled = valBool(val)
  result = 1

proc fallbackOscThunk(command: cint; frag: VTermStringFragment;
                      user: pointer): cint {.cdecl.} =
  ## State-layer OSC fallback. libvterm's `on_osc` consumes OSC 0/1/2/52
  ## itself; everything else (OSC 7, 8, 9, 99, 1337, ...) is handed to
  ## us here.
  ##
  ## Snapshot the libvterm cursor before dispatching: OSC 8 needs the
  ## cursor at link-open and link-close to attribute the URI to the
  ## cells touched by intervening text.
  let inner = innerOf(user)
  var pos: VTermPos
  let state = vterm_obtain_state(inner.vt.p)
  vterm_state_get_cursorpos(state, addr pos)
  handleOsc(inner.extended, int(command), frag.str, fragLen(frag),
            fragInitial(frag), fragFinal(frag),
            int(pos.row), int(pos.col))
  result = 1

proc fallbackDcsThunk(nativeCommand: VTermConstCharPtr; commandlen: csize_t;
                      frag: VTermStringFragment;
                      user: pointer): cint {.cdecl.} =
  ## State-layer DCS fallback. libvterm itself only consumes
  ## `\x1bP$q...` (status-string queries); every other DCS -- including
  ## Sixel (final byte `q`) -- is routed here.
  let command = cstring(nativeCommand)
  let inner = innerOf(user)
  var pos: VTermPos
  let state = vterm_obtain_state(inner.vt.p)
  vterm_state_get_cursorpos(state, addr pos)
  handleDcs(inner.extended, command, int(commandlen),
            frag.str, fragLen(frag),
            fragInitial(frag), fragFinal(frag),
            int(pos.row), int(pos.col))
  result = 1

proc fallbackApcThunk(frag: VTermStringFragment;
                      user: pointer): cint {.cdecl.} =
  ## State-layer APC fallback. libvterm has no APC handlers itself;
  ## every APC reaches us. We use it for Kitty graphics (leading `G`).
  let inner = innerOf(user)
  var pos: VTermPos
  let state = vterm_obtain_state(inner.vt.p)
  vterm_state_get_cursorpos(state, addr pos)
  handleApc(inner.extended, frag.str, fragLen(frag),
            fragInitial(frag), fragFinal(frag),
            int(pos.row), int(pos.col))
  result = 1

# NB: A symmetric `fallbackCsiThunk` would let us catch the CSI sequences
# libvterm's state layer can't parse, but we instead pre-scan the byte
# stream in `feed()` so we also cover the DEC private modes that
# libvterm consumes silently without invoking ANY callback. The pre-scan
# is comprehensive; a state-layer CSI fallback would only duplicate the
# information.

# ---------------------------------------------------------------------------
# Lifetime hooks
# ---------------------------------------------------------------------------

proc `=copy`*(dest: var Screen; src: Screen) {.error.}
proc `=copy`(dest: var OwnedVTerm; src: OwnedVTerm) {.error.}
  ## An `OwnedVTerm` is unique by construction; copying one would hand two
  ## owners the same `vterm_free` obligation.

when defined(gcDestructors):
  # arc/orc: release is fully compiler-driven and `Screen` deliberately
  # carries NO `=destroy` hook of its own.
  #
  # Nim 2.2.4 does not destroy an object's fields when that object has a
  # user-defined destructor (verified with a standalone probe: a `ref`
  # field of an object with a hand-written `=destroy` is never released).
  # A hook on `Screen` would therefore strand the entire `ScreenInner`
  # block -- libvterm instance included -- so the chain is instead:
  #
  #   generated =destroy(Screen)
  #     -> releases `inner`; last reference dies
  #     -> generated =destroy(ScreenInner)
  #          -> =destroy(extended) / title / iconName   (generated)
  #          -> =destroy(OwnedVTerm)                    (below)
  #               -> vterm_free
  #
  # Deterministic and at exactly the same program point as before: the
  # scope exit of the owning `Screen`.
  proc `=destroy`(o: OwnedVTerm) =
    if o.p != nil:
      vterm_free(o.p)
else:
  # refc: the collector never runs `=destroy` hooks on the objects it
  # sweeps (verified with the same probe), so the one resource the GC
  # knows nothing about -- the libvterm instance -- has to be released
  # from the hook the compiler *does* call, which is `Screen`'s. Nim
  # 2.x's `proc =destroy(s: T)` form is gated on `defined(gcDestructors)`;
  # under `--mm:refc` the older `proc =destroy(s: var T)` signature is
  # the one that gets invoked.
  #
  # Nothing else is released here on purpose. `extended`, `title` and
  # `iconName` are ordinary GC-managed memory and are collected normally
  # -- which is true only because `inner` is now a traced allocation.
  proc `=destroy`*(s: var Screen) =
    if s.inner != nil and s.inner.vt.p != nil:
      vterm_free(s.inner.vt.p)
      s.inner.vt.p = nil

# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------

proc newScreen*(rows, cols: int): Screen =
  ## Create a new Screen with the given dimensions.
  doAssert rows > 0 and cols > 0, "screen dimensions must be positive"
  var inner: ref ScreenInner
  new inner
  # `new`, not `alloc0`: this block embeds `ExtendedState`, whose grids,
  # tables and buffers are GC-managed. Raw allocator memory is not walked
  # by `--mm:refc`'s mark phase, so those buffers had no live root and
  # were swept out from under the still-valid `rows`/`cols` beside them.
  # See the module header for the full account.
  #
  # The address is stable for the block's lifetime -- Nim never relocates
  # heap cells -- so it is safe to hand to libvterm as the C `user` word.
  let innerPtr = addr inner[]
  inner.rows = rows
  inner.cols = cols
  inner.cursorShape = csBlock
  inner.cursorVisible = true
  inner.extended = newExtendedState()
  resizeGrids(inner.extended, rows, cols)
  inner.vt.p = vterm_new(rows.cint, cols.cint)
  if inner.vt.p == nil:
    # `inner` is GC-owned; unwinding drops the last reference to it.
    raise newException(OSError, "vterm_new failed")
  vterm_set_utf8(inner.vt.p, 1.cint)

  # Materialise the state layer + screen layer. Order matters:
  # * `vterm_obtain_state` registers state's parser callbacks with the
  #   parser layer. We must NOT install our own parser callbacks after
  #   this -- doing so would unhook the state machine entirely.
  # * `vterm_obtain_screen` then registers screen's state callbacks.
  let state = vterm_obtain_state(inner.vt.p)
  let scr = vterm_obtain_screen(inner.vt.p)
  # Allocate the alt-screen buffer up-front so DEC mode 1049 / 47 / 1047
  # actually switch to a valid back-buffer rather than no-op-ing in
  # libvterm's "alt-screen disabled" branch.
  vterm_screen_enable_altscreen(scr, 1.cint)
  vterm_screen_reset(scr, 1.cint)

  # Wire the screen-level settermprop callback so we mirror push-mode
  # property updates into pull-style getters. libvterm stores the
  # callbacks struct *pointer* (does not copy), so we park it in the
  # heap-pinned ScreenInner.
  inner.screenCallbacks.settermprop = settermPropThunk
  vterm_screen_set_callbacks(scr, addr inner.screenCallbacks, innerPtr)

  # State-layer fallbacks: we receive every OSC libvterm doesn't itself
  # handle (OSC 7, 8, 9, 99, 1337, ...) plus DCS (Sixel) and APC (Kitty
  # graphics). CSI fallback is intentionally unwired -- the byte-stream
  # pre-scanner in `feed()` covers our extended CSI repertoire (including
  # DEC private modes that libvterm silently consumes without invoking
  # any callback at all).
  inner.stateFallbacks.osc = fallbackOscThunk
  inner.stateFallbacks.dcs = fallbackDcsThunk
  inner.stateFallbacks.apc = fallbackApcThunk
  vterm_state_set_unrecognised_fallbacks(state, addr inner.stateFallbacks, innerPtr)

  result = Screen(inner: inner)

proc size*(s: Screen): tuple[rows, cols: int] =
  if s.inner == nil: return (0, 0)
  (s.inner.rows, s.inner.cols)

proc resize*(s: var Screen; rows, cols: int) =
  doAssert s.inner != nil
  doAssert rows > 0 and cols > 0
  vterm_set_size(s.inner.vt.p, rows.cint, cols.cint)
  s.inner.rows = rows
  s.inner.cols = cols
  resizeGrids(s.inner.extended, rows, cols)

# ---------------------------------------------------------------------------
# Feeding bytes
# ---------------------------------------------------------------------------

const csiArgMax = clong((1 shl 31) - 2)
  ## Largest value a CSI argument takes: libvterm's CSI_ARG_MISSING - 1.
  ## Longer digit runs saturate here, matching the vendored parser.c.

const csiArgsMax = 16
  ## libvterm's CSI_ARGS_MAX. parser.c stores at most this many parameters.
  ## A ':' sub-parameter occupies a slot the same way ';' does.

proc parseCsiArgs(bytes: openArray[byte]; start: int): tuple[args: seq[clong], next: int] =
  ## Parse semicolon/colon-separated decimal args, capped at `csiArgsMax`
  ## the way parser.c's CSI_ARGS state counts them. Returns the parsed
  ## args (with the CSI_ARG_FLAG_MORE bit set on every arg followed by a
  ## colon that still fitted in the cap) and the index of the byte after
  ## the last digit/separator.
  ##
  ## `result.args.len` is parser.c's `argi`: the index of the slot now
  ## being closed. Once that index is `csiArgsMax - 1`, the slot is the
  ## last one stored. The separator is not allowed to open another, and
  ## a ':' does not set MORE on the last slot -- parser.c breaks before
  ## `CSI_ARG_FLAG_MORE` when `argi >= CSI_ARGS_MAX - 1`, because a
  ## consumer that followed MORE would read one past `args[15]`. Digits
  ## after that belong to a parameter this parser does not store, so
  ## they are not folded into the last slot either.
  ##
  ## Each value saturates at `csiArgMax`, as libvterm's parser does. A
  ## run of 19 or more digits would otherwise raise OverflowDefect, and a
  ## value of 2^31 or more would carry the MORE bit and be read as a
  ## colon sub-parameter run.
  result.args = @[]
  var i = start
  var cur: clong = 0
  var sawDigit = false
  var ignoring = false
  while i < bytes.len:
    let b = bytes[i]
    if b >= 0x30 and b <= 0x39:
      if not ignoring:
        let digit = clong(int(b) - 0x30)
        cur =
          if cur > (csiArgMax - digit) div 10: csiArgMax
          else: cur * 10 + digit
        sawDigit = true
      inc i
    elif b == 0x3B or b == 0x3A:  # ';' or ':'
      if ignoring:
        inc i
        continue
      if result.args.len >= csiArgsMax - 1:
        # Closing the last stored slot. Emit it without MORE and ignore
        # every parameter the separator would have started.
        result.args.add(if sawDigit: cur else: clong(0))
        cur = 0
        sawDigit = false
        ignoring = true
        inc i
        continue
      # An empty slot (no digits before the separator) still
      # belongs to the run when the separator is `:` -- e.g. the
      # `::` in `CSI 58:2::R:G:B` is the (empty) colorspace token of
      # the colon-run, not the end of it. We therefore tag empty
      # colon-slots with MORE just like populated ones, so the
      # downstream SGR walker doesn't split the run prematurely.
      let withMore = if b == 0x3A: cur or (clong(1) shl 31) else: cur
      let payload =
        if sawDigit: withMore
        elif b == 0x3A: clong(0) or (clong(1) shl 31)
        else: clong(0)
      result.args.add payload
      cur = 0
      sawDigit = false
      inc i
    else:
      break
  if not ignoring and (sawDigit or result.args.len > 0):
    result.args.add cur
  result.next = i

proc parseOneCsi(bytes: openArray[byte]; start: int):
    tuple[ok: bool; leader: char; args: seq[clong]; final: char; next: int] =
  ## Parse a single CSI starting at `bytes[start]` (which must be ESC `[`).
  ## On success, returns the parsed components and the byte index past
  ## the final byte. Returns `ok = false` if the CSI is incomplete (for
  ## example, the terminator falls past `bytes.len`).
  result.ok = false
  if start + 1 >= bytes.len: return
  if bytes[start] != 0x1B or bytes[start + 1] != 0x5B: return
  var j = start + 2
  if j >= bytes.len: return
  # Optional leader byte: ?, >, =, <
  if j < bytes.len and bytes[j] in {0x3F.byte, 0x3E.byte, 0x3D.byte, 0x3C.byte}:
    result.leader = char(bytes[j])
    inc j
  # Parse args
  let parsed = parseCsiArgs(bytes, j)
  result.args = parsed.args
  j = parsed.next
  # Optional intermed bytes (we don't store them but skip)
  while j < bytes.len and bytes[j] >= 0x20 and bytes[j] <= 0x2F:
    inc j
  if j >= bytes.len: return
  result.final = char(bytes[j])
  inc j
  result.next = j
  result.ok = true

proc cursorRowCol(inner: ptr ScreenInner): tuple[row, col: int] =
  ## Read libvterm's current cursor position. Used by the chunked feed
  ## walker to decide which cells were touched by a fixed-pen run.
  var pos: VTermPos
  let state = vterm_obtain_state(inner.vt.p)
  vterm_state_get_cursorpos(state, addr pos)
  (int(pos.row), int(pos.col))

proc stampExtUnderlineRange(inner: ptr ScreenInner;
                            r0, c0, r1, c1: int) =
  ## Stamp every cell in the half-open rectangle starting at (r0, c0)
  ## inclusive and ending at (r1, c1) exclusive, walking row-major. Used
  ## by the chunked feed walker after libvterm has consumed a fixed-pen
  ## run -- (r0, c0) is the cursor before the run, (r1, c1) the cursor
  ## after. The rectangle wraps at the right margin: cells from c0 to
  ## the row's last column are filled on r0, then any full rows, then
  ## leading cells of r1 up to c1 - 1.
  ##
  ## Both the underline-style (`extUnderlineGrid`) and the underline-
  ## color (`extUnderlineColorGrid`) overlays are stamped here -- they
  ## share the same SGR run boundaries, so a single walk does both.
  let cols = inner.cols
  if cols <= 0: return
  if r0 == r1 and c0 == c1: return  # nothing emitted
  if r0 < 0 or r0 >= inner.rows: return
  var row = r0
  var col = c0
  # Guard against arbitrarily large iterations -- libvterm clamps cursor
  # to the screen, but a defensive cap avoids infinite loops if the
  # snapshot disagreed with our local view.
  var safety = inner.rows * cols + cols
  while safety > 0:
    dec safety
    let endCol = if row == r1: c1 else: cols
    var c = col
    while c < endCol:
      stampExtUnderlineCell(inner.extended, row, c)
      stampExtUnderlineColorCell(inner.extended, row, c)
      inc c
    if row >= r1: break
    inc row
    if row >= inner.rows: break
    col = 0

proc feedRaw(inner: ptr ScreenInner; bytes: openArray[byte]; lo, hi: int) =
  ## Feed `bytes[lo ..< hi]` to libvterm without prescan / chunking.
  if hi <= lo: return
  let p = cast[cstring](unsafeAddr bytes[lo])
  # NB: `cast[cstring]` at the FFI boundary -- same charter justification
  # as the parent `feed`.
  discard vterm_input_write(inner.vt.p, p, csize_t(hi - lo))

proc utf8HoldBack*(bytes: openArray[byte]): int =
  ## How many bytes at the END of `bytes` form an INCOMPLETE UTF-8 sequence
  ## (0 when the buffer ends on a sequence boundary).
  ##
  ## WHY THIS EXISTS. libvterm holds FIVE UTF-8 decoder instances -- one per
  ## G0..G3 charset slot plus a dedicated `encoding_utf8` -- and
  ## `state.c:on_text` picks between them ONCE PER TEXT RUN, from the high bit
  ## of the run's first byte:
  ##
  ##     !(bytes[eaten] & 0x80) ? &state->encoding[state->gl_set]
  ##                            : &state->encoding_utf8
  ##
  ## In UTF-8 mode `vterm_state_reset` makes all four G-slots UTF-8 decoders
  ## too, each with its OWN `data` block. So a multi-byte sequence split across
  ## two `vterm_input_write` calls is decoded by two different instances: the
  ## first half's `bytes_remaining` is stranded in `encoding[gl_set]` (chosen
  ## because that run began on an ASCII byte), and the continuation bytes that
  ## arrive next are handed to `encoding_utf8`, which has no state and emits
  ## U+FFFD for each of them. The stranded half then corrupts the NEXT
  ## ASCII-initial run as well, because `decode_utf8` emits a second U+FFFD
  ## when it meets an ASCII byte with `bytes_remaining` set.
  ##
  ## MEASURED, both symptoms and the boundary condition. Feeding
  ## `CSI 1;1H` + `" "` + `"▒" x 10` as two writes split one byte before the
  ## end of the last glyph puts U+FFFD at (0,10); feed one more ASCII-initial
  ## run after it (`CSI 2;1H` + `"abc"`) and a SECOND U+FFFD lands at (1,0),
  ## which is the stranded `bytes_remaining` corrupting the next run. Splitting
  ## the same stream with NO ascii byte in the run -- so both halves take the
  ## `encoding_utf8` branch -- is clean, which is what identifies the instance
  ## choice rather than the split as the cause. A 40x120 screen of box-drawing
  ## glyphs behind ASCII row labels, fed in 4096-byte chunks (which is exactly
  ## what TermAssert's `pump` does with a pty), lost 5 cells to U+FFFD and 29
  ## to the corruption that follows; at 1024-byte chunks, 20 and 115; at
  ## 3-byte chunks, 69 and 545. `tests/test_utf8_split_across_feeds.nim` pins
  ## every one of those, deterministically -- do NOT rely on an end-to-end pty
  ## comparison for this, because whether a read lands mid-sequence is a
  ## scheduling accident and 15 consecutive runs of one reproduced nothing.
  ##
  ## The remedy is to never hand libvterm a truncated sequence. `feed` holds
  ## the tail back and prepends it to the next call, so whichever decoder
  ## instance is chosen sees a whole sequence and cannot lose it. Fixing the
  ## instance choice in the vendored C would be the other half of it, upstream.
  var trailing = 0
  var i = bytes.len - 1
  while i >= 0 and trailing < 3 and (bytes[i] and 0xC0'u8) == 0x80'u8:
    dec i
    inc trailing
  # Only continuation bytes: already malformed, and libvterm's own reporting
  # of that is better than a hold-back that could never resolve.
  if i < 0: return 0
  let lead = bytes[i]
  let need =
    if (lead and 0x80'u8) == 0x00'u8: 1
    elif (lead and 0xE0'u8) == 0xC0'u8: 2
    elif (lead and 0xF0'u8) == 0xE0'u8: 3
    elif (lead and 0xF8'u8) == 0xF0'u8: 4
    else: 0
  if need == 0: return 0        # invalid lead byte: libvterm's to report
  let have = trailing + 1
  if have < need: have else: 0

const MaxHeldCsi* = 256
  ## The longest incomplete CSI `csiHoldBack` keeps back. A real control
  ## sequence is far shorter (the longest isonim-tui emits, a truecolor
  ## foreground and background with attributes, is under 60 bytes); a run of
  ## parameter bytes longer than this is malformed, and is passed through for
  ## libvterm to report rather than hoarded until a final byte that may never
  ## come.

proc csiHoldBack*(bytes: openArray[byte]): int =
  ## How many bytes at the END of `bytes` are the start of a control sequence
  ## whose final byte has not arrived yet: a lone `ESC`, or `ESC [` followed
  ## only by parameter (0x30-0x3F) and intermediate (0x20-0x2F) bytes
  ## (ECMA-48 §5.4: https://ecma-international.org/publications-and-standards/standards/ecma-48/).
  ## 0 when the buffer does not end inside one.
  ##
  ## WHY THIS EXISTS. libvterm has no underline colour (CSI 58 / 59) and no
  ## dotted or dashed underline (CSI 4:4 / 4:5), so `feedChunk` reads every
  ## SGR itself, hands it to the overlay's pen (`handleCsi`) and stamps the
  ## cells of each text run with that pen. It can only read a CSI that is
  ## whole in the buffer it is given. A CSI split between two `feed` calls
  ## was fed to libvterm in two halves -- which libvterm joins, so its own
  ## attributes were right -- but the walker saw neither half as a CSI: the
  ## first ended the buffer unfinished, the second began without `ESC [`.
  ## The overlay's pen kept its old value, and every cell drawn after the
  ## lost 58 (or 59) carried the wrong underline colour up to the next SGR.
  ## Non-SGR sequences the overlay reads (DEC private modes, the kitty
  ## keyboard's `CSI = u`) were lost the same way.
  ##
  ## A pty reader splits sequences wherever a read ends (TermAssert's `pump`
  ## reads up to 4096 bytes), which is a scheduling accident: CodeTracer's
  ## terminal snapshots showed an underline colour that came and went between
  ## runs on a loaded host. `tests/test_sgr_split_across_feeds.nim` splits
  ## streams at every byte offset and pins each to the one-write screen.
  ##
  ## The remedy is the same as `utf8HoldBack`'s: `feed` keeps the unfinished
  ## sequence and prepends it to the next call, so the walker always sees a
  ## CSI whole.
  if bytes.len == 0: return 0
  # The last ESC, no further back than a held CSI may reach.
  let floor = max(0, bytes.len - MaxHeldCsi)
  var esc = bytes.len - 1
  while esc >= floor and bytes[esc] != 0x1B'u8:
    dec esc
  if esc < floor: return 0
  if esc == bytes.len - 1: return 1             # a lone ESC: CSI, or not, next
  if bytes[esc + 1] != 0x5B'u8: return 0        # not `ESC [`: libvterm's alone
  for i in esc + 2 ..< bytes.len:
    let b = bytes[i]
    if b < 0x20'u8 or b > 0x3F'u8:
      # A final byte (or a C0 control libvterm acts on inside the sequence):
      # the CSI is complete, or not a CSI the walker reads.
      return 0
  bytes.len - esc

proc feedChunk(s: var Screen; bytes: openArray[byte])

proc heldBack(bytes: openArray[byte]): int {.inline.} =
  ## The incomplete tail `feed` keeps for the next call: an unfinished UTF-8
  ## character or an unfinished control sequence. At most one of them is
  ## non-zero -- a CSI's bytes are all ASCII, and an unfinished UTF-8
  ## character is never inside one.
  max(utf8HoldBack(bytes), csiHoldBack(bytes))

proc feed*(s: var Screen; bytes: openArray[byte]) =
  ## Feed UTF-8 / ANSI bytes from the child process into the parser.
  ##
  ## An incomplete sequence at the end of `bytes` is HELD BACK and prepended
  ## to the next call: a multi-byte UTF-8 character (`utf8HoldBack`; before
  ## it, the split silently produced U+FFFD) and a control sequence still
  ## waiting for its final byte (`csiHoldBack`; before it, a split SGR 58 /
  ## 59 never reached the underline-colour overlay). Callers that read a pty
  ## in fixed-size chunks (TermAssert's `pump` reads 4096 at a time) split
  ## both routinely.
  if s.inner == nil: return
  let inner = addr s.inner[]
  if inner.pending.len == 0 and bytes.len == 0: return
  if inner.pending.len == 0:
    let hold = heldBack(bytes)
    if hold == 0:
      feedChunk(s, bytes)
      return
    if hold < bytes.len:
      feedChunk(s, bytes.toOpenArray(0, bytes.len - hold - 1))
    inner.pending = @[]
    for i in bytes.len - hold ..< bytes.len:
      inner.pending.add bytes[i]
    return
  var buf = inner.pending
  inner.pending = @[]
  for b in bytes: buf.add b
  let hold = heldBack(buf)
  if hold > 0:
    for i in buf.len - hold ..< buf.len:
      inner.pending.add buf[i]
    buf.setLen(buf.len - hold)
  if buf.len > 0:
    feedChunk(s, buf)

proc feedChunk(s: var Screen; bytes: openArray[byte]) =
  ## `feed` minus the hold-back of an incomplete trailing sequence.
  ##
  ## The byte stream is walked in chunks delimited by SGR sequences. For
  ## each chunk we record libvterm's cursor before and after, then stamp
  ## the per-cell extended-underline grid AND the per-cell underline-
  ## color grid with the active pens. Those grids are the only way to
  ## recover dotted (CSI 4:4) / dashed (CSI 4:5) styles and the colored-
  ## underline state (CSI 58 / 59) because libvterm has no native
  ## representation for either. Single / double / curly remain libvterm-
  ## tracked.
  if s.inner == nil or bytes.len == 0: return
  # The chunked walker and the callback thunks share one `ptr ScreenInner`
  # view of the block; `s.inner` keeps it alive for the duration.
  let inner = addr s.inner[]
  let scr = vterm_obtain_screen(inner.vt.p)
  # Walk the byte stream once, dispatching SGR-pen updates between
  # text-bearing chunks. Other CSIs (DEC modes, mouse, kitty kbd, etc.)
  # are still pre-scanned -- we just dispatch them to the extended-state
  # handler at the same boundary point so the prescan side-effects
  # remain in lockstep with the libvterm-side effects.
  var lo = 0
  var i = 0
  var prevCursor = cursorRowCol(inner)
  while i + 1 < bytes.len:
    if bytes[i] != 0x1B or bytes[i + 1] != 0x5B:  # not ESC [
      inc i
      continue
    let p = parseOneCsi(bytes, i)
    # Incomplete: `feed` holds an unfinished CSI back (`csiHoldBack`), so
    # one reaches here only when it is malformed past that bound; libvterm
    # gets the rest raw and reports it.
    if not p.ok: break
    # We split the stream at every CSI we care about. SGR (`m`) updates
    # the pen; other CSIs go to the extended-state handler unchanged.
    # Everything between `lo` and `i` plus the CSI itself is fed to
    # libvterm together: we want libvterm to consume the SGR before we
    # snapshot the post-cursor for the run that follows.
    let leaderStr = if p.leader == '\0': "" else: $p.leader
    if leaderStr == "" and p.final == 'm':
      # Snapshot cursor BEFORE feeding the upcoming bytes-up-to-CSI run,
      # then feed the run + the SGR itself, scan any Kitty U+10EEEE
      # placeholders in the run using the pre-SGR pen, then update our pen so
      # the next run's stamping picks up the new pen value.
      feedRaw(inner, bytes, lo, p.next)
      let post = cursorRowCol(inner)
      scanKittyPlaceholders(inner.extended, bytes, lo, i,
                            prevCursor.row, prevCursor.col)
      stampExtUnderlineRange(inner, prevCursor.row, prevCursor.col,
                             post.row, post.col)
      handleCsi(inner.extended, leaderStr, p.args, "", p.final)
      lo = p.next
      prevCursor = post
    elif leaderStr == "" and p.final in {'H', 'f'}:
      # Cursor positioning boundary: flush preceding text run first so
      # Kitty U+10EEEE placeholder scanning sees the exact post-CUP cursor.
      if i > lo:
        feedRaw(inner, bytes, lo, i)
        let mid = cursorRowCol(inner)
        scanKittyPlaceholders(inner.extended, bytes, lo, i,
                              prevCursor.row, prevCursor.col)
        stampExtUnderlineRange(inner, prevCursor.row, prevCursor.col,
                               mid.row, mid.col)
      feedRaw(inner, bytes, i, p.next)
      lo = p.next
      prevCursor = cursorRowCol(inner)
    else:
      # Non-SGR CSI -- still dispatch to extended-state, but no
      # pen-flush boundary. The bytes flow through with the rest of the
      # current run.
      handleCsi(inner.extended, leaderStr, p.args, "", p.final)
    i = p.next
  # Tail: feed everything after the last SGR/CUP (or the whole stream if none
  # were present), scan placeholders, and stamp the resulting cursor advance.
  if lo < bytes.len:
    feedRaw(inner, bytes, lo, bytes.len)
    let post = cursorRowCol(inner)
    scanKittyPlaceholders(inner.extended, bytes, lo, bytes.len,
                          prevCursor.row, prevCursor.col)
    stampExtUnderlineRange(inner, prevCursor.row, prevCursor.col,
                           post.row, post.col)
  vterm_screen_flush_damage(scr)

proc feed*(s: var Screen; text: string) {.inline.} =
  ## Convenience overload -- feeds the bytes of a Nim string.
  if text.len == 0: return
  feed(s, toOpenArrayByte(text, 0, text.high))

# ---------------------------------------------------------------------------
# Cell queries
# ---------------------------------------------------------------------------

proc toColor(c: VTermColor): Color =
  if colorIsDefaultFg(c) or colorIsDefaultBg(c):
    Color(kind: ckDefault)
  elif colorIsRgb(c):
    Color(kind: ckRgb, r: colorRed(c), g: colorGreen(c), b: colorBlue(c))
  else:
    Color(kind: ckIndexed, idx: colorIdx(c))

proc cellAt*(s: Screen; row, col: int): Cell =
  ## Return the cell at the given position. Out-of-range queries return a
  ## default-initialised cell (rune `\0`, default colors, no attributes).
  if s.inner == nil: return
  if row < 0 or row >= s.inner.rows or col < 0 or col >= s.inner.cols:
    return
  let scr = vterm_obtain_screen(s.inner.vt.p)
  var raw: VTermScreenCellRaw
  let pos = VTermPos(row: row.cint, col: col.cint)
  if vterm_screen_get_cell(scr, pos, addr raw) == 0:
    return
  # THE TRAILING HALF OF A DOUBLE-WIDTH CELL, and it is not a rune.
  #
  # libvterm stamps `chars[0] = (uint32_t)-1` on the cell to the right of a
  # width-2 glyph (`vendor/libvterm/src/screen.c:191`) and uses that sentinel,
  # and only that sentinel, to answer `width` for the LEADING half
  # (`screen.c:1019`). `vterm_screen_get_cell` copies `chars` verbatim, so a
  # query for the trailing half itself yields `chars[0] == 0xFFFFFFFF` and
  # `width == 1` — 0xFFFFFFFF is not a codepoint, and `Rune(...)` of it raised
  # `RangeDefect: value out of range: 4294967295` on every screen containing a
  # CJK glyph or a wide emoji. Measured: feeding "┌世界─┐" through this Screen
  # and reading cell (0,2) crashed `cellAt`, and took down with it every caller
  # that walks a whole screen THROUGH `cellAt` — TermAssert's `renderPlain`,
  # `renderCellmap`, `renderAnsi`, `renderSvg` and `renderTreedump` are all of
  # them. (`contents()` was NOT affected: it goes through `region`, which asks
  # libvterm for the text with `vterm_screen_get_text` and never builds a
  # `Rune`. So the screen still had readable TEXT while every per-cell reader
  # of it died, which is what made this hard to see.)
  #
  # The trailing half is reported the way every consumer already models it and
  # the way `isonim-tui/src/isonim_tui/cells.nim` documents its own: `rune = 0`,
  # `width = 0`. That makes "skip the cells whose width is 0" a correct screen
  # walk, and the same rule on both sides of a comparison between a composited
  # buffer and a parsed one.
  const wideContinuationSentinel = high(uint32)
  if raw.chars[0] == wideContinuationSentinel:
    result.width = 0
  else:
    if raw.chars[0] != 0:
      result.rune = Rune(raw.chars[0])
    result.width = int(raw.width)
  result.fg = toColor(raw.fg)
  result.bg = toColor(raw.bg)
  if attrBold(raw.attrs): result.attrs.incl caBold
  if attrItalic(raw.attrs): result.attrs.incl caItalic
  if attrBlink(raw.attrs): result.attrs.incl caBlink
  if attrReverse(raw.attrs): result.attrs.incl caReverse
  if attrConceal(raw.attrs): result.attrs.incl caConceal
  if attrStrike(raw.attrs): result.attrs.incl caStrike
  case attrUnderline(raw.attrs).int
  of 0: result.underline = usNone
  of 1: result.underline = usSingle
  of 2: result.underline = usDouble
  of 3: result.underline = usCurly
  else: result.underline = usNone
  # Extended-state overlay layers
  result.hyperlinkId = HyperlinkId(uint32(currentHyperlinkAt(s.inner.extended, row, col)))
  result.imageRef = ImageRef(uint32(imageRefAt(s.inner.extended, row, col)))
  # Per-cell extended-underline lookup -- libvterm's `attrUnderline` only
  # exposes 0..3 (none/single/double/curly), so dotted (CSI 4:4) and
  # dashed (CSI 4:5) come from the per-cell grid the chunked feed walker
  # maintains. If a cell has both a libvterm-tracked underline AND an
  # ext-underline (which can't happen for the same SGR run -- 4:N maps to
  # exactly one style), `extUnderline` takes precedence so consumers see
  # the modern style.
  result.extUnderline = case extUnderlineCellAt(s.inner.extended, row, col)
    of esuNone: usNone
    of esuDotted: usDotted
    of esuDashed: usDashed
  if result.extUnderline != usNone:
    result.underline = result.extUnderline
  # Per-cell underline-color lookup -- libvterm has no awareness of CSI
  # 58 / 59, so the color is tracked independently in the same chunked
  # walker. `colDefault` (the natural zero-valued `Color`) means "no
  # explicit underline color"; consumers fall back to the foreground.
  let extCol = extUnderlineColorCellAt(s.inner.extended, row, col)
  result.underlineColor = case extCol.kind
    of eckDefault: colDefault
    of eckIndexed: Color(kind: ckIndexed, idx: extCol.idx)
    of eckRgb:     Color(kind: ckRgb, r: extCol.r, g: extCol.g, b: extCol.b)

# ---------------------------------------------------------------------------
# Bulk text queries
# ---------------------------------------------------------------------------

proc region*(s: Screen; row, col, w, h: int): string =
  ## Return a flat UTF-8 string of the requested rectangular region.
  ## libvterm packs cells row-by-row with newline separators between rows.
  if s.inner == nil or w <= 0 or h <= 0: return ""
  let r0 = max(0, row)
  let c0 = max(0, col)
  let r1 = min(s.inner.rows, row + h)
  let c1 = min(s.inner.cols, col + w)
  if r1 <= r0 or c1 <= c0: return ""
  let scr = vterm_obtain_screen(s.inner.vt.p)
  let rect = VTermRect(startRow: r0.cint, endRow: r1.cint,
                       startCol: c0.cint, endCol: c1.cint)
  # Reasonable upper bound: 4 bytes per cell (max UTF-8 codepoint) plus
  # a newline per row.
  let cap = 4 * (r1 - r0) * (c1 - c0) + (r1 - r0) + 16
  var buf = newString(cap)
  let n = vterm_screen_get_text(scr, cast[cstring](buf[0].addr),
                                csize_t(cap), rect)
  buf.setLen(int(n))
  result = move(buf)

proc contents*(s: Screen): string =
  ## Return the full visible screen text as one UTF-8 string with rows
  ## joined by '\n'.
  if s.inner == nil: return ""
  region(s, 0, 0, s.inner.cols, s.inner.rows)

proc containsText*(s: Screen; needle: string): bool =
  if needle.len == 0: return true
  contents(s).contains(needle)

# ---------------------------------------------------------------------------
# Cursor
# ---------------------------------------------------------------------------

proc cursorPosition*(s: Screen): tuple[row, col: int] =
  if s.inner == nil: return (0, 0)
  let state = vterm_obtain_state(s.inner.vt.p)
  var pos: VTermPos
  vterm_state_get_cursorpos(state, addr pos)
  (int(pos.row), int(pos.col))

proc cursorShape*(s: Screen): CursorShape =
  if s.inner == nil: csBlock else: s.inner.cursorShape

proc cursorBlink*(s: Screen): bool =
  s.inner != nil and s.inner.cursorBlink

proc cursorVisible*(s: Screen): bool =
  s.inner != nil and s.inner.cursorVisible

# ---------------------------------------------------------------------------
# Mirrored push-state queries
# ---------------------------------------------------------------------------

proc title*(s: Screen): string =
  if s.inner == nil: "" else: s.inner.title

proc iconName*(s: Screen): string =
  if s.inner == nil: "" else: s.inner.iconName

proc altScreenActive*(s: Screen): bool =
  s.inner != nil and s.inner.altScreenActive

proc reverseVideo*(s: Screen): bool =
  s.inner != nil and s.inner.reverseVideo

proc focusReportEnabled*(s: Screen): bool =
  s.inner != nil and s.inner.focusReportEnabled

# ---------------------------------------------------------------------------
# Extended-state queries (forwarded from the overlay)
# ---------------------------------------------------------------------------

proc workingDirectory*(s: Screen): string =
  if s.inner == nil: "" else: workingDirectory(s.inner.extended)

proc notifications*(s: Screen): seq[Notification] =
  if s.inner == nil: @[] else: notifications(s.inner.extended)

proc synchronizedOutput*(s: Screen): bool =
  s.inner != nil and synchronizedOutput(s.inner.extended)

proc synchronizedOutputStats*(s: Screen): SyncOutputStats =
  if s.inner == nil: SyncOutputStats(balanced: true)
  else: synchronizedOutputStats(s.inner.extended)

proc synchronizedOutputBalanced*(s: Screen): bool =
  if s.inner == nil: true
  else: synchronizedOutputBalanced(s.inner.extended)

proc kittyKeyboardFlags*(s: Screen): set[KittyKeyFlag] =
  if s.inner == nil: {} else: kittyKeyboardFlags(s.inner.extended)

proc modifyOtherKeys*(s: Screen): int =
  if s.inner == nil: 0 else: modifyOtherKeys(s.inner.extended)

proc mouseProtocol*(s: Screen): MouseProtocol =
  if s.inner == nil: mpNone else: mouseProtocol(s.inner.extended)

proc mouseTracking*(s: Screen): MouseTracking =
  ## The pointer events the application enabled; what a real terminal would
  ## report to it.
  if s.inner == nil: return mtNone
  case s.inner.mouseProtocolNum
  of 1: mtClick
  of 2: mtDrag
  of 3: mtMove
  else: mtNone

proc takeReplies*(s: var Screen): string =
  ## The bytes the emulated terminal would send BACK to the program since the
  ## last call, in order: its answers to the queries the program wrote
  ## (Primary and Secondary Device Attributes, the cursor position report
  ## `CSI 6 n` and DECXCPR `CSI ? 6 n`, DSR 5, DECRQM, DECRQSS, XTVERSION).
  ## libvterm queues them while `feed` parses the queries; nothing is sent
  ## anywhere until the caller writes them to the program, as a terminal does.
  ## Taking them empties the queue.
  if s.inner == nil: return ""
  let vt = s.inner.vt.p
  let n = int(vterm_output_get_buffer_current(vt))
  if n == 0: return ""
  result = newString(n)
  let got = int(vterm_output_read(vt, cstring(result), csize_t(n)))
  result.setLen(got)

proc windowOps*(s: Screen): seq[WindowOp] =
  if s.inner == nil: @[] else: windowOps(s.inner.extended)

proc hyperlinkAt*(s: Screen; row, col: int): Option[Hyperlink] =
  if s.inner == nil: return none(Hyperlink)
  let id = currentHyperlinkAt(s.inner.extended, row, col)
  if id == 0: none(Hyperlink) else: hyperlinkById(s.inner.extended, id)

proc hyperlinks*(s: Screen): seq[Hyperlink] =
  if s.inner == nil: @[] else: hyperlinks(s.inner.extended)

proc images*(s: Screen): seq[ImageRef] =
  if s.inner == nil: return @[]
  let raw = images(s.inner.extended)
  result = newSeq[ImageRef](raw.len)
  for i, r in raw: result[i] = ImageRef(r)

proc imageAt*(s: Screen; row, col: int): Option[ImageRef] =
  if s.inner == nil: return none(ImageRef)
  let r = imageRefAt(s.inner.extended, row, col)
  if r == 0: none(ImageRef) else: some(ImageRef(r))

proc imageData*(s: Screen; r: ImageRef): Image =
  if s.inner == nil: return Image(format: ifPlaceholder)
  imageData(s.inner.extended, uint32(r))

proc kittyPlaceholderAt*(s: Screen; row, col: int): Option[KittyPlaceholderCell] =
  if s.inner == nil: return none(KittyPlaceholderCell)
  kittyPlaceholderAt(s.inner.extended, row, col)

proc kittyImageById*(s: Screen; kittyId: uint32): Option[ImageRef] =
  if s.inner == nil: return none(ImageRef)
  let r = kittyImageRefById(s.inner.extended, kittyId)
  if r.isSome: some(ImageRef(r.get)) else: none(ImageRef)

proc sixelStrips*(s: Screen): seq[SixelStripRecord] =
  if s.inner == nil: @[] else: sixelStrips(s.inner.extended)
