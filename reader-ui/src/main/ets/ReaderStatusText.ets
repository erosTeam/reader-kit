import { LengthMetrics } from '@kit.ArkUI'

export const READER_STATUS_INK = '#99FFFFFF'
export const READER_STATUS_OUTLINE = '#80000000'
const READER_STATUS_STROKE_WIDTH_VP = -2.5

/** Outline passive labels against both light and dark artwork. */
@ComponentV2
export struct ReaderStatusText {
  @Require @Param value: string
  @Require @Param fontSize: number
  @Require @Param textId: string
  private controller: TextController = new TextController()

  @Monitor('value', 'fontSize')
  private updateText(): void {
    const styled = new MutableStyledString(this.value, [])
    styled.setStyle({ start: 0, length: this.value.length, styledKey: StyledStringKey.FONT,
      styledValue: new TextStyle({ fontColor: READER_STATUS_INK, fontSize: LengthMetrics.vp(this.fontSize),
        fontWeight: FontWeight.Medium, strokeWidth: LengthMetrics.vp(READER_STATUS_STROKE_WIDTH_VP),
        strokeColor: READER_STATUS_OUTLINE }),
    })
    this.controller.setStyledString(styled)
  }

  build() {
    Text(undefined, { controller: this.controller }).textAlign(TextAlign.Center).maxLines(1)
      .onAppear((): void => { this.updateText() }).id(this.textId)
  }
}
