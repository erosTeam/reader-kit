import { ReaderViewportTransform } from '@reader-kit/core'
import { ReaderImageEffects, READER_PAPER_TEXTURE_TILE_SIZE, usesFullscreenPaperTexture } from './ReaderImageEffects'

const TILE = READER_PAPER_TEXTURE_TILE_SIZE

function tilePhase(value: number): number {
  return -(((value % TILE) + TILE) % TILE)
}

/** Physical coordinates relative to the untransformed image/viewport.
 * The clip owns exactly one piece of the paper. The tile grid is anchored
 * independently to the image center, even for an asymmetric gap or margin. */
export class ReaderPaperSheet {
  x: number
  y: number
  width: number
  height: number
  tileWidth: number
  tileHeight: number
  offsetX: number
  offsetY: number
  scale: number
  phaseX: number
  phaseY: number
  clockwise: boolean

  constructor(width: number, height: number, motion: ReaderViewportTransform, clockwise: boolean,
    left: number = 0, top: number = 0, right: number = 0, bottom: number = 0,
    originX: number = 0, originY: number = 0, minWidth: number = width, minHeight: number = height) {
    this.x = -left
    this.y = -top
    this.width = width + left + right
    this.height = height + top + bottom
    this.offsetX = motion.x + (left - right) / 2
    this.offsetY = motion.y + (top - bottom) / 2
    this.scale = motion.scale
    this.clockwise = clockwise
    // Inverse-map the furthest clip edges. Grow in whole tiles on both
    // sides so a pan, elastic pinch or a change of anchor never resets phase.
    // Reserve the resting bounds too. A double-tap animation must not
    // interpolate the tile count (and move the grid under the focal point).
    const radiusX = Math.max(minWidth / 2, (this.width / 2 + Math.abs(this.offsetX)) / this.scale)
    const radiusY = Math.max(minHeight / 2, (this.height / 2 + Math.abs(this.offsetY)) / this.scale)
    const w = 2 * TILE * Math.ceil(radiusX / TILE)
    const h = 2 * TILE * Math.ceil(radiusY / TILE)
    this.tileWidth = clockwise ? h : w
    this.tileHeight = clockwise ? w : h
    const x = originX + width / 2
    const y = originY + height / 2
    this.phaseX = tilePhase(clockwise ? y : x)
    this.phaseY = tilePhase(clockwise ? -x : y)
  }
}

interface ReaderPaperLayerParams {
  effects: ReaderImageEffects
  sheet: ReaderPaperSheet
}

// Paint after image effects, inside the moving snapshot source. Never add
// a second pass for HDR, a retained drawable, WebtoonMargin or the gap.
@Builder
export function ReaderPaperLayer($$: ReaderPaperLayerParams): void {
  if (usesFullscreenPaperTexture($$.effects) && $$.effects.paperTexture !== undefined &&
    $$.sheet.width > 0 && $$.sheet.height > 0) {
    Stack({ alignContent: Alignment.Center }) {
      // Match ReaderPagedImage inside the transformed Row. Rotation must
      // never rotate the parent's pan or the asymmetric clip compensation.
      Stack({ alignContent: Alignment.Center }) {
        Column() {}
          .width($$.sheet.tileWidth).height($$.sheet.tileHeight)
          .backgroundImage($$.effects.paperTexture, ImageRepeat.XY)
          .backgroundImageSize({ width: TILE, height: TILE })
          .backgroundImagePosition({ x: $$.sheet.phaseX, y: $$.sheet.phaseY })
          .opacity($$.effects.paperTextureOpacity)
          .rotate({ angle: $$.sheet.clockwise ? 90 : 0 })
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
      }
      .width($$.sheet.width).height($$.sheet.height)
      .scale({ x: $$.sheet.scale, y: $$.sheet.scale })
      .translate({ x: $$.sheet.offsetX, y: $$.sheet.offsetY })
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
    }
    .direction(Direction.Ltr)
    .width($$.sheet.width).height($$.sheet.height)
    .position({ x: $$.sheet.x, y: $$.sheet.y })
    .clip(true).zIndex(2).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
  }
}

interface ReaderEmptyPaperParams {
  effects: ReaderImageEffects
}

// Only while there is no measured page/list. Mutually exclusive with sheets.
@Builder
export function ReaderEmptyPaper($$: ReaderEmptyPaperParams): void {
  if (usesFullscreenPaperTexture($$.effects) && $$.effects.paperTexture !== undefined) {
    Column() {}.width('100%').height('100%')
      .backgroundImage($$.effects.paperTexture, ImageRepeat.XY)
      .backgroundImageSize({ width: TILE, height: TILE })
      .opacity($$.effects.paperTextureOpacity)
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
  }
}

/** List coordinates, independent of scrolling. The native space belongs to
 * the preceding row. Only paint bounds change when a raised image crosses it. */
@ObservedV2
export class ReaderPaperStrip {
  index: number = -1
  @Trace origin: number = 0
  @Trace width: number = 1
  @Trace height: number = 1
  @Trace horizontal: boolean = false
  @Trace rtl: boolean = false
  @Trace margin: number = 0
  @Trace gap: number = 0
  @Trace motion: ReaderViewportTransform = new ReaderViewportTransform()

  extent(): number { return this.horizontal ? this.width : this.height }

  // Adjoining strips have the same physical tile coordinate at the seam.
  // Keep the existing anchor when LazyForEach mounts a row on either side.
  join(other: ReaderPaperStrip): void {
    const follows = this.index > other.index
    const gap = follows ? other.gap : this.gap
    this.origin = other.origin + (follows !== this.rtl ? other.extent() + gap : -this.extent() - gap)
  }

  private start(motion: ReaderViewportTransform): number {
    const shift = this.horizontal ? motion.x : motion.y
    return Math.min(this.rtl ? -this.gap : 0, shift - this.extent() * (motion.scale - 1) / 2)
  }

  private end(motion: ReaderViewportTransform): number {
    const shift = this.horizontal ? motion.x : motion.y
    return Math.max(this.rtl ? 0 : this.gap, shift + this.extent() * (motion.scale - 1) / 2)
  }

  sheet(raised: ReaderPaperStrip | undefined, clockwise: boolean = false,
    motion: ReaderViewportTransform = new ReaderViewportTransform()): ReaderPaperSheet {
    let before = -this.start(motion)
    let after = this.end(motion)
    // Clip neighbouring strips at the raised image edge, even for transparent
    // originals. Negative insets trim a strip, including completely hidden rows.
    if (raised !== undefined && raised !== this) {
      const delta = raised.origin - this.origin
      if (delta > 0) {
        after = Math.min(after, delta + raised.start(raised.motion) - this.extent())
      } else {
        before = Math.min(before, -delta - raised.extent() - raised.end(raised.motion))
      }
    }
    return this.horizontal ?
      new ReaderPaperSheet(this.width, this.height, motion, clockwise, before, 0, after, 0, this.origin, 0,
        this.width + 2 * this.gap, this.height) :
      new ReaderPaperSheet(this.width, this.height, motion, clockwise, this.margin, before, this.margin, after,
        this.margin, this.origin, this.width + 2 * this.margin, this.height + 2 * this.gap)
  }
}
