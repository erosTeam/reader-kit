import { ColorMetrics } from '@kit.ArkUI'
import { READER_ENHANCEMENT_ACTIVE_ALPHA, readerEnhancementContentColor } from './ReaderEnhancementContrast'

const ENHANCEMENT_STATUS_ICON_SIZE: number = 14
export const ENHANCEMENT_STATUS_BUTTON_SIZE: number = 22
const ENHANCEMENT_STATUS_IDLE_OPACITY: number = 0.78
const ENHANCEMENT_STATUS_DISABLED_OPACITY: number = 0.39

/** Hosts own processors; reader-kit shows only current presentation state. */
@ComponentV2
export struct ReaderEnhancementStatus {
  @Param processing: boolean = false
  @Param applied: boolean = false
  /** A temporary current-unit override is visually disabled, not hidden. */
  @Param enhancementEnabled: boolean = true
  /** Only an explicitly capable host turns the status leaf into a hot zone. */
  @Param toggleAvailable: boolean = false
  @Param accent: ResourceColor = '#D93646'
  @Param sessionToggleAvailable: boolean = false
  @Event onToggleSession: () => void = () => {}
  @Event onToggle: () => void = () => {}

  private active(): boolean {
    return this.enhancementEnabled && (this.processing || this.applied)
  }

  private activeFill(): string {
    const color = ColorMetrics.resourceColor(this.accent)
    // Keep the adopted theme fill, but let the comic show through. Ink selection
    // accounts for both darkest and lightest content underneath the user-selected 40% fill.
    return ColorMetrics.rgba(color.red, color.green, color.blue, READER_ENHANCEMENT_ACTIVE_ALPHA).color
  }

  private activeInk(): string {
    const color = ColorMetrics.resourceColor(this.accent)
    return readerEnhancementContentColor(color.red, color.green, color.blue)
  }

  @Builder
  private BadgeContents() {
    if (this.enhancementEnabled && this.processing) {
      LoadingProgress().width(ENHANCEMENT_STATUS_ICON_SIZE).height(ENHANCEMENT_STATUS_ICON_SIZE).color(this.activeInk())
    } else {
      SymbolGlyph($r('sys.symbol.AI_hd_rectangle')).fontSize(ENHANCEMENT_STATUS_ICON_SIZE)
        .fontColor([this.active() ? this.activeInk() : Color.White])
        .opacity(this.active() ? 1 : this.enhancementEnabled ? ENHANCEMENT_STATUS_IDLE_OPACITY : ENHANCEMENT_STATUS_DISABLED_OPACITY)
    }
  }

  build() {
    if (this.sessionToggleAvailable) {
      Stack({ alignContent: Alignment.Center }) { this.BadgeContents() }
        .width(ENHANCEMENT_STATUS_BUTTON_SIZE).height(ENHANCEMENT_STATUS_BUTTON_SIZE)
        .borderRadius(ENHANCEMENT_STATUS_BUTTON_SIZE / 2)
        .backgroundColor(this.active() ? this.activeFill() : '#26000000')
        .hitTestBehavior(HitTestMode.Block)
        .priorityGesture(GestureGroup(GestureMode.Exclusive,
          LongPressGesture({ repeat: false }).onAction((): void => { this.onToggleSession() }),
          TapGesture().onAction((): void => { if (this.toggleAvailable) this.onToggle() })))
        .onClick((event: ClickEvent): void => {
          // Touch and mouse clicks are handled by the exclusive gesture group.
          if (this.toggleAvailable && (event.source === SourceType.KEY || event.source === SourceType.Unknown)) this.onToggle()
        })
        .id('rkit-enhancement-status')
    } else {
      Stack({ alignContent: Alignment.Center }) { this.BadgeContents() }
        .width(ENHANCEMENT_STATUS_BUTTON_SIZE).height(ENHANCEMENT_STATUS_BUTTON_SIZE)
        .borderRadius(ENHANCEMENT_STATUS_BUTTON_SIZE / 2)
        .backgroundColor(this.active() ? this.activeFill() : '#26000000')
        .hitTestBehavior(this.toggleAvailable ? HitTestMode.Block : HitTestMode.None)
        .enabled(this.toggleAvailable)
        .onClick((): void => { if (this.toggleAvailable) this.onToggle() })
        .id('rkit-enhancement-status')
    }
  }
}
