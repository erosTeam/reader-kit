import { ReaderChromeAppearance, DEFAULT_READER_CHROME_APPEARANCE } from './ReaderChromeAppearance'
import { ReaderModeControlParams } from './ReaderModeControl'
import { ReaderAutoReadControlParams } from './ReaderAutoReadPolicy'
import { ReaderPagedSnapshot, ReaderPagedFrame, ReaderDisplayPolicy, ReaderUnitKey,
  ReaderImageMenuTarget, ReaderImageSaveChoice, ReaderImageSaveTarget, ReaderImageShareTarget } from '@reader-kit/core'
import { Binding, FrameCallback, UIUtils, uiMaterial } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import { SymbolGlyphModifier } from '@kit.ArkUI'
import { ReaderHostAction, ReaderHostActionBadge } from './ReaderHostAction'
import { readerElementKey } from './ReaderElementKey'
import { ReaderEnhancementStatus } from './ReaderEnhancementStatus'
import { ReaderTitleParams } from './ReaderTitleParams'

export class ReaderImageMenuRequest {
  readonly x: number
  readonly y: number
  readonly target?: ReaderImageMenuTarget
  readonly pressedFrame?: ReaderPagedFrame

  constructor(x: number, y: number, target?: ReaderImageMenuTarget, pressedFrame?: ReaderPagedFrame) {
    this.x = x
    this.y = y
    this.target = target
    this.pressedFrame = pressedFrame
  }
}

class ReaderActionMenu {
  readonly id: number
  readonly request: ReaderImageMenuRequest | null
  appeared: boolean = false
  sharePending: boolean = false

  constructor(id: number, request: ReaderImageMenuRequest | null) {
    this.id = id
    this.request = request
  }
}

const CHROME_ACTION_TOUCH_SIZE: number = 44
const CHROME_ACTION_SYMBOL_SIZE: number = 22
const CHROME_SHOW_DURATION_MS: number = 240
const CHROME_HIDE_DURATION_MS: number = 200

export type ReaderRuntimePolicyIntent = 'layout' | 'direction' | 'reading_mode' | 'spread_layout' |
  'first_page_alone' | 'split_wide_pages'

// Zero-radius effects lose their tint. Paint the same translucent fill directly
// when blur is disabled, leaving the content and controls at full opacity.
const CHROME_BAR_TINT: ResourceColor = '#B3000000'

export function readerChromeBarBackgroundEffect(): BackgroundEffectOptions {
  return {
    radius: 10,
    saturation: 1.0,
    brightness: 1.0,
    color: CHROME_BAR_TINT,
  }
}

export function readerChromeBarHitTestBehavior(): HitTestMode {
  return deviceInfo.sdkApiVersion >= 20 ? HitTestMode.BLOCK_HIERARCHY : HitTestMode.Default
}

class ReaderSliderMaterial implements AttributeModifier<SliderAttribute> {
  private disableBlur: boolean

  constructor(disableBlur: boolean) {
    this.disableBlur = disableBlur
  }

  applyNormalAttribute(slider: SliderAttribute): void {
    if (deviceInfo.apiAvailable('26.0.0')) slider.systemMaterial(this.disableBlur ? uiMaterial.Material.empty : undefined)
  }
}

const PLAIN_SLIDER = new ReaderSliderMaterial(true)
const SYSTEM_SLIDER = new ReaderSliderMaterial(false)

class ReaderSubmenuSurface implements AttributeModifier<MenuAttribute> {
  private readonly options: MenuOptions

  constructor(options: MenuOptions) {
    this.options = options
  }

  applyNormalAttribute(menu: MenuAttribute): void {
    menu.backgroundColor(this.options.backgroundColor)
    menu.backgroundBlurStyle(this.options.backgroundBlurStyle, this.options.backgroundBlurStyleOptions)
    if (deviceInfo.apiAvailable('26.0.0')) menu.systemMaterial(this.options.systemMaterial)
  }
}

class ReaderChromeFadeFrame extends FrameCallback {
  private readonly run: () => void
  constructor(run: () => void) {
    super()
    this.run = run
  }
  onFrame(_frameTimeInNano: number): void { this.run() }
}

/** Default overlay chrome. It emits intentions; it never opens a catalog or writes preferences. */
@ComponentV2
export struct ReaderChrome {
  @Param appearance: ReaderChromeAppearance = DEFAULT_READER_CHROME_APPEARANCE
  @Param hostModeControlAvailable: boolean = false
  @BuilderParam modeControl: (params: ReaderModeControlParams) => void = this.EmptyModeControl
  @Param hostTitleControlAvailable: boolean = false
  @BuilderParam titleControl: (params: Binding<ReaderTitleParams>) => void = this.EmptyTitleControl
  @Require @Param snapshot: ReaderPagedSnapshot
  @Param active: boolean = true
  @Param visible: boolean = true
  @Param thumbnailRailMounted: boolean = false
  @Param thumbnailRailExpanded: boolean = false
  @Param thumbnailRailHeight: number = 156
  @BuilderParam thumbnailRail: () => void = this.EmptyThumbnailRail
  @Param topInset: number = 0
  @Param bottomInset: number = 0
  @Param accent: ResourceColor = '#D93646'
  @Param thumbnailsVisible: boolean = false
  @Param shareAvailable: boolean = false
  @Param shareBusy: boolean = false
  @Param saveAvailable: boolean = false
  @Param saveBusy: boolean = false
  @Param hostAutoReadControlAvailable: boolean = false
  @BuilderParam autoReadControl: (params: ReaderAutoReadControlParams) => void = this.EmptyAutoReadControl
  @Param autoReadAvailable: boolean = false
  @Param cropAvailable: boolean = false
  @Param enhancementVisible: boolean = false
  @Param enhancementProcessing: boolean = false
  @Param enhancementApplied: boolean = false
  @Param enhancementEnabled: boolean = true
  @Param enhancementToggleAvailable: boolean = false
  @Param enhancementSessionToggleAvailable: boolean = false
  @Event onToggleEnhancementSession: () => void = () => {}
  @Event onToggleEnhancement: () => void = () => {}
  @Event onCrop: () => void = () => {}
  @Param originalAvailable: boolean = false
  @Event onOriginal: (frames: ReaderPagedFrame[], unit: ReaderUnitKey, navigation: number, enabled: boolean) => void = () => {}
  @Param autoReadEnabled: boolean = false
  @Event onAutoRead: () => void = () => {}
  @Event onSetAutoRead: (enabled: boolean) => void = () => {}
  @Event onSave: (choice: ReaderImageSaveChoice, target?: ReaderImageMenuTarget) => void = () => {}
  @Param informationBusy: boolean = false
  @Param informationPreparing: boolean = false
  @Param informationAvailable: boolean = false
  @Param reloadAvailable: boolean = true
  @Param zoomResetAvailable: boolean = false
  @Event onResetZoom: (source: ReaderUnitKey, navigation: number) => void = () => {}
  @Event onReload: (frame: ReaderPagedFrame, unit: ReaderUnitKey, topology: number, navigation: number,
    itemKey: string) => void = () => {}
  @Param chapterNavigationAvailable: boolean = false
  @Param chapterNavigationBusy: boolean = false
  @Event onChapter: (direction: 'previous' | 'next', source: ReaderUnitKey) => void = () => {}
  @Param hostSettingsAvailable: boolean = false
  @Event onHostSettings: () => void = () => {}
  @Param externalOpenAvailable: boolean = false
  @Event onExternalOpen: (source: ReaderUnitKey) => void = () => {}
  @Param hostActions: ReaderHostAction[] = []
  @Event onHostAction: (id: string, source: ReaderUnitKey, navigation: number, sourceIndex: number, target?: ReaderImageMenuTarget) => void = () => {}
  /** Optional host-owned center control. reader-kit owns only placement and stale target validation. */
  @Param hostCenterActionAvailable: boolean = false
  @Param hostCenterActionLabel: ResourceStr = ''
  @Event onHostCenterAction: (source: ReaderUnitKey, navigation: number) => void = () => {}
  @Event onInformation: (frame: ReaderPagedFrame, target?: ReaderImageMenuTarget) => void = () => {}
  @Event onShare: (target?: ReaderImageMenuTarget) => void = () => {}
  @Param imageMenuRequest: ReaderImageMenuRequest | null = null
  @Event resolveImageMenuTarget: (target: ReaderImageMenuTarget) => ReaderPagedSnapshot | null = () => null
  @Event onImageMenuRejected: (request: ReaderImageMenuRequest) => void = () => {}
  @Event onThumbnails: () => void = () => {}
  @Event onMenuVisible: (visible: boolean, imageMenu?: boolean) => void = () => {}
  @Event onClose: () => void = () => {}
  @Event onPolicy: (policy: ReaderDisplayPolicy, intent: ReaderRuntimePolicyIntent) => void = () => {}
  @Event onShiftSpread: (unit: ReaderUnitKey, topology: number, navigation: number) => void = () => {}
  @Event onSeek: (index: number, unit: ReaderUnitKey, navigation: number) => void = () => {}
  @Event onPreview: (index: number, unit: ReaderUnitKey | null, navigation: number) => void = () => {}
  @Event onMountedChange: (mounted: boolean) => void = () => {}
  @Event onFadeOutComplete: () => void = () => {}
  @Local private preview: number = -1
  @Local private moreShown: boolean = false
  @Local private imageMenuShown: boolean = false
  @Local private actionMenu: ReaderActionMenu | null = null
  @Local private moreOptions: MenuOptions = {}
  @Local private imageOptions: MenuOptions = {}
  @Local private imageContextOptions: ContextMenuOptions | undefined = undefined
  @Local private moreMenuTextColor: ResourceColor = $r('sys.color.font_primary')
  @Local private saveMenuShown: boolean = false
  @Local private originalMenuShown: boolean = false
  @Local private chromeOpacity: number = 1
  @Local private chromeLayerVisible: boolean = true
  private fadeEpoch: number = 0
  private originalFrames: ReaderPagedFrame[] = []
  private originalUnit: ReaderUnitKey | null = null
  private originalNavigation: number = -1
  private saveLeft: ReaderImageSaveTarget | null = null
  private saveRight: ReaderImageSaveTarget | null = null
  private saveBoth: ReaderImageSaveTarget | null = null
  private saveLeftIndex: number = -1
  private saveRightIndex: number = -1
  private seekUnit: ReaderUnitKey | null = null
  private seekNavigation: number = -1
  private moreUnit: ReaderUnitKey | null = null
  private moreTopology: number = -1
  private moreNavigation: number = -1
  private nextActionMenuId: number = 0

