import { ColorMetrics, FrameCallback } from '@kit.ArkUI'

/**
 * Faithful kit port of the legacy host ReaderLoadingBar + ReaderLoadingStage
 * presentation. Visual constants are kept from the
 * NN/NE ReaderPage implementations (height 4, width 80%, maxWidth 180,
 * radius 2, track alpha 0.2, slider ratio 0.3, progress anim
 * 220ms EaseOut, indeterminate step 900ms, stage spacing 8, label font 14,
 * padding 24): the shared cell reuses the existing product presentation
 * instead of inventing new geometry. Real byte counts show a percentage while
 * receiving data. Unknown lengths and completed transfers with pixels still
 * pending use the indeterminate bar and the current stage label.
 */
const LOADING_PROGRESS_ANIM_DURATION: number = 220
const LOADING_INDETERMINATE_ANIM_DURATION: number = 900
const LOADING_BAR_HEIGHT: number = 4
const LOADING_BAR_WIDTH_PERCENT: string = '80%'
const LOADING_BAR_MAX_WIDTH: number = 180
const LOADING_SLIDER_WIDTH_RATIO: number = 0.3
const LOADING_BAR_RADIUS: number = 2
const LOADING_BAR_BG: ResourceColor = '#33FFFFFF'
const LOADING_BAR_FG: ResourceColor = Color.White
const LOADING_STAGE_SPACE: number = 8
const LOADING_STAGE_PADDING: number = 24
const LOADING_STAGE_FONT: number = 14
const LOADING_TRANSITION_PANEL_COLOR: ResourceColor = '#665F6368'
const LOADING_TRANSITION_PANEL_RADIUS: number = 24
const LOADING_TRANSITION_PANEL_BOTTOM: number = 16

class ReaderLoadingAfterLayout extends FrameCallback {
  private readonly start: () => void

  constructor(start: () => void) {
    super()
    this.start = start
  }

  onIdle(_timeLeftInNano: number): void { this.start() }
}

@ComponentV2
struct ReaderLoadingBar {
  @Param determinate: boolean = false
  @Param ratio: number = 0
  @Param barFillColor: ResourceColor = LOADING_BAR_FG
  @Param barTrackColor: ResourceColor = LOADING_BAR_BG
  @Local trackWidth: number = 0
  @Local private indeterminateVisible: boolean = false
  @Local private indeterminateRunning: boolean = false
  private inViewport: boolean = false
  private animationEpoch: number = 0

  aboutToDisappear(): void {
    this.inViewport = false
    this.syncIndeterminateAnimation()
  }

  @Monitor('determinate')
  private onDeterminateChanged(): void {
    this.syncIndeterminateAnimation()
  }

  private syncIndeterminateAnimation(): void {
    const visible = !this.determinate && this.inViewport && this.trackWidth > 0
    if (visible === this.indeterminateVisible) return
    this.animationEpoch += 1
    this.indeterminateRunning = false
    this.indeterminateVisible = visible
  }

  private startIndeterminateAnimation(): void {
    const epoch = this.animationEpoch
    // Start after the new List row has been laid out. ArkUI owns subsequent
    // turns of the same animation, so each leg needs no JS layout transaction.
    this.getUIContext().postFrameCallback(new ReaderLoadingAfterLayout((): void => {
      if (epoch === this.animationEpoch && this.indeterminateVisible && !this.determinate) {
        this.indeterminateRunning = true
      }
    }))
  }

  private barWidth(): number {
    return this.trackWidth > 0 ? this.trackWidth : LOADING_BAR_MAX_WIDTH
  }

  private sliderWidth(): number {
    return this.barWidth() * LOADING_SLIDER_WIDTH_RATIO
  }

  private clampedRatio(): number {
    if (this.ratio < 0) {
      return 0
    }
    if (this.ratio > 1) {
      return 1
    }
    return this.ratio
  }

