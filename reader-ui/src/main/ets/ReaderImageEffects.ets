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
  paperColorFilter: ColorFilter | undefined = undefined
  paperTextureOpacity: number = 0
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