  private openMenu(imageOnly: boolean): void {
    if (this.moreShown || this.imageMenuShown) return
    const request = imageOnly ? this.imageMenuRequest : null
    if (imageOnly && request === null) return
    const menu = new ReaderActionMenu(++this.nextActionMenuId, request)
    const options: MenuOptions = {
      placement: imageOnly ? Placement.BottomLeft : Placement.BottomRight,
      aboutToAppear: (): void => {
        if (this.actionMenu?.id !== menu.id) return
        menu.appeared = true
        this.onMenuVisible(true, imageOnly)
      },
      onDisappear: (): void => { this.finishMoreMenu(menu) },
    }
    this.moreUnit = this.snapshot.unit?.key.copy() ?? null
    this.moreTopology = this.snapshot.topologyRevision
    this.moreNavigation = this.snapshot.navigationRevision
    // Resolve host colors before the native popup enters its own theme context.
    this.moreMenuTextColor = this.appearance.resolveMoreMenuTextColor?.() ?? $r('sys.color.font_primary')
    this.actionMenu = menu
    if (imageOnly) {
      this.imageOptions = this.menuOptions(options)
      this.imageContextOptions = this.pressedImageOptions(menu, options)
      this.imageMenuShown = true
    } else {
      this.moreOptions = this.menuOptions(options)
      this.moreShown = true
    }
  }

  private pressedImageOptions(menu: ReaderActionMenu, lifecycle: MenuOptions): ContextMenuOptions | undefined {
    const resolve = this.appearance.resolveImageContextMenuOptions
    if (resolve === undefined || menu.request === null || deviceInfo.sdkApiVersion < 23) return undefined
    return resolve({
      placement: Placement.BottomLeft,
      aboutToAppear: lifecycle.aboutToAppear,
      onDisappear: lifecycle.onDisappear,
      hapticFeedbackMode: HapticFeedbackMode.ENABLED,
      modalMode: ModalMode.TARGET_WINDOW,
      mask: {
        // The reader owns the visual focus transition. Keep the native mask
        // for dismissal without applying a second visual backdrop.
        color: Color.Transparent,
        backgroundBlurStyle: BlurStyle.NONE,
      },
    })
  }

  @Monitor('imageMenuRequest')
  onImageMenuRequested(): void {
    const request = this.imageMenuRequest
    if (request === null) {
      const menu = this.actionMenu
      if (menu !== null && menu.request !== null) {
        // A cancelled binding may never appear. Ignore its late native callbacks.
        menu.sharePending = false
        this.finishMoreMenu(menu)
      }
      return
    }
    if (this.active && !this.moreShown && !this.imageMenuShown &&
      (request.target === undefined || this.resolveImageMenuTarget(request.target) !== null)) this.openMenu(true)
    else this.onImageMenuRejected(request)
  }

  private menuImageTarget(): ReaderImageMenuTarget | undefined {
    return this.actionMenu?.request?.target
  }

  private menuSelectionCurrent(menu: ReaderActionMenu): boolean {
    // Native items can deliver a click after dismissal or after a different popup
    // opens. The callback belongs to its own presentation and pressed image.
    return this.actionMenu?.id === menu.id &&
      (menu.request === null ? this.moreShown : this.imageMenuShown) && this.menuTargetCurrent(menu.request?.target)
  }

  private menuImageSnapshot(): ReaderPagedSnapshot | null {
    const target = this.menuImageTarget()
    return target === undefined ? this.snapshot : this.resolveImageMenuTarget(target)
  }

  private menuTargetCurrent(target: ReaderImageMenuTarget | undefined = this.menuImageTarget()): boolean {
    return this.active && this.snapshot.phase === 'ready' && this.moreUnit !== null &&
      this.snapshot.unit?.key.equals(this.moreUnit) === true &&
      this.snapshot.topologyRevision === this.moreTopology && this.snapshot.navigationRevision === this.moreNavigation &&
      (target === undefined ? this.pressedFrameCurrent() : this.resolveImageMenuTarget(target) !== null)
  }

  private pressedFrameCurrent(): boolean {
    const frame = this.actionMenu?.request?.pressedFrame
    return frame === undefined || this.snapshot.frames.some((value: ReaderPagedFrame): boolean =>
      value.slotId === frame.slotId && value.part.fragment === frame.part.fragment &&
      value.asset.assetRequestId === frame.asset.assetRequestId && value.asset.phase === 'displayed')
  }

  private dismissActionMenu(): void {
    this.moreShown = false
    this.imageMenuShown = false
  }


  @Monitor('snapshot', 'active')
  onSnapshotChanged(): void {
    const menu = this.actionMenu
    if (menu !== null && (!this.active || this.moreUnit !== null &&
      (this.snapshot.unit?.key.equals(this.moreUnit) !== true ||
        this.snapshot.topologyRevision !== this.moreTopology ||
        this.snapshot.navigationRevision !== this.moreNavigation) ||
      menu.request !== null && !this.menuTargetCurrent())) {
      menu.sharePending = false
      this.dismissActionMenu()
      if (menu.request !== null && !menu.appeared) {
        // A bind invalidated before the popup appears can have no dismissal
        // event. Release only the focus that belonged to this request.
        this.actionMenu = null
        this.onImageMenuRejected(menu.request)
      }
    }
    if (this.originalMenuShown && (!this.active || !this.originalTargetsCurrent())) this.originalMenuShown = false
    if (this.saveMenuShown && (!this.active || !this.saveTargetsCurrent())) this.saveMenuShown = false
    if (!this.active || this.snapshot.phase !== 'ready' ||
      this.seekUnit !== null && (!this.snapshot.unit?.key.equals(this.seekUnit) ||
        this.snapshot.navigationRevision !== this.seekNavigation)) this.cancelSeek()
  }

  aboutToAppear(): void {
    this.chromeOpacity = this.visible ? 1 : 0
    this.chromeLayerVisible = this.visible
    this.onMountedChange(true)
  }

