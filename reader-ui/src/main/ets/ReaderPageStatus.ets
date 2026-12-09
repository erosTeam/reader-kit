import { ReaderStatusText } from './ReaderStatusText'
import { ReaderEnhancementStatus } from './ReaderEnhancementStatus'

export const READER_PERSISTENT_STATUS_BOTTOM_MARGIN_VP = 8

/** Passive reading status, outlined for both light and dark original pages. */
@ComponentV2
export struct ReaderPageStatus {
  @Require @Param value: string
  @Param bottomMargin: number = 0
  @Param minHeight: number = 0
  @Param showPageNumber: boolean = true
  @Require @Param pageNumberFontSize: number
  @Param showEnhancement: boolean = false
  @Param enhancementProcessing: boolean = false
  @Param enhancementApplied: boolean = false
  @Param enhancementEnabled: boolean = true
  @Param enhancementToggleAvailable: boolean = false
  @Param enhancementSessionToggleAvailable: boolean = false
  @Event onToggleEnhancementSession: () => void = () => {}
  @Param accent: ResourceColor = '#D93646'
  @Event onToggleEnhancement: () => void = () => {}

  build() {
    Row({ space: 4 }) {
      if (this.showPageNumber) {
        ReaderStatusText({ value: this.value, fontSize: this.pageNumberFontSize, textId: 'rkit-persistent-page' })
      }
      if (this.showEnhancement) {
        ReaderEnhancementStatus({ processing: this.enhancementProcessing,
          applied: this.enhancementApplied, enhancementEnabled: this.enhancementEnabled,
          toggleAvailable: this.enhancementToggleAvailable, accent: this.accent,
          sessionToggleAvailable: this.enhancementSessionToggleAvailable,
          onToggleSession: (): void => { this.onToggleEnhancementSession() },
          onToggle: (): void => { this.onToggleEnhancement() } })
      }
    }.width('100%').justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
      .constraintSize({ minHeight: this.minHeight })
      .margin({ bottom: this.bottomMargin })
      .hitTestBehavior((this.enhancementToggleAvailable || this.enhancementSessionToggleAvailable) ? HitTestMode.Transparent : HitTestMode.None)
  }
}
