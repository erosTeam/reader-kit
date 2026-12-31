import { ReaderImageEffects, READER_PAPER_TEXTURE_TILE_SIZE, usesFullscreenPaperTexture } from './ReaderImageEffects'
import { ReaderImagePressFeedback } from './ReaderTapSequence'
import { ReaderChromeAppearance, DEFAULT_READER_CHROME_APPEARANCE } from './ReaderChromeAppearance'
import { ReaderSystemBarController } from './ReaderSystemBarController'
import { ReaderModeControlParams } from './ReaderModeControl'
import { FrameCallback, UIUtils } from '@kit.ArkUI'
import { image } from '@kit.ImageKit'
import { ReaderPagedSession, ReaderPagedSnapshot, ReaderReadingAnchor, ReaderUnitKey, ReaderFragment, ReaderDisplayPolicy, ReaderLayout,
  ReaderVariantPreference, ReaderProcessingPolicy, ReaderProcessingResult, ReaderPage, ReaderTemporaryVariantScope, ReaderTemporaryVariantOverride,
  ReaderInputPort, ReaderMoveIntent, ReaderImageShareTarget,
  ReaderImageShareController, ReaderPagedFrame, ReaderImageInformation, ReaderImageMenuTarget,
  ReaderImageSaveController, ReaderImageSaveChoice, ReaderAutoReadController } from '@reader-kit/core'
import { ReaderPagerCommand, ReaderPagerSurface } from './ReaderPagerSurface'
import { ReaderContinuousSurface, READER_CONTINUOUS_DEFAULT_TURN_DISTANCE } from './ReaderContinuousSurface'
import { ReaderChrome, ReaderImageMenuRequest, ReaderRuntimePolicyIntent } from './ReaderChrome'
import { ReaderPageStatus, READER_PERSISTENT_STATUS_BOTTOM_MARGIN_VP } from './ReaderPageStatus'
import { ENHANCEMENT_STATUS_BUTTON_SIZE } from './ReaderEnhancementStatus'
import { ReaderThumbnailRail } from './ReaderThumbnailRail'
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit'
import { Binding } from '@kit.ArkUI'
import { ReaderEntryRect, ReaderEntryTransition } from './ReaderEntryTransition'
import { ReaderEntryPreview, ReaderEntryPreviewSource, ReaderOpeningPreview } from './ReaderEntryPreview'
import { ReaderTapAction } from './ReaderTapAction'
import { ReaderTapZonePreviewRegion } from './ReaderTapZonePreviewRegion'
import { ReaderHostAction } from './ReaderHostAction'
import { ReaderZoomResetCommand } from './ReaderZoomResetCommand'
import { ReaderCloseContext } from './ReaderCloseContext'
import { readerElementKey } from './ReaderElementKey'
import { ReaderMediaActions } from './ReaderMediaActions'
import { ReaderChapterNavigation } from './ReaderChapterNavigation'
import { ReaderHostStatus } from './ReaderHostStatus'
import { ReaderObservationSink } from './ReaderObservationSink'
import { ReaderPreferenceSink } from './ReaderPreferenceSink'
import { ReaderActivitySink } from './ReaderActivitySink'
import { ReaderHostSettings } from './ReaderHostSettings'
import { ReaderExternalOpen } from './ReaderExternalOpen'
import { ReaderHostActions } from './ReaderHostActions'
import { ReaderCenterAction } from './ReaderCenterAction'
import { ReaderVariantPolicy } from './ReaderVariantPolicy'
import { ReaderCropPolicy } from './ReaderCropPolicy'
import { ReaderAutoReadControlParams, ReaderAutoReadPolicy } from './ReaderAutoReadPolicy'
import { ReaderTapPolicy } from './ReaderTapPolicy'
import { ReaderTemporaryVariantControl } from './ReaderTemporaryVariantControl'
import { ReaderTitleParams } from './ReaderTitleParams'

// One render boundary after the finite native show, never a status-inset gate.
// FrameCallback.onIdle also requests a frame when none is pending (API12).
class ReaderChromeAfterFrame extends FrameCallback {
  private reveal: () => void
  constructor(reveal: () => void) { super(); this.reveal = reveal }
  onIdle(_remaining: number): void { this.reveal() }
}

const READER_IMAGE_FOCUS_BLUR_RADIUS_VP: number = 24

class ReaderPressedImageFocus {
  readonly request: ReaderImageMenuRequest
  readonly pixels: image.PixelMap
  readonly rect: ReaderEntryRect
  readonly pressedScale: number

  constructor(request: ReaderImageMenuRequest, pixels: image.PixelMap, rect: ReaderEntryRect, pressedScale: number) {
    this.request = request
    this.pixels = pixels
    this.rect = rect
    this.pressedScale = pressedScale
  }
}