  @Monitor('visible')
  onVisibleChanged(): void {
    const epoch = ++this.fadeEpoch
    if (this.visible) {
      const wasHidden = !this.chromeLayerVisible
      this.chromeLayerVisible = true
      const startFadeIn = (): void => {
        if (epoch !== this.fadeEpoch || !this.visible) return
        this.getUIContext().animateTo({ duration: CHROME_SHOW_DURATION_MS, curve: Curve.EaseOut }, (): void => {
          this.chromeOpacity = 1
        })
      }
      if (wasHidden) {
        this.chromeOpacity = 0
        this.getUIContext().postFrameCallback(new ReaderChromeFadeFrame(startFadeIn))
      } else {
        startFadeIn()
      }
    } else {
      if (this.moreShown) this.moreShown = false
      if (this.originalMenuShown) this.originalMenuShown = false
      if (this.saveMenuShown) this.saveMenuShown = false
      if (this.actionMenu !== null) this.actionMenu.sharePending = false
      this.cancelSeek()
      this.onMenuVisible(false)
      if (!this.chromeLayerVisible) {
        this.chromeOpacity = 0
        this.onFadeOutComplete()
        return
      }
      this.getUIContext().postFrameCallback(new ReaderChromeFadeFrame((): void => {
        if (epoch !== this.fadeEpoch || this.visible) return
        this.getUIContext().animateTo({
          duration: CHROME_HIDE_DURATION_MS,
          curve: Curve.EaseIn,
          onFinish: (): void => {
            if (epoch === this.fadeEpoch && !this.visible) {
              this.chromeLayerVisible = false
              this.onFadeOutComplete()
            }
          },
        }, (): void => {
          this.chromeOpacity = 0
        })
      }))
    }
  }

  aboutToDisappear(): void {
    this.fadeEpoch += 1
    this.onMountedChange(false)
    this.actionMenu = null
    this.dismissActionMenu()
    this.cancelSeek(); this.onMenuVisible(false)
  }

  private cancelSeek(): void {
    const hadPreview = this.seekUnit !== null
    this.preview = -1; this.seekUnit = null; this.seekNavigation = -1
    if (hadPreview) this.onPreview(-1, null, -1)
  }
  private count(): number { return this.snapshot.unit?.pageCount ?? 0 }
  private page(): number { return this.count() > 0 ? (this.snapshot.anchor?.sourceIndexHint ?? 0) + 1 : 0 }
  private value(): number { return this.preview >= 1 ? this.preview : this.page() }

  private beginSeek(): void {
    if (!this.active || this.snapshot.phase !== 'ready' || this.snapshot.unit === null) return
    this.seekUnit = this.snapshot.unit.key.copy()
    this.seekNavigation = this.snapshot.navigationRevision
  }

  private commitSeek(value: number): void {
    const unit = this.seekUnit
    const navigation = this.seekNavigation
    const current = this.active && this.snapshot.phase === 'ready' && unit !== null &&
      this.snapshot.unit?.key.equals(unit) && this.snapshot.navigationRevision === navigation
    if (current && unit !== null) this.onSeek(Math.round(value) - 1, unit, navigation)
    this.cancelSeek()
  }

