## image_types.nim -- value types for the image registry.
##
## These types live in their own module so the pixel decoders
## (`decoders/{kitty,sixel,iterm2}.nim`) can import them without
## introducing a circular dependency on `extended_state.nim`, which is
## the registry-side consumer.
##
## Public-API rules: values only, no `ref`.

type
  ImageFormat* = enum
    ## When pixel decoders are deferred, all decoded images carry
    ## `ifPlaceholder` so callers can still discriminate.
    ifPlaceholder, ifSixel, ifKitty, ifITerm2

  Transparency* = enum
    txOpaque, txTransparent

  ImagePlacement* = object
    row*, col*: int
    width*, height*: int  ## In cells (0 = unspecified / pixel-only)

  KittyPlaceholderCell* = object
    ## A Kitty Unicode placeholder cell (`U+10EEEE` + row/col diacritics +
    ## FG-encoded `image_id` + optional underline-color `placement_id`).
    imageId*: uint32
    placementId*: uint32
    imageRow*: int
    imageCol*: int
    imageRef*: uint32     ## Bound registry ID (0 if image not yet uploaded)
    valid*: bool

  SixelStripRecord* = object
    ## One Sixel DCS strip parsed by the overlay, preserving P1;P2;P3 and
    ## `"Pan;Pad;Ph;Pv` raster attributes for strict verification.
    row*, col*: int
    p1*, p2*, p3*: int
    pan*, pad*: int
    width*, height*: int
    imageRef*: uint32

  SyncOutputStats* = object
    ## Balanced tracking for `DEC ?2026` Synchronized Output (`h` / `l`).
    active*: bool
    beginCount*: int
    endCount*: int
    unmatchedEnds*: int
    balanced*: bool

  Image* = object
    format*: ImageFormat
    pixels*: seq[byte]   ## Decoded RGBA. Empty if decode failed or
                         ## was deferred -- callers can fall back to
                         ## `rawSize` for telemetry.
    width*, height*: int  ## Pixels.
    placement*: ImagePlacement
    zIndex*: int
    transparency*: Transparency
    rawSize*: int        ## Bytes of the raw payload, useful for
                         ## telemetry even when pixel decoding fails.
    kittyImageId*: uint32
    kittyPlacementId*: uint32
    isVirtual*: bool
    frameCount*: int
    lastFrameNum*: int
    sixelP1*, sixelP2*, sixelP3*: int
    sixelPan*, sixelPad*: int
    sixelStripCount*: int