  private fillWidth(): number {
    return this.barWidth() * this.clampedRatio()
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      if (this.determinate) {
        Row()
          .width(this.fillWidth())
          .height(LOADING_BAR_HEIGHT)
          .backgroundColor(this.barFillColor)
          .borderRadius(LOADING_BAR_RADIUS)
          .animation({ duration: LOADING_PROGRESS_ANIM_DURATION, curve: Curve.EaseOut })
          .transition(TransitionEffect.IDENTITY)
          .hitTestBehavior(HitTestMode.None)
      } else if (this.indeterminateVisible) {
        Row()
          .width(this.sliderWidth())
          .height(LOADING_BAR_HEIGHT)
          .backgroundColor(this.barFillColor)
          .borderRadius(LOADING_BAR_RADIUS)
          .translate({ x: this.indeterminateRunning ? this.barWidth() - this.sliderWidth() : 0 })
          .animation({ duration: LOADING_INDETERMINATE_ANIM_DURATION, curve: Curve.EaseInOut,
            iterations: -1, playMode: PlayMode.Alternate })
          .transition(TransitionEffect.IDENTITY)
          .hitTestBehavior(HitTestMode.None)
          .onAppear((): void => { this.startIndeterminateAnimation() })
      } else {
        Row()
          .width(this.sliderWidth())
          .height(LOADING_BAR_HEIGHT)
          .backgroundColor(this.barFillColor)
          .borderRadius(LOADING_BAR_RADIUS)
          .transition(TransitionEffect.IDENTITY)
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width(LOADING_BAR_WIDTH_PERCENT)
    .constraintSize({ maxWidth: LOADING_BAR_MAX_WIDTH })
    .height(LOADING_BAR_HEIGHT)
    .backgroundColor(this.barTrackColor)
    .borderRadius(LOADING_BAR_RADIUS)
    .clip(true)
    .hitTestBehavior(HitTestMode.None)
    // Native lists can build and lay out a cached page before it enters the viewport.
    .onVisibleAreaChange([0], (_expanding: boolean, ratio: number): void => {
      this.inViewport = ratio > 0
      this.syncIndeterminateAnimation()
    })
    .onAreaChange((_oldArea: Area, area: Area): void => {
      this.trackWidth = area.width as number
      this.syncIndeterminateAnimation()
    })
  }
}

/**
 * Shared loading presentation, including the legacy panel that keeps loading
 * readable over retained entry pixels. The host retains proxy ownership.
 */
@ComponentV2
export struct ReaderLoadingStage {
  @Consumer('readerKit.disableControlBlur') private disableControlBlur: boolean = false
  @Param label: ResourceStr = ''
  @Param loaded: number = 0
  @Param total: number = 0
  @Param showTransitionBackground: boolean = false
  @Param loadingInk: ResourceColor = LOADING_BAR_FG

  // Plain feedback follows the host canvas. Retained entry pixels keep the
  // existing dark transition panel and light ink, independent of canvas color.
  private loadingForeground(): ResourceColor {
    return this.showTransitionBackground ? LOADING_BAR_FG : this.loadingInk
  }

  private loadingTrack(): ResourceColor {
    const color = ColorMetrics.resourceColor(this.loadingForeground())
    return ColorMetrics.rgba(color.red, color.green, color.blue, 0.2).color
  }

  private hasProgress(): boolean {
    return this.total > 0 && this.loaded < this.total
  }

  private progressRatio(): number {
    return this.hasProgress() ? Math.max(0, this.loaded / this.total) : 0
  }

  private progressPercent(): string {
    // Rounding must not announce completion before receiving the last bytes.
    return `${Math.min(99, Math.round(this.progressRatio() * 100))}%`
  }

  @Builder
  private LoadingElements() {
    ReaderLoadingBar({ determinate: this.hasProgress(), ratio: this.progressRatio(),
      barFillColor: this.loadingForeground(), barTrackColor: this.loadingTrack() })
    Text(this.hasProgress() ? this.progressPercent() : this.label)
      .fontSize(LOADING_STAGE_FONT)
      .fontColor(this.loadingForeground())
      .textAlign(TextAlign.Center)
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private LoadingContent() {
    Column({ space: LOADING_STAGE_SPACE }) {
      this.LoadingElements()
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding(LOADING_STAGE_PADDING)
    .hitTestBehavior(HitTestMode.None)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.showTransitionBackground) {
        Column({ space: LOADING_STAGE_SPACE }) {
          this.LoadingElements()
        }
        .width(LOADING_BAR_WIDTH_PERCENT)
        .constraintSize({ maxWidth: LOADING_BAR_MAX_WIDTH + LOADING_STAGE_PADDING * 2 })
        .hitTestBehavior(HitTestMode.None)
        .alignItems(HorizontalAlign.Center)
        .padding({
          top: LOADING_STAGE_PADDING + LOADING_TRANSITION_PANEL_BOTTOM,
          bottom: LOADING_TRANSITION_PANEL_BOTTOM,
          left: LOADING_STAGE_PADDING,
          right: LOADING_STAGE_PADDING,
        })
        .backgroundBlurStyle(this.disableControlBlur ? BlurStyle.NONE : BlurStyle.BACKGROUND_THIN)
        .backgroundColor(LOADING_TRANSITION_PANEL_COLOR)
        .borderRadius(LOADING_TRANSITION_PANEL_RADIUS)
        .clip(true)
      } else {
        this.LoadingContent()
      }
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
  }
}