  private sliderChanged(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin) this.beginSeek()
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      if (this.seekUnit !== null && this.preview !== Math.round(value)) {
        this.preview = Math.round(value)
        this.onPreview(this.preview - 1, this.seekUnit.copy(), this.seekNavigation)
      }
    } else if (mode === SliderChangeMode.Click) {
      if (this.seekUnit === null) this.beginSeek()
      this.commitSeek(value)
    } else if (mode === SliderChangeMode.End) this.commitSeek(value)
  }

  private setLayout(layout: 'single' | 'spread' | 'continuous', axis: 'horizontal' | 'vertical' = 'horizontal'): void {
    const policy = this.snapshot.policy.copy()
    policy.layout = layout
    policy.automaticPaging = false
    policy.pagingAxis = axis
    this.onPolicy(policy, 'layout')
  }

  @Builder
  private EmptyModeControl(_params: ReaderModeControlParams) {}

  @Builder
  private EmptyAutoReadControl(_params: ReaderAutoReadControlParams) {}

  @Builder
  private EmptyTitleControl(_params: Binding<ReaderTitleParams>) {}

  @Builder
  private EmptyThumbnailRail() {}

  private toggleSpreadLayout(): void {
    const policy = this.snapshot.policy.copy()
    if (policy.layout !== 'spread') return
    policy.spreadLayout = policy.spreadLayout === 'joined' ? 'split' : 'joined'
    this.onPolicy(policy, 'spread_layout')
  }

  private canOriginal(frame: ReaderPagedFrame): boolean {
    const current = this.snapshot.frames.find(value => value.slotId === frame.slotId && value.asset.requestId === frame.asset.requestId)
    return current !== undefined && current.asset.kind === 'original' && (current.asset.variant === 'original' ||
      current.asset.phase === 'displayed' && current.asset.originalAvailable)
  }

  private originalTargetsCurrent(): boolean {
    return this.originalUnit !== null && this.snapshot.unit?.key.equals(this.originalUnit) === true &&
      this.originalNavigation === this.snapshot.navigationRevision &&
      this.originalFrames.length === this.snapshot.frames.length && this.originalFrames.every(frame =>
        this.snapshot.frames.some(current => current.slotId === frame.slotId &&
          current.asset.requestId === frame.asset.requestId))
  }

  private openOriginal(): void {
    if (!this.active || this.snapshot.originalPreparing || this.saveBusy || this.shareBusy || this.informationBusy ||
      this.snapshot.unit === null || !this.snapshot.frames.some(frame => this.canOriginal(frame))) return
    this.originalFrames = this.snapshot.frames.slice()
    this.originalUnit = this.snapshot.unit.key.copy()
    this.originalNavigation = this.snapshot.navigationRevision
    if (this.originalFrames.length > 1) { this.saveMenuShown = false; this.originalMenuShown = true }
    else this.selectOriginal(this.originalFrames)
  }

  private selectOriginal(frames: ReaderPagedFrame[]): void {
    this.originalMenuShown = false
    if (!this.active || this.snapshot.originalPreparing || !this.originalTargetsCurrent() || this.originalUnit === null ||
      frames.length === 0 || !frames.every(frame => this.canOriginal(frame))) return
    this.onOriginal(frames, this.originalUnit.copy(), this.originalNavigation,
      !frames.every(frame => frame.asset.variant === 'original'))
  }

  @Builder
  private OriginalMenu() {
    Menu() {
      ForEach(this.originalFrames, (frame: ReaderPagedFrame, index: number) => {
        MenuItem({ content: index === 0 ? $r('app.string.rkit_info_left', frame.part.sourceIndex + 1) :
          $r('app.string.rkit_info_right', frame.part.sourceIndex + 1),
          symbolEndIcon: frame.asset.variant === 'original' ? new SymbolGlyphModifier($r('sys.symbol.checkmark')) : undefined })
          .id(`rkit-original-source-${frame.part.sourceIndex}`).enabled(this.canOriginal(frame))
          .onClick((): void => { this.selectOriginal([frame]) })
      }, (frame: ReaderPagedFrame): string => `${frame.slotId}`)
      MenuItem({ content: this.originalFrames.every(frame => frame.asset.variant === 'original') ?
        $r('app.string.rkit_original_disable_both') : $r('app.string.rkit_original_enable_both') })
        .id('rkit-original-both').enabled(this.originalFrames.every(frame => this.canOriginal(frame)))
        .onClick((): void => { this.selectOriginal(this.originalFrames) })
    }
  }

  private saveTarget(choice: ReaderImageSaveChoice): ReaderImageSaveTarget | null {
    return ReaderImageSaveTarget.from(this.snapshot, choice)
  }

  private saveTargetsCurrent(): boolean {
    const left = this.saveTarget('left'), right = this.saveTarget('right')
    return (this.saveLeft === null ? left === null : left !== null && this.saveLeft.equals(left)) &&
      (this.saveRight === null ? right === null : right !== null && this.saveRight.equals(right))
  }

  private openSave(): void {
    if (!this.active || this.saveBusy || this.shareBusy || this.informationBusy || this.snapshot.originalPreparing) return
    if (this.snapshot.policy.layout === 'spread' && this.snapshot.frames.length === 2) {
      this.saveLeftIndex = this.snapshot.frames[0].part.sourceIndex
      this.saveRightIndex = this.snapshot.frames[1].part.sourceIndex
      this.saveLeft = this.saveTarget('left')
      this.saveRight = this.saveTarget('right')
      this.saveBoth = this.saveTarget('both')
      this.saveMenuShown = this.saveLeft !== null || this.saveRight !== null
    } else if (this.saveTarget('current') !== null) this.onSave('current')
  }

  private selectSave(choice: ReaderImageSaveChoice, expected: ReaderImageSaveTarget | null): void {
    this.saveMenuShown = false
    const current = this.saveTarget(choice)
    if (this.active && !this.saveBusy && !this.shareBusy && !this.informationBusy && !this.snapshot.originalPreparing &&
      expected !== null && current !== null && expected.equals(current)) this.onSave(choice)
  }

  @Builder
  private SaveMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.rkit_info_left', this.saveLeftIndex + 1) })
        .id('rkit-save-left').enabled(this.saveLeft !== null)
        .onClick((): void => { this.selectSave('left', this.saveLeft) })
      MenuItem({ content: $r('app.string.rkit_info_right', this.saveRightIndex + 1) })
        .id('rkit-save-right').enabled(this.saveRight !== null)
        .onClick((): void => { this.selectSave('right', this.saveRight) })
      MenuItem({ content: $r('app.string.rkit_save_both') })
        .id('rkit-save-both').enabled(this.saveBoth !== null)
        .onClick((): void => { this.selectSave('both', this.saveBoth) })
    }
  }

  private informationFrames(): ReaderPagedFrame[] {
    return (this.menuImageSnapshot()?.frames ?? []).filter((frame: ReaderPagedFrame): boolean =>
      frame.asset.kind === 'original' && frame.asset.phase === 'displayed' && frame.asset.informationAvailable)
  }

  private currentInformationFrame(slotId: number): ReaderPagedFrame | undefined {
    return this.informationFrames().find(frame => frame.slotId === slotId)
  }

  private selectInformation(frame: ReaderPagedFrame, menu: ReaderActionMenu): void {
    if (!this.menuSelectionCurrent(menu)) return
    const current = this.currentInformationFrame(frame.slotId)
    const target = this.menuImageTarget()
    this.dismissActionMenu()
    if (current !== undefined) this.onInformation(current, target)
  }

  private currentReloadFrame(slotId: number): ReaderPagedFrame | undefined {
    return this.snapshot.frames.find(frame => frame.slotId === slotId && frame.asset.page !== null &&
      (frame.asset.phase === 'displayed' || frame.asset.phase === 'failed'))
  }

  private selectReload(frame: ReaderPagedFrame): void {
    const current = this.currentReloadFrame(frame.slotId)
    const source = this.moreUnit
    const topology = this.moreTopology
    const navigation = this.moreNavigation
    const itemKey = this.snapshot.displayKeys[this.snapshot.displayIndex] ?? ''
    this.moreShown = false
    if (this.active && this.reloadAvailable && current !== undefined && source !== null && itemKey.length > 0 &&
      this.snapshot.phase === 'ready' && this.snapshot.unit?.key.equals(source) &&
      this.snapshot.topologyRevision === topology && this.snapshot.navigationRevision === navigation) {
      this.onReload(current, source.copy(), topology, navigation, itemKey)
    }
  }

  private selectChapter(direction: 'previous' | 'next'): void {
    const source = this.moreUnit
    const available = direction === 'previous' ? this.snapshot.canPreviousUnit : this.snapshot.canNextUnit
    this.moreShown = false
    if (this.active && this.chapterNavigationAvailable && !this.chapterNavigationBusy && available &&
      this.snapshot.phase === 'ready' && source !== null && this.snapshot.unit?.key.equals(source)) {
      this.onChapter(direction, source.copy())
    }
  }

  private selectExternalOpen(): void {
    const source = this.moreUnit
    this.moreShown = false
    if (this.active && this.externalOpenAvailable && this.snapshot.phase === 'ready' && source !== null &&
      this.snapshot.unit?.key.equals(source)) this.onExternalOpen(source.copy())
  }

  private selectResetZoom(): void {
    const source = this.moreUnit
    const navigation = this.moreNavigation
    this.moreShown = false
    if (this.active && this.zoomResetAvailable && this.snapshot.phase === 'ready' && source !== null &&
      this.snapshot.unit?.key.equals(source) && this.snapshot.navigationRevision === navigation) {
      this.onResetZoom(source.copy(), navigation)
    }
  }

  private selectHostAction(action: ReaderHostAction, menu: ReaderActionMenu): void {
    if (!this.menuSelectionCurrent(menu)) return
    const target = this.menuImageTarget()
    const snapshot = this.menuImageSnapshot()
    const source = target === undefined ? this.moreUnit : snapshot?.unit?.key ?? null
    const sourceIndex = snapshot?.anchor?.sourceIndexHint ?? -1
    const valid = this.hostActionEnabled(action) && source !== null && sourceIndex >= 0
    this.dismissActionMenu()
    if (valid && source !== null) this.onHostAction(action.id, source.copy(), this.moreNavigation, sourceIndex, target)
  }

  private selectHostCenterAction(source: ReaderUnitKey, navigation: number): void {
    if (this.active && this.hostCenterActionAvailable && this.snapshot.phase === 'ready' &&
      this.snapshot.unit?.key.equals(source) === true && this.snapshot.navigationRevision === navigation) {
      this.onHostCenterAction(source.copy(), navigation)
    }
  }

  @Builder
  private InformationChoice(menu: ReaderActionMenu) {
    Menu() {
      ForEach(this.snapshot.frames, (frame: ReaderPagedFrame, index: number) => {
        MenuItem({ content: index === 0 ? $r('app.string.rkit_info_left', frame.part.sourceIndex + 1) :
          $r('app.string.rkit_info_right', frame.part.sourceIndex + 1) })
          .enabled(this.currentInformationFrame(frame.slotId) !== undefined)
          .id(`rkit-info-source-${frame.part.sourceIndex}`)
          .onClick((): void => { this.selectInformation(frame, menu) })
      }, (frame: ReaderPagedFrame): string => `${frame.slotId}`)
    }.attributeModifier(this.submenuSurface())
  }

  @Builder
  private ReloadChoice(menu: ReaderActionMenu) {
    Menu() {
      ForEach(this.snapshot.frames, (frame: ReaderPagedFrame, index: number) => {
        MenuItem({ content: index === 0 ? $r('app.string.rkit_info_left', frame.part.sourceIndex + 1) :
          $r('app.string.rkit_info_right', frame.part.sourceIndex + 1) })
          .enabled(this.currentReloadFrame(frame.slotId) !== undefined)
          .id(`rkit-reload-source-${frame.part.sourceIndex}`)
          .onClick((): void => { if (this.menuSelectionCurrent(menu)) this.selectReload(frame) })
      }, (frame: ReaderPagedFrame): string => `${frame.slotId}`)
    }.attributeModifier(this.submenuSurface())
  }

  private menuSaveTarget(choice: ReaderImageSaveChoice): ReaderImageSaveTarget | null {
    const snapshot = this.menuImageSnapshot()
    return snapshot === null ? null : ReaderImageSaveTarget.from(snapshot, choice)
  }

  private selectMoreSave(choice: ReaderImageSaveChoice, menu: ReaderActionMenu): void {
    if (!this.menuSelectionCurrent(menu)) return
    const target = this.menuImageTarget()
    const valid = this.saveAvailable && !this.saveBusy && !this.shareBusy &&
      !this.informationBusy && !this.snapshot.originalPreparing && this.menuSaveTarget(choice) !== null
    this.dismissActionMenu()
    if (valid) this.onSave(choice, target)
  }

  private finishMoreMenu(menu: ReaderActionMenu): void {
    if (this.actionMenu?.id !== menu.id) return
    const target = menu.request?.target
    const share = menu.sharePending && this.menuTargetCurrent(target)
    this.dismissActionMenu()
    this.actionMenu = null
    this.onMenuVisible(false, menu.request !== null)
    // Surface rejects sharing while a native menu is visible.
    if (share && this.actionMenu === null && this.menuTargetCurrent(target) &&
      this.shareAvailable && !this.shareBusy && !this.saveBusy &&
      !this.informationBusy && !this.snapshot.originalPreparing) this.onShare(target)
  }

  @Builder
  private MoreSaveChoice(menu: ReaderActionMenu) {
    Menu() {
      MenuItem({ content: $r('app.string.rkit_info_left', (this.snapshot.frames[0]?.part.sourceIndex ?? 0) + 1) })
        .enabled(this.menuSaveTarget('left') !== null)
        .onClick((): void => { this.selectMoreSave('left', menu) })
      MenuItem({ content: $r('app.string.rkit_info_right', (this.snapshot.frames[1]?.part.sourceIndex ?? 0) + 1) })
        .enabled(this.menuSaveTarget('right') !== null)
        .onClick((): void => { this.selectMoreSave('right', menu) })
      MenuItem({ content: $r('app.string.rkit_save_both') }).enabled(this.menuSaveTarget('both') !== null)
        .onClick((): void => { this.selectMoreSave('both', menu) })
    }.attributeModifier(this.submenuSurface())
  }

  @Builder
  private ReloadSourceAction(menu: ReaderActionMenu) {
    if (this.reloadAvailable && this.snapshot.frames.length > 1) {
      MenuItem({ content: $r('app.string.rkit_reload_source'), builder: (): void => { this.ReloadChoice(menu) } })
        .id('rkit-reload-source-spread')
        .enabled(this.snapshot.frames.some(frame => this.currentReloadFrame(frame.slotId) !== undefined))
    } else if (this.reloadAvailable) {
      MenuItem({ content: $r('app.string.rkit_reload_source') }).id('rkit-reload-source')
        .enabled(this.snapshot.frames.some(frame => this.currentReloadFrame(frame.slotId) !== undefined))
        .onClick((): void => {
          const frame = this.snapshot.frames[0]
          if (frame !== undefined && this.menuSelectionCurrent(menu)) this.selectReload(frame)
        })
    }
  }

  @Builder
  private ImageInformationAction(menu: ReaderActionMenu) {
    if (this.informationAvailable && (this.menuImageSnapshot()?.frames.length ?? 0) > 1) {
      MenuItem({ content: $r('app.string.rkit_image_info'), builder: (): void => { this.InformationChoice(menu) } })
        .id('rkit-image-info-spread')
        .enabled(this.informationFrames().length > 0)
    } else if (this.informationAvailable) {
      MenuItem({ content: $r('app.string.rkit_image_info') }).id('rkit-image-info')
        .enabled(this.informationFrames().length > 0)
        .onClick((): void => {
          const frame = this.informationFrames()[0]
          if (frame !== undefined) this.selectInformation(frame, menu)
        })
    }
  }

  @Builder
  private SaveImageAction(menu: ReaderActionMenu) {
    if (this.appearance.mediaActionsInMenu && this.saveAvailable) {
      if (this.menuImageTarget() === undefined && this.snapshot.policy.layout === 'spread' && this.snapshot.frames.length === 2) {
        MenuItem({ content: $r('app.string.rkit_save_image'), builder: (): void => { this.MoreSaveChoice(menu) } })
          .enabled(this.active && !this.saveBusy && !this.shareBusy && !this.snapshot.originalPreparing)
      } else {
        MenuItem({ content: $r('app.string.rkit_save_image') })
          .enabled(this.active && !this.saveBusy && !this.shareBusy && !this.snapshot.originalPreparing &&
            this.menuSaveTarget('current') !== null)
          .onClick((): void => { this.selectMoreSave('current', menu) })
      }
    }
  }

  @Builder
  private ShareImageAction(menu: ReaderActionMenu) {
    if (this.appearance.mediaActionsInMenu && this.shareAvailable) {
      MenuItem({ content: $r('app.string.rkit_share_image') })
        .enabled(this.active && !this.shareBusy && !this.saveBusy && !this.snapshot.originalPreparing &&
          (!this.appearance.compactMoreActions || this.menuShareAvailable()))
        .onClick((): void => {
          if (!this.menuSelectionCurrent(menu)) return
          menu.sharePending = true
          this.dismissActionMenu()
        })
    }
  }

  private menuShareAvailable(): boolean {
    const snapshot = this.menuImageSnapshot()
    return snapshot !== null && ReaderImageShareTarget.from(snapshot) !== null
  }

  @Builder
  private ReaderUtilityActions(menu: ReaderActionMenu) {
    if (this.externalOpenAvailable) {
      MenuItem({ content: $r('app.string.rkit_open_external') }).id('rkit-open-external')
        .enabled(this.active && this.snapshot.phase === 'ready' && this.moreUnit !== null)
        .onClick((): void => { if (this.menuSelectionCurrent(menu)) this.selectExternalOpen() })
    }
    MenuItem({ content: $r('app.string.rkit_reset_zoom') }).id('rkit-reset-zoom')
      .enabled(this.active && this.zoomResetAvailable && this.snapshot.phase === 'ready' && this.moreUnit !== null &&
        this.snapshot.navigationRevision === this.moreNavigation)
      .onClick((): void => { if (this.menuSelectionCurrent(menu)) this.selectResetZoom() })
  }

  @Builder
  private BadgedHostActionLabel(action: ReaderHostAction, badge: ReaderHostActionBadge) {
    Row({ space: 4 }) {
      Text(action.label)
        .fontSize($r('sys.float.Body_L'))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.moreMenuTextColor)
        .flexShrink(1)
      Text(badge.label)
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(badge.textColor)
        .backgroundColor(badge.fillColor)
        .borderRadius(999)
        .padding({ left: 5, right: 5, top: 2.5, bottom: 2.5 })
        .flexShrink(0)
      if (action.checked) {
        Blank()
        SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([this.moreMenuTextColor])
      }
    // ArkUI provides the outer inset. This padding aligns the custom label with native menu items.
    }.constraintSize({ minHeight: 48 }).padding({ left: 12, right: 12 })
  }

  private hostActionEnabled(action: ReaderHostAction): boolean {
    return action.enabled && !action.busy && this.menuTargetCurrent() &&
      (!this.isImageMenuAction(action) || !this.appearance.compactMoreActions || this.menuSaveTarget('current') !== null ||
        this.menuSaveTarget('left') !== null || this.menuSaveTarget('right') !== null)
  }

  @Builder
  private MoreHostActions(actions: ReaderHostAction[], menu: ReaderActionMenu) {
    ForEach(actions, (action: ReaderHostAction) => {
      if (action.badge !== undefined) {
        MenuItem(() => { this.BadgedHostActionLabel(action, action.badge!) })
          .id(`rkit-host-action-${action.id}`)
          .accessibilityText(action.label + ' ' + action.badge.label)
          .enabled(this.hostActionEnabled(action))
          .onClick((): void => { this.selectHostAction(action, menu) })
      } else {
        MenuItem({ content: action.label,
          symbolEndIcon: action.checked ? new SymbolGlyphModifier($r('sys.symbol.checkmark')) : undefined })
          .id(`rkit-host-action-${action.id}`)
          .enabled(this.hostActionEnabled(action))
          .onClick((): void => { this.selectHostAction(action, menu) })
      }
    }, (action: ReaderHostAction): string => readerElementKey(action.id))
  }

  @Builder
  private MoreChapterActions(menu: ReaderActionMenu) {
    if (this.chapterNavigationAvailable) {
      MenuItem({ content: $r('app.string.rkit_previous_unit') }).id('rkit-previous-chapter')
        .enabled(this.active && this.snapshot.phase === 'ready' && !this.chapterNavigationBusy && this.snapshot.canPreviousUnit)
        .onClick((): void => { if (this.menuSelectionCurrent(menu)) this.selectChapter('previous') })
      MenuItem({ content: $r('app.string.rkit_next_unit') }).id('rkit-next-chapter')
        .enabled(this.active && this.snapshot.phase === 'ready' && !this.chapterNavigationBusy && this.snapshot.canNextUnit)
        .onClick((): void => { if (this.menuSelectionCurrent(menu)) this.selectChapter('next') })
    }
  }

  private moreHostMenuGroups(): string[] {
    return Array.from(new Set(this.hostActions.map((action: ReaderHostAction) => action.menuGroup)))
  }

  @Builder
  private ImageActionItems(menu: ReaderActionMenu) {
    this.SaveImageAction(menu)
    this.MoreHostActions(this.hostActions.filter((action: ReaderHostAction) => action.menuGroup === 'page'), menu)
    this.ShareImageAction(menu)
    this.MoreHostActions(this.hostActions.filter((action: ReaderHostAction) => action.menuGroup === 'page-secondary'), menu)
    this.ImageInformationAction(menu)
  }

  @Builder
  private ImageActionSubmenu(menu: ReaderActionMenu) {
    Menu() {
      this.ImageActionItems(menu)
    }.fontColor(this.moreMenuTextColor).attributeModifier(this.submenuSurface())
      .subMenuExpandingMode(SubMenuExpandingMode.STACK_EXPAND)
  }

  @Builder
  private ImageActionMenu() {
    Menu() {
      ForEach(this.actionMenus(true), (menu: ReaderActionMenu) => {
        this.ImageActionItems(menu)
      }, (menu: ReaderActionMenu): string => menu.id.toString())
    }.fontColor(this.moreMenuTextColor).subMenuExpandingMode(SubMenuExpandingMode.STACK_EXPAND)
  }

  @Builder
  private TranslationMenu(menu: ReaderActionMenu) {
    Menu() {
      this.MoreHostActions(this.hostActions.filter((action: ReaderHostAction) => action.menuGroup === 'translation'), menu)
    }.fontColor(this.moreMenuTextColor).attributeModifier(this.submenuSurface())
  }

  private hasChapterJump(): boolean {
    return this.chapterNavigationAvailable && (this.snapshot.canPreviousUnit || this.snapshot.canNextUnit)
  }

  @Builder
  private ChapterMenu(menu: ReaderActionMenu) {
    Menu() {
      if (this.hasChapterJump()) {
        this.MoreChapterActions(menu)
      }
      this.MoreHostActions(this.hostActions.filter((action: ReaderHostAction) => action.menuGroup === 'chapter'), menu)
    }.fontColor(this.moreMenuTextColor).attributeModifier(this.submenuSurface())
  }

  @Builder
  private LegacyImageActions(menu: ReaderActionMenu) {
    this.ReloadSourceAction(menu)
    this.ImageInformationAction(menu)
    this.SaveImageAction(menu)
    this.ShareImageAction(menu)
    this.ReaderUtilityActions(menu)
  }

  private isImageMenuAction(action: ReaderHostAction): boolean {
    return action.menuGroup === 'page' || action.menuGroup === 'page-secondary'
  }

  private actionMenus(imageOnly: boolean): ReaderActionMenu[] {
    const menu = this.actionMenu
    return menu !== null && (menu.request !== null) === imageOnly ? [menu] : []
  }

  @Builder
  private MoreMenu() {
    Menu() {
      ForEach(this.actionMenus(false), (menu: ReaderActionMenu) => {
        this.MoreMenuItems(menu)
      }, (menu: ReaderActionMenu): string => menu.id.toString())
    }.fontColor(this.moreMenuTextColor).subMenuExpandingMode(this.appearance.compactMoreActions
      ? SubMenuExpandingMode.STACK_EXPAND : SubMenuExpandingMode.SIDE_EXPAND)
  }

  @Builder
  private MoreMenuItems(menu: ReaderActionMenu) {
    if (this.appearance.compactMoreActions) {
      if (this.informationAvailable || this.saveAvailable || this.shareAvailable ||
        this.hostActions.some((action: ReaderHostAction): boolean => this.isImageMenuAction(action))) {
        MenuItem({ content: $r('app.string.rkit_image_actions'), builder: (): void => { this.ImageActionSubmenu(menu) } })
      }
      if (this.hostActions.some((action: ReaderHostAction): boolean => action.menuGroup === 'translation')) {
        MenuItem({ content: $r('app.string.rkit_translation_actions'), builder: (): void => { this.TranslationMenu(menu) } })
      }
      if (this.hasChapterJump() ||
        this.hostActions.some((action: ReaderHostAction): boolean => action.menuGroup === 'chapter')) {
        MenuItem({ content: $r('app.string.rkit_chapter_actions'), builder: (): void => { this.ChapterMenu(menu) } })
      }
      this.ReloadSourceAction(menu)
      this.ReaderUtilityActions(menu)
      this.MoreHostActions(this.hostActions.filter((action: ReaderHostAction) =>
        !this.isImageMenuAction(action) && action.menuGroup !== 'translation' && action.menuGroup !== 'chapter'), menu)
    } else if (this.appearance.groupMoreActions === true) {
      MenuItemGroup() {
        this.LegacyImageActions(menu)
      }
      ForEach(this.moreHostMenuGroups(), (group: string) => {
        MenuItemGroup() {
          this.MoreHostActions(this.hostActions.filter((action: ReaderHostAction) => action.menuGroup === group), menu)
        }
      }, (group: string): string => group)
      if (this.chapterNavigationAvailable) {
        MenuItemGroup() {
          this.MoreChapterActions(menu)
        }
      }
    } else {
      this.LegacyImageActions(menu)
      this.MoreHostActions(this.hostActions, menu)
      this.MoreChapterActions(menu)
    }
  }

  private menuOptions(options: MenuOptions): MenuOptions {
    if (this.appearance.resolveMenuOptions) return this.appearance.resolveMenuOptions(options)
    if (deviceInfo.apiAvailable('26.0.0')) {
      options.systemMaterial = this.appearance.disableControlBlur ? uiMaterial.Material.empty :
        new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THICK })
    }
    return options
  }

  private submenuSurface(): ReaderSubmenuSurface | undefined {
    // Native child menus have their own surface. Resolve the host's policy
    // for each child instead of painting a card over the backdrop.
    const options = this.appearance.resolveMenuOptions?.({})
    if (options !== undefined) return new ReaderSubmenuSurface(options)
    const backgroundColor = this.appearance.submenuBackground
    return backgroundColor === undefined ? undefined : new ReaderSubmenuSurface({ backgroundColor })
  }

  @Builder
  private RuntimeMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.rkit_single') }).onClick((): void => { this.setLayout('single') })
      MenuItem({ content: $r('app.string.rkit_vertical_paged') }).id('rkit-vertical-paged')
        .onClick((): void => { this.setLayout('single', 'vertical') })
      MenuItem({ content: $r('app.string.rkit_spread') }).onClick((): void => { this.setLayout('spread') })
      if (this.snapshot.policy.layout === 'spread') {
        MenuItem({ content: this.snapshot.policy.spreadLayout === 'joined' ?
          $r('app.string.rkit_spread_split') : $r('app.string.rkit_spread_joined') })
          .id('rkit-spread-layout').onClick((): void => { this.toggleSpreadLayout() })
      }
      MenuItem({ content: $r('app.string.rkit_continuous') }).onClick((): void => { this.setLayout('continuous') })
      if (this.cropAvailable) {
        MenuItem({ content: this.snapshot.cropEnabled ? $r('app.string.rkit_crop_off') : $r('app.string.rkit_crop_on') })
          .id('rkit-crop-toggle').enabled(this.active && this.snapshot.phase === 'ready')
          .onClick((): void => { this.onCrop() })
      }
      MenuItem({ content: this.snapshot.policy.direction === 'ltr' ? $r('app.string.rkit_rtl') : $r('app.string.rkit_ltr') })
        .enabled(this.snapshot.policy.layout !== 'continuous' && this.snapshot.policy.pagingAxis !== 'vertical')
        .onClick((): void => {
          const policy = this.snapshot.policy.copy()
          policy.direction = policy.direction === 'ltr' ? 'rtl' : 'ltr'
          this.onPolicy(policy, 'direction')
        })
      MenuItem({ content: this.snapshot.policy.firstPageAlone ? $r('app.string.rkit_cover_off') : $r('app.string.rkit_cover_on') })
        .enabled(this.snapshot.policy.layout === 'spread')
        .onClick((): void => {
          const policy = this.snapshot.policy.copy()
          policy.firstPageAlone = !policy.firstPageAlone
          this.onPolicy(policy, 'first_page_alone')
        })
      MenuItem({ content: this.snapshot.policy.splitWidePages ? $r('app.string.rkit_split_off') : $r('app.string.rkit_split_on') })
        .enabled(this.snapshot.policy.layout === 'single')
        .onClick((): void => {
          const policy = this.snapshot.policy.copy()
          policy.splitWidePages = !policy.splitWidePages
          if (policy.splitWidePages) policy.rotateWidePages = false
          this.onPolicy(policy, 'split_wide_pages')
        })
    }
  }

  @Builder
  private AutoReadControl() {
    if (this.hostAutoReadControlAvailable) {
      this.autoReadControl({
        active: this.active, ready: this.snapshot.phase === 'ready',
        available: this.autoReadAvailable && (this.autoReadEnabled ||
          this.snapshot.phase === 'ready' && this.snapshot.displayCount > 1),
        enabled: this.autoReadEnabled, onSetEnabled: this.onSetAutoRead, onMenuVisible: this.onMenuVisible,
      })
    } else if (this.autoReadAvailable) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.clock')).fontSize(CHROME_ACTION_SYMBOL_SIZE)
          .fontColor([this.autoReadEnabled ? this.accent : Color.White])
      }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
        .enabled(this.active && (this.autoReadEnabled ||
          this.snapshot.phase === 'ready' && this.snapshot.displayCount > 1))
        .id('rkit-auto-read')
        .accessibilityText(this.autoReadEnabled ? $r('app.string.rkit_auto_read_stop') : $r('app.string.rkit_auto_read_start'))
        .onClick(this.onAutoRead)
    }
  }

  @Builder
  private ThumbnailControl() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.rectangle_grid_2x1')).fontSize(CHROME_ACTION_SYMBOL_SIZE)
        .fontColor([this.thumbnailsVisible ? this.accent : Color.White])
    }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
      .enabled(this.active && this.snapshot.phase === 'ready')
      .id('rkit-toggle-thumbnails').accessibilityText($r('app.string.rkit_thumbnail'))
      .onClick(this.onThumbnails)
  }

  @Builder
  private CenterControl() {
    if (this.hostCenterActionAvailable) {
      Text(this.hostCenterActionLabel).fontSize(13).fontColor(Color.White)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
        .layoutWeight(1).height(44)
        .id('rkit-host-center-action')
        .enabled(this.active && this.snapshot.phase === 'ready' && this.snapshot.unit !== null)
        .onClick((): void => {
          const source = this.snapshot.unit?.key
          if (source !== undefined) this.selectHostCenterAction(source.copy(), this.snapshot.navigationRevision)
        })
    } else {
      Blank()
    }
  }

  @Builder
  private SpreadShiftControl() {
    if (this.snapshot.policy.layout === 'spread') {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.transfer')).fontSize(CHROME_ACTION_SYMBOL_SIZE)
          .fontColor([this.snapshot.canShiftSpread ? Color.White : $r('sys.color.font_tertiary')])
      }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
        .enabled(this.active && this.snapshot.canShiftSpread)
        .id('rkit-shift-spread').accessibilityText($r('app.string.rkit_shift_spread'))
        .onClick((): void => {
          if (this.snapshot.unit !== null) this.onShiftSpread(this.snapshot.unit.key.copy(),
            this.snapshot.topologyRevision, this.snapshot.navigationRevision)
        })
    }
  }

  @Builder
  private SpreadToggleControl() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.book')).fontSize(CHROME_ACTION_SYMBOL_SIZE)
        .fontColor([this.snapshot.policy.layout === 'spread' ? this.accent : Color.White])
    }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
      .enabled(this.active && this.snapshot.phase === 'ready' && this.snapshot.policy.layout !== 'continuous')
      .id('rkit-toggle-spread').accessibilityText($r('app.string.rkit_spread'))
      .onClick((): void => { this.setLayout(this.snapshot.policy.layout === 'spread' ? 'single' : 'spread') })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Stack({ alignContent: Alignment.Center }) {
        Row() {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
          }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
            .id('rkit-close').accessibilityText($r('app.string.rkit_close'))
            .onClick((): void => { this.onClose() })
          if (this.hostTitleControlAvailable) {
            this.titleControl(UIUtils.makeBinding<ReaderTitleParams>(() => ({
              unitKey: this.snapshot.unit?.key.copy() ?? null,
              pageIndex: this.snapshot.anchor?.sourceIndexHint ?? 0,
              pageCount: this.count(),
            })))
            // Keep the optional Kit enhancement affordance visible without
            // stacking it over the host's title/page/chapter projection.
            if (this.enhancementVisible) {
              ReaderEnhancementStatus({ processing: this.enhancementProcessing,
                applied: this.enhancementApplied, enhancementEnabled: this.enhancementEnabled,
                toggleAvailable: this.enhancementToggleAvailable, accent: this.accent,
                sessionToggleAvailable: this.enhancementSessionToggleAvailable,
                onToggleSession: (): void => { this.onToggleEnhancementSession() },
                onToggle: (): void => { this.onToggleEnhancement() } })
            }
          } else {
            Blank()
          }
          if (this.shareAvailable && !this.appearance.mediaActionsInMenu) {
            Button({ type: ButtonType.Circle }) {
              if (this.shareBusy) {
                LoadingProgress().width(CHROME_ACTION_SYMBOL_SIZE).height(CHROME_ACTION_SYMBOL_SIZE).color(Color.White)
              } else {
                SymbolGlyph($r('sys.symbol.share')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
              }
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .id('rkit-share-image').accessibilityText($r('app.string.rkit_share_image'))
              .enabled(this.active && this.snapshot.phase === 'ready' && !this.shareBusy && !this.saveBusy && !this.snapshot.originalPreparing)
              .onClick((): void => { this.onShare() })
          }
          if (this.hostSettingsAvailable) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.gearshape')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .id('rkit-host-settings').accessibilityText($r('app.string.rkit_host_settings'))
              .enabled(this.active && (this.snapshot.phase === 'ready' || this.snapshot.phase === 'failed'))
              .onClick(this.onHostSettings)
          } else {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.gearshape')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .id('rkit-runtime-settings').accessibilityText($r('app.string.rkit_runtime_settings'))
              .enabled(this.active && this.snapshot.phase === 'ready')
              .bindMenu(this.RuntimeMenu, this.menuOptions({
                aboutToAppear: (): void => { this.onMenuVisible(true) },
                onDisappear: (): void => { this.onMenuVisible(false) },
              }))
          }
          if (this.reloadAvailable || this.informationAvailable || this.externalOpenAvailable || this.zoomResetAvailable || this.chapterNavigationAvailable ||
            this.hostActions.length > 0) {
            Button({ type: ButtonType.Circle }) {
              if (this.informationPreparing) {
                LoadingProgress().width(CHROME_ACTION_SYMBOL_SIZE).height(CHROME_ACTION_SYMBOL_SIZE).color(Color.White)
              } else {
                SymbolGlyph($r('sys.symbol.dot_grid_2x2')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
              }
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .margin({ left: this.appearance.topActionSpacing })
              .id('rkit-more').accessibilityText($r('app.string.rkit_more'))
              .enabled(this.active && this.snapshot.phase === 'ready' && (this.reloadAvailable || this.zoomResetAvailable ||
                this.informationFrames().length > 0 || this.externalOpenAvailable ||
                this.hostActions.some((action: ReaderHostAction): boolean => action.enabled && !action.busy) ||
                this.chapterNavigationAvailable && this.snapshot.phase === 'ready') &&
                !this.chapterNavigationBusy && !this.informationBusy && !this.shareBusy && !this.saveBusy && !this.snapshot.originalPreparing)
              .onClick((): void => { this.openMenu(false) })
              .bindMenu(this.moreShown, this.MoreMenu, this.moreOptions)
          }
        }.width('100%').height(56).alignItems(VerticalAlign.Center)
        if (!this.hostTitleControlAvailable) {
          Row({ space: 4 }) {
            Text(`${this.page()} / ${this.count()}`).fontSize(14).fontColor(Color.White)
              .maxLines(1).textAlign(TextAlign.Center).hitTestBehavior(HitTestMode.None)
              .id('rkit-chrome-page')
            if (this.enhancementVisible) {
              ReaderEnhancementStatus({ processing: this.enhancementProcessing,
                applied: this.enhancementApplied, enhancementEnabled: this.enhancementEnabled,
                toggleAvailable: this.enhancementToggleAvailable, accent: this.accent,
                sessionToggleAvailable: this.enhancementSessionToggleAvailable,
                onToggleSession: (): void => { this.onToggleEnhancementSession() },
                onToggle: (): void => { this.onToggleEnhancement() } })
            }
          }
          .alignItems(VerticalAlign.Center)
            .hitTestBehavior((this.enhancementToggleAvailable || this.enhancementSessionToggleAvailable) ? HitTestMode.Transparent : HitTestMode.None)
        }
      }.width('100%').height(this.topInset + 56)
        .padding({ top: this.topInset, left: 8, right: 8 })
        .backgroundEffect(this.appearance.disableControlBlur ? undefined : readerChromeBarBackgroundEffect())
        .backgroundColor(this.appearance.disableControlBlur ? CHROME_BAR_TINT : Color.Transparent)
        .position({ x: 0, y: 0 })
        .opacity(this.chromeOpacity)
        .visibility(this.chromeLayerVisible ? Visibility.Visible : Visibility.Hidden)
        .hitTestBehavior(this.visible ? readerChromeBarHitTestBehavior() : HitTestMode.None)
        .enabled(this.visible)
        .onClick((): void => {})
        .id('rkit-chrome-top')

      Column() {
        if (this.thumbnailRailMounted) {
          Column() {
            this.thumbnailRail()
          }
          .width('100%')
          .height(this.thumbnailRailExpanded ? this.thumbnailRailHeight : 0)
          .padding({ top: this.thumbnailRailExpanded ? 8 : 0, bottom: this.thumbnailRailExpanded ? 8 : 0 })
          .opacity(this.thumbnailRailExpanded ? 1 : 0)
          .clip(true)
          .hitTestBehavior(this.thumbnailRailExpanded && this.visible ? HitTestMode.Default : HitTestMode.None)
          .enabled(this.thumbnailRailExpanded && this.visible)
          .id('rkit-thumbnail-rail-wrapper')
        }

        Column({ space: this.appearance.columnSpacing }) {
        Row({ space: 4 }) {
          Text(`${this.appearance.fixedCounterSides || this.snapshot.policy.direction !== 'rtl' ? this.value() : this.count()}`)
            .fontSize(14).fontColor(Color.White).constraintSize({ minWidth: 30 }).maxLines(1)
          Slider({ value: Math.max(1, this.value()), min: 1, max: Math.max(2, this.count()), step: 1,
            style: SliderStyle.InSet, reverse: this.snapshot.policy.direction === 'rtl' })
            .attributeModifier(this.appearance.disableControlBlur ? PLAIN_SLIDER : SYSTEM_SLIDER)
            .layoutWeight(1).trackColor('#33FFFFFF').selectedColor(this.accent)
            .enabled(this.active && this.snapshot.phase === 'ready' && this.count() > 1)
            .id('rkit-source-slider').accessibilityText($r('app.string.rkit_seek_page'))
            .onChange((value: number, mode: SliderChangeMode): void => { this.sliderChanged(value, mode) })
            .onTouch((event: TouchEvent): void => {
              if (event.type === TouchType.Cancel) this.cancelSeek()
            })
          Text(`${this.appearance.fixedCounterSides || this.snapshot.policy.direction !== 'rtl' ? this.count() : this.value()}`)
            .fontSize(14).fontColor(Color.White).constraintSize({ minWidth: 30 }).maxLines(1).textAlign(TextAlign.End)
        }.width('100%').height(this.appearance.sliderHeight > 0 ? this.appearance.sliderHeight : undefined)
          .alignItems(VerticalAlign.Center)
        Row() {
          if (this.saveAvailable && !this.appearance.mediaActionsInMenu) {
            Button({ type: ButtonType.Circle }) {
              if (this.saveBusy) {
                LoadingProgress().width(CHROME_ACTION_SYMBOL_SIZE).height(CHROME_ACTION_SYMBOL_SIZE).color(Color.White)
              } else {
                SymbolGlyph($r('sys.symbol.arrow_down_to_line')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
              }
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .id('rkit-save-image').accessibilityText($r('app.string.rkit_save_image'))
              .enabled(this.active && !this.saveBusy && !this.shareBusy && !this.informationBusy && !this.snapshot.originalPreparing &&
                (this.saveTarget('current') !== null || this.saveTarget('left') !== null || this.saveTarget('right') !== null))
              .onClick((): void => { this.openSave() })
              .bindMenu(this.saveMenuShown, this.SaveMenu, this.menuOptions({
                placement: Placement.TopRight,
                aboutToAppear: (): void => { this.onMenuVisible(true) },
                onDisappear: (): void => { this.saveMenuShown = false; this.onMenuVisible(false) },
              }))
          }
          if (this.originalAvailable) {
            Button({ type: ButtonType.Circle }) {
              if (this.snapshot.originalPreparing) {
                LoadingProgress().width(CHROME_ACTION_SYMBOL_SIZE).height(CHROME_ACTION_SYMBOL_SIZE).color(this.accent)
              } else {
                SymbolGlyph($r('sys.symbol.arrow_outward_and_rectangle')).fontSize(CHROME_ACTION_SYMBOL_SIZE)
                  .fontColor([this.snapshot.frames.some(frame => frame.asset.variant === 'original') ? this.accent : Color.White])
              }
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .id('rkit-original-image').accessibilityText($r('app.string.rkit_original'))
              .enabled(this.active && !this.snapshot.originalPreparing && !this.saveBusy && !this.shareBusy &&
                !this.informationBusy && this.snapshot.frames.some(frame => this.canOriginal(frame)))
              .onClick((): void => { this.openOriginal() })
              .bindMenu(this.originalMenuShown, this.OriginalMenu, this.menuOptions({
                placement: Placement.TopRight,
                aboutToAppear: (): void => { this.onMenuVisible(true) },
                onDisappear: (): void => { this.originalMenuShown = false; this.onMenuVisible(false) },
              }))
          }
          // Restore the established host order without changing shared actions.
          if (this.appearance.spreadControlsLeading) {
            this.SpreadToggleControl()
            this.SpreadShiftControl()
            this.CenterControl()
            this.AutoReadControl()
            this.ThumbnailControl()
          } else {
            this.AutoReadControl()
            this.ThumbnailControl()
            this.CenterControl()
            this.SpreadShiftControl()
            this.SpreadToggleControl()
          }
          if (this.hostModeControlAvailable) {
            this.modeControl({ policy: this.snapshot.policy, enabled: this.active && this.snapshot.phase === 'ready',
              onChange: (policy: ReaderDisplayPolicy): void => {
                if (this.active && this.snapshot.phase === 'ready') this.onPolicy(policy, 'reading_mode')
              },
              onMenuVisible: this.onMenuVisible,
            })
          } else {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph(this.snapshot.policy.layout === 'continuous' || this.snapshot.policy.pagingAxis === 'vertical' ?
                $r('sys.symbol.scroll_vertical') :
                this.snapshot.policy.direction === 'rtl' ? $r('sys.symbol.arrow_left_and_square') : $r('sys.symbol.arrow_right_and_square')).fontSize(CHROME_ACTION_SYMBOL_SIZE).fontColor([Color.White])
            }.width(CHROME_ACTION_TOUCH_SIZE).height(CHROME_ACTION_TOUCH_SIZE).backgroundColor(Color.Transparent)
              .enabled(this.active && this.snapshot.phase === 'ready')
              .id('rkit-reading-mode').accessibilityText($r('app.string.rkit_runtime_settings'))
              .bindMenu(this.RuntimeMenu, this.menuOptions({
                aboutToAppear: (): void => { this.onMenuVisible(true) },
                onDisappear: (): void => { this.onMenuVisible(false) },
              }))
          }
        }.width('100%').height(this.appearance.controlsHeight > 0 ? this.appearance.controlsHeight : undefined)
          .padding({ left: this.appearance.controlsPadding, right: this.appearance.controlsPadding })
          .alignItems(VerticalAlign.Center)
        }.width('100%').height(this.bottomInset + this.appearance.bottomHeight)
          .padding({ left: 16, right: 16, top: 8, bottom: this.bottomInset + 8 })
      }.width('100%')
        .height(this.bottomInset + this.appearance.bottomHeight +
          (this.thumbnailRailExpanded ? this.thumbnailRailHeight : 0))
        .justifyContent(FlexAlign.End)
        .clip(true)
        .backgroundEffect(this.appearance.disableControlBlur ? undefined : readerChromeBarBackgroundEffect())
        .backgroundColor(this.appearance.disableControlBlur ? CHROME_BAR_TINT : Color.Transparent)
        .opacity(this.chromeOpacity)
        .visibility(this.chromeLayerVisible ? Visibility.Visible : Visibility.Hidden)
        .hitTestBehavior(this.visible ? readerChromeBarHitTestBehavior() : HitTestMode.None)
        .enabled(this.visible)
        .onClick((): void => {})
        .id('rkit-chrome-bottom')
      if (this.appearance.compactMoreActions) {
        // Native popup anchor only. The reading surface still owns all touches.
        if (this.imageContextOptions !== undefined) {
          Row().width(1).height(1).hitTestBehavior(HitTestMode.None)
            .position({ x: this.actionMenu?.request?.x ?? 0, y: this.actionMenu?.request?.y ?? 0 })
            .bindContextMenu(this.imageMenuShown, this.ImageActionMenu, this.imageContextOptions)
        } else {
          Row().width(1).height(1).hitTestBehavior(HitTestMode.None)
            .position({ x: this.actionMenu?.request?.x ?? 0, y: this.actionMenu?.request?.y ?? 0 })
            .bindMenu(this.imageMenuShown, this.ImageActionMenu, this.imageOptions)
        }
      }
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.Transparent)
  }
}
