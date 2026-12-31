export const READER_PAPER_TEXTURE_TILE_SIZE: number = 192

/** Optional display-only effects. No cache, asset, gesture or policy ownership. */
export class ReaderImageEffects {
  hdrBrightness: boolean = false
  grayscale: boolean = false
  inverted: boolean = false
  tint: boolean = false
  tintColor: ResourceColor = Color.Transparent
  blendMode: BlendMode = BlendMode.SRC_OVER
  dimOpacity: number = 0
  paperTexture: ResourceStr | undefined = undefined
  paperToneColor: ResourceColor | undefined = undefined
  paperToneChannels: number[] | undefined = undefined
  paperColorFilter: ColorFilter | undefined = undefined
  paperTextureOpacity: number = 0
}

/** Quantize once so white image pixels and the modulated white canvas share the same bytes. */
export function resolvePaperToneChannels(tone: number[], strength: number): number[] {
  const amount = strength > 0 ? Math.min(1, strength) : 0
  const channels: number[] = []
  for (let i = 0; i < 3; i++) {
    const raw = tone[i]
    const channel = Number.isFinite(raw) ? Math.max(0, Math.min(255, raw)) : 0
    channels.push(Math.round(255 * (1 - amount * (1 - channel / 255))))
  }
  return channels
}

export function applyReaderPaperTone(effects: ReaderImageEffects, tone: number[] | undefined, strength: number): void {
  if (tone === undefined || tone.length < 3 || !(strength > 0) ||
    !Number.isFinite(tone[0]) || !Number.isFinite(tone[1]) || !Number.isFinite(tone[2])) {
    effects.paperToneColor = undefined
    effects.paperToneChannels = undefined
    effects.paperColorFilter = undefined
    return
  }
  const rgb = resolvePaperToneChannels(tone, strength)
  effects.paperToneChannels = rgb
  effects.paperToneColor = `rgb(${rgb[0]},${rgb[1]},${rgb[2]})`
  effects.paperColorFilter = new ColorFilter([
    rgb[0] / 255, 0, 0, 0, 0,
    0, rgb[1] / 255, 0, 0, 0,
    0, 0, rgb[2] / 255, 0, 0,
    0, 0, 0, 1, 0,
  ])
}

/** Hosts supplying only a filter retain the original image-local fibers. */
export function usesFullscreenPaperTexture(effects: ReaderImageEffects): boolean {
  return effects.paperTexture !== undefined && effects.paperTextureOpacity > 0 && effects.paperToneColor !== undefined
}

/** A per-image modifier keeps paper tone scoped to the decoded source. */
export class ReaderImageColorModifier implements AttributeModifier<ImageAttribute> {
  static readonly none: ReaderImageColorModifier = new ReaderImageColorModifier()
  private readonly filter: ColorFilter | undefined

  constructor(filter?: ColorFilter) {
    this.filter = filter
  }

  applyNormalAttribute(attribute: ImageAttribute): void {
    if (this.filter !== undefined) attribute.colorFilter(this.filter)
  }
}

interface ReaderImageEffectOverlayParams {
  effects: ReaderImageEffects
}

@Builder
export function ReaderImageEffectOverlays($$: ReaderImageEffectOverlayParams): void {
  if ($$.effects.tint) {
    Column() {}.width('100%').height('100%').backgroundColor($$.effects.tintColor)
      .blendMode($$.effects.blendMode).hitTestBehavior(HitTestMode.None)
  }
  if ($$.effects.dimOpacity > 0) {
    Column() {}.width('100%').height('100%').backgroundColor(Color.Black)
      .opacity($$.effects.dimOpacity).hitTestBehavior(HitTestMode.None)
  }
}

/** Isolate blending to drawable pixels; loading, chrome and status remain siblings. */
@ComponentV2
export struct ReaderImageEffectsLayer {
  @Param effects: ReaderImageEffects = new ReaderImageEffects()
  @BuilderParam content: () => void

  build() {
    Stack() {
      Stack() {
        this.content()
      }.width('100%').height('100%')
        .grayscale(this.effects.grayscale ? 1 : 0)
        .invert(this.effects.inverted ? 1 : 0)
      ReaderImageEffectOverlays({ effects: this.effects })
    }.width('100%').height('100%')
      .blendMode(BlendMode.SRC_OVER, this.effects.tint ? BlendApplyType.OFFSCREEN : BlendApplyType.FAST)
  }
}