/** Reading composition only. The host owns its route, window and persistence. */
@ComponentV2
export struct ReaderSurface {
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param canvasBackground: ResourceColor = Color.Black
  @Param canvasForeground: ResourceColor = Color.White
  @Param loadingInk: ResourceColor | null = null
  /** Hosts may fade the canvas independently while a root-owned transition proxy keeps the image visible. */
  @Param canvasBackdropOpacity: number = 1
  /** A close handoff may retire Reader controls and images without removing its canvas. */
  @Param bodyOpacity: number = 1
  @Require @Param session: ReaderPagedSession
  @Require @Param initialUnit: ReaderUnitKey
  @Require @Param active: boolean
  /** Route lifetime for current-unit overrides; host sheets pause operations without ending it. */
  @Param temporaryVariantActive: boolean = true
  @Param closing: boolean = false
  /** Optional host-owned catalog copy; omitted hosts retain the stock failure text. */
  @Param catalogFailureText: (() => string) | null = null
  /** Optional Host login/recovery action. Omitted consumers retain the existing catalog retry. */
  @Param catalogFailureActionLabel: (() => string) | null = null
  @Param catalogFailureAction: (() => Promise<void>) | null = null
  @Param showPageNumber: boolean = true
  @Param pageNumberFontSize: number = 14
  /** The height in vp of a companion bottom row. Zero keeps intrinsic page status sizing. */
  @Param pageStatusAlignmentHeight: number = 0
  /** Hides only the persistent badge. The toolbar retains the native HD actions. */
  @Param showPersistentEnhancement: boolean = true
  /** Preferred grouped capability. Legacy scalar inputs remain temporarily source-compatible. */
  @Param tapPolicy: ReaderTapPolicy | null = null
  @Param tapZoneResolver: ((xFraction: number, yFraction: number, layout: ReaderLayout) => ReaderTapAction) | null = null
  /** Host-owned normalized geometry; revision explicitly requests one-shot shared presentation. */
  @Param tapZonePreviewRegions: ReaderTapZonePreviewRegion[] = []
  @Param tapZonePreviewRevision: number = 0
  @Param windowPresentation: ReaderSystemBarController | null = null
  @Param windowFullscreen: boolean = true
  @Param windowCanvasDark: boolean = true
  @Param initialIndex: number = 0
  @Param topInset: number = 0
  @Param bottomInset: number = 0
  @Param accent: ResourceColor = '#D93646'
  @Param input: ReaderInputPort | null = null
  /** Optional host media operations stay in one narrow capability bundle. */
  @Param mediaActions: ReaderMediaActions | null = null
  @Param autoReadPolicy: ReaderAutoReadPolicy | null = null
  /** A host mode change can stop the current timer without changing its policy. */
  @Param autoReadStopRevision: number = 0
  @Param autoScrollSpeed: number = 0
  @Event onAutoScrollStop: () => void = () => {}
  @Param pageTurnAnimation: boolean = false
  /** Opt in after the host has verified fit and native-detail zoom on its devices. */
  @Param fitPagedImageDecode: boolean = false
  @Param imageScaleType: number = 1
  @Param zoomStart: number = 1
  /** Disabled double tap routes a single immediately; hosts own the persisted choice. */
  @Param doubleTapEnabled: boolean = true
  @Param imageLongPressEnabled: boolean = true
  @Param doubleTapIntervalMs: number = 300
  /** Host-owned visual spacing between continuous pages and separated spread slots. */
  @Param pageGap: number = 0
  @Param webtoonWidthRatio: number = 1
  @Param webtoonTurnDistanceRatio: number = READER_CONTINUOUS_DEFAULT_TURN_DISTANCE
  /** Host preference for future cache warming; native render neighbors remain fixed and bounded. */
  @Param preloadDepth: number = 0
  /**
   * Initial chrome visibility on entry. All three legacy hosts mount their
   * reader with chrome hidden and reveal it only on a user gesture (or a failed
   * first load): NextN `ReaderPage.readerChromeVisible`, NextE
   * `ReaderPage.showChrome` from `RouteParams.initialChromeVisible`, and Koma
   * `ReaderPage.chromeShown`. The shared surface must open the same way instead
   * of painting the top/bottom bars on the first frame. A host-owned QA path
   * may pass `true` explicitly; the product default stays hidden.
   */
  @Param initialChromeVisible: boolean = false
  /** Temporary host preview hides bars/rail without toggling the saved chrome
   * state or native window insets. Exiting preview restores that same state,
   * with no image/session reconstruction or viewport resize during filtering. */
  @Param chromeSuppressed: boolean = false
  /**
   * Hosts bump this when a presentation setting that affects window chrome
   * flips (fullscreen, background, theme). The surface re-publishes its real
   * chrome state through the activity sink, keeping one authoritative chrome
   * stream instead of hosts reading surface internals.
   */
  @Param chromeRepublishToken: number = 0
  /** Optional host policy. Null retains the default, unprocessed asset behavior. */
  @Param variantPolicy: ReaderVariantPolicy | null = null
  /** Optional current-unit enhancement control; services and preferences stay host-owned. */
  @Param temporaryVariantControl: ReaderTemporaryVariantControl | null = null
  @Param cropPolicy: ReaderCropPolicy | null = null
  @Param hostSettings: ReaderHostSettings | null = null
  @Param externalOpen: ReaderExternalOpen | null = null
  @Param hostActions: ReaderHostActions | null = null
  @Param centerAction: ReaderCenterAction | null = null
  /** Passive host feedback; null means absent and it never changes layout or handles input. */
  @Param hostStatus: ReaderHostStatus | null = null
  /** Optional passive status arranged with the page footer, never over its controls. */
  @Param bottomStatusVisible: boolean = false
  @BuilderParam bottomStatus?: () => void
  /** Optional host continuation; chapter catalog, loading and persistence remain outside reader-kit. */
  @Param chapterNavigation: ReaderChapterNavigation | null = null
  /** Native-visible progress only; persistence and business reactions remain host-owned. */
  @Param observation: ReaderObservationSink | null = null
  /** Adopted display changes only; the host owns its preference model and persistence. */
  @Param preferenceSink: ReaderPreferenceSink | null = null
  @Param entryTransition: ReaderEntryTransition | null = null
  @Param entryPreview: ReaderEntryPreviewSource | null = null
  @Param contentOpacity: number = 1
  @Param chromeAppearance: ReaderChromeAppearance = DEFAULT_READER_CHROME_APPEARANCE
  // Page loading and retry overlays live below both virtualized viewport types.
  // Share this appearance independently of page identity or decode requests.
  @Provider('readerKit.disableControlBlur') private disableControlBlur: boolean = false
  @BuilderParam modeControl?: (params: ReaderModeControlParams) => void
  @BuilderParam autoReadControl?: (params: ReaderAutoReadControlParams) => void
  /** Optional host-owned title leaf; omitted hosts keep the stock centered page indicator. */
  @BuilderParam titleControl?: (params: Binding<ReaderTitleParams>) => void
  @Param openingPreview: ReaderOpeningPreview | null = null
  @Event onClose: (context: ReaderCloseContext | null) => void = () => {}
  /** A manual next action exhausted the surface and has no resolved adjacent unit. */
  @Event onForwardBoundary: (unit: ReaderUnitKey) => void = () => {}
  /** Raw Image presentation, before core incorporates the measured original geometry. */
  @Event onAssetPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number) => void =
    () => {}
  /** Host-neutral UI activity signals for presentation and pausable processors. */
  @Param activitySink: ReaderActivitySink | null = null
  @Local private state: ReaderPagedSnapshot = new ReaderPagedSnapshot()
  private entryCropDeferred: boolean = false
  @Local private chromeVisible: boolean = false
  @Local private thumbnailsVisible: boolean = false
  @Local private retainedThumbnailUnit: string = ''
  @Local private previewIndex: number = -1
  @Local private tapZonePreviewVisible: boolean = false
  @Local private shareBusy: boolean = false
  @Local private saveBusy: boolean = false
  @Local private autoReadEnabled: boolean = false
  @Local private pagerCommand: ReaderPagerCommand | null = null
  @Local private zoomResetCommand: ReaderZoomResetCommand | null = null
  @Local private zoomed: boolean = false
  private pagerCommandSerial: number = 0
  private zoomResetSerial: number = 0
  private autoReadController: ReaderAutoReadController = new ReaderAutoReadController((): boolean => {
    // Automatic reading keeps its existing per-image dwell/readiness contract.
    return this.externalMove('next', false)
  }, undefined, (): void => { this.session.requestAutoReadTargetSource() })
  private saveController: ReaderImageSaveController = new ReaderImageSaveController()
  private saveFeedback: ResourceStr | null = null
  @Local private informationBusy: boolean = false
  private informationEpoch: number = 0
  private originalFeedbackEpoch: number = 0
  @Local private informationPresented: boolean = false
  private informationNavigation: number = -1
  private shareController: ReaderImageShareController = new ReaderImageShareController()
  private inputConnection: number = 0
  private inputLocked: boolean = false
  private inputTopology: number = -1
  @Local private touching: boolean = false
  @Local private menuVisible: boolean = false
  @Local private imageMenuPreparing: boolean = false
  @Local private imageFocus: ReaderPressedImageFocus | null = null
  @Local private imageFocusAmount: number = 0
  private imageFocusBlurRadiusPx: number = 0
  @Local private imageFocusScale: number = 1
  private imageFocusEpoch: number = 0
  private imagePressFeedback: ReaderImagePressFeedback = new ReaderImagePressFeedback()
  private imageFocusReturnTouch: boolean = false
  private openingImageFocus: boolean = false
  @Local private imageMenuRequest: ReaderImageMenuRequest | null = null
  private saveImageMenuTarget?: ReaderImageMenuTarget
  private shareImageMenuTarget?: ReaderImageMenuTarget
  private chromeEpoch: number = 0
  private chromeShowPending: boolean = false
  private chromeHideFadePending: boolean = false
  private chromeMounted: boolean = false
  private chromeDisposed: boolean = false
  private chromeCloseRequested: boolean = false
  private lastObservedSignature: string = ''
  private lastObservedPositionSignature: string = ''
  private variantAttemptContext: string = ''
  private variantAttempts: Set<string> = new Set<string>()
  private temporaryVariantOverride: ReaderTemporaryVariantOverride = new ReaderTemporaryVariantOverride()
  private interactionBusyReported: boolean = false
  private tapZonePreviewShownRevision: number = 0
  private appliedCropSourceRevision: string = ''

  private reportZoomed(zoomed: boolean, topology: number, navigation: number): void {
    if (!this.active || this.closing || this.chromeDisposed || topology !== this.state.topologyRevision ||
      navigation !== this.state.navigationRevision) return
    if (this.zoomed === zoomed) return
    this.zoomed = zoomed
    if (zoomed && this.autoScrollSpeed > 0) this.onAutoScrollStop()
    if (this.inputLocked) this.reportInteractionBusy()
  }

  private resetZoom(source: ReaderUnitKey, navigation: number): void {
    if (!this.active || this.closing || this.chromeDisposed || !this.zoomed || this.state.phase !== 'ready' ||
      this.state.unit?.key.equals(source) !== true || this.state.navigationRevision !== navigation) return
    this.zoomResetSerial += 1
    this.zoomResetCommand = new ReaderZoomResetCommand(this.zoomResetSerial,
      this.state.topologyRevision, this.state.navigationRevision)
  }

  private processingPolicySignature: string = ''

  private syncProcessingPolicy(state: ReaderPagedSnapshot, scope: ReaderTemporaryVariantScope | null): void {
    const policy = this.variantPolicy
    if (policy === null || !policy.supportsProcessing()) return
    const fallback = policy.defaultPreference()
    const signature = JSON.stringify([policy.revision, fallback.variant, fallback.identity,
      policy.automaticNext, this.temporaryVariantOverride.revision,
      this.cropPolicy?.enabled ?? false, this.cropPolicy?.sourceRevision ?? ''])
    if (signature === this.processingPolicySignature) return
    this.processingPolicySignature = signature
    this.session.setProcessingPolicy(new ReaderProcessingPolicy(signature, policy.automaticNext,
      (page: ReaderPage, automatic: boolean): ReaderVariantPreference =>
        this.temporaryVariantOverride.preference(scope?.unit.equals(page.unit) === true ? scope : null,
          page.sourceIndex, page.key, policy.processingPreference(page, automatic), true),
      (index: number, preference: ReaderVariantPreference, result: ReaderProcessingResult): void =>
        policy.selectionCompleted(index, preference, result)), this.cropPolicy?.sourceRevision ?? '')
  }

  private syncPreferredVariant(state: ReaderPagedSnapshot): void {
    const unit = state.unit?.key
    const temporaryScope = this.reconcileTemporaryVariantOverride(state)
    if (this.variantPolicy?.supportsProcessing() === true) {
      this.syncProcessingPolicy(state, temporaryScope)
      return
    }
    if (this.processingPolicySignature.length > 0) {
      this.processingPolicySignature = ''; this.session.setProcessingPolicy(null)
    }
    const fallback = this.variantPolicy?.defaultPreference() ?? new ReaderVariantPreference()
    const hasPerSourcePreference = this.variantPolicy?.hasPerSourcePreference() ?? false
    const context = JSON.stringify([unit?.scope ?? '', unit?.work ?? '', unit?.unit ?? '', state.navigationRevision,
      fallback.variant, fallback.identity, hasPerSourcePreference, this.variantPolicy?.revision ?? 0,
      this.temporaryVariantControl?.available ?? false, this.temporaryVariantOverride.revision])
    if (context !== this.variantAttemptContext) {
      this.variantAttemptContext = context
      this.variantAttempts.clear()
    }
    if (!this.active || this.closing || this.chromeDisposed || state.phase !== 'ready' ||
      state.kind !== 'original' || unit === undefined) return
    // The entry owns the selected display item's visible composite, including
    // both parts of a spread. Replacing either displayed asset can advance the
    // selection/load identity during flight. Offscreen neighbor preparation is
    // separate and remains available; resume the normal policy after finish.
    if (this.entryVariantBlocked) return
    state.frames.forEach((frame: ReaderPagedFrame): void => {
      if (frame.asset.phase !== 'displayed') return
      const resolved = this.variantPolicy?.preference(frame.part.sourceIndex) ?? fallback
      const preference = this.temporaryVariantOverride.preference(temporaryScope, frame.part.sourceIndex,
        frame.asset.page?.key ?? '', resolved)
      // A retained fallback remains displayed while the session has advanced
      // its request epoch for a replacement candidate. Do not reselect until
      // the candidate becomes current.
      if (frame.asset.requestId !== frame.asset.assetRequestId) {
        if (preference.variant === 'default') {
          this.session.cancelRetainedProcessedVariantReplacements([frame.part.sourceIndex])
        }
        return
      }
      if (preference.variant !== 'default' && preference.identity.length === 0) return
      const wantsDefault = preference.variant === 'default'
      if (wantsDefault && frame.asset.variant !== 'enhanced' &&
        !(hasPerSourcePreference && frame.asset.variant === 'translated')) {
        this.session.cancelProcessedVariantPreparations([frame.part.sourceIndex])
        return
      }
      if (!wantsDefault && (frame.asset.variant === 'original' ||
        (!hasPerSourcePreference && frame.asset.variant === 'translated') ||
        (frame.asset.variant === preference.variant && frame.asset.variantIdentity === preference.identity))) return
      const attempt = JSON.stringify([frame.part.sourceIndex, frame.slotId, frame.asset.requestId,
        preference.variant, preference.identity])
      if (this.variantAttempts.has(attempt)) return
      this.variantAttempts.add(attempt)
      void this.session.selectVariant(frame.slotId, frame.asset.requestId, unit.copy(), state.navigationRevision,
        preference.variant, preference.identity).then(result => {
          this.variantPolicy?.selectionCompleted(frame.part.sourceIndex, preference, result)
        })
    })
  }

  private reportInteractionBusy(): void {
    const busy = this.active && !this.closing && !this.chromeDisposed &&
      // A settled zoom still blocks paging, but waiting for it to unlock would starve HD processing.
      (this.touching || this.menuBlocksInput() || this.tapZonePreviewVisible || (this.inputLocked && !this.zoomed) ||
        this.entryTransition?.blocksInput() === true)
    this.session.setAutomaticPagingBusy(this.touching || this.inputLocked ||
      this.entryTransition?.blocksInput() === true)
    if (busy === this.interactionBusyReported) return
    this.interactionBusyReported = busy
    this.activitySink?.interactionBusyChanged(busy)
  }

  private publishObserved(state: ReaderPagedSnapshot): void {
    const anchor = state.observedAnchor
    if (!this.active || state.phase !== 'ready' || anchor === null ||
      state.observedSelectionId !== state.selectionId || state.unit?.key.equals(anchor.unit) !== true) return
    const signature = JSON.stringify([anchor.unit.scope, anchor.unit.work, anchor.unit.unit, anchor.pageKey,
      anchor.sourceIndexHint, anchor.fragment, anchor.x, anchor.y, state.observedSelectionId])
    if (signature !== this.lastObservedSignature) {
      this.lastObservedSignature = signature
      this.observation?.observeAnchor(anchor)
    }
    const position = state.observedPosition()
    if (position === null) return
    const positionSignature = JSON.stringify([signature, position.displayedSourceIndexes,
      position.terminalSourceDisplayed])
    if (positionSignature === this.lastObservedPositionSignature) return
    this.lastObservedPositionSignature = positionSignature
    this.observation?.observePosition(position)
  }

  @Monitor('chromeAppearance')
  syncControlSurface(): void {
    this.disableControlBlur = this.chromeAppearance.disableControlBlur === true
  }

  aboutToAppear(): void {
    this.syncControlSurface()
    this.chromeDisposed = false
    this.chromeCloseRequested = false
    // Initial chrome uses the same show ordering as a later tap.
    this.chromeVisible = false
    this.commitChromeVisible(this.initialChromeVisible)
    this.syncPreferredVariant(this.session.snapshot())
    this.session.setNeighborPreload(true)
    this.session.setPagedPreloadDepth(this.preloadDepth)
    this.session.setPreloadDepth(this.preloadDepth)
    this.appliedCropSourceRevision = this.cropPolicy?.sourceRevision ?? ''
    this.entryCropDeferred = this.entryVariantBlocked
    this.session.setCropPresentationDeferred(this.entryCropDeferred)
    this.session.setCropEnabled(this.cropPolicy?.enabled ?? false)
    this.session.setViewportActive(this.active)
    this.autoReadController.subscribe((enabled: boolean): void => {
      this.autoReadEnabled = enabled
      if (!enabled) this.session.cancelAutoReadSourcePreparations()
    })
    this.shareController.subscribe((busy: boolean): void => { this.shareBusy = busy; this.syncAutoRead() })
    this.saveController.subscribe((busy: boolean): void => { this.saveBusy = busy; this.syncAutoRead() })
    this.session.subscribe((state: ReaderPagedSnapshot): void => {
      if (this.retainedThumbnailUnit.length > 0 && (state.unit === null ||
        !state.unit.key.equals(this.state.unit?.key ?? this.initialUnit) ||
        state.unit.pageCount !== this.state.unit?.pageCount)) this.retainedThumbnailUnit = ''
      if (state.topologyRevision !== this.state.topologyRevision || state.navigationRevision !== this.state.navigationRevision ||
        state.displayIndex !== this.state.displayIndex) this.zoomed = false
      if (state.navigationRevision !== this.state.navigationRevision || state.displayIndex !== this.state.displayIndex ||
        state.unit?.key.equals(this.state.unit?.key ?? this.initialUnit) !== true) this.originalFeedbackEpoch += 1
      if (this.informationBusy && !this.informationPresented && state.navigationRevision !== this.informationNavigation) {
        this.informationEpoch += 1; this.informationBusy = false
      }
      this.state = state
      this.publishObserved(state)
      this.syncPreferredVariant(state)
      this.entryTransition?.update(state)
      this.updatePendingMediaTargets(state)
      this.syncAutoRead()
    }, (anchor: ReaderReadingAnchor, selectionId: number): void => {
      const state = this.state
      if (this.chromeDisposed || state.phase !== 'ready' || state.selectionId !== selectionId ||
        state.unit?.key.equals(anchor.unit) !== true) return
      // The session publishes the selection before any visibility receipt.
      // Confirm its anchor without invalidating unchanged images and chrome.
      state.anchor = anchor.copy()
      state.observedAnchor = anchor.copy()
      state.observedSelectionId = selectionId
      this.publishObserved(state)
    })
    this.inputConnection = this.input?.connect((intent: ReaderMoveIntent): boolean => this.externalMove(intent)) ?? 0
    void this.session.open(this.initialUnit, this.initialIndex)
  }

  @Monitor('preloadDepth')
  onPreloadDepthChanged(): void {
    this.session.setPagedPreloadDepth(this.preloadDepth)
    this.session.setPreloadDepth(this.preloadDepth)
  }

  @Monitor('chromeRepublishToken')
  onChromeRepublishTokenChanged(): void {
    if (this.chromeDisposed) return
    this.publishChromePresentation()
  }

  @Monitor('cropPolicy')
  onCropPolicyChanged(): void {
    // The host settings sheet can flip crop on/off while the reader stays open,
    // which changes only `enabled` and leaves the detector revision alone. Apply
    // the switch unconditionally (`setCropEnabled` is a no-op when unchanged) so
    // the retained page follows the host setting exactly as the legacy reader does.
    this.session.setCropEnabled(this.cropPolicy?.enabled ?? false)
    const revision = this.cropPolicy?.sourceRevision ?? ''
    if (revision === this.appliedCropSourceRevision) return
    this.appliedCropSourceRevision = revision
    this.session.refreshCrop()
  }

  aboutToDisappear(): void {
    this.chromeDisposed = true
    this.releaseImageFocus()
    this.temporaryVariantOverride.clear()
    this.autoReadController.close()
    this.invalidateChromeShow()
    this.entryTransition?.cancel()
    this.informationEpoch += 1
    this.shareController.close()
    this.saveController.close()
    this.saveFeedback = null
    this.input?.disconnect(this.inputConnection)
    if (this.interactionBusyReported) {
      this.interactionBusyReported = false
      this.activitySink?.interactionBusyChanged(false)
    }
    this.session.close()
  }

  @Monitor('active')
  onActiveChanged(): void {
    if (!this.active) {
      this.releaseImageFocus()
      this.originalFeedbackEpoch += 1
      this.invalidateChromeShow()
      this.entryTransition?.cancel()
      this.previewIndex = -1; this.tapZonePreviewVisible = false; this.touching = false
      if (!this.informationPresented) { this.informationEpoch += 1; this.informationBusy = false }
      this.variantAttemptContext = ''
      this.variantAttempts?.clear()
      this.zoomed = false
    }
    if (this.shareController.busy() || this.saveController.busy()) {
      this.updatePendingMediaTargets(this.session.snapshot())
    }
    this.flushSaveFeedback()
    this.session.setViewportActive(this.active)
    if (this.active) this.publishChromePresentation()
    this.reportInteractionBusy?.()
    this.syncPreferredVariant(this.session.snapshot())
    this.syncAutoRead()
  }

  @Monitor('temporaryVariantActive')
  onTemporaryVariantLifecycleChanged(): void {
    if (!this.temporaryVariantActive) {
      this.temporaryVariantOverride.clear()
      this.variantAttemptContext = ''
      this.variantAttempts?.clear()
    }
    this.syncPreferredVariant(this.session.snapshot())
  }

  @Monitor('variantPolicy')
  onVariantPolicyChanged(): void {
    this.syncPreferredVariant(this.session.snapshot())
  }

  @Computed
  private get entryVariantBlocked(): boolean {
    const phase = this.entryTransition?.phase
    return phase !== undefined && phase !== 'finished' && phase !== 'cancelled'
  }

  @Monitor('entryVariantBlocked')
  onEntryVariantGateChanged(): void {
    if (this.entryCropDeferred && !this.entryVariantBlocked) {
      this.entryCropDeferred = false
      if (this.entryTransition?.phase === 'finished' && this.active && !this.closing) {
        this.getUIContext().animateTo({ duration: 180, curve: Curve.FastOutSlowIn }, (): void => {
          UIUtils.applySync((): void => { this.session.setCropPresentationDeferred(false) })
        })
      } else {
        this.session.setCropPresentationDeferred(false)
      }
    }
    if (this.entryTransition?.phase === 'finished') this.syncPreferredVariant(this.session.snapshot())
  }

  @Monitor('temporaryVariantControl')
  onTemporaryVariantControlChanged(): void {
    this.syncPreferredVariant(this.session.snapshot())
  }

  @Monitor('autoReadPolicy', 'shareBusy', 'saveBusy', 'informationBusy', 'previewIndex')
  onAutoReadInputsChanged(): void { this.syncAutoRead() }

  @Monitor('autoReadStopRevision')
  onHostAutoReadStopRequested(): void { this.autoReadController.stop() }

  @Monitor('tapPolicy', 'tapZonePreviewRevision', 'tapZonePreviewRegions')
  onTapZonePreviewChanged(): void {
    const revision = this.tapPolicy?.previewRevision ?? this.tapZonePreviewRevision
    if (revision <= this.tapZonePreviewShownRevision || this.closing ||
      this.chromeDisposed || this.state.phase !== 'ready' || this.validTapZonePreviewRegions().length === 0) return
    this.tapZonePreviewShownRevision = revision
    this.tapZonePreviewVisible = true
    this.commitChromeVisible(false)
    this.reportInteractionBusy()
    this.syncAutoRead()
  }

  @Computed
  private get autoReadEntryBlocked(): boolean { return this.entryTransition?.phase === 'layout' }

  @Monitor('autoReadEntryBlocked')
  onAutoReadEntryChanged(): void { this.syncAutoRead() }

  private syncAutoRead(prepareForEnable: boolean = false): void {
    if (this.autoReadPolicy?.available !== true || this.closing || this.chromeCloseRequested || this.chromeDisposed) {
      this.autoReadController.stop()
      return
    }
    // update() builds a full chapter display map. Manual scrolling has no
    // auto-read timer; prepare from the current snapshot only when enabling it.
    if (!prepareForEnable && !this.autoReadController.isEnabled()) return
    this.autoReadController.update(this.state, this.active,
      this.touching || this.menuBlocksInput() || this.tapZonePreviewVisible || this.shareBusy || this.saveBusy ||
      this.informationBusy || this.state.originalPreparing ||
      this.previewIndex >= 0 || this.inputTopology !== this.state.topologyRevision || this.inputLocked ||
      this.entryTransition?.phase === 'layout', this.autoReadPolicy.seconds, this.autoReadPolicy.targetReadiness)
  }

  private toggleAutoRead(): void {
    if (this.autoReadPolicy?.available !== true || !this.active || this.closing || this.chromeCloseRequested) return
    this.syncAutoRead(!this.autoReadController.isEnabled())
    this.autoReadController.setEnabled(!this.autoReadController.isEnabled())
  }

  private setAutoRead(enabled: boolean): void {
    if (!enabled) this.autoReadController.stop()
    else if (!this.autoReadController.isEnabled()) this.toggleAutoRead()
  }

  private applyPolicy(policy: ReaderDisplayPolicy, intent: ReaderRuntimePolicyIntent): void {
    if (!this.active || this.closing || this.state.phase !== 'ready') return
    this.session.setPolicy(policy)
    this.preferenceSink?.policyChanged(this.session.snapshot().policy, intent)
  }

  private toggleCrop(): void {
    if (this.cropPolicy?.available !== true || !this.active || this.closing || this.state.phase !== 'ready') return
    const policy = this.state.policy.copy()
    this.session.setCropEnabled(!this.state.cropEnabled)
    this.preferenceSink?.cropChanged(this.session.snapshot().cropEnabled, policy)
  }

  private updatePendingMediaTargets(state: ReaderPagedSnapshot): void {
    // Save and share capture the current page at invocation. Only a pending
    // operation needs live invalidation when the reader moves or goes inactive.
    if (this.shareController.busy()) {
      const snapshot = this.mediaSnapshot(state, this.shareImageMenuTarget)
      this.shareController.update(snapshot === null ? null : ReaderImageShareTarget.from(snapshot), this.active)
    }
    if (this.saveController.busy()) {
      const snapshot = this.mediaSnapshot(state, this.saveImageMenuTarget)
      this.saveController.update(snapshot ?? state, this.active && snapshot !== null)
    }
  }

  private flushSaveFeedback(): void {
    if (!this.active || this.chromeDisposed || this.closing || this.chromeCloseRequested || this.saveFeedback === null) return
    this.getUIContext().getPromptAction().showToast({ message: this.saveFeedback })
    this.saveFeedback = null
  }

  private mediaSnapshot(state: ReaderPagedSnapshot, target?: ReaderImageMenuTarget): ReaderPagedSnapshot | null {
    return target === undefined ? state : this.session.imageMenuSnapshot(target)
  }

  // The More submenu and HD control have independent entry points.
  private imageLongPressActive(): boolean {
    return this.chromeAppearance.compactMoreActions === true && this.imageLongPressEnabled
  }

  private activeImagePressFeedback(): ReaderImagePressFeedback | null {
    return this.imageLongPressActive() && this.chromeAppearance.resolveImageContextMenuOptions !== undefined &&
      deviceInfo.sdkApiVersion >= 23 ? this.imagePressFeedback : null
  }

  @Monitor('imageLongPressEnabled')
  onImageLongPressEnabledChanged(): void {
    if (this.imageLongPressEnabled) return
    // Invalidate captures, queued frames and even an already presented native popup.
    this.imageMenuRequest = null
    this.releaseImageFocus()
  }

  private openImageMenu(windowX: number, windowY: number, target?: ReaderImageMenuTarget,
    pressedFrame?: ReaderPagedFrame, scale: number = 1): boolean {
    if (!this.imageLongPressActive()) return false
    if (!this.active || this.closing || this.chromeCloseRequested || this.menuBlocksInput() || this.tapZonePreviewVisible ||
      this.informationBusy || this.shareBusy || this.saveBusy || this.previewIndex >= 0 ||
      this.state.originalPreparing || this.state.phase !== 'ready' ||
      (this.mediaActions === null && !this.session.informationSupported() && this.hostActions === null)) return false
    const pressed = target === undefined ? null : this.session.imageMenuSnapshot(target)
    if (target !== undefined && pressed === null) return false
    const context = this.getUIContext()
    const rect = context.getComponentUtils().getRectangleById('rkit-reading-surface')
    const x = windowX - context.px2vp(rect.windowOffset.x)
    const y = windowY - context.px2vp(rect.windowOffset.y)
    const width = context.px2vp(rect.size.width)
    const height = context.px2vp(rect.size.height)
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || y < 0 || x >= width || y >= height ||
      this.imagePressOnChrome(windowX, windowY)) return false
    const frame = pressed?.frames[0] ?? pressedFrame
    const request = new ReaderImageMenuRequest(x, y, target, frame)
    if (this.chromeAppearance.resolveImageContextMenuOptions !== undefined && deviceInfo.sdkApiVersion >= 23 &&
      frame !== undefined && frame.asset.kind === 'original' && frame.asset.phase === 'displayed') {
      void this.captureImageFocus(request, frame, scale)
    } else {
      this.imageMenuRequest = request
    }
    return true
  }

  private imagePressOnChrome(windowX: number, windowY: number): boolean {
    if (!this.chromeShown()) return false
    const context = this.getUIContext()
    const px = context.vp2px(windowX)
    const py = context.vp2px(windowY)
    const utils = context.getComponentUtils()
    // During native menu teardown, hit testing can also deliver to the reader
    // beneath a control. Only exposed image pixels can open an image menu.
    return ['rkit-chrome-top', 'rkit-chrome-bottom'].some((id: string): boolean => {
      const region = utils.getRectangleById(id)
      return px >= region.windowOffset.x && px < region.windowOffset.x + region.size.width &&
        py >= region.windowOffset.y && py < region.windowOffset.y + region.size.height
    })
  }

  private pressedImageContentId(frame: ReaderPagedFrame): string {
    return `rkit-entry-content-${this.entryTransition?.entryId ?? 0}-${frame.slotId}-${frame.asset.assetRequestId}`
  }

  private pressedImageVisibleRect(frame: ReaderPagedFrame, scale: number, pressedScale: number): ReaderEntryRect | null {
    const context = this.getUIContext()
    const utils = context.getComponentUtils()
    const sourceId = 'rkit-image-focus-source'
    const source = utils.getRectangleById(sourceId)
    const content = context.getFrameNodeById(this.pressedImageContentId(frame))
    if (content === null) return null
    const bounds = content.getMeasuredSize()
    const origin = content.getPositionToWindowWithTransform()
    const x = context.vp2px(origin.x) - source.windowOffset.x
    const y = context.vp2px(origin.y) - source.windowOffset.y
    let top = 0
    let bottom = source.size.height
    if (this.chromeShown()) {
      const header = utils.getRectangleById('rkit-chrome-top')
      const footer = utils.getRectangleById('rkit-chrome-bottom')
      top = Math.max(top, header.windowOffset.y + header.size.height - source.windowOffset.y)
      if (footer.size.height > 0) bottom = Math.min(bottom, footer.windowOffset.y - source.windowOffset.y)
    }
    const left = Math.ceil(Math.max(0, x))
    const right = Math.floor(Math.min(source.size.width, x + bounds.width * scale * pressedScale))
    const clippedTop = Math.ceil(Math.max(top, y))
    const clippedBottom = Math.floor(Math.min(bottom, y + bounds.height * scale * pressedScale))
    const region = new ReaderEntryRect(left, clippedTop, right - left, clippedBottom - clippedTop)
    return region.valid() ? region : null
  }

  private async captureImageFocus(request: ReaderImageMenuRequest, frame: ReaderPagedFrame, scale: number): Promise<void> {
    const snapshot = this.session.snapshot()
    const epoch = ++this.imageFocusEpoch
    const context = this.getUIContext()
    // Preparing the focus pauses input independently of a native menu. A
    // rejected request or deactivation can release preparation before ArkUI
    // ever accepts the request or emits a disappearance callback.
    this.imageMenuPreparing = true
    this.imagePressFeedback.hold(this.pressedImageContentId(frame))
    this.reportInteractionBusy()
    this.syncAutoRead()
    try {
      const localScale = context.getComponentUtils().getRectangleById(this.pressedImageContentId(frame)).scale.x
      const pressedScale = Number.isFinite(localScale) && localScale >= 0.94 && localScale <= 1 ? localScale : 1
      const region = this.pressedImageVisibleRect(frame, scale, pressedScale)
      if (region !== null) {
        // Crop the actual composited page before reading pixels. This preserves
        // the visible zoom, filters, rotation and scrolling seam without loading
        // the whole source image or capturing the controls.
        const pixels = await context.getComponentSnapshot().get('rkit-image-focus-source', {
          region: { left: region.x, top: region.y, right: region.x + region.width, bottom: region.y + region.height },
        })
        if (this.imageFocusCurrent(epoch, snapshot, request)) {
          const focus = new ReaderPressedImageFocus(request, pixels, new ReaderEntryRect(
            context.px2vp(region.x), context.px2vp(region.y), context.px2vp(region.width), context.px2vp(region.height)),
            pressedScale)
          this.imageFocus = focus
          this.revealImageFocus(focus)
          return
        }
        void pixels.release().catch((): void => {})
      }
    } catch (_error) {
      // A stale or temporarily unavailable render surface keeps the media menu usable.
    }
    if (this.imageFocusCurrent(epoch, snapshot, request)) this.imageMenuRequest = request
    else if (epoch === this.imageFocusEpoch) this.releaseImageFocus()
  }

  private imageFocusCurrent(epoch: number, from: ReaderPagedSnapshot, request: ReaderImageMenuRequest): boolean {
    const current = this.session.snapshot()
    const frame = request.pressedFrame
    return this.imageMenuPreparing && !this.menuVisible && this.active && !this.closing &&
      !this.chromeCloseRequested && epoch === this.imageFocusEpoch &&
      current.phase === 'ready' && current.unit !== null && from.unit?.key.equals(current.unit.key) === true &&
      current.navigationRevision === from.navigationRevision && current.topologyRevision === from.topologyRevision &&
      (request.target !== undefined ? this.session.imageMenuSnapshot(request.target) !== null : frame === undefined ||
        current.frames.some(value => value.slotId === frame.slotId && value.part.fragment === frame.part.fragment &&
          value.asset.assetRequestId === frame.asset.assetRequestId && value.asset.phase === 'displayed'))
  }

  private revealImageFocus(focus: ReaderPressedImageFocus): void {
    if (this.imageFocus !== focus || this.openingImageFocus) return
    this.openingImageFocus = true
    const epoch = this.imageFocusEpoch
    const from = this.session.snapshot()
    const context = this.getUIContext()
    context.postFrameCallback(new ReaderChromeAfterFrame((): void => {
      if (epoch !== this.imageFocusEpoch) return
      if (this.imageFocusCurrent(epoch, from, focus.request)) this.imageMenuRequest = focus.request
      else this.releaseImageFocus()
    }))
  }

  private releaseImageFocus(): void {
    this.imagePressFeedback.release(this.imageLongPressEnabled && this.active && !this.closing && !this.chromeDisposed)
    this.imageFocusReturnTouch = false
    const preparing = this.imageMenuPreparing
    this.imageMenuPreparing = false
    if (preparing) this.imageMenuRequest = null
    this.imageFocusEpoch += 1
    this.openingImageFocus = false
    this.imageFocusAmount = 0
    this.imageFocusScale = 1
    const focus = this.imageFocus
    this.imageFocus = null
    if (focus !== null) void focus.pixels.release().catch((): void => {})
    if ((preparing || focus !== null) && !this.chromeDisposed) {
      this.reportInteractionBusy()
      this.syncAutoRead()
    }
  }

  private menuBlocksInput(): boolean {
    return this.menuVisible || this.imageMenuPreparing || this.imageFocus !== null
  }

  private updateMenuVisibility(visible: boolean, imageMenu: boolean = false): void {
    this.menuVisible = visible
    this.imageFocusReturnTouch = false
    if (visible && imageMenu) {
      this.imageMenuPreparing = false
      const focus = this.imageFocus
      if (focus !== null) {
        const context = this.getUIContext()
        // ArkUI foreground blur uses px. Convert once for the menu's window
        // so press focus has its own density-independent radius.
        this.imageFocusBlurRadiusPx = context.vp2px(READER_IMAGE_FOCUS_BLUR_RADIUS_VP)
        // The native popup owns the single haptic request. Its appearance is
        // also the start of the visible rebound and the backdrop blur.
        context.animateTo({ duration: 205, curve: Curve.FastOutSlowIn }, (): void => {
          this.imagePressFeedback.release(false)
          this.imageFocusScale = 1.055 / focus.pressedScale
          this.imageFocusAmount = 1
        })
      } else this.imagePressFeedback.release(true)
    }
    if (visible && !imageMenu && this.imageMenuPreparing) this.releaseImageFocus()
    if (!visible && imageMenu && this.imageFocus !== null && this.imageFocusAmount > 0) {
      const epoch = ++this.imageFocusEpoch
      const restScale = 1 / this.imageFocus.pressedScale
      this.getUIContext().animateTo({ duration: 200, curve: Curve.FastOutSlowIn, onFinish: (): void => {
        if (epoch === this.imageFocusEpoch) this.releaseImageFocus()
      } }, (): void => {
        this.imageFocusScale = restScale
        this.imageFocusAmount = 0
      })
    } else if (!visible && imageMenu) {
      this.releaseImageFocus()
    }
    this.reportInteractionBusy()
    this.syncAutoRead()
  }

  private async saveImage(choice: ReaderImageSaveChoice, target?: ReaderImageMenuTarget): Promise<void> {
    const host = this.mediaActions?.imageSave ?? null
    if (host === null || !this.active || this.closing || this.chromeCloseRequested ||
      this.saveBusy || this.shareBusy || this.informationBusy || this.previewIndex >= 0) return
    const state = this.session.snapshot()
    const snapshot = this.mediaSnapshot(state, target)
    if (snapshot === null || state.originalPreparing) return
    this.saveImageMenuTarget = target
    this.saveController.update(snapshot, this.active)
    const result = await this.saveController.save(host, choice)
    this.saveImageMenuTarget = undefined
    if (this.chromeDisposed) return
    if (result.outcome === 'failed') this.saveFeedback = $r('app.string.rkit_save_failed')
    else if (result.outcome === 'completed') {
      const saved = result.items.filter(item => item.status === 'saved').length
      const failed = result.items.filter(item => item.status === 'failed').length
      if (saved > 0) this.saveFeedback = saved === result.items.length ? $r('app.string.rkit_save_success') :
        $r('app.string.rkit_save_partial', saved, result.items.length)
      else if (failed > 0 || result.items.length === 0) this.saveFeedback = $r('app.string.rkit_save_failed')
    }
    this.flushSaveFeedback()
  }

  private async shareImage(target?: ReaderImageMenuTarget): Promise<void> {
    const host = this.mediaActions?.imageShare ?? null
    if (host === null || !this.active || this.previewIndex >= 0 || this.menuVisible || this.informationBusy || this.saveBusy ||
      this.shareBusy) return
    const state = this.session.snapshot()
    const snapshot = this.mediaSnapshot(state, target)
    if (snapshot === null || state.originalPreparing) return
    this.shareImageMenuTarget = target
    this.shareController.update(ReaderImageShareTarget.from(snapshot), this.active)
    const outcome = await this.shareController.share(host)
    this.shareImageMenuTarget = undefined
    if (outcome === 'failed' && this.active) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.rkit_share_failed') })
    }
  }

  private async selectOriginal(frames: ReaderPagedFrame[], unit: ReaderUnitKey, navigation: number, enabled: boolean): Promise<void> {
    if (!this.active || this.closing || this.chromeCloseRequested || this.chromeDisposed || this.saveBusy || this.shareBusy ||
      this.informationBusy || this.previewIndex >= 0 || this.session.snapshot().originalPreparing) return
    const epoch = this.originalFeedbackEpoch
    const displayIndex = this.session.snapshot().displayIndex
    const results = await Promise.all(frames.map(frame =>
      this.session.selectOriginal(frame.slotId, frame.asset.requestId, unit, navigation, enabled)))
    const current = this.session.snapshot()
    if (!this.active || this.closing || this.chromeCloseRequested || this.chromeDisposed || epoch !== this.originalFeedbackEpoch ||
      current.unit?.key.equals(unit) !== true || current.navigationRevision !== navigation || current.displayIndex !== displayIndex ||
      results.some(result => result === 'stale')) return
    const failed = frames.filter((_frame, index) => results[index] === 'unavailable')
    if (failed.length > 0) this.getUIContext().getPromptAction().showToast({
      message: $r('app.string.rkit_original_failed', failed.map(frame => `${frame.part.sourceIndex + 1}`).join(', ')),
    })
  }

  private text(name: string): string {
    // This HAR is merged into the host. Main/test packages do not share numeric resource IDs.
    return this.getUIContext().getHostContext()?.resourceManager.getStringByNameSync(name) ?? ''
  }

  private informationText(value: ReaderImageInformation, frame: ReaderPagedFrame): string {
    const unknown = this.text('rkit_unknown')
    const format = value.mimeType.startsWith('image/') ? value.mimeType.substring(6).toUpperCase() : unknown
    const bytes = value.bytes > 0 ? (value.bytes < 1024 ? `${value.bytes} B` : value.bytes < 1048576 ?
      `${(value.bytes / 1024).toFixed(1)} KB` : `${(value.bytes / 1048576).toFixed(1)} MB`) : unknown
    let variant = unknown
    if (value.variant === 'source') variant = this.text('rkit_info_source')
    else if (value.variant === 'resampled') variant = this.text('rkit_info_resampled')
    else if (value.variant === 'original') variant = this.text('rkit_original')
    else if (value.variant === 'enhanced') variant = this.text('rkit_info_enhanced')
    else if (value.variant === 'translated') variant = this.text('rkit_info_translated')
    const lines: string[] = [
      `${this.text('rkit_info_format')}${format}`,
      `${this.text('rkit_info_size')}${bytes}`,
      `${this.text('rkit_info_current')}${variant}`,
    ]
    if (value.originalAvailable !== null) lines.push(this.text(value.originalAvailable ?
      'rkit_info_original_available' : 'rkit_info_original_unavailable'))
    lines.push(`${this.text('rkit_info_dimensions')}${value.width > 0 && value.height > 0 ?
      `${value.width} x ${value.height}` : unknown}`)
    const supplemental = this.mediaActions?.informationSupplement?.(frame, value) ?? []
    lines.push(...supplemental.filter((line: string): boolean => line.trim().length > 0))
    return lines.join('\n')
  }

  private enhancementSourceIndex(): number {
    return this.state.anchor?.sourceIndexHint ?? -1
  }

  private enhancementVisible(): boolean {
    const preference = this.variantPolicy?.defaultPreference()
    return preference?.variant === 'enhanced' && preference.identity.length > 0
  }

  private enhancementSessionToggleAvailable(): boolean {
    return this.temporaryVariantControl?.onToggleSession != null && this.active && !this.closing &&
      !this.chromeDisposed && this.state.phase === 'ready'
  }

  private showEnhancementStatus(): boolean {
    return this.enhancementVisible() || this.temporaryVariantControl?.onToggleSession != null
  }

  private toggleEnhancementSession(): void {
    if (!this.enhancementSessionToggleAvailable()) return
    this.temporaryVariantOverride.clear()
    this.temporaryVariantControl?.onToggleSession?.()
  }

  private temporaryVariantScope(state: ReaderPagedSnapshot): ReaderTemporaryVariantScope | null {
    const unit = state.unit?.key
    if (unit === undefined || state.phase !== 'ready' || state.kind !== 'original') return null
    const pages: ReaderPage[] = []
    state.frames.forEach((frame: ReaderPagedFrame): void => {
      const page = frame.asset.page
      if (page === null || page === undefined || pages.some((value: ReaderPage): boolean =>
        value.sourceIndex === page.sourceIndex && value.key === page.key)) return
      pages.push(page.copy())
    })
    return pages.length > 0 ? ReaderTemporaryVariantScope.fromPages(unit, state.navigationRevision, pages) : null
  }

  private temporaryVariantToggleAvailable(state: ReaderPagedSnapshot = this.state): boolean {
    if (this.temporaryVariantControl?.available !== true || !this.enhancementVisible()) return false
    const scope = this.temporaryVariantScope(state)
    return scope !== null && this.canToggleVariantScope(scope)
  }

  private canToggleVariantScope(scope: ReaderTemporaryVariantScope): boolean {
    return scope.sources.every((source): boolean => {
      const preference = this.variantPolicy?.preference(source.sourceIndex) ?? new ReaderVariantPreference()
      return preference.variant === 'enhanced' && preference.identity.length > 0
    })
  }

  private reconcileTemporaryVariantOverride(state: ReaderPagedSnapshot): ReaderTemporaryVariantScope | null {
    // Until a user disables enhancement for the visible page, a new
    // render snapshot has no temporary scope to reconcile.
    if (!this.temporaryVariantOverride.hasOverride()) return null
    const scope = this.temporaryVariantScope(state)
    if (!this.temporaryVariantActive || this.closing || this.chromeDisposed ||
      this.temporaryVariantControl?.available !== true || !this.enhancementVisible() ||
      scope === null || !this.canToggleVariantScope(scope)) {
      this.temporaryVariantOverride.clear()
      return null
    }
    this.temporaryVariantOverride.reconcile(scope)
    return scope
  }

  private enhancementEnabledForCurrentUnit(): boolean {
    return this.temporaryVariantControl?.sessionEnabled !== false && (!this.temporaryVariantOverride.hasOverride() ||
      !this.temporaryVariantOverride.isDisabled(this.temporaryVariantScope(this.state)))
  }

  private toggleTemporaryVariant(): void {
    const scope = this.temporaryVariantScope(this.state)
    if (scope === null || !this.temporaryVariantToggleAvailable(this.state)) return
    const enabled = this.temporaryVariantOverride.toggle(scope)
    this.variantAttemptContext = ''
    this.variantAttempts.clear()
    this.temporaryVariantControl?.changed(enabled)
    this.syncPreferredVariant(this.session.snapshot())
  }

  private enhancementProcessing(): boolean {
    const sourceIndex = this.enhancementSourceIndex()
    return sourceIndex >= 0 && this.state.isPreparingVariant(sourceIndex, 'enhanced')
  }

  private enhancementApplied(): boolean {
    const sourceIndex = this.enhancementSourceIndex()
    return sourceIndex >= 0 && this.state.frames.some((frame: ReaderPagedFrame): boolean =>
      frame.part.sourceIndex === sourceIndex && frame.asset.phase === 'displayed' &&
      frame.asset.variant === 'enhanced')
  }

  private async showInformation(frame: ReaderPagedFrame, target?: ReaderImageMenuTarget): Promise<void> {
    const state = this.session.snapshot()
    const unit = this.mediaSnapshot(state, target)?.unit?.key.copy() ?? null
    if (!this.active || this.informationBusy || this.shareBusy || this.saveBusy || this.session.snapshot().originalPreparing ||
      this.previewIndex >= 0 || unit === null) return
    const epoch = ++this.informationEpoch
    console.info(`[ReaderSurface] information_request source=${frame.part.sourceIndex} slot=${frame.slotId} request=${frame.asset.assetRequestId}`)
    this.informationNavigation = state.navigationRevision
    this.informationBusy = true
    const value = await this.session.imageInformation(frame.slotId, frame.asset.assetRequestId, unit, state.navigationRevision, target)
    if (epoch !== this.informationEpoch) return
    if (!this.active || this.session.snapshot().navigationRevision !== state.navigationRevision) {
      this.informationBusy = false
      return
    }
    if (value === null) {
      console.warn('[ReaderSurface] information_unavailable')
      this.informationBusy = false
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.rkit_info_failed') })
      return
    }
    try {
      this.informationPresented = true
      console.info('[ReaderSurface] information_present')
      const options: AlertDialogParamWithConfirm | AlertDialogParamWithButtons | AlertDialogParamWithOptions = {
        title: $r('app.string.rkit_info_title', frame.part.sourceIndex + 1),
        message: this.informationText(value, frame),
        primaryButton: { value: $r('app.string.rkit_ok'), action: (): void => {} },
        onDidDisappear: (): void => {
          if (epoch === this.informationEpoch) { this.informationPresented = false; this.informationBusy = false }
        },
      }
      this.chromeAppearance.applyInformationDialogSurface?.(options)
      this.getUIContext().showAlertDialog(options)
    } catch (error) {
      console.warn(`[ReaderSurface] information_present_failed code=${(error as BusinessError).code ?? 0}`)
      this.informationPresented = false; this.informationBusy = false
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.rkit_info_failed') })
    }
  }

  private invalidateChromeShow(): void {
    this.chromeEpoch += 1
    this.chromeShowPending = false
    this.chromeHideFadePending = false
  }

  @Monitor('closing')
  onClosingChanged(): void {
    if (this.closing) {
      this.releaseImageFocus()
      this.temporaryVariantOverride.clear()
      this.originalFeedbackEpoch += 1
      this.session.cancelOriginalPreparations()
      this.autoReadController.stop()
      this.saveController.close()
      this.invalidateChromeShow()
      this.variantAttemptContext = ''
      this.variantAttempts?.clear()
    }
    this.reportInteractionBusy?.()
    this.syncPreferredVariant(this.session.snapshot())
  }

  private requestClose(): void {
    const context = ReaderCloseContext.fromViewport(this.state, this.getUIContext())
    this.chromeCloseRequested = true
    this.releaseImageFocus()
    this.originalFeedbackEpoch += 1
    this.session.cancelOriginalPreparations()
    this.autoReadController.stop()
    this.saveController.close()
    this.invalidateChromeShow()
    this.onClose(context)
  }

  private thumbnailUnitIdentity(): string {
    const unit = this.state.unit
    return JSON.stringify([unit?.key.scope, unit?.key.work, unit?.key.unit, unit?.pageCount])
  }

  private chromeShown(): boolean { return this.chromeVisible && !this.chromeSuppressed }

  private thumbnailRailExpanded(): boolean {
    return this.state.unit !== null && this.thumbnailsVisible && this.active && this.state.phase === 'ready'
  }

  private thumbnailRailMounted(): boolean {
    return this.state.unit !== null && (this.thumbnailRailVisible() ||
      this.retainedThumbnailUnit === this.thumbnailUnitIdentity())
  }

  private thumbnailRailHeight(): number { return this.thumbnailRailExpanded() ? 156 : 0 }

  private thumbnailRailVisible(): boolean {
    return this.chromeShown() && this.thumbnailsVisible && this.active && this.state.phase === 'ready'
  }

  private toggleThumbnails(): void {
    const nextVisible = !this.thumbnailsVisible
    this.getUIContext().animateTo({ duration: 220, curve: Curve.FastOutSlowIn }, (): void => {
      this.thumbnailsVisible = nextVisible
    })
  }

  private requestChapter(direction: 'previous' | 'next', source: ReaderUnitKey): void {
    const current = this.session.snapshot()
    if (this.chapterNavigation === null || this.chapterNavigation.busy || !this.active || this.closing ||
      this.chromeDisposed || this.chromeCloseRequested || current.phase !== 'ready' ||
      current.unit?.key.equals(source) !== true) return
    this.previewIndex = -1
    this.autoReadController.stop()
    this.chapterNavigation.request(direction, source)
  }

  private requestBoundaryChapter(direction: 'previous' | 'next', topology: number, navigation: number): void {
    const current = this.session.snapshot()
    if (current.policy.layout === 'continuous' || current.phase !== 'ready' ||
      topology !== current.topologyRevision || navigation !== current.navigationRevision ||
      current.unit === null) return
    const available = direction === 'previous' ? current.canPreviousUnit : current.canNextUnit
    if (available) this.requestChapter(direction, current.unit.key)
    else if (direction === 'next') this.reportForwardBoundary(current.unit.key)
  }

  private reportForwardBoundary(unit: ReaderUnitKey): void {
    if (!this.active || this.closing || this.chromeDisposed || this.chromeCloseRequested ||
      this.chapterNavigation?.busy === true) return
    this.onForwardBoundary(unit.copy())
  }

  private commitChromeVisible(visible: boolean): void {
    const wasVisible = this.chromeShown()
    const resumeDuringHideFade = visible && this.chromeHideFadePending
    this.chromeHideFadePending = false
    // A real window show finishes before chrome is painted. Without a window
    // controller, chrome remains synchronous and usable; never wait for an inset.
    this.chromeShowPending = visible && !this.chromeVisible && !resumeDuringHideFade &&
      this.windowPresentation !== null
    if (!this.chromeShowPending) this.chromeVisible = visible
    if (!visible) this.previewIndex = -1
    if (!visible && wasVisible && this.chromeMounted && this.windowPresentation !== null &&
      this.active && !this.closing && !this.chromeDisposed && !this.chromeCloseRequested) {
      // Symmetrical with reveal: fade chrome out in place before hiding the status bar
      // so the top bar does not jump upward while fading out.
      this.chromeEpoch += 1
      this.chromeHideFadePending = true
      this.activitySink?.chromeChanged(false)
      console.info('[ReaderSurface] chrome=false')
      return
    }
    this.publishChromePresentation()
  }

  private onChromeFadeOutComplete(): void {
    if (!this.chromeHideFadePending || this.chromeVisible || this.chromeShowPending ||
      !this.active || this.closing || this.chromeDisposed || this.chromeCloseRequested) return
    this.chromeHideFadePending = false
    this.publishChromePresentation()
  }

  private async finishChromeShow(epoch: number, operation: Promise<void>): Promise<void> {
    // Unsupported/failed native status-bar control must not strand the toolbar.
    try { await operation } catch (_) {}
    if (epoch !== this.chromeEpoch || !this.active || this.closing ||
      this.chromeDisposed || this.chromeCloseRequested || !this.chromeShowPending) return
    // The controller now waits for the actual native area when applicable:
    // NextN197/113 and /117 proved setter completion plus one frame was early.
    // This frame lets the host's existing safe-area parameters reach the view.
    // Zero-area/unavailable windows settle in the controller; never gate on this.topInset.
    this.getUIContext().postFrameCallback(new ReaderChromeAfterFrame((): void => {
      if (epoch !== this.chromeEpoch || !this.active || this.closing ||
        this.chromeDisposed || this.chromeCloseRequested || !this.chromeShowPending) return
      this.chromeShowPending = false
      this.chromeVisible = true
      this.activitySink?.chromeChanged(true)
      console.info('[ReaderSurface] chrome=true')
    }))
  }

  private publishChromePresentation(): void {
    const epoch = ++this.chromeEpoch
    const operation = this.windowPresentation?.presentChrome(
      this.chromeVisible || this.chromeShowPending || this.chromeHideFadePending,
      this.windowFullscreen, this.windowCanvasDark,
      (): boolean => epoch === this.chromeEpoch && this.active && !this.closing &&
        !this.chromeDisposed && !this.chromeCloseRequested) ?? Promise.resolve()
    if (this.chromeShowPending) {
      void this.finishChromeShow(epoch, operation)
    } else {
      void operation.catch((): void => {})
      this.activitySink?.chromeChanged(this.chromeVisible)
      console.info(`[ReaderSurface] chrome=${this.chromeVisible}`)
    }
  }

  @Monitor('windowPresentation', 'windowFullscreen', 'windowCanvasDark')
  onWindowPresentationChanged(): void {
    if (!this.chromeDisposed) this.publishChromePresentation()
  }

  private toggleChrome(): void {
    if (!this.active || this.closing || this.chromeDisposed || this.chromeCloseRequested) return
    this.commitChromeVisible(!(this.chromeVisible || this.chromeShowPending))
  }

  private chromeTransition(): TransitionEffect {
    return TransitionEffect.asymmetric(
      TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }),
      TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseIn }),
    )
  }

  private handleReaderTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      // The native mask owns the dismissal gesture. Only a fresh pointer
      // sequence in the reader can take over while the image returns.
      this.imageFocusReturnTouch = event.touches.length === 1 && !this.menuVisible &&
        !this.imageMenuPreparing && this.imageFocus !== null
    } else if (event.type === TouchType.Cancel || event.touches.length > 1) {
      this.imageFocusReturnTouch = false
    }
    this.touching = event.type !== TouchType.Up && event.type !== TouchType.Cancel
    this.reportInteractionBusy()
    this.syncAutoRead()
  }

  private pageTap(x: number, y: number): ReaderTapAction {
    if (!this.active || this.closing || this.chromeDisposed || this.chromeCloseRequested ||
      this.menuVisible || this.imageMenuPreparing || (this.imageFocus !== null && !this.imageFocusReturnTouch) ||
      this.shareBusy || this.saveBusy || this.informationBusy || this.tapZonePreviewVisible || this.previewIndex >= 0 ||
      !Number.isFinite(x) || !Number.isFinite(y)) return 'none'
    this.imageFocusReturnTouch = false
    const continuous = this.state.policy.layout === 'continuous'
    const session = this.session
    const topology = this.state.topologyRevision
    const navigation = this.state.navigationRevision
    const sessionNavigation = session.snapshot().navigationRevision
    const policyAction: ReaderTapAction | null = this.tapPolicy?.resolve(x, y, this.state.policy.layout) ?? null
    const action: ReaderTapAction = policyAction !== null ? policyAction : this.tapZoneResolver !== null
      ? this.tapZoneResolver(x, y, this.state.policy.layout)
      : continuous || (x >= 1 / 3 && x <= 2 / 3) ? 'menu' : x < 1 / 3 ? 'left' : 'right'
    if (!this.active || this.closing || this.chromeDisposed || this.chromeCloseRequested ||
      this.session !== session || this.state.topologyRevision !== topology ||
      this.state.navigationRevision !== navigation || session.snapshot().navigationRevision !== sessionNavigation) return 'none'
    if (action === 'menu') { this.toggleChrome(); return 'menu' }
    if (action === 'none') return action
    // A pending original/entry geometry cannot veto a navigation intent.
    // The session owns whether the requested page exists; zoom owns pixels.
    if (this.entryTransition?.phase === 'layout') this.entryTransition.cancel()
    if (continuous) return action
    const previous = action === 'previous' ||
      (action === 'left' && this.state.policy.direction === 'ltr') ||
      (action === 'right' && this.state.policy.direction === 'rtl')
    const direction: ReaderMoveIntent = previous ? 'previous' : 'next'
    const current = session.snapshot()
    const atBoundary = current.displayCount > 0 && current.displayIndex === this.state.displayIndex &&
      (direction === 'previous' ? current.displayIndex === 0 : current.displayIndex + 1 === current.displayCount)
    const nativeTarget = current.pagerIndex + (direction === 'next' ? 1 : -1)
    const preparedNeighbor = nativeTarget >= 0 && nativeTarget < current.pagerKeys.length
    if (atBoundary && !preparedNeighbor && !this.inputLocked) {
      this.requestBoundaryChapter(direction, topology, navigation)
    } else {
      this.requestMove(direction)
    }
    return action
  }

  private retry(topology: number, key: string, slot: number, request: number): void {
    void this.session.retryItem(topology, key, slot, request)
  }

  private resolveNotice(topology: number, navigation: number, key: string,
    slot: number, request: number, noticeId: string): Promise<boolean> {
    return this.session.resolveNoticeItem(topology, navigation, key, slot, request, noticeId)
  }

  private externalMove(intent: ReaderMoveIntent, continuousViewport: boolean = true): boolean {
    if (!this.active || this.closing || this.chromeDisposed || this.chromeCloseRequested ||
      this.touching || this.menuBlocksInput() || this.shareBusy || this.saveBusy || this.informationBusy ||
      this.tapZonePreviewVisible || this.previewIndex >= 0 ||
      this.inputLocked) return false
    if (this.entryTransition?.phase === 'layout') this.entryTransition.cancel()
    return this.requestMove(intent, continuousViewport)
  }

  private continuousInput: ReaderInputPort = new ReaderInputPort()

  private requestMove(intent: ReaderMoveIntent, continuousViewport: boolean = true): boolean {
    const before = this.session.snapshot()
    if (continuousViewport && before.policy.layout === 'continuous') {
      if (this.autoScrollSpeed > 0) this.onAutoScrollStop()
      return this.continuousInput.move(intent)
    }
    // The automatic reader retains its own stop behavior. An explicit hardware
    // command can report the same exhausted pager edge as a tap or touch swipe.
    if (continuousViewport && intent === 'next' && before.policy.layout !== 'continuous' &&
      before.phase === 'ready' && before.unit !== null && !before.canNextUnit &&
      before.pagerKeys.length > 0 && before.pagerIndex + 1 === before.pagerKeys.length &&
      before.topologyRevision === this.state.topologyRevision &&
      before.navigationRevision === this.state.navigationRevision) {
      this.reportForwardBoundary(before.unit.key)
      return false
    }
    if (this.pageTurnAnimation && before.policy.layout !== 'continuous' &&
      before.topologyRevision === this.state.topologyRevision &&
      before.navigationRevision === this.state.navigationRevision &&
      before.displayIndex === this.state.displayIndex) {
      const target = before.pagerIndex + (intent === 'next' ? 1 : -1)
      if (target < 0 || target >= before.pagerKeys.length) return false
      this.pagerCommand = new ReaderPagerCommand(
        ++this.pagerCommandSerial,
        target,
        before.topologyRevision,
        before.navigationRevision,
        before.pagerKeys[target],
      )
      return true
    }
    const navigation = before.navigationRevision
    if (before.policy.layout === 'continuous') this.session.move(intent)
    else this.session.selectPagerIndex(before.pagerIndex + (intent === 'next' ? 1 : -1),
      before.topologyRevision, before.navigationRevision)
    return this.session.snapshot().navigationRevision !== navigation
  }

  private reportInputLock(locked: boolean, topology: number): void {
    if (topology !== this.state.topologyRevision) return
    this.inputTopology = topology
    this.inputLocked = locked
    this.reportInteractionBusy()
    this.syncAutoRead()
  }

  private reportAssetPresented(slotId: number, requestId: number, success: boolean, width: number, height: number): void {
    // Host diagnostics are observational only: a host exception must never
    // block the core presentation acknowledgement that already existed here.
    try {
      this.onAssetPresented(slotId, requestId, success, width, height)
    } catch (_) {
    }
    this.session.reportPresentation(slotId, requestId, success, width, height)
  }

  private validTapZonePreviewRegions(): ReaderTapZonePreviewRegion[] {
    const regions = this.tapPolicy?.previewRegions() ?? this.tapZonePreviewRegions
    return regions.filter((region: ReaderTapZonePreviewRegion): boolean => region.valid())
  }

  private tapZonePreviewColor(action: ReaderTapAction): ResourceColor {
    if (action === 'previous') return '#CCFF7733'
    if (action === 'next') return '#CC3FAE58'
    if (action === 'left') return '#CC7D1128'
    if (action === 'right') return '#CC5F8F99'
    return '#CC756872'
  }

  private tapZonePreviewLabel(action: ReaderTapAction): Resource {
    if (action === 'previous') return $r('app.string.rkit_previous_page')
    if (action === 'next') return $r('app.string.rkit_next_page')
    if (action === 'left') return $r('app.string.rkit_tap_left')
    if (action === 'right') return $r('app.string.rkit_tap_right')
    return $r('app.string.rkit_tap_menu')
  }

  private dismissTapZonePreview(): void {
    if (!this.tapZonePreviewVisible) return
    this.tapZonePreviewVisible = false
    this.reportInteractionBusy()
    this.syncAutoRead()
  }

  @Builder
  private HostModeControl(params: ReaderModeControlParams) {
    if (this.modeControl !== undefined) this.modeControl(params)
  }

  @Builder
  private HostAutoReadControl(params: ReaderAutoReadControlParams) {
    if (this.autoReadControl !== undefined) this.autoReadControl(params)
  }

  private hasPageStatus(): boolean {
    return (this.showPageNumber || (this.showPersistentEnhancement && this.showEnhancementStatus())) &&
      this.state.unit !== null &&
      this.state.unit.pageCount > 0
  }

  @Builder
  private HostBottomStatus() {
    Row() {
      if (this.bottomStatus !== undefined) this.bottomStatus()
    }.hitTestBehavior(HitTestMode.None)
  }

  private pageStatusMinHeight(): number {
    return this.pageStatusAlignmentHeight > 0
      ? Math.max(this.pageStatusAlignmentHeight, ENHANCEMENT_STATUS_BUTTON_SIZE) : 0
  }

  private pageStatusBottomMargin(): number {
    // Hold the center steady when HD appears or disappears, while keeping its full touch target.
    const extraHeight = this.pageStatusMinHeight() - this.pageStatusAlignmentHeight
    return this.bottomInset + Math.max(0, READER_PERSISTENT_STATUS_BOTTOM_MARGIN_VP - extraHeight / 2)
  }

  @Builder
  private PersistentPageStatus(bottomMargin: number) {
    ReaderPageStatus({ value: `${(this.state.anchor?.sourceIndexHint ?? 0) + 1} / ${this.state.unit?.pageCount ?? 0}`,
      bottomMargin, minHeight: this.pageStatusMinHeight(),
      showPageNumber: this.showPageNumber, pageNumberFontSize: this.pageNumberFontSize,
      showEnhancement: this.showPersistentEnhancement && this.showEnhancementStatus(),
      enhancementProcessing: this.enhancementVisible() && this.enhancementProcessing(),
      enhancementApplied: this.enhancementVisible() && this.enhancementApplied(),
      enhancementEnabled: this.enhancementEnabledForCurrentUnit(),
      enhancementToggleAvailable: this.showPersistentEnhancement && this.temporaryVariantToggleAvailable(), accent: this.accent,
      enhancementSessionToggleAvailable: this.showPersistentEnhancement && this.enhancementSessionToggleAvailable(),
      onToggleEnhancementSession: (): void => { this.toggleEnhancementSession() },
      onToggleEnhancement: (): void => { this.toggleTemporaryVariant() } })
  }

  @Builder
  private HostTitleControl(params: Binding<ReaderTitleParams>) {
    if (this.titleControl !== undefined) {
      this.titleControl(params)
    }
  }

  @Builder
  private ReaderScene() {
    Stack({ alignContent: Alignment.Bottom }) {
      // The canvas and Reader body have distinct transition owners. A host can
      // fade this backdrop while a root proxy owns the moving image, without
      // exposing the destination beneath an abruptly removed Reader surface.
      if (usesFullscreenPaperTexture(this.imageEffects)) {
        // Only the static colors belong in this offscreen pass. Keep the native
        // resource binding outside the dark content theme and HDR pages out of it.
        Stack() {
          Column() {}.width('100%').height('100%').backgroundColor(this.canvasBackground)
          Column() {}.width('100%').height('100%').backgroundColor(this.imageEffects.paperToneColor)
            .blendMode(BlendMode.MODULATE).hitTestBehavior(HitTestMode.None)
        }.width('100%').height('100%')
          .opacity(this.canvasBackdropOpacity)
          .grayscale(this.imageEffects.grayscale ? 1 : 0)
          .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
          .hitTestBehavior(HitTestMode.None)
      } else {
        Column() {}.width('100%').height('100%')
          .backgroundColor(this.canvasBackground)
          .opacity(this.canvasBackdropOpacity)
          .hitTestBehavior(HitTestMode.None)
      }
      Stack({ alignContent: Alignment.Bottom }) {
      // Preview pixels remain beneath request-owned feedback until the original is readable.
      // A host supplies preview data but cannot render an independent loading layer.
      this.OpeningPreview()
      if (this.entryTransition !== null && this.entryPreview !== null) {
        ReaderEntryPreview({ entry: this.entryTransition, source: this.entryPreview })
      }
      // Keep the content theme independent of the host canvas.
      WithTheme({ colorMode: ThemeColorMode.DARK }) {
        Stack() {
        if (this.state.policy.layout === 'continuous') {
          ReaderContinuousSurface({
            imagePressFeedback: this.activeImagePressFeedback(),
            loadingInk: this.loadingInk ?? this.canvasForeground,
            imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
            ignoreHeldTap: this.chromeAppearance.compactMoreActions === true && !this.imageLongPressEnabled,
            doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
            pageGap: this.pageGap, pageTurnAnimation: this.pageTurnAnimation, input: this.continuousInput,
            webtoonWidthRatio: this.webtoonWidthRatio, webtoonTurnDistanceRatio: this.webtoonTurnDistanceRatio,
            snapshot: this.state, active: this.active,
            autoScrollSpeed: this.autoScrollSpeed,
            autoScrollPaused: this.menuBlocksInput() || this.touching ||
              this.shareBusy || this.saveBusy || this.informationBusy ||
              this.previewIndex >= 0 || this.tapZonePreviewVisible,
            onAutoScrollStop: this.onAutoScrollStop,
            zoomResetCommand: this.zoomResetCommand,
            entryTransition: this.entryTransition,
            onInputLockChange: (locked: boolean, topology: number): void => { this.reportInputLock(locked, topology) },
            onZoomedChange: (zoomed: boolean, topology: number, navigation: number): void => {
              this.reportZoomed(zoomed, topology, navigation)
            },
            onBoundary: (direction: 'previous' | 'next', topology: number, navigation: number,
              edgeKey: string, stillAtEdge: () => boolean): void => {
              const end = this.session.requestContinuousBoundary(topology, navigation, direction, edgeKey, stillAtEdge)
              if (end !== null) this.reportForwardBoundary(end)
            },
            onContinuationRetry: (key: string, topology: number, navigation: number): void => {
              this.session.retryContinuousContinuation(key, topology, navigation)
            },
            onImageLongPress: !this.imageLongPressActive() ? undefined :
              (x: number, y: number, target: ReaderImageMenuTarget, scale?: number): boolean =>
                this.openImageMenu(x, y, target, undefined, scale),
            onTap: (x: number, y: number): ReaderTapAction => {
              const action = this.pageTap(x, y)
              if (this.autoScrollSpeed > 0 && (action === 'next' || action === 'previous')) this.onAutoScrollStop()
              return action
            },
            onRange: (start: number, end: number, topology: number, navigation: number, position?: number): void => {
              this.session.setContinuousRange(start, end, topology, navigation, position)
            },
            onDecodedOriginal: (slot: number, request: number): void => { this.session.reportDecoded(slot, request) },
            onPresented: (slot: number, request: number, success: boolean, width: number, height: number): void => {
              this.reportAssetPresented(slot, request, success, width, height)
            },
            onRetry: (topology: number, key: string, slot: number, request: number): void => {
              this.retry(topology, key, slot, request)
            },
            onNoticeAction: (topology: number, navigation: number, key: string, slot: number,
              request: number, noticeId: string): Promise<boolean> => {
              return this.resolveNotice(topology, navigation, key, slot, request, noticeId)
            },
            onFailed: (topology: number, key: string, slot: number, request: number, fragment: ReaderFragment): void => {
              this.session.reportCachedRenderFailure(topology, key, slot, request, fragment)
            },
            onVisible: (topology: number, navigation: number, key: string, slot: number, request: number, x: number, y: number): void => {
              this.session.reportContinuousVisible(topology, navigation, key, slot, request, x, y)
            },
          })
        } else {
          ReaderPagerSurface({
            imagePressFeedback: this.activeImagePressFeedback(),
            fitPagedImageDecode: this.fitPagedImageDecode,
            imageScaleType: this.imageScaleType, zoomStart: this.zoomStart,
            loadingInk: this.loadingInk ?? this.canvasForeground,
            imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
            ignoreHeldTap: this.chromeAppearance.compactMoreActions === true && !this.imageLongPressEnabled,
            doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
            pageGap: this.pageGap,
            snapshot: this.state, active: this.active,
            zoomResetCommand: this.zoomResetCommand,
            command: this.pagerCommand,
            entryTransition: this.entryTransition,
            onViewportChange: (width: number, height: number): void => {
              this.session.setAutomaticPagingViewport(width, height)
            },
            onInputLockChange: (locked: boolean, topology: number): void => { this.reportInputLock(locked, topology) },
            onZoomedChange: (zoomed: boolean, topology: number, navigation: number): void => {
              this.reportZoomed(zoomed, topology, navigation)
            },
            onBoundary: (direction: 'previous' | 'next', topology: number, navigation: number): void => {
              this.requestBoundaryChapter(direction, topology, navigation)
            },
            onImageLongPress: !this.imageLongPressActive() ? undefined :
              (x: number, y: number, frame?: ReaderPagedFrame, scale?: number): boolean =>
                this.openImageMenu(x, y, undefined, frame, scale),
            onTap: (x: number, y: number): void => { this.pageTap(x, y) },
            onPrepareTarget: (index: number, topology: number, navigation: number,
              adjacentEdge?: 'retire-spare' | 'prepare'): void => {
              this.session.preparePagerTarget(index, topology, navigation, adjacentEdge)
            },
            onSelect: (index: number, topology: number, navigation: number): void => {
              this.session.selectPagerIndex(index, topology, navigation)
            },
            onDecodedOriginal: (slot: number, request: number): void => { this.session.reportDecoded(slot, request) },
            onPresented: (slot: number, request: number, success: boolean, width: number, height: number): void => {
              this.reportAssetPresented(slot, request, success, width, height)
            },
            onRetry: (topology: number, key: string, slot: number, request: number): void => {
              this.retry(topology, key, slot, request)
            },
            onNoticeAction: (topology: number, navigation: number, key: string, slot: number,
              request: number, noticeId: string): Promise<boolean> => {
              return this.resolveNotice(topology, navigation, key, slot, request, noticeId)
            },
            onFailed: (topology: number, key: string, slot: number, request: number, fragment: ReaderFragment): void => {
              this.session.reportCachedRenderFailure(topology, key, slot, request, fragment)
            },
            onVisible: (selection: number, slot: number, request: number, fragment: ReaderFragment): void => {
              this.session.reportVisible(selection, slot, request, fragment)
            },
          })
        }
        // Snapshot the same fixed fibers the reader sees, above inverted pages
        // and below the error, status, preview and chrome siblings.
        if (usesFullscreenPaperTexture(this.imageEffects) && this.imageEffects.paperTexture !== undefined) {
          Column() {}.width('100%').height('100%')
            .backgroundImage(this.imageEffects.paperTexture, ImageRepeat.XY)
            .backgroundImageSize({ width: READER_PAPER_TEXTURE_TILE_SIZE, height: READER_PAPER_TEXTURE_TILE_SIZE })
            .opacity(this.imageEffects.paperTextureOpacity)
            .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
        }
        }.width('100%').height('100%').opacity(this.contentOpacity).id('rkit-image-focus-source')
      }
      if (this.state.error.length > 0) {
        Column({ space: 16 }) {
          Text(this.catalogFailureText?.() || $r('app.string.rkit_catalog_failed')).fontColor(this.canvasForeground).fontSize(16)
          Button(this.catalogFailureActionLabel?.() || $r('app.string.rkit_retry')).height(40).constraintSize({ minWidth: 120 })
            .backgroundColor(this.accent).fontColor(Color.White)
            .onClick((): void => {
              if (this.catalogFailureAction !== null) void this.catalogFailureAction()
              else void this.session.retry()
            })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center).padding(24)
          // A failed catalog has no page to own taps. The retry button still
          // handles its own tap and the surrounding surface owns the chrome.
          .onClick((): void => {
            if (!this.menuVisible && !this.tapZonePreviewVisible) this.toggleChrome()
          })
      }
      if (this.hostStatus !== null && this.hostStatus.text.length > 0) {
        Row({ space: 8 }) {
          if (this.hostStatus.busy) {
            LoadingProgress().width(18).height(18).color(Color.White)
          } else {
            SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(18).fontColor([Color.White])
          }
          Text(this.hostStatus.text).fontSize(12).fontColor(Color.White).maxLines(2)
        }.padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .backgroundColor('#CC000000').borderRadius(20)
          .position({ x: 16, y: this.topInset + 72 }).hitTestBehavior(HitTestMode.None)
          .id('rkit-host-status')
      }
      if (this.tapZonePreviewVisible) {
        this.TapZonePreview()
      }
      ReaderChrome({ appearance: this.chromeAppearance, hostModeControlAvailable: this.modeControl !== undefined,
        modeControl: (params: ReaderModeControlParams): void => { this.HostModeControl(params) },
        hostTitleControlAvailable: this.titleControl !== undefined,
        titleControl: (params: Binding<ReaderTitleParams>): void => {
          this.HostTitleControl(params)
        },
        snapshot: this.state, active: this.active, visible: this.chromeShown(),
        imageMenuRequest: this.imageMenuRequest,
        onImageMenuRejected: (request: ReaderImageMenuRequest): void => {
          if (this.imageMenuPreparing && request === this.imageMenuRequest) this.releaseImageFocus()
        },
        resolveImageMenuTarget: (target: ReaderImageMenuTarget): ReaderPagedSnapshot | null =>
          this.session.imageMenuSnapshot(target),
        thumbnailRailMounted: this.thumbnailRailMounted(),
        thumbnailRailExpanded: this.thumbnailRailExpanded(),
        thumbnailRailHeight: 156,
        thumbnailRail: (): void => { this.ThumbnailRailContent() },
        topInset: this.topInset,
        bottomInset: this.bottomInset, accent: this.accent, onClose: (): void => this.requestClose(),
        thumbnailsVisible: this.thumbnailsVisible,
        chapterNavigationAvailable: this.chapterNavigation !== null,
        chapterNavigationBusy: this.chapterNavigation?.busy ?? false,
        onChapter: (direction: 'previous' | 'next', source: ReaderUnitKey): void => {
          this.requestChapter(direction, source)
        },
        shareAvailable: this.mediaActions !== null && this.mediaActions.imageShare !== null,
        shareBusy: this.shareBusy,
        saveAvailable: this.mediaActions !== null && this.mediaActions.imageSave !== null,
        saveBusy: this.saveBusy,
        hostAutoReadControlAvailable: this.autoReadControl !== undefined,
        autoReadControl: (params: ReaderAutoReadControlParams): void => { this.HostAutoReadControl(params) },
        autoReadAvailable: this.autoReadPolicy?.available === true, autoReadEnabled: this.autoReadEnabled,
        cropAvailable: this.cropPolicy?.available === true,
        enhancementVisible: this.showEnhancementStatus(),
        enhancementProcessing: this.enhancementProcessing(),
        enhancementApplied: this.enhancementApplied(),
        enhancementEnabled: this.enhancementEnabledForCurrentUnit(),
        enhancementToggleAvailable: this.temporaryVariantToggleAvailable(),
        enhancementSessionToggleAvailable: this.enhancementSessionToggleAvailable(),
        onToggleEnhancementSession: (): void => { this.toggleEnhancementSession() },
        onToggleEnhancement: (): void => { this.toggleTemporaryVariant() },
        hostSettingsAvailable: this.hostSettings !== null,
        onHostSettings: (): void => { this.hostSettings?.request() },
        externalOpenAvailable: this.externalOpen !== null,
        onExternalOpen: (source: ReaderUnitKey): void => { this.externalOpen?.request(source) },
        hostActions: this.hostActions?.items() ?? [],
        onHostAction: (id: string, source: ReaderUnitKey, navigation: number, sourceIndex: number,
          target?: ReaderImageMenuTarget): void => {
          if (target === undefined) this.hostActions?.request(id, source, navigation, sourceIndex)
          else this.hostActions?.request(id, source, navigation, sourceIndex, target)
        },
        hostCenterActionAvailable: this.centerAction !== null,
        hostCenterActionLabel: this.centerAction?.label ?? '',
        onHostCenterAction: (source: ReaderUnitKey, navigation: number): void => {
          this.centerAction?.request(source, navigation)
        },
        onCrop: (): void => { this.toggleCrop() },
        originalAvailable: this.session.originalSelectionSupported(),
        onOriginal: (frames: ReaderPagedFrame[], unit: ReaderUnitKey, navigation: number, enabled: boolean): void => {
          void this.selectOriginal(frames, unit, navigation, enabled)
        },
        onAutoRead: (): void => { this.toggleAutoRead() },
        onSetAutoRead: (enabled: boolean): void => { this.setAutoRead(enabled) },
        onSave: (choice: ReaderImageSaveChoice, target?: ReaderImageMenuTarget): void => { void this.saveImage(choice, target) },
        informationBusy: this.informationBusy,
        informationPreparing: this.informationBusy && !this.informationPresented,
        informationAvailable: this.session.informationSupported(),
        zoomResetAvailable: this.zoomed,
        onResetZoom: (source: ReaderUnitKey, navigation: number): void => { this.resetZoom(source, navigation) },
        onReload: (frame: ReaderPagedFrame, _unit: ReaderUnitKey, topology: number, navigation: number,
          itemKey: string): void => {
          void this.session.reloadItem(topology, navigation, itemKey, frame.slotId, frame.asset.requestId)
        },
        onInformation: (frame: ReaderPagedFrame, target?: ReaderImageMenuTarget): void => { void this.showInformation(frame, target) },
        onShare: (target?: ReaderImageMenuTarget): void => { void this.shareImage(target) },
        onMenuVisible: (visible: boolean, imageMenu?: boolean): void => { this.updateMenuVisibility(visible, imageMenu) },
        onThumbnails: (): void => { this.toggleThumbnails() },
        onPolicy: (policy: ReaderDisplayPolicy, intent: ReaderRuntimePolicyIntent): void => {
          this.applyPolicy(policy, intent)
        },
        onShiftSpread: (unit: ReaderUnitKey, topology: number, navigation: number): void => {
          this.session.shiftSpread(unit, topology, navigation)
        },
        onPreview: (index: number, unit: ReaderUnitKey | null, navigation: number): void => {
          this.previewIndex = this.active && this.chromeVisible && unit !== null &&
            this.state.unit?.key.equals(unit) && this.state.navigationRevision === navigation ? index : -1
          this.syncAutoRead()
          console.info(`[ReaderSurface] preview_source=${this.previewIndex} reading_source=${this.state.anchor?.sourceIndexHint ?? -1}`)
        },
        onSeek: (index: number, unit: ReaderUnitKey, navigation: number): void => {
          this.session.seekSource(index, unit, navigation)
          console.info(`[ReaderSurface] seek_source=${index}`)
        },
        onMountedChange: (mounted: boolean): void => {
          this.chromeMounted = mounted
          if (!mounted) this.chromeHideFadePending = false
        },
        onFadeOutComplete: (): void => {
          this.onChromeFadeOutComplete()
        },
      })
      if (this.chromeShown()) {
        if (this.bottomStatusVisible && this.bottomStatus !== undefined) {
          Row() { this.HostBottomStatus() }
            .margin({ bottom: this.bottomInset + this.chromeAppearance.bottomHeight + this.thumbnailRailHeight() + 4 })
            .hitTestBehavior(HitTestMode.None)
            .transition(this.chromeTransition())
        }
      } else if (this.bottomStatusVisible && this.bottomStatus !== undefined) {
        // One bottom anchor for both rows. The passive status cannot cover
        // the counter or take the taps intended for the reading surface.
        Column({ space: 4 }) {
          this.HostBottomStatus()
          if (this.hasPageStatus()) this.PersistentPageStatus(0)
        }.width('100%').margin({ bottom: this.hasPageStatus() ? this.pageStatusBottomMargin() :
          this.bottomInset + READER_PERSISTENT_STATUS_BOTTOM_MARGIN_VP }).hitTestBehavior(HitTestMode.Transparent)
      } else if (this.hasPageStatus()) {
        this.PersistentPageStatus(this.pageStatusBottomMargin())
      }
      }.width('100%').height('100%').opacity(this.bodyOpacity)
    }.width('100%').height('100%').backgroundColor(Color.Transparent)
      .blur(this.chromeAppearance.disableControlBlur ? 0 : this.imageFocusBlurRadiusPx * this.imageFocusAmount)
  }

  @Builder
  private PressedImage(focus: ReaderPressedImageFocus) {
    Image(focus.pixels).syncLoad(true)
      .width(focus.rect.width).height(focus.rect.height).objectFit(ImageFit.Fill)
      .position({ x: focus.rect.x, y: focus.rect.y })
      .scale({ x: this.imageFocusScale, y: this.imageFocusScale,
        centerX: Math.max(0, Math.min(focus.rect.width, focus.request.x - focus.rect.x)),
        centerY: Math.max(0, Math.min(focus.rect.height, focus.request.y - focus.rect.y)) })
      .translate({ y: -9 * this.imageFocusAmount })
      .shadow({ radius: 12 * this.imageFocusAmount, color: '#40000000', offsetY: 3 * this.imageFocusAmount })
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
      .id('rkit-pressed-image-preview')
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      this.ReaderScene()
      if (this.imageFocus !== null) this.PressedImage(this.imageFocus)
    }.width('100%').height('100%').clip(true).id('rkit-reading-surface')
      .onTouch((event: TouchEvent): void => { this.handleReaderTouch(event) })
  }

  @Builder
  private ThumbnailRailContent() {
    // Retain decoded previews when hiding a strip the user already opened.
    // A new chapter should not build an invisible List and its placeholder tiles.
    ForEach([this.thumbnailUnitIdentity()], (identity: string) => {
      ReaderThumbnailRail({ session: this.session, snapshot: this.state, accent: this.accent,
        visible: this.thumbnailRailVisible(),
        previewIndex: this.previewIndex,
        onSeek: (index: number, unit: ReaderUnitKey, navigation: number): void => {
          this.session.seekSource(index, unit, navigation)
        },
      })
        .onAppear((): void => {
          if (identity === this.thumbnailUnitIdentity()) this.retainedThumbnailUnit = identity
        })
    }, (identity: string): string => readerElementKey(identity))
  }

  @Builder
  private OpeningPreview() {
    if (this.openingPreview !== null) {
      Image(this.openingPreview.pixels)
        .width(this.openingPreview.rect.width).height(this.openingPreview.rect.height)
        .objectFit(ImageFit.Fill).syncLoad(true)
        .position({ x: this.openingPreview.rect.x, y: this.openingPreview.rect.y })
        .opacity(this.openingPreview.opacity).hitTestBehavior(HitTestMode.None)
    }
  }

  @Builder
  private TapZonePreview() {
    Stack() {
      ForEach(this.validTapZonePreviewRegions(), (region: ReaderTapZonePreviewRegion) => {
        Stack({ alignContent: Alignment.Center }) {
          Text(this.tapZonePreviewLabel(region.action))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(Color.White)
            .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            .backgroundColor('#99000000').borderRadius(999)
        }
          .position({ x: `${region.left * 100}%`, y: `${region.top * 100}%` })
          .width(`${(region.right - region.left) * 100}%`)
          .height(`${(region.bottom - region.top) * 100}%`)
          .backgroundColor(this.tapZonePreviewColor(region.action))
          .id(`rkit-tap-zone-${region.key()}`)
      }, (region: ReaderTapZonePreviewRegion): string => readerElementKey(region.key()))
    }
      .width('100%').height('100%').hitTestBehavior(HitTestMode.Block)
      .onClick((): void => { this.dismissTapZonePreview() })
      .id('rkit-tap-zone-preview')
  }
}
