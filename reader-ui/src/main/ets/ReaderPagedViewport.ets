import { ReaderPaperLayer, ReaderPaperSheet } from './ReaderPaperSheet'
import { image } from '@kit.ImageKit'
import { ReaderImageEffects, ReaderImageEffectOverlays, ReaderImageColorModifier,
  READER_PAPER_TEXTURE_TILE_SIZE, usesFullscreenPaperTexture } from './ReaderImageEffects'
import { ReaderHdrImage } from './ReaderHdrImage'
import { ReaderSharedImageRequest, decodeReaderSharedImage, releaseReaderSharedPixels } from './ReaderSharedImageDecode'
import { ReaderPagedSnapshot, ReaderPagedFrame, ReaderDisplayPolicy, ReaderAssetNotice,
  ReaderFragment, ReaderImageCropRegion, readerPolicyRotatesPage, readerPagedFrameAspectRatio, readerPageIsWide } from '@reader-kit/core'
import { ReaderViewportGeometry, ReaderViewportTransform } from '@reader-kit/core'
import { ReaderFailurePanel } from './ReaderFailurePanel'
import { ReaderAssetNoticePanel } from './ReaderAssetNoticePanel'
import { ReaderImagePressFeedback, READER_DOUBLE_TAP_ZOOM_DURATION_MS, READER_IMAGE_LONG_PRESS_MS, ReaderTapSequence } from './ReaderTapSequence'
import { ReaderTapArbiter, ReaderTapPoint } from './ReaderTapArbiter'
import { ReaderEntryRect, ReaderEntryTarget, ReaderEntryTransition } from './ReaderEntryTransition'
import { ColorMetrics, FrameCallback } from '@kit.ArkUI'
import { ReaderContinuousEntryPosition } from './ReaderContinuousEntryPosition'
import { ReaderZoomResetCommand } from './ReaderZoomResetCommand'
import { normalizedReaderPageGap } from './ReaderPageGap'
import { readerElementKey } from './ReaderElementKey'
import { ReaderLoadingStage } from './ReaderLoadingStage'
import { ReaderImagePlaceholder, ReaderImagePresentation } from './ReaderImagePlaceholder'

interface ReaderPaperTextureSize {
  width: number
  height: number
}

class ReaderEntryAfterLayout extends FrameCallback {
  private action: () => void
  constructor(action: () => void) { super(); this.action = action }
  onIdle(_remaining: number): void { this.action() }
}

/** One monotonic layout clock also survives a selected leaf being remounted. */
class ReaderEntryLayoutRevision {
  private static current: number = 0
  static next(previous: number): number {
    ReaderEntryLayoutRevision.current = Math.max(ReaderEntryLayoutRevision.current, previous) + 1
    return ReaderEntryLayoutRevision.current
  }
}

/** Preserve only the selected entry's measured bounds across asset delivery remounts. */
class ReaderEntryMeasurement {
  entryId: number = -1
  contentRect: ReaderEntryRect | null = null
}

function rotatedFrame(frame: ReaderPagedFrame, policy: ReaderDisplayPolicy): boolean {
  return frame.part.fragment === 'whole' && readerPolicyRotatesPage(policy, frame.asset.page)
}

/** Entry eligibility only; ordinary image layout keeps its existing fallback. */
export class ReaderEntryGeometryGate {
  static sameRect(a: ReaderEntryRect, b: ReaderEntryRect, tolerance: number): boolean {
    return a.valid() && b.valid() && Number.isFinite(tolerance) && tolerance >= 0 &&
      Math.abs(a.x - b.x) <= tolerance && Math.abs(a.y - b.y) <= tolerance &&
      Math.abs(a.width - b.width) <= tolerance && Math.abs(a.height - b.height) <= tolerance
  }

  static dimensions(width: number, height: number): 'invalid' | 'unknown' | 'ready' {
    if (!Number.isFinite(width) || !Number.isFinite(height) || width < 0 || height < 0) return 'invalid'
    return width === 0 || height === 0 ? 'unknown' : 'ready'
  }

  static frame(frame: ReaderPagedFrame): 'invalid' | 'unknown' | 'ready' {
    if (frame.asset.phase === 'failed' || frame.asset.kind !== 'original') return 'invalid'
    const page = frame.asset.page
    if (page === null) return 'unknown'
    const state = ReaderEntryGeometryGate.dimensions(page.width, page.height)
    if (state !== 'ready' && !(state === 'unknown' && frame.part.fragment === 'whole' && !frame.crop.applied() &&
      page.hasWholePagePreviewGeometry())) return state
    return Number.isFinite(readerPagedFrameAspectRatio(frame)) &&
      readerPagedFrameAspectRatio(frame) > 0 ? 'ready' : 'invalid'
  }

  static ready(frames: ReaderPagedFrame[]): boolean {
    return frames.length > 0 && frames.every((frame: ReaderPagedFrame) => ReaderEntryGeometryGate.frame(frame) === 'ready')
  }

  static cancel(frames: ReaderPagedFrame[], phase: string): boolean {
    return frames.some((frame: ReaderPagedFrame) => {
      const state = ReaderEntryGeometryGate.frame(frame)
      return state === 'invalid' || (state === 'unknown' && phase !== 'layout')
    })
  }

  /** A terminal decode without dimensions cancels only the still-current selected entry. */
  static invalidDecoded(entry: ReaderEntryTransition, snapshot: ReaderPagedSnapshot,
    slotId: number, requestId: number, assetRequestId: number): void {
    if (!entry.pending() || requestId <= 0 || assetRequestId <= 0 ||
      !snapshot.frames.some((frame: ReaderPagedFrame) => frame.slotId === slotId &&
      frame.asset.kind === 'original' && frame.asset.requestId === requestId &&
      frame.asset.assetRequestId === assetRequestId)) return
    const source = snapshot.frames.find((frame: ReaderPagedFrame) => entry.matches(frame.part))
    if (source === undefined) return
    const target = new ReaderEntryTarget(source.part)
    target.selectionId = snapshot.selectionId
    target.topologyRevision = snapshot.topologyRevision
    target.navigationRevision = snapshot.navigationRevision
    target.slotId = source.slotId
    target.requestId = source.asset.requestId
    target.assetRequestId = source.asset.assetRequestId
    target.layoutRevision = ReaderEntryLayoutRevision.next(entry.target?.layoutRevision ?? 0)
    // No geometry or image failure is invented. Publication uses the existing live-identity fence.
    entry.publishTarget(target)
    if (entry.target?.layoutRevision === target.layoutRevision) entry.cancel()
  }
}

// The two columns have equal widths even if the actual images do not.
// Gesture bounds and the current measure pass must use the same outer edges.
class ReaderSplitMeasure {
  ratios: number[]
  heights: number[]
  gap: number
  slotWidth: number = 0

  constructor(ratios: number[], heights: number[], gap: number) {
    this.ratios = ratios
    this.heights = heights
    this.gap = gap
  }

  containedHeight(width: number, height: number, index: number): number {
    return Math.min(height, Math.max(1, (width - this.gap) / 2) / this.ratios[index])
  }

  page(width: number, height: number, mode: number, density: number): ReaderViewportGeometry {
    const slot = Math.max(1, (width - this.gap) / 2)
    const heights = [this.containedHeight(width, height, 0), this.containedHeight(width, height, 1)]
    const left = -width / 2 + (slot - heights[0] * this.ratios[0]) / 2
    const right = width / 2 - (slot - heights[1] * this.ratios[1]) / 2
    const scale = Math.max(...heights.map((h: number, i: number): number =>
      this.heights[i] > 0 ? this.heights[i] / h : 2))
    const fitted = new ReaderViewportGeometry(width, height, right - left, Math.max(...heights),
      Math.max(1, scale), (left + right) / 2)
    return mode > 1 ? fitted.scaledPage(mode, density, scale) : fitted
  }
}

// Once a drag finishes, make its position part of the layout from which
// the system animates. A differently sized window uses its own page start.
class ReaderRestingPan {
  width: number
  height: number
  x: number
  y: number

  constructor(width: number, height: number, x: number, y: number) {
    this.width = width
    this.height = height
    this.x = x
    this.y = y
  }

  matches(width: number, height: number): boolean {
    return Math.abs(this.width - width) < 0.5 && Math.abs(this.height - height) < 0.5
  }
}

/** Selected display-item rendering only; no app navigation, settings or progress owner. */
@ComponentV2
export struct ReaderPagedViewport {
  // Cached native items may decode before their own area callback. Use the
  // current pager constraint for fitting instead of a per-item 1px bootstrap.
  @Require @Param viewportWidth: number
  @Require @Param viewportHeight: number
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param pageGap: number = 0
  @Param turnOffset: number = 0
  @Param paperGap: number = 0
  @Param lastPage: boolean = true
  @Param fitPagedImageDecode: boolean = false
  @Param imageScaleType: number = 1
  @Param zoomStart: number = 1
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Require @Param snapshot: ReaderPagedSnapshot
  @Require @Param active: boolean
  @Param entryTransition: ReaderEntryTransition | null = null
  @Param selected: boolean = true
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Event onTap: (xFraction: number, yFraction: number) => void = () => {}
  @Param onImageLongPress: ((windowX: number, windowY: number, frame?: ReaderPagedFrame, scale?: number) => boolean) | undefined = undefined
  @Event onInputLockChange: (locked: boolean) => void = () => {}
  @Event onZoomedChange: (zoomed: boolean) => void = () => {}
  @Event onDecodedOriginal: (slotId: number, requestId: number) => void = () => {}
  @Event onPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onVisible: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onFailed: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onRetry: (slotId: number, requestId: number) => void = () => {}
  @Event onNoticeAction: (slotId: number, requestId: number, noticeId: string) => Promise<boolean> =
    async (_slotId: number, _requestId: number, _noticeId: string): Promise<boolean> => false
  private measuredViewportWidth: number = 1
  private measuredViewportHeight: number = 1
  @Local private entryViewportLaidOut: boolean = false
  @Local private viewportOnScreen: boolean = false
  @Local private restingPan: ReaderRestingPan | undefined = undefined
  @Local private zoomState: ReaderViewportTransform = new ReaderViewportTransform()
  @Local private zoomAnimating: boolean = false
  @Local private recovering: boolean = false
  private recoveryIdentity: string = ''
  private transformIdentity: string = ''
  private gestureIdentity: string = ''
  private pinchStart: ReaderViewportTransform = new ReaderViewportTransform()
  private panStart: ReaderViewportTransform = new ReaderViewportTransform()
  private pinchX: number = 0
  private pinchY: number = 0
  @Local private pinching: boolean = false
  private panning: boolean = false
  private ignorePan: boolean = false
  private pinchAdjusted: boolean = false
  private animationTimer: number = 0
  private visibilityTimer: number = 0
  private lastZoomResetSerial: number = 0
  private tapSequence: ReaderTapSequence = new ReaderTapSequence()
  private tapNavigation: string = ''
  private tapArbiter: ReaderTapArbiter = new ReaderTapArbiter(
    (point: ReaderTapPoint): void => {
      if (this.active && this.selected && this.tapNavigation === this.tapNavigationKey()) {
        this.onTap(point.x / this.viewportWidth, point.y / this.viewportHeight)
      }
    },
    (point: ReaderTapPoint): void => {
      if (this.tapNavigation === this.tapNavigationKey()) this.doubleTapAt(point.x, point.y)
    })
  private entryMeasurement: ReaderEntryMeasurement = new ReaderEntryMeasurement()

  private tapNavigationKey(): string {
    return `${this.snapshot.topologyRevision}:${this.snapshot.navigationRevision}:${this.snapshot.displayIndex}`
  }

  @Monitor('doubleTapEnabled', 'doubleTapIntervalMs')
  onTapPreferenceChanged(): void { this.tapArbiter.cancel() }

  private identity(): string {
    return `${this.snapshot.navigationRevision}:${this.snapshot.kind}:${this.snapshot.policy.layout}:${this.snapshot.policy.direction}:` +
      `${this.snapshot.policy.rotateWidePages}:${this.effectivePageGap()}:` +
      this.snapshot.frames.map((frame: ReaderPagedFrame) =>
        `${frame.slotId}:${frame.asset.zoomOriginRequestId ?? frame.asset.assetRequestId}:${frame.part.fragment}`).join('|')
  }

  @Monitor('snapshot', 'active', 'selected', 'pageGap', 'imageScaleType', 'zoomStart', 'viewportWidth', 'viewportHeight')
  onContentChanged(): void {
    if (!this.active || !this.selected || this.tapNavigation !== this.tapNavigationKey()) this.tapArbiter.cancel()
    const recoveryIdentity = `${this.snapshot.topologyRevision}:${this.snapshot.displayIndex}:${this.snapshot.kind}`
    if (recoveryIdentity !== this.recoveryIdentity) {
      this.recoveryIdentity = recoveryIdentity
      this.recovering = false
    }
    const failed = this.snapshot.frames.some((frame: ReaderPagedFrame) => frame.asset.phase === 'failed')
    if (failed && this.selected && this.active && this.entryTransition?.pending()) {
      const source = this.snapshot.frames.find((frame: ReaderPagedFrame) =>
        this.entryTransition?.matches(frame.part) === true && frame.asset.phase === 'failed')
      if (source !== undefined) {
        const target = new ReaderEntryTarget(source.part)
        target.selectionId = this.snapshot.selectionId
        target.topologyRevision = this.snapshot.topologyRevision
        target.navigationRevision = this.snapshot.navigationRevision
        target.slotId = source.slotId
        target.requestId = source.asset.requestId
        target.assetRequestId = source.asset.assetRequestId
        target.layoutRevision = ReaderEntryLayoutRevision.next(this.entryTransition.target?.layoutRevision ?? 0)
        target.failed = true
        this.entryTransition.publishTarget(target)
      }
      // Recovery changes joined image geometry into equal failure slots.
      this.entryTransition.cancel()
    }
    if (this.selected && this.active && this.entryTransition?.pending() &&
      ReaderEntryGeometryGate.cancel(this.snapshot.frames, this.entryTransition.phase)) {
      // Zero metadata can be refined by the real Image while the initial layout waits.
      this.entryTransition.cancel()
    }
    if (this.selected && this.active && this.entryTransition?.pending() && this.snapshot.frames.some((frame: ReaderPagedFrame) =>
      this.entryTransition?.matches(frame.part) === true && rotatedFrame(frame, this.snapshot.policy))) {
      // Preview geometry is unrotated host space. Do not morph it into a rotated leaf.
      this.entryTransition.cancel()
    }
    if (failed) this.recovering = true
    else if (this.snapshot.frames.length > 0 && this.snapshot.frames.every((frame: ReaderPagedFrame) =>
      frame.asset.phase === 'displayed')) this.recovering = false
    const identity = this.identity() + (this.imageScaleType > 1 ?
      ':' + this.pageIdentity : '')
    if (this.selected && this.imageScaleType > 1 && this.pageScale !== 1) this.entryTransition?.cancel()
    if (identity !== this.transformIdentity || !this.selected || failed) {
      this.cancelGesture()
      this.restingPan = undefined
      this.transformIdentity = identity
      this.setZoomState(this.imageScaleType > 1 && !failed ? this.pageStart() : new ReaderViewportTransform())
      this.pinchAdjusted = false
    } else if (!this.gesturesEnabled()) {
      this.cancelGesture()
      if (this.zoomState.zoomed()) this.setZoomState(this.zoomState.constrained(this.geometry()))
      else if (this.imageScaleType <= 1) this.setZoomState(new ReaderViewportTransform())
    } else if (this.zoomState.x !== 0 || this.zoomState.y !== 0) {
      // Center is always inside the allowed range. Routine page updates
      // at zero offset need no frame ratio or crop geometry for clamping.
      this.setZoomState(this.zoomState.constrained(this.geometry()))
    }
    this.scheduleSelectedVisible()
  }

  aboutToAppear(): void {
    this.lastZoomResetSerial = this.zoomResetCommand?.serial ?? 0
    this.onContentChanged()
  }
  aboutToDisappear(): void {
    this.tapArbiter.cancel()
    this.cancelGesture()
    if (this.visibilityTimer !== 0) clearTimeout(this.visibilityTimer)
    this.visibilityTimer = 0
  }

  @Monitor('zoomState', 'zoomAnimating', 'pinching', 'active', 'selected')
  onInputStateChanged(): void {
    if (this.selected && (this.pageScale !== 1 || this.zoomState.zoomed() || this.zoomAnimating || this.pinching ||
      this.zoomState.x !== 0 || this.zoomState.y !== 0)) this.entryTransition?.cancel()
    this.onInputLockChange(this.selected && this.active &&
      (this.zoomState.zoomed() || this.zoomAnimating || this.pinching))
    this.onZoomedChange(this.selected && this.active && this.zoomState.zoomed())
  }

  @Monitor('zoomResetCommand')
  onZoomResetCommandChanged(): void {
    const command = this.zoomResetCommand
    if (command === null || command.serial <= this.lastZoomResetSerial) return
    this.lastZoomResetSerial = command.serial
    if (!this.active || !this.selected || command.topologyRevision !== this.snapshot.topologyRevision ||
      command.navigationRevision !== this.snapshot.navigationRevision) return
    this.cancelGesture()
    this.pinchAdjusted = false
    this.restingPan = undefined
    this.zoomState = this.imageScaleType > 1 ? this.pageStart() : new ReaderViewportTransform()
    this.onZoomedChange(false)
    this.logTransform('menu-reset')
  }

  private gesturesEnabled(): boolean {
    return this.active && this.selected && this.snapshot.phase === 'ready' && this.snapshot.frames.length > 0 &&
      this.snapshot.frames.every((frame: ReaderPagedFrame) => frame.asset.phase === 'displayed')
  }

  /**
   * The selected pager item is the native visibility owner. A spread can have
   * two independently decoded Image leaves, so neither leaf is allowed to
   * choose progress. Publish only the anchor-named original after its selected
   * viewport has adopted the displayed snapshot; the session still performs
   * the final selection/request/crop fences and deduplication.
   */
  private reportSelectedVisible(): void {
    const anchor = this.snapshot.anchor
    if (!this.active || !this.selected || this.snapshot.phase !== 'ready' || anchor === null ||
      this.zoomAnimating || this.pinching || this.zoomState.scale !== 1 ||
      this.entryTransition?.pending() === true) return
    const frame = this.snapshot.frames.find((value: ReaderPagedFrame): boolean =>
      value.part.sourceIndex === anchor.sourceIndexHint && value.part.pageKey === anchor.pageKey &&
      value.asset.kind === 'original' && value.asset.phase === 'displayed' &&
      value.asset.page?.key === anchor.pageKey && value.asset.assetRequestId > 0)
    if (frame === undefined) return
    this.onVisible(this.snapshot.selectionId, frame.slotId, frame.asset.assetRequestId, frame.part.fragment)
  }

  private scheduleSelectedVisible(): void {
    if (this.visibilityTimer !== 0) clearTimeout(this.visibilityTimer)
    this.visibilityTimer = 0
    if (!this.active || !this.selected) return
    const selection = this.snapshot.selectionId
    const navigation = this.snapshot.navigationRevision
    this.visibilityTimer = setTimeout((): void => {
      this.visibilityTimer = 0
      if (this.snapshot.selectionId !== selection || this.snapshot.navigationRevision !== navigation) return
      this.reportSelectedVisible()
    }, 0)
  }

  private stopAnimation(): void {
    if (this.animationTimer !== 0) clearTimeout(this.animationTimer)
    this.animationTimer = 0
    this.zoomAnimating = false
  }

  private cancelGesture(): void {
    this.stopAnimation()
    this.gestureIdentity = ''
    this.pinching = false
    this.panning = false
    this.ignorePan = true
  }

  private geometry(): ReaderViewportGeometry {
    // Unknown source sizes cannot define zoom bounds yet. Use the current
    // container and reconcile once the real image metadata arrives.
    if (this.snapshot.frames.some((frame: ReaderPagedFrame): boolean =>
      readerPagedFrameAspectRatio(frame, this.snapshot.policy) <= 0)) {
      return new ReaderViewportGeometry(this.viewportWidth, this.viewportHeight,
        this.viewportWidth, this.viewportHeight, 2)
    }
    const density = this.imageScaleType > 1 ? this.getUIContext().vp2px(1) : 1
    if (this.splitMeasure !== undefined) {
      return this.splitMeasure.page(this.viewportWidth, this.viewportHeight, this.imageScaleType, density)
    }
    const height = this.frameHeight()
    const scales = this.sourceHeights.map((h: number): number => h > 0 ? h / height : 2)
    const fitted = new ReaderViewportGeometry(this.viewportWidth, this.viewportHeight,
      height * this.totalRatio(), height, Math.max(1, ...scales))
    return this.imageScaleType > 1 ?
      fitted.scaledPage(this.imageScaleType, density, Math.max(...scales)) : fitted
  }

  @Computed
  private get pageGeometry(): ReaderViewportGeometry { return this.geometry() }

  @Computed
  private get pageScale(): number {
    return this.imageScaleType > 1 && this.snapshot.frames.length > 0 &&
      !this.snapshot.frames.some((frame: ReaderPagedFrame) => frame.asset.phase === 'failed') ?
      this.pageGeometry.pageScale : 1
  }

  private get pageIdentity(): string {
    const g = this.pageGeometry
    return `${this.imageScaleType}:${this.zoomStart}:${g.width}:${g.height}:${g.contentWidth}:${g.contentHeight}`
  }

  private pageStart(): ReaderViewportTransform {
    return this.pageGeometry.pageStart(this.zoomStart, this.snapshot.policy.direction === 'rtl',
      this.snapshot.policy.pagingAxis === 'vertical')
  }

  // At the initial scale only consume motion toward unseen content. At either
  // edge the opposite gesture belongs to the native pager again.
  @Computed
  private get panDirection(): PanDirection {
    if (this.zoomState.zoomed()) return PanDirection.All
    if (this.pageScale <= 1) return PanDirection.None
    const g = this.pageGeometry
    const x = this.zoomState.x + g.contentCenterX
    const y = this.zoomState.y
    const dx = (g.contentWidth - g.width) / 2
    const dy = (g.contentHeight - g.height) / 2
    let direction = PanDirection.None
    if (x + dx > 0.01) direction |= PanDirection.Left
    if (dx - x > 0.01) direction |= PanDirection.Right
    if (y + dy > 0.01) direction |= PanDirection.Up
    if (dy - y > 0.01) direction |= PanDirection.Down
    return direction
  }

  private logTransform(action: string): void {
    console.info(`[ReaderViewport] action=${action} selection=${this.snapshot.selectionId} scale=${this.zoomState.scale.toFixed(3)} x=${this.zoomState.x.toFixed(2)} y=${this.zoomState.y.toFixed(2)}`)
  }

  private setZoomState(next: ReaderViewportTransform): void {
    const current = this.zoomState
    if (current.scale !== next.scale || current.x !== next.x || current.y !== next.y) this.zoomState = next
  }

  private imageLongPress(event?: GestureEvent): void {
    const finger = event?.fingerList.find((value: FingerInfo) => value !== undefined)
    if (this.onImageLongPress === undefined || finger === undefined || !this.gesturesEnabled() ||
      !this.tapSequence.allowed() || this.pinching || this.panning || this.zoomAnimating ||
      this.entryTransition?.pending() === true) return
    const geometry = this.geometry()
    const scale = this.zoomState.scale
    const x = finger.localX - geometry.width / 2 - this.zoomState.x - geometry.contentCenterX
    const y = finger.localY - geometry.height / 2 - this.zoomState.y
    if (Math.abs(x) > geometry.contentWidth * scale / 2 || Math.abs(y) > geometry.contentHeight * scale / 2) return
    if (this.onImageLongPress(finger.globalX, finger.globalY, this.pressedFrame(geometry, x / scale, y / scale),
      this.rowTransform.scale)) {
      this.tapSequence.suppress()
      this.tapArbiter.cancel()
    }
  }

  private pressedFrame(geometry: ReaderViewportGeometry, x: number, y: number): ReaderPagedFrame | undefined {
    const frames = this.snapshot.frames
    if (frames.length < 2) return frames[0]
    if (this.equalSlots()) {
      // Undo the same native fit and user zoom applied to the row. Unjoined
      // pages occupy separate cells, and the gap belongs to neither image.
      const fittedX = (x + geometry.contentCenterX) / Math.max(geometry.pageScale, 0.01)
      const gap = this.effectivePageGap()
      const first = fittedX < 0
      const slotCenter = (first ? -1 : 1) * (this.viewportWidth + gap) / 4
      const frame = frames[first ? 0 : 1]
      const ratio = readerPagedFrameAspectRatio(frame, this.snapshot.policy)
      const height = Math.min(this.viewportHeight, this.equalSlotWidth() / ratio)
      return ratio > 0 && Math.abs(fittedX - slotCenter) <= height * ratio / 2 &&
        Math.abs(y) / Math.max(geometry.pageScale, 0.01) <= height / 2 ? frame : undefined
    }
    const firstWidth = geometry.contentHeight * readerPagedFrameAspectRatio(frames[0], this.snapshot.policy)
    return frames[x + geometry.contentWidth / 2 < firstWidth ? 0 : 1]
  }

  private doubleTapAt(x: number, y: number): void {
    if (!this.doubleTapEnabled || !this.gesturesEnabled() || this.pinching) return
    this.cancelGesture()
    const geometry = this.geometry()
    const target = this.zoomState.doubleTapScale(geometry, this.pinchAdjusted)
    this.pinchAdjusted = false
    this.zoomAnimating = true
    // Even duration 0 flushes ArkUI layout. Like continuous reading, start
    // an animation only for a real double tap, outside normal page updates.
    this.getUIContext().animateTo({ duration: READER_DOUBLE_TAP_ZOOM_DURATION_MS, curve: Curve.FastOutSlowIn }, (): void => {
      if (target === 1) this.restingPan = undefined
      this.setZoomState(target === 1 ? this.pageStart() : this.zoomState.zoom(geometry, target, x, y))
    })
    this.animationTimer = setTimeout((): void => {
      this.animationTimer = 0
      this.zoomAnimating = false
      this.logTransform('double-tap')
    }, READER_DOUBLE_TAP_ZOOM_DURATION_MS)
  }

  private beginPinch(event?: GestureEvent): void {
    if (!this.gesturesEnabled() || event === undefined) return
    this.tapArbiter.cancel()
    this.tapSequence.suppress()
    this.stopAnimation()
    this.gestureIdentity = this.identity()
    this.pinching = true
    this.panning = false
    this.ignorePan = true
    this.pinchStart = this.zoomState
    this.pinchX = event.pinchCenterX
    this.pinchY = event.pinchCenterY
  }

  private updatePinch(event?: GestureEvent): void {
    if (!this.pinching || !this.gesturesEnabled() || event === undefined || this.gestureIdentity !== this.identity()) return
    this.pinchAdjusted = true
    this.zoomState = this.pinchStart.zoom(this.geometry(), this.pinchStart.scale * event.scale,
      this.pinchX, this.pinchY, event.pinchCenterX, event.pinchCenterY, true)
  }

  private endPinch(): void {
    if (!this.pinching) return
    this.pinching = false
    if (!this.zoomState.zoomed()) this.restingPan = undefined
    this.zoomState = this.zoomState.zoomed() ? this.zoomState.settled(this.geometry()) : this.pageStart()
    this.logTransform('pinch')
  }

  private beginPan(): void {
    this.ignorePan = this.pinching || !this.gesturesEnabled() || this.panDirection === PanDirection.None
    this.panning = !this.ignorePan
    if (!this.panning) return
    this.tapArbiter.cancel()
    this.tapSequence.suppress()
    this.stopAnimation()
    this.gestureIdentity = this.identity()
    this.panStart = this.zoomState
  }

  private updatePan(event?: GestureEvent): void {
    if (!this.panning || this.ignorePan || this.pinching || !this.gesturesEnabled() ||
      event === undefined || this.gestureIdentity !== this.identity()) return
    this.zoomState = new ReaderViewportTransform(this.panStart.scale, this.panStart.x + event.offsetX,
      this.panStart.y + event.offsetY).constrained(this.pageGeometry)
  }

  private endPan(): void {
    if (this.panning && !this.ignorePan) {
      if ((this.measuredPageRatio !== undefined || this.splitBounds !== undefined) && this.zoomState.scale === 1) {
        const start = this.pageStart()
        this.restingPan = new ReaderRestingPan(this.viewportWidth, this.viewportHeight,
          this.zoomState.x - start.x, this.zoomState.y - start.y)
      }
      this.logTransform('pan')
    }
    this.panning = false
  }

  @Computed
  private get contentRatio(): number {
    return Math.max(0.01, this.snapshot.frames.reduce((sum: number, frame: ReaderPagedFrame) =>
      sum + readerPagedFrameAspectRatio(frame, this.snapshot.policy), 0))
  }

  private totalRatio(): number { return this.contentRatio }

  private frameHeight(): number { return Math.min(this.viewportHeight, this.viewportWidth / this.totalRatio()) }

  private splitLayout(): boolean {
    return this.snapshot.policy.layout === 'spread' && this.snapshot.policy.spreadLayout === 'split' &&
      this.snapshot.frames.length === 2
  }

  private effectivePageGap(): number {
    if (!this.splitLayout()) return 0
    return Math.min(normalizedReaderPageGap(this.pageGap), Math.max(0, this.viewportWidth - 2))
  }

  private equalSlotWidth(): number {
    return Math.max(1, (this.viewportWidth - this.effectivePageGap()) / Math.max(1, this.snapshot.frames.length))
  }

  @Computed
  private get sourceHeights(): number[] {
    return this.snapshot.frames.map((frame: ReaderPagedFrame): number => {
      const rotated = rotatedFrame(frame, this.snapshot.policy)
      return frame.asset.kind === 'original'
        ? (rotated ? (frame.asset.page?.width ?? 0) * frame.crop.region(frame.part).width :
          (frame.asset.page?.height ?? 0) * frame.crop.region(frame.part).height) :
        (rotated ? frame.asset.page?.thumbnail.width ?? 0 : frame.asset.page?.thumbnail.height ?? 0)
    })
  }

  @Computed
  private get splitMeasure(): ReaderSplitMeasure | undefined {
    if (!this.splitLayout()) return undefined
    return new ReaderSplitMeasure(this.snapshot.frames.map((frame: ReaderPagedFrame): number =>
      readerPagedFrameAspectRatio(frame, this.snapshot.policy)), this.sourceHeights, this.effectivePageGap())
  }

  @Computed
  private get splitBounds(): ReaderSplitMeasure | undefined {
    if (!this.splitLayout() || this.recovering || this.entryTransition?.pending() === true ||
      this.snapshot.frames.some((frame: ReaderPagedFrame): boolean => frame.asset.kind !== 'original' ||
        frame.part.fragment !== 'whole' || rotatedFrame(frame, this.snapshot.policy) ||
        readerPagedFrameAspectRatio(frame, this.snapshot.policy) <= 0)) return undefined
    return this.splitMeasure
  }

  private equalSlots(): boolean {
    return this.recovering || this.splitLayout() || (this.snapshot.frames.length > 1 &&
      this.snapshot.frames.some((frame: ReaderPagedFrame): boolean =>
        readerPagedFrameAspectRatio(frame, this.snapshot.policy) <= 0))
  }

  /** Unknown ratios never determine image size. A single whole page fits the
   * viewport; joined spreads temporarily keep separate slots until both real
   * ratios are known. Entry and rotated wide pages keep their measured contracts. */
  private fitWholePageInViewport(): boolean {
    if (this.snapshot.frames.length !== 1) return false
    const frame = this.snapshot.frames[0]
    if (readerPagedFrameAspectRatio(frame, this.snapshot.policy) <= 0) return true
    return this.joinedRatio === undefined && this.snapshot.policy.layout === 'single' && !this.snapshot.policy.splitWidePages &&
      !this.snapshot.policy.rotateWidePages && frame.asset.kind === 'original' &&
      frame.part.fragment === 'whole' && this.entryTransition?.pending() !== true
  }

  @Computed
  private get joinedRatio(): number | undefined {
    if (this.equalSlots() || this.snapshot.frames.length === 0 ||
      (this.snapshot.frames.length === 1 && this.snapshot.policy.layout !== 'spread' && !this.snapshot.policy.automaticPaging) ||
      this.entryTransition?.pending() === true ||
      this.snapshot.frames.some((frame: ReaderPagedFrame) => readerPagedFrameAspectRatio(frame, this.snapshot.policy) <= 0 ||
        frame.asset.kind !== 'original' || frame.part.fragment !== 'whole' || rotatedFrame(frame, this.snapshot.policy))) {
      return undefined
    }
    return this.totalRatio()
  }

  // Whole images must resize inside the system rotation transaction. The
  // viewport props arrive later and are only suitable for gesture bounds.
  @Computed
  private get measuredPageRatio(): number | undefined {
    if (this.imageScaleType <= 1 || this.recovering) return undefined
    if (this.joinedRatio !== undefined) return this.joinedRatio
    return this.fitWholePageInViewport() &&
      readerPagedFrameAspectRatio(this.snapshot.frames[0], this.snapshot.policy) > 0 ? this.totalRatio() : undefined
  }

  @Computed
  private get rowTransform(): ReaderViewportTransform {
    const zoom = this.zoomState
    if (this.measuredPageRatio === undefined && this.splitBounds === undefined) {
      return new ReaderViewportTransform(this.pageScale * zoom.scale, zoom.x, zoom.y)
    }
    const start = this.pageStart()
    return new ReaderViewportTransform(zoom.scale, zoom.x - start.x - (this.restingPan?.x ?? 0),
      zoom.y - start.y - (this.restingPan?.y ?? 0))
  }

  private contentId(): string {
    return this.selected ? 'rkit-paged-content' : `rkit-cached-content-${this.snapshot.displayIndex}`
  }

  private entryRatiosReady(): boolean {
    return ReaderEntryGeometryGate.ready(this.snapshot.frames)
  }

  @Builder
  private ClippedPage() {
    Stack() {
      ReaderOriginalBounds({
        ratio: this.measuredPageRatio ?? this.joinedRatio, restingPan: this.restingPan, contentId: this.contentId(),
        split: this.splitBounds,
        scaleMode: this.measuredPageRatio === undefined && this.splitBounds === undefined ? 1 : this.imageScaleType,
        start: this.zoomStart, rtl: this.snapshot.policy.direction === 'rtl',
        vertical: this.snapshot.policy.pagingAxis === 'vertical',
        sourceHeight: this.imageScaleType === 5 ? this.pageGeometry.contentHeight : 0
      }) {
        Row({ space: this.splitBounds !== undefined ? 0 : this.effectivePageGap() }) {
          ForEach(this.snapshot.frames, (frame: ReaderPagedFrame) => {
            // Resolve the current frame by key on same-key updates. Each child
            // consumes only its own asset, even while the other side is decoding.
            ReaderPagedCell({
              imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects, loadingInk: this.loadingInk,
              ignoreHeldTap: this.ignoreHeldTap,
              imagePressFeedback: this.active && this.selected && this.snapshot.phase === 'ready'
                ? this.imagePressFeedback : null,
              hdrMayStart: this.active,
              frame: this.snapshot.frames.find((item: ReaderPagedFrame): boolean =>
                item.slotId === frame.slotId && item.part.fragment === frame.part.fragment) ?? frame,
              policy: this.snapshot.policy,
              pagedDecode: !this.fitPagedImageDecode ? 'default' :
                this.selected && (this.pageScale > 1 || this.zoomState.zoomed() || this.pinching) ? 'original' : 'fit',
              compact: this.snapshot.frames.length > 1, column: this.splitBounds, joinedRatio: this.joinedRatio,
              selectionId: this.selected ? this.snapshot.selectionId : 0,
              navigationRevision: this.selected ? this.snapshot.navigationRevision : 0,
              topologyRevision: this.snapshot.topologyRevision,
              ready: this.snapshot.phase === 'ready', slotId: frame.slotId,
              showsLoading: this.selected || this.viewportOnScreen,
              entryTransition: this.entryTransition,
              entryMeasurement: this.entryMeasurement,
              entryGeometryReady: this.entryViewportLaidOut && this.entryRatiosReady(),
              renderedFragment: frame.part.fragment,
              // Zero leaves the fitted width to the cell's current reactive frame, not this stable-key closure.
              frameWidth: this.fitWholePageInViewport() ? this.viewportWidth :
                this.equalSlots() ? this.equalSlotWidth() : 0,
              frameHeight: this.fitWholePageInViewport() || this.equalSlots() ? this.viewportHeight : this.frameHeight(),
              fitViewport: this.fitWholePageInViewport() || (this.equalSlots() &&
                readerPagedFrameAspectRatio(frame, this.snapshot.policy) <= 0),
              active: this.selected && this.active && !this.zoomAnimating && this.zoomState.scale === 1,
              onDecodedOriginal: this.onDecodedOriginal,
              onPresented: this.onPresented, onVisible: this.onVisible, onFailed: this.onFailed,
              onInvalidDecodedMetrics: (slotId: number, requestId: number, assetRequestId: number): void => {
                if (this.selected && this.active && this.entryTransition !== null) {
                  ReaderEntryGeometryGate.invalidDecoded(this.entryTransition, this.snapshot, slotId, requestId, assetRequestId)
                }
              },
              onRetry: this.onRetry, onNoticeAction: this.onNoticeAction,
            })
          }, (frame: ReaderPagedFrame): string => readerElementKey(`${frame.slotId}:${frame.part.fragment}`))
        }
        .direction(Direction.Ltr)
        // Bind the ratio on the measured node too. Late page metadata must
        // invalidate layout even if the window itself has not changed.
        // An explicit aspectRatio caps a joined Row at its parent's width
        // even when the measured spread must overflow it for panning.
        .aspectRatio(this.measuredPageRatio === undefined ? this.joinedRatio : undefined)
        .width(this.splitBounds !== undefined || this.fitWholePageInViewport() || this.joinedRatio !== undefined ? '100%' : this.equalSlots() ? this.viewportWidth : this.frameHeight() * this.totalRatio())
        .height(this.splitBounds !== undefined || this.fitWholePageInViewport() || this.joinedRatio !== undefined ? '100%' : this.equalSlots() ? this.viewportHeight : this.frameHeight())
        .scale({ x: this.rowTransform.scale, y: this.rowTransform.scale })
        .translate({ x: this.rowTransform.x, y: this.rowTransform.y })
        .id(this.contentId())
      }
      if (this.snapshot.phase === 'catalog' && this.snapshot.frames.length === 0) {
        ReaderLoadingStage({ label: $r('app.string.rkit_loading_resolving'), loadingInk: this.loadingInk })
      }
    }
    .alignContent(Alignment.Center)
    .width('100%').height('100%')
    .clip(true)
  }

  @Computed
  private get separatePaper(): boolean {
    const frames = this.snapshot.frames
    return frames.length === 2 &&
      rotatedFrame(frames[0], this.snapshot.policy) !== rotatedFrame(frames[1], this.snapshot.policy)
  }

  private pagePaper(second: boolean = false): ReaderPaperSheet {
    const index = this.snapshot.displayIndex
    const vertical = this.snapshot.policy.pagingAxis === 'vertical'
    const rtl = !vertical && this.snapshot.policy.direction === 'rtl'
    const w = this.viewportWidth
    const h = this.viewportHeight
    const extent = vertical ? h : w
    // A mixed turn moves the image inside a flush Swiper slot. Invert that
    // displacement at BOTH clip edges (negative insets trim the far side).
    // Each side fills only its own displacement, even between scroll callbacks.
    const shift = rtl ? -this.turnOffset : this.turnOffset
    const before = (index === 0 ? extent : 0) + shift
    const after = (this.lastPage ? extent : this.paperGap) - shift
    const origin = index * (extent + this.paperGap) * (rtl ? -1 : 1) + this.turnOffset
    // ReaderOriginalBounds places the row at pageStart + restingPan.
    // rowTransform subtracts that layout offset, so zoomState is the net
    // translation, including when endPan moves the offset back into layout.
    const motion = new ReaderViewportTransform(this.rowTransform.scale, this.zoomState.x, this.zoomState.y)
    const frame = this.snapshot.frames[second ? 1 : 0]
    const rotated = frame !== undefined && rotatedFrame(frame, this.snapshot.policy)
    let left = vertical ? 0 : rtl ? after : before
    let right = vertical ? 0 : rtl ? before : after
    if (this.separatePaper) {
      // Row is LTR even in RTL books. Rotated cells bypass native joinedRatio
      // and splitBounds. Match their fitted widths or bisect equal slots' gap.
      // Clip in screen coordinates, keeping the same uncut grid under pan.
      const delta = this.equalSlots() ? 0 : this.frameHeight() *
        (readerPagedFrameAspectRatio(this.snapshot.frames[0], this.snapshot.policy) - this.totalRatio() / 2)
      const seam = Math.max(-left, Math.min(w + right, w / 2 + motion.x + motion.scale * delta))
      if (second) left = -seam
      else right = seam - w
    }
    const g = this.pageGeometry
    const base = motion.scale / this.zoomState.scale
    const extra = 2 * Math.max(before, after)
    const minWidth = (Math.max(w, g.contentWidth + 2 * Math.abs(g.contentCenterX)) + (vertical ? 0 : extra)) / base
    const minHeight = (Math.max(h, g.contentHeight) + (vertical ? extra : 0)) / base
    return new ReaderPaperSheet(w, h, motion, rotated,
      left, vertical ? before : 0, right, vertical ? after : 0,
      vertical ? 0 : origin, vertical ? origin : 0, minWidth, minHeight)
  }

  build() {
    Stack() {
      this.ClippedPage()
      if (this.viewportWidth > 1 && this.viewportHeight > 1 && usesFullscreenPaperTexture(this.imageEffects)) {
        ReaderPaperLayer({ effects: this.imageEffects, sheet: this.pagePaper() })
        if (this.separatePaper) {
          ReaderPaperLayer({ effects: this.imageEffects, sheet: this.pagePaper(true) })
        }
      }
    }
    .width('100%').height('100%')
    .translate({ x: this.snapshot.policy.pagingAxis === 'vertical' ? 0 : this.turnOffset,
      y: this.snapshot.policy.pagingAxis === 'vertical' ? this.turnOffset : 0 })
    .id(this.selected ? 'rkit-image-viewport' : `rkit-cached-viewport-${this.snapshot.displayIndex}`)
    .onVisibleAreaChange([0], (_expanding: boolean, ratio: number): void => {
      const onScreen = ratio > 0
      if (this.viewportOnScreen !== onScreen) this.viewportOnScreen = onScreen
    })
    .onTouch((event: TouchEvent): void => {
      this.tapSequence.touch(event, this.ignoreHeldTap)
      if (event.type === TouchType.Down && this.tapSequence.allowed()) {
        const point = event.touches[0]
        if (point !== undefined) this.tapArbiter.down(point.x, point.y)
      } else if (!this.tapSequence.allowed()) this.tapArbiter.cancel()
    })
    // A slide moves the viewport without changing its fit or zoom constraints.
    .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
      if (this.entryViewportLaidOut && this.entryTransition !== null && this.entryTransition.target !== null &&
        (this.measuredViewportWidth !== Math.max(1, Number(size.width)) ||
          this.measuredViewportHeight !== Math.max(1, Number(size.height)))) this.entryTransition.cancel()
      this.cancelGesture()
      this.measuredViewportWidth = Math.max(1, Number(size.width))
      this.measuredViewportHeight = Math.max(1, Number(size.height))
      this.entryViewportLaidOut = true
      if (this.zoomState.zoomed() || this.zoomState.x !== 0 || this.zoomState.y !== 0) {
        this.setZoomState(this.zoomState.zoomed() ? this.zoomState.settled(this.geometry()) : this.pageStart())
      }
    })
    .onGestureJudgeBegin((info: GestureInfo): GestureJudgeResult =>
      info.type === GestureControl.GestureType.LONG_PRESS_GESTURE && this.onImageLongPress === undefined
        ? GestureJudgeResult.REJECT : GestureJudgeResult.CONTINUE)
    .gesture(GestureGroup(GestureMode.Parallel,
      TapGesture({ count: 1 }).onAction((event?: GestureEvent): void => {
        if (this.active && this.selected && !this.pinching && this.tapSequence.allowed() && event !== undefined) {
          const location = event.tapLocation
          if (location !== undefined && Number.isFinite(location.x) && Number.isFinite(location.y)) {
            this.tapNavigation = this.tapNavigationKey()
            this.tapArbiter.tap(new ReaderTapPoint(location.x, location.y, location.windowX, location.windowY),
              this.doubleTapEnabled, this.doubleTapIntervalMs)
          }
        }
      }),
      LongPressGesture({ fingers: 1, duration: READER_IMAGE_LONG_PRESS_MS }).onAction((event?: GestureEvent): void => { this.imageLongPress(event) }),
      PinchGesture({ fingers: 2 })
        .onActionStart((event?: GestureEvent): void => { this.beginPinch(event) })
        .onActionUpdate((event?: GestureEvent): void => { this.updatePinch(event) })
        .onActionEnd((): void => { this.endPinch() })
        .onActionCancel((): void => { this.endPinch() }),
      PanGesture({ fingers: 1, direction: this.panDirection === PanDirection.None ? PanDirection.All : this.panDirection,
        distance: this.panDirection === PanDirection.None ? 10000 : 1 })
        .onActionStart((): void => { this.beginPan() })
        .onActionUpdate((event?: GestureEvent): void => { this.updatePan(event) })
        .onActionEnd((): void => { this.endPan() })
        .onActionCancel((): void => { this.endPan() }),
    ))
  }
}

@ComponentV2
struct ReaderPagedCell {
  @Param ignoreHeldTap: boolean = false
  @Param hdrMayStart: boolean = false
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Require @Param frame: ReaderPagedFrame
  @Require @Param policy: ReaderDisplayPolicy
  @Param pagedDecode: ReaderPagedDecode = 'default'
  @Param compact: boolean = false
  @Param ready: boolean = false
  @Param showsLoading: boolean = true
  @Param selectionId: number = 0
  @Param navigationRevision: number = 0
  @Param topologyRevision: number = 0
  @Param entryTransition: ReaderEntryTransition | null = null
  @Param entryMeasurement: ReaderEntryMeasurement | null = null
  @Param entryGeometryReady: boolean = false
  @Require @Param slotId: number
  @Require @Param renderedFragment: ReaderFragment
  @Require @Param frameWidth: number
  @Require @Param frameHeight: number
  @Param fitViewport: boolean = false
  @Param column: ReaderSplitMeasure | undefined = undefined
  @Param joinedRatio: number | undefined = undefined
  @Require @Param active: boolean
  @Local private retainedFrameValue: ReaderPagedFrame | null = null
  @Local private decodedOriginalIdentity: string = ''
  @Event onDecodedOriginal: (slotId: number, requestId: number) => void = () => {}
  @Event onPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onVisible: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onFailed: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onInvalidDecodedMetrics: (slotId: number, requestId: number, assetRequestId: number) => void = () => {}
  @Event onRetry: (slotId: number, requestId: number) => void = () => {}
  @Event onNoticeAction: (slotId: number, requestId: number, noticeId: string) => Promise<boolean> =
    async (_slotId: number, _requestId: number, _noticeId: string): Promise<boolean> => false
  @Local private noticeActionBusy: boolean = false

  private originalDrawableIdentity(): string {
    const frame = this.frame
    return `${this.slotId}:${frame.asset.assetRequestId}:` +
      `${frame.part.sourceIndex}:${this.renderedFragment}:${frame.asset.visualRevision}`
  }

  private originalDecoded(identity: string): void {
    if (this.frame.asset.kind === 'original' && identity === this.originalDrawableIdentity()) {
      this.onDecodedOriginal(this.slotId, this.frame.asset.assetRequestId)
      this.decodedOriginalIdentity = identity
    }
  }

  @Computed
  private get settledImagePresentation(): ReaderImagePresentation {
    return new ReaderImagePresentation(this.frame, this.decodedOriginalIdentity, null,
      this.splitTopologyPending())
  }

  private imagePresentation(): ReaderImagePresentation {
    // A live entry still reads its owning claim. Once settled, the pixels and
    // placeholder share one projection for the current asset and decode.
    if (this.entryTransition?.pending() !== true) return this.settledImagePresentation
    return new ReaderImagePresentation(this.frame, this.decodedOriginalIdentity, this.entryTransition,
      this.splitTopologyPending())
  }

  /** Unknown or wide whole frames are still the pre-split projection. */
  private splitTopologyPending(): boolean {
    const frame = this.frame
    if (this.policy.layout !== 'single' || !this.policy.splitWidePages ||
      frame.part.fragment !== 'whole') return false
    const page = frame.asset.page
    return page === null || page.width <= 0 || page.height <= 0 ||
      readerPageIsWide(page, this.policy.widePageRatio)
  }

  private syncRetainedFrame(): void {
    const frame = this.frame
    const retainedUri = frame.asset.retainedUri
    const retainedRequest = frame.asset.retainedAssetRequestId
    // Do not collapse equal URI strings. A force reload is a new presentation
    // epoch, and ArkUI may not emit onComplete when one Image node keeps the
    // same file source. The separate candidate site below owns that callback.
    if (retainedUri.length === 0 || retainedRequest <= 0) {
      this.retainedFrameValue = null
      return
    }
    if (this.retainedFrameValue?.asset.uri === retainedUri &&
      this.retainedFrameValue.asset.assetRequestId === retainedRequest) return
    const asset = frame.asset.copy()
    asset.phase = 'displayed'
    asset.uri = retainedUri
    asset.requestId = retainedRequest
    asset.assetRequestId = retainedRequest
    asset.retainedUri = ''
    asset.retainedAssetRequestId = 0
    asset.pixelSize = frame.asset.retainedPixelSize
    asset.retainedPixelSize = null
    asset.preferSharedMemoryDecode = frame.asset.retainedPreferSharedMemoryDecode
    asset.retainedPreferSharedMemoryDecode = false
    const retained = new ReaderPagedFrame(frame.slotId, frame.part, asset, frame.crop)
    retained.cropPending = frame.cropPending
    this.retainedFrameValue = retained
  }

  aboutToAppear(): void { this.syncRetainedFrame() }

  @Monitor('frame')
  onFrameChanged(): void { this.syncRetainedFrame() }

  private presentedFrame(): ReaderPagedFrame {
    return this.retainedFrameValue ?? this.frame
  }

  @Computed
  private get imageRatio(): number { return readerPagedFrameAspectRatio(this.frame, this.policy) }

  private cellWidth(): number {
    return this.frameWidth > 0 ? this.frameWidth : this.frameHeight * this.imageRatio
  }

  @Computed
  private get imageHeight(): number {
    return this.fitViewport ? this.frameHeight : Math.min(this.frameHeight, this.cellWidth() / this.imageRatio)
  }

  @Computed
  private get imageWidth(): number {
    return this.fitViewport ? this.cellWidth() : this.imageHeight * this.imageRatio
  }

  private rotateClockwise(): boolean { return rotatedFrame(this.frame, this.policy) }

  private entryContentReady(): boolean {
    const transition = this.entryTransition
    const frame = this.frame
    return this.active && this.entryGeometryReady && transition !== null && transition.pending() &&
      transition.matches(frame.part) && frame.asset.kind === 'original' && this.renderedFragment === 'whole' &&
      !this.rotateClockwise()
  }

  private async resolveNoticeAction(): Promise<void> {
    const frame = this.frame
    const notice = frame.asset.notice
    if (notice === null || this.noticeActionBusy) return
    this.noticeActionBusy = true
    try {
      await this.onNoticeAction(this.slotId, frame.asset.assetRequestId, notice.id)
    } finally {
      this.noticeActionBusy = false
    }
  }

  build() {
    Stack() {
      if (this.frame.asset.phase === 'suppressed' && this.frame.asset.notice !== null) {
        ReaderAssetNoticePanel({
          notice: this.frame.asset.notice as ReaderAssetNotice,
          page: this.frame.part.sourceIndex + 1,
          compact: this.compact,
          actionBusy: this.noticeActionBusy,
          onAction: (): void => { void this.resolveNoticeAction() },
        })
      } else if (this.frame.asset.phase === 'failed') {
        ReaderFailurePanel({
          page: this.frame.part.sourceIndex + 1, compact: this.compact,
          failure: this.frame.asset.failure,
          retryEnabled: this.active,
          onRetry: (): void => { this.onRetry(this.slotId, this.frame.asset.requestId) },
        })
      } else if (this.frame.asset.uri.length > 0 || this.entryContentReady()) {
        // This first call site exists from initial decode onward. During an exact
        // replacement it keeps the same presented URI/id/native node in front;
        // the conditional second site below alone owns the new request.
        ReaderPagedImage({
          imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
          ignoreHeldTap: this.ignoreHeldTap,
          imagePressFeedback: this.imagePressFeedback,
          pagedDecode: this.pagedDecode, fitDecodeToContent: this.policy.layout === 'single',
          hdrWaitForSelection: true, hdrMayStart: this.hdrMayStart,
          frame: this.presentedFrame(), selectionId: this.selectionId,
          pagedPaperIdentity: this.imageEffects.paperTexture !== undefined ? this.decodedOriginalIdentity : '',
          topologyRevision: this.topologyRevision, navigationRevision: this.navigationRevision,
          entryTransition: this.retainedFrameValue === null ? this.entryTransition : null,
          entryMeasurement: this.entryMeasurement,
          entryPhase: this.entryTransition?.phase ?? 'finished',
          entryLayoutWidth: this.entryGeometryReady ?
            this.imageWidth : 0,
          entryLayoutHeight: this.entryGeometryReady ? this.imageHeight : 0,
          allocatedWidth: this.imageWidth,
          allocatedHeight: this.imageHeight,
          geometryAllocationRequired: true, column: this.column,
          nativeFit: this.column !== undefined || (this.fitViewport && !this.compact), fittedCell: this.joinedRatio !== undefined,
          slotId: this.slotId, assetRequestId: this.presentedFrame().asset.assetRequestId,
          renderedFragment: this.renderedFragment,
          rotateClockwise: this.rotateClockwise(),
          active: this.retainedFrameValue === null && this.active && this.ready,
          onDecodedOriginal: (identity: string): void => {
            if (this.retainedFrameValue === null) this.originalDecoded(identity)
          },
          onPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number): void => {
            if (this.retainedFrameValue === null) this.onPresented(slotId, requestId, success, width, height)
          },
          onVisible: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment): void => {
            if (this.retainedFrameValue === null) this.onVisible(selectionId, slotId, requestId, fragment)
          },
          onFailed: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment): void => {
            if (this.retainedFrameValue === null) this.onFailed(selectionId, slotId, requestId, fragment)
          },
          onInvalidDecodedMetrics: (slotId: number, requestId: number, assetRequestId: number): void => {
            if (this.retainedFrameValue === null) this.onInvalidDecodedMetrics(slotId, requestId, assetRequestId)
          },
        })
          .opacity(this.imagePresentation().pixels ? 1 : 0)
          .width(this.column !== undefined || this.fitViewport || this.joinedRatio !== undefined ? '100%' : this.imageWidth)
          .height(this.column !== undefined || this.fitViewport || this.joinedRatio !== undefined ? '100%' : this.imageHeight)
          .zIndex(this.retainedFrameValue !== null &&
            (this.imageEffects.hdrBrightness || this.frame.asset.phase === 'decoding') ? 1 : 0)
        if (this.retainedFrameValue !== null) {
          ReaderPagedImage({
            imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
            ignoreHeldTap: this.ignoreHeldTap,
            imagePressFeedback: this.imagePressFeedback,
            pagedDecode: this.pagedDecode, fitDecodeToContent: this.policy.layout === 'single',
            hdrWaitForSelection: true,
            frame: this.frame, selectionId: this.selectionId,
            topologyRevision: this.topologyRevision, navigationRevision: this.navigationRevision,
            entryTransition: this.entryTransition,
            entryMeasurement: this.entryMeasurement,
            entryPhase: this.entryTransition?.phase ?? 'finished',
            entryLayoutWidth: this.entryGeometryReady ?
              this.imageWidth : 0,
            entryLayoutHeight: this.entryGeometryReady ? this.imageHeight : 0,
            allocatedWidth: this.imageWidth,
            allocatedHeight: this.imageHeight,
            geometryAllocationRequired: true, column: this.column,
            nativeFit: this.column !== undefined || (this.fitViewport && !this.compact), fittedCell: this.joinedRatio !== undefined,
            slotId: this.slotId, assetRequestId: this.frame.asset.assetRequestId,
            renderedFragment: this.renderedFragment,
            rotateClockwise: this.rotateClockwise(),
            active: this.active && this.ready,
            onDecodedOriginal: (identity: string): void => { this.originalDecoded(identity) },
            onPresented: this.onPresented, onVisible: this.onVisible, onFailed: this.onFailed,
            onInvalidDecodedMetrics: this.onInvalidDecodedMetrics,
          })
            // A newly decoded candidate already has the destination bounds.
            // Keep it behind the original's letterbox until presentation.
            .opacity(this.imagePresentation().pixels && (this.frame.asset.phase === 'displayed' ||
              this.frame.asset.retainedUri !== this.frame.asset.uri) ? 1 : 0)
            .width(this.column !== undefined || this.fitViewport || this.joinedRatio !== undefined ? '100%' : this.imageWidth)
            .height(this.column !== undefined || this.fitViewport || this.joinedRatio !== undefined ? '100%' : this.imageHeight)
            .zIndex(!this.imageEffects.hdrBrightness && this.frame.asset.phase === 'displayed' ? 1 : 0)
        }
      }
      // A settled page must not mount an empty loading component when a
      // swipe changes which cached cells are visible.
      if (this.imagePresentation().loading && this.showsLoading) {
        ReaderImagePlaceholder({ loadingInk: this.loadingInk, presentation: this.imagePresentation(),
          frame: this.frame, entryTransition: this.entryTransition }).zIndex(2)
      }
    }
    .width(this.column !== undefined ? '50%' : this.joinedRatio !== undefined ? `${100 * this.imageRatio / this.joinedRatio}%` : this.fitViewport && !this.compact ? '100%' : this.cellWidth())
    .height(this.column !== undefined || this.joinedRatio !== undefined || (this.fitViewport && !this.compact) ? '100%' : this.frameHeight).clip(this.joinedRatio === undefined)
    .id(`rkit-part-${this.frame.part.sourceIndex}-${this.frame.part.fragment}`)
  }
}

export type ReaderPagedDecode = 'default' | 'fit' | 'original'

class ReaderImageDecodeModifier extends ReaderImageColorModifier {
  static readonly defaultDecode = new ReaderImageDecodeModifier('default')
  static readonly fit = new ReaderImageDecodeModifier('fit')
  static readonly original = new ReaderImageDecodeModifier('original')

  private readonly mode: ReaderPagedDecode
  private readonly sourceSize: ImageSourceSize

  readonly continuousPreviewScale: number

  constructor(mode: ReaderPagedDecode, width: number = 0, height: number = 0,
    continuousPreviewScale: number = 1, colorFilter?: ColorFilter) {
    super(colorFilter)
    this.mode = mode
    this.sourceSize = { width, height }
    this.continuousPreviewScale = continuousPreviewScale
  }

  withColorFilter(filter: ColorFilter | undefined): ReaderImageDecodeModifier {
    if (filter === undefined) return this
    return new ReaderImageDecodeModifier(this.mode, Number(this.sourceSize.width), Number(this.sourceSize.height),
      this.continuousPreviewScale, filter)
  }

  applyNormalAttribute(attribute: ImageAttribute): void {
    super.applyNormalAttribute(attribute)
    if (this.mode === 'default') return
    // Zero clears a previous explicit fit size on the same Image. ArkUI keeps
    // the fitted drawable visible while the original is decoded for zoom.
    attribute.autoResize(this.mode === 'fit').sourceSize(this.sourceSize)
  }
}

// Constrain the page in the parent's own measure pass. A width-only
// aspectRatio overflows short windows, while a size callback is a frame late.
@ComponentV2
struct ReaderOriginalBounds {
  @Param ratio: number | undefined = undefined
  @Param contentId: string = ''
  @Param restingPan: ReaderRestingPan | undefined = undefined
  @Param split: ReaderSplitMeasure | undefined = undefined
  @Param column: ReaderSplitMeasure | undefined = undefined
  @Param scaleMode: number = 1
  @Param start: number = 1
  @Param rtl: boolean = false
  @Param vertical: boolean = false
  @Param sourceHeight: number = 0
  private left: number = 0
  private top: number = 0

  // A decoded ratio or a new setting can arrive after the first measure,
  // including on a cached page. The viewport size need not change then.
  @Monitor('split', 'restingPan', 'scaleMode', 'ratio', 'sourceHeight', 'start', 'rtl', 'vertical')
  onPageLayoutChanged(): void {
    if (this.contentId.length > 0) this.getUIContext().getFrameNodeById(this.contentId)?.setNeedsLayout()
  }
  @BuilderParam content: () => void

  onMeasureSize(_self: GeometryInfo, children: Measurable[], constraints: ConstraintSizeOptions): SizeResult {
    this.left = 0
    this.top = 0
    // The page row or original image can detach between layout passes.
    // Honor the parent's minimums without recording geometry for a missing page.
    const child = children[0]
    if (child === undefined) {
      return { width: Number(constraints.minWidth) || 0, height: Number(constraints.minHeight) || 0 }
    }
    const w = Number(constraints.maxWidth)
    const h = Number(constraints.maxHeight)
    if (this.split !== undefined) {
      const page = this.split.page(w, h, this.scaleMode, this.getUIContext().vp2px(1))
      // Each half of the Row spans one column plus the gap. Centering the
      // image in its narrower slot leaves exactly one scaled gap between them.
      this.split.slotWidth = Math.max(1, (w - this.split.gap) / 2) * page.pageScale
      return this.measurePage(child, page, (w + this.split.gap) * page.pageScale, h * page.pageScale)
    }
    if (this.ratio === undefined) return child.measure(constraints)
    const height = Math.min(h, (this.column?.slotWidth ?? w) / this.ratio)
    const width = height * this.ratio
    if (this.scaleMode > 1 && height > 0) {
      const viewport = new ReaderViewportGeometry(w, h, width, height)
      // sourceHeight is already converted from source pixels to vp.
      const page = viewport.scaledPage(this.scaleMode, 1, this.sourceHeight / height)
      return this.measurePage(child, page, page.contentWidth, page.contentHeight)
    }
    return child.measure({ minWidth: width, maxWidth: width, minHeight: height, maxHeight: height })
  }

  private measurePage(child: Measurable, page: ReaderViewportGeometry, width: number, height: number): SizeResult {
    const anchor = page.pageStart(this.start, this.rtl, this.vertical)
    const size = child.measure({ minWidth: width, maxWidth: width, minHeight: height, maxHeight: height })
    this.left = (page.width - size.width) / 2 + anchor.x
    this.top = (page.height - size.height) / 2 + anchor.y
    return { width: page.width, height: page.height }
  }

  onPlaceChildren(_self: GeometryInfo, children: Layoutable[], _constraints: ConstraintSizeOptions): void {
    const child = children[0]
    if (child === undefined) return
    const pan = this.restingPan
    if (this.scaleMode > 1 && pan !== undefined && pan.matches(Number(_constraints.maxWidth), Number(_constraints.maxHeight))) {
      child.layout({ x: this.left + pan.x, y: this.top + pan.y })
    } else {
      child.layout({ x: this.left, y: this.top })
    }
  }

  build() { this.content() }
}

@ComponentV2
export struct ReaderPagedImage {
  @Param ignoreHeldTap: boolean = false
  // The paged cell retains its candidate's exact decode receipt after the
  // handoff. A stable Image reusing the same enhanced URI need not complete
  // again. This receipt authorizes paper only, never presentation or progress.
  @Param pagedPaperIdentity: string = ''
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Local private pressScale: number = 1
  @Local private pressAnchorX: number = 0
  @Local private pressAnchorY: number = 0
  private pressTimer: number = -1
  private pressFinger: number = -1
  private pressWindowX: number = 0
  private pressWindowY: number = 0
  @Param pagedDecode: ReaderPagedDecode = 'default'
  @Param hdrPreserveSourceResolution: boolean = false
  @Param hdrWaitForSelection: boolean = false
  @Param hdrMayStart: boolean = false
  @Param fitDecodeToContent: boolean = false
  @Param continuousDecodeWidth: number = 0
  @Param quarantineOriginal: boolean = false
  @Param guardUndecodedOriginal: boolean = false
  @Param alignGeometryBeforeVisible: boolean = false
  @Param continuousEntry: ReaderContinuousEntryPosition | null = null
  @Require @Param frame: ReaderPagedFrame
  @Require @Param slotId: number
  @Require @Param assetRequestId: number
  @Require @Param selectionId: number
  @Require @Param renderedFragment: ReaderFragment
  @Require @Param active: boolean
  @Param rotateClockwise: boolean = false
  @Param thumbnailCover: boolean = false
  @Param topologyRevision: number = 0
  @Param navigationRevision: number = 0
  @Param entryTransition: ReaderEntryTransition | null = null
  @Param entryMeasurement: ReaderEntryMeasurement | null = null
  @Param entryPhase: string = 'finished'
  @Param entryLayoutWidth: number = 0
  @Param entryLayoutHeight: number = 0
  @Param allocatedWidth: number = 0
  @Param allocatedHeight: number = 0
  @Param geometryAllocationRequired: boolean = false
  @Param column: ReaderSplitMeasure | undefined = undefined
  @Param nativeFit: boolean = false
  @Param fittedCell: boolean = false

  @Computed
  private get nativeRatio(): number | undefined {
    if (!this.nativeFit || this.rotateClockwise || this.frame.part.fragment !== 'whole') return undefined
    if (this.frame.crop.applied()) {
      const ratio = readerPagedFrameAspectRatio(this.frame)
      return ratio > 0 ? ratio : undefined
    }
    const width = this.frame.asset.pixelSize?.width ?? this.frame.asset.page?.width ?? 0
    const height = this.frame.asset.pixelSize?.height ?? this.frame.asset.page?.height ?? 0
    return width > 0 && height > 0 ? width / height : undefined
  }
  @Computed
  private get fillsOriginalBounds(): boolean { return this.fittedCell || this.nativeRatio !== undefined }

  // The clip is the cropped page. Size and position the full bitmap in
  // that clip's coordinate space so both follow the same rotation layout.
  @Computed
  private get bitmapWidth(): Length {
    return this.fillsOriginalBounds ? `${100 / this.cropRegion.width}%` : this.renderWidth() / this.cropRegion.width
  }

  @Computed
  private get bitmapHeight(): Length {
    return this.fillsOriginalBounds ? `${100 / this.cropRegion.height}%` : this.renderHeight() / this.cropRegion.height
  }

  @Computed
  private get bitmapPosition(): Position {
    const region = this.cropRegion
    if (this.fillsOriginalBounds) {
      return { x: `${-100 * region.x / region.width}%`, y: `${-100 * region.y / region.height}%` }
    }
    return { x: -this.renderWidth() * region.x / region.width, y: -this.renderHeight() * region.y / region.height }
  }

  // Loading feedback follows the actual native decode; stable presentation
  // remains a separate, post-frame receipt for entry and return ownership.
  @Event onDecodedOriginal: (identity: string) => void = () => {}
  @Event onPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onStableNative: (topologyRevision: number, navigationRevision: number, selectionId: number,
    slotId: number, requestId: number, sourceIndex: number,
    fragment: ReaderFragment, visualRevision: number, width: number, height: number) => void = () => {}
  @Event onVisible: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onFailed: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onInvalidDecodedMetrics: (slotId: number, requestId: number, assetRequestId: number) => void = () => {}
  @Local private viewportWidth: number = 1
  @Local private viewportHeight: number = 1
  @Local private sheetWidth: number = 0
  @Local private sheetHeight: number = 0
  private fullyVisible: boolean = false
  private originalVisible: boolean = false
  @Local private hdrVisible: boolean = false
  @Local private hdrReadyPageKey: string = ''
  @Local private hdrOpaquePageKey: string = ''
  private decoded: boolean = false
  private decodedRequestId: number = 0
  @Local private stableNativeIdentity: string = ''
  @Local private stableDrawableIdentity: string = ''
  private scheduledNativeIdentity: string = ''
  private selectedReplayIdentity: string = ''
  private entryContentLaidOut: boolean = false
  private entryLeafLaidOut: boolean = false
  private entryLayoutRevision: number = 0
  private decodedWidth: number = 0
  private decodedHeight: number = 0
  private decodedGeometryIdentity: string = ''
  @Local private decodedDrawableIdentity: string = ''
  private pendingDecodedIdentity: string = ''
  private scheduledPresentationRequestId: number = 0
  private scheduledPresentationGeometryIdentity: string = ''
  private entryMounted: boolean = false
  private measuredEntryId: number = -1
  private measuredEntryRect: ReaderEntryRect | null = null
  @Local private sharedPixels?: image.PixelMap = undefined
  @Local private sharedPixelsIdentity: string = ''
  @Local private sharedFallbackKey: string = ''
  private sharedRequestKey: string = ''
  private sharedRequestGeneration: number = 0
  private retiredSharedPixels?: image.PixelMap = undefined

  aboutToAppear(): void {
    this.entryMounted = true
    this.updateHdrVisibility()
    this.scheduleNativeStability()
    this.updateSharedDecode()
  }

  aboutToDisappear(): void {
    this.cancelImagePress(false)
    this.entryMounted = false
    this.sharedRequestKey = ''
    this.sharedRequestGeneration++
    void releaseReaderSharedPixels(this.sharedPixels)
    void releaseReaderSharedPixels(this.retiredSharedPixels)
    this.sharedPixels = undefined
    this.retiredSharedPixels = undefined
    this.sharedPixelsIdentity = ''
    this.sharedFallbackKey = ''
  }

  @Monitor('slotId', 'assetRequestId', 'imagePressFeedback')
  onImagePressOwnerChanged(): void {
    this.cancelImagePress(false)
  }

  @Monitor('frame')
  onImagePressAssetChanged(): void {
    if (!this.imagePressAvailable()) this.cancelImagePress(false)
  }

  private imagePressAvailable(): boolean {
    // In continuous mode the zoom owner permits press feedback while the
    // image keeps paged visibility reporting disabled.
    return this.imagePressFeedback !== null && this.frame.asset.phase === 'displayed' &&
      this.frame.asset.kind === 'original' && this.entryTransition?.pending() !== true
  }

  private pressFeedbackOwner: ReaderImagePressFeedback | null = null
  private readonly restoreImagePress = (animate: boolean): void => { this.cancelImagePress(animate) }

  private cancelImagePress(animate: boolean = true): void {
    this.pressFeedbackOwner?.forget(this.restoreImagePress)
    this.pressFeedbackOwner = null
    if (this.pressTimer !== -1) clearTimeout(this.pressTimer)
    this.pressTimer = -1
    this.pressFinger = -1
    if (this.pressScale === 1) return
    if (animate) {
      this.getUIContext().animateTo({ duration: 110, curve: Curve.EaseOut }, () => { this.pressScale = 1 })
    } else {
      this.pressScale = 1
    }
  }

  private onImagePressTouch(event: TouchEvent): void {
    // The recognized long press owns the scale until native menu appearance.
    // ArkUI may deliver Up or Cancel while the surface is still reading pixels.
    if (this.pressFeedbackOwner?.holds(this.restoreImagePress) === true) return
    const point = event.touches[0]
    if (event.touches.length !== 1 || point === undefined || event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.cancelImagePress()
      return
    }
    if (!this.imagePressAvailable()) {
      this.cancelImagePress(false)
      return
    }
    if (event.type === TouchType.Down) {
      this.cancelImagePress(false)
      const feedback = this.imagePressFeedback
      if (feedback === null || !feedback.begin(this.entryContentId(), this.restoreImagePress)) return
      this.pressFeedbackOwner = feedback
      this.pressFinger = point.id
      this.pressWindowX = point.windowX
      this.pressWindowY = point.windowY
      this.pressAnchorX = point.x
      this.pressAnchorY = point.y
      // Delay the visual press slightly so taps and scrolling keep their usual
      // response. The existing LongPressGesture still decides when to open.
      this.pressTimer = setTimeout((): void => {
        this.pressTimer = -1
        if (!this.imagePressAvailable()) {
          this.cancelImagePress(false)
          return
        }
        this.getUIContext().animateTo({ duration: 125, curve: Curve.EaseOut }, () => { this.pressScale = 0.965 })
      }, 120)
    } else if (point.id !== this.pressFinger || Math.hypot(point.windowX - this.pressWindowX,
      point.windowY - this.pressWindowY) > 8) {
      this.cancelImagePress()
    }
  }

  @Monitor('imageEffects', 'hdrMayStart', 'frame')
  onHdrPreferenceChanged(): void { this.updateHdrVisibility() }

  private updateHdrVisibility(): void {
    // A paged leaf starts only after native selection settles. Keep its
    // mounted HDR pixels for the existing Swiper cell lifetime, including a
    // swipe away and a return to the same decoded asset.
    const show = this.imageEffects.hdrBrightness && (this.hdrWaitForSelection
      ? this.hdrMayStart || this.hdrReadyPageKey === this.hdrContentKey()
      : this.originalVisible)
    if (this.hdrVisible !== show) this.hdrVisible = show
    if (!show) {
      this.hdrReadyPageKey = ''
      this.hdrOpaquePageKey = ''
    }
  }

  @Monitor('active', 'selectionId', 'frame')
  onSelectionChanged(): void {
    this.schedulePresentation()
    this.publishEntryTarget()
    this.reportVisible()
    this.scheduleNativeStability()
    // A cached Swiper neighbor may have completed before the command claim
    // existed. Re-publish only that same mounted Image's decode when it becomes
    // the selected native cell; a displayed URI alone cannot create a receipt.
    if (!this.active || !this.entryMounted || !this.decoded || this.decodedRequestId !== this.assetRequestId ||
      this.frame.asset.phase !== 'displayed') return
    const original = this.frame.asset.kind === 'original'
    const geometry = original ? this.originalGeometryIdentity() : ''
    if (original && (!this.originalGeometryReady() || this.decodedGeometryIdentity !== geometry)) return
    const identity = `${this.selectionId}:${this.slotId}:${this.assetRequestId}:${geometry}`
    if (this.selectedReplayIdentity === identity) return
    this.selectedReplayIdentity = identity
    const width = this.decodedWidth
    const height = this.decodedHeight
    this.getUIContext().postFrameCallback(new ReaderEntryAfterLayout((): void => {
      if (this.active && this.entryMounted && this.decoded && this.decodedRequestId === this.assetRequestId &&
        this.frame.asset.phase === 'displayed' && this.selectedReplayIdentity === identity) {
        this.onPresented(this.slotId, this.assetRequestId, true, width, height)
      } else if (this.selectedReplayIdentity === identity) {
        this.selectedReplayIdentity = ''
      }
    }))
  }

  @Monitor('frame', 'entryTransition', 'entryLayoutWidth', 'entryLayoutHeight', 'topologyRevision', 'navigationRevision', 'continuousEntry')
  onEntryLayoutChanged(): void {
    this.publishPendingDecoded()
    this.schedulePresentation()
    this.publishEntryTarget()
    this.scheduleNativeStability()
  }

  private nativeIdentity(): string {
    return `${this.topologyRevision}:${this.navigationRevision}:${this.selectionId}:` +
      `${this.slotId}:${this.assetRequestId}:` +
      `${this.frame.part.sourceIndex}:${this.renderedFragment}:${this.frame.asset.visualRevision}:` +
      this.originalGeometryIdentity()
  }

  private hdrContentKey(): string {
    return `${this.slotId}:${this.frame.part.sourceIndex}:${this.renderedFragment}:${this.frame.asset.page?.key ?? ''}`
  }

  private drawableIdentity(): string {
    // Selection changes do not invalidate pixels on a mounted Image. A changed
    // resource/part/revision does, including the distinct native B child.
    return `${this.slotId}:${this.assetRequestId}:` +
      `${this.frame.part.sourceIndex}:${this.renderedFragment}:${this.frame.asset.visualRevision}`
  }

  private originalGeometryReady(): boolean {
    // A newly mounted Image otherwise decodes against the initial 1x1 box.
    // onComplete reports the source dimensions even when the native PixelMap
    // for that first box is only a few pixels wide.
    if (!this.entryContentLaidOut || this.viewportWidth <= 1 || this.viewportHeight <= 1) return false
    if (this.allocatedWidth <= 1 || this.allocatedHeight <= 1) return !this.geometryAllocationRequired
    return Math.abs(this.viewportWidth - this.allocatedWidth) <= 1 &&
      Math.abs(this.viewportHeight - this.allocatedHeight) <= 1
  }

  private originalMountReady(): boolean {
    // Do not let native decoding start against the constructor's 1x1 fallback.
    return this.renderWidth() > 1 && this.renderHeight() > 1 &&
      ((!this.quarantineOriginal && !this.guardUndecodedOriginal) || this.originalGeometryReady())
  }

  private originalGeometryIdentity(): string {
    return `${this.drawableIdentity()}:${this.renderWidth()}x${this.renderHeight()}:` +
      `${this.allocatedWidth}x${this.allocatedHeight}:${this.rotateClockwise}`
  }

  /** Merge one native decode receipt with the later current displayed metadata. */
  private scheduleNativeStability(): void {
    const page = this.frame.asset.page
    if ((!this.quarantineOriginal && !this.guardUndecodedOriginal) || !this.originalGeometryReady() ||
      this.decodedGeometryIdentity !== this.originalGeometryIdentity() ||
      !this.entryMounted || !this.decoded ||
      this.decodedRequestId !== this.assetRequestId || this.frame.asset.kind !== 'original' ||
      this.frame.asset.phase !== 'displayed' || this.decodedWidth <= 0 || this.decodedHeight <= 0 ||
      (this.quarantineOriginal && (page?.width !== this.decodedWidth || page?.height !== this.decodedHeight))) return
    const identity = this.nativeIdentity()
    if (this.stableNativeIdentity === identity || this.scheduledNativeIdentity === identity) return
    this.scheduledNativeIdentity = identity
    this.getUIContext().postFrameCallback(new ReaderEntryAfterLayout((): void => {
      if (this.scheduledNativeIdentity !== identity) return
      this.scheduledNativeIdentity = ''
      const currentPage = this.frame.asset.page
      if ((!this.quarantineOriginal && !this.guardUndecodedOriginal) || !this.originalGeometryReady() ||
        this.decodedGeometryIdentity !== this.originalGeometryIdentity() ||
        !this.entryMounted || !this.decoded ||
        this.decodedRequestId !== this.assetRequestId || this.nativeIdentity() !== identity ||
        this.frame.asset.phase !== 'displayed' ||
        (this.quarantineOriginal && (currentPage?.width !== this.decodedWidth ||
          currentPage?.height !== this.decodedHeight))) return
      this.stableNativeIdentity = identity
      this.stableDrawableIdentity = this.originalGeometryIdentity()
      this.onStableNative(this.topologyRevision, this.navigationRevision, this.selectionId,
        this.slotId, this.assetRequestId, this.frame.part.sourceIndex, this.renderedFragment,
        this.frame.asset.visualRevision, this.decodedWidth, this.decodedHeight)
      this.reportVisible()
    }))
  }

  @Monitor('entryPhase')
  onEntryPhaseChanged(): void { this.reportVisible() }

  private markEntryLeafLaidOut(): void {
    this.entryLeafLaidOut = true
    this.publishEntryTarget()
  }

  private imageAreaChanged(size: SizeOptions): void {
    this.viewportWidth = Math.max(1, Number(size.width))
    this.viewportHeight = Math.max(1, Number(size.height))
    this.entryContentLaidOut = true
    this.schedulePresentation()
    this.publishEntryTarget()
    this.scheduleNativeStability()
  }

  private entryLeafId(): string {
    return `rkit-entry-image-${this.entryTransition?.entryId ?? 0}-${this.slotId}-${this.assetRequestId}`
  }

  private entryContentId(): string {
    return `rkit-entry-content-${this.entryTransition?.entryId ?? 0}-${this.slotId}-${this.assetRequestId}`
  }

  private reportInvalidDecodedMetrics(): boolean {
    if (this.entryTransition === null || !this.entryTransition.pending() || !this.entryMounted || !this.active ||
      this.frame.asset.kind !== 'original' || !this.decoded ||
      ReaderEntryGeometryGate.dimensions(this.decodedWidth, this.decodedHeight) === 'ready') return false
    // A sibling may already have refined selection while this callback still holds the old snapshot.
    // Keep the terminal fact on this leaf and retry through the current-snapshot monitors.
    this.onInvalidDecodedMetrics(this.slotId, this.frame.asset.requestId, this.assetRequestId)
    return true
  }

  private publishEntryTarget(failed: boolean = false): void {
    // Ordinary scrolling has no entry geometry claim. Do not enqueue work that
    // measureEntryTarget would discard after every image/layout update.
    if (this.entryTransition === null || !this.entryTransition.pending()) return
    const position = this.continuousEntry
    if (position !== null && !position.isCurrent()) return
    // State monitors run before native layout. Both paged and continuous
    // measurements must read the fitted rectangle after that layout is applied.
    this.getUIContext().postFrameCallback(new ReaderEntryAfterLayout((): void => {
      if (this.continuousEntry !== position || (position !== null && !position.isCurrent())) return
      this.measureEntryTarget(failed, position)
    }))
  }

  private measureEntryTarget(failed: boolean, position: ReaderContinuousEntryPosition | null): void {
    if (!failed && this.reportInvalidDecodedMetrics()) return
    const transition = this.entryTransition
    if (transition === null || !transition.pending() || !this.entryMounted ||
      (position === null ? !this.active : this.continuousEntry !== position || !position.isCurrent()) ||
      !transition.matches(this.frame.part)) return
    if (this.rotateClockwise) { transition.cancel(); return }
    if (position !== null && this.decoded && ReaderEntryGeometryGate.dimensions(this.decodedWidth, this.decodedHeight) !== 'ready') {
      transition.cancel(); return
    }
    if (this.measuredEntryId !== transition.entryId) {
      this.measuredEntryId = transition.entryId
      this.measuredEntryRect = null
      this.entryLayoutRevision = 0
    }
    const target = new ReaderEntryTarget(this.frame.part)
    target.selectionId = position?.selection ?? this.selectionId
    target.topologyRevision = position?.topology ?? this.topologyRevision
    target.navigationRevision = position?.navigation ?? this.navigationRevision
    target.slotId = this.slotId
    target.requestId = this.frame.asset.requestId
    target.assetRequestId = this.assetRequestId
    target.failed = failed
    target.decodedReady = this.decoded
    target.layoutRevision = Math.max(this.entryLayoutRevision, transition.target?.layoutRevision ?? 0)
    if (failed) { transition.publishTarget(target); return }
    const page = this.frame.asset.page
    // Sprite/fragment clipping and unknown original geometry need a different
    // content contract; never advertise their outer wrapper as the image bounds.
    if (this.frame.asset.kind !== 'original' || this.renderedFragment !== 'whole' || this.frame.crop.applied()) {
      transition.cancel(); return
    }
    if (page === null) return
    // Decode reports canonical dimensions at the existing presentation frame.
    // Do not compare that new decode with an earlier preview-derived layout.
    if (this.decoded && (page.width !== this.decodedWidth || page.height !== this.decodedHeight)) return
    const geometry = ReaderEntryGeometryGate.frame(this.frame)
    if (geometry === 'invalid' || (geometry === 'unknown' && transition.phase !== 'layout')) {
      transition.cancel(); return
    }
    // completed() reports into core first; the callback's old @Param may still contain zero.
    // Wait for its current snapshot and the actual fitted area, never publish the fallback ratio.
    if (geometry === 'unknown') return
    const layoutWidth = position?.width ?? this.entryLayoutWidth
    const layoutHeight = position?.height ?? this.entryLayoutHeight
    if (!this.entryContentLaidOut || layoutWidth <= 0 || layoutHeight <= 0) return
    if (this.frame.asset.uri.length > 0 && !this.entryLeafLaidOut) return
    try {
      const context = this.getUIContext()
      // This is the same fitted content Stack that owns the delivered Image,
      // not the outer cell (which also owns loading and failure presentation).
      const leaf = context.getComponentUtils().getRectangleById(this.entryContentId())
      if (this.frame.asset.uri.length > 0) {
        const image = context.getComponentUtils().getRectangleById(this.entryLeafId())
        if (Math.abs(image.windowOffset.x - leaf.windowOffset.x) > 1 ||
          Math.abs(image.windowOffset.y - leaf.windowOffset.y) > 1 ||
          Math.abs(image.size.width - leaf.size.width) > 1 || Math.abs(image.size.height - leaf.size.height) > 1) {
          if (transition.phase !== 'layout') transition.cancel()
          return
        }
      }
      const viewport = context.getComponentUtils().getRectangleById(position === null ? 'rkit-image-viewport' : 'rkit-continuous-list')
      let rect = new ReaderEntryRect(context.px2vp(leaf.windowOffset.x), context.px2vp(leaf.windowOffset.y),
        context.px2vp(leaf.size.width), context.px2vp(leaf.size.height))
      if (!rect.valid()) return
      // Parent/child area callbacks have no guaranteed order. Wait until this
      // leaf has actually applied the current cell fit before publishing it.
      if (Math.abs(leaf.size.width - context.vp2px(layoutWidth)) > 1 ||
        Math.abs(leaf.size.height - context.vp2px(layoutHeight)) > 1) {
        if (transition.phase !== 'layout') transition.cancel()
        return
      }
      if (position === null && (leaf.windowOffset.x < viewport.windowOffset.x - 1 || leaf.windowOffset.y < viewport.windowOffset.y - 1 ||
        leaf.windowOffset.x + leaf.size.width > viewport.windowOffset.x + viewport.size.width + 1 ||
        leaf.windowOffset.y + leaf.size.height > viewport.windowOffset.y + viewport.size.height + 1)) {
        transition.cancel(); return
      }
      if (position !== null) {
        // The host may own the preview; ReaderSurface always owns the content clip.
        const root = context.getComponentUtils().getRectangleById('rkit-reading-surface')
        const left = Math.max(viewport.windowOffset.x, root.windowOffset.x)
        const top = Math.max(viewport.windowOffset.y, root.windowOffset.y)
        const right = Math.min(viewport.windowOffset.x + viewport.size.width, root.windowOffset.x + root.size.width)
        const bottom = Math.min(viewport.windowOffset.y + viewport.size.height, root.windowOffset.y + root.size.height)
        const clip = new ReaderEntryRect(context.px2vp(left), context.px2vp(top), context.px2vp(right - left), context.px2vp(bottom - top))
        if (!clip.valid() || rect.x >= clip.x + clip.width || rect.y >= clip.y + clip.height ||
          rect.x + rect.width <= clip.x || rect.y + rect.height <= clip.y) { transition.cancel(); return }
        target.clipRect = clip
      }
      // Contain must occupy the measured Image itself. Unexpected decoded
      // proportions are not permission to stretch a thumbnail to this box.
      if (this.decoded && this.decodedWidth > 0 && this.decodedHeight > 0 &&
        Math.abs(leaf.size.width - leaf.size.height * this.decodedWidth / this.decodedHeight) > 1) {
        if (transition.phase !== 'layout') transition.cancel()
        return
      }
      const previous = transition.target
      const inheritedRect = this.entryMeasurement?.entryId === transition.entryId ?
        this.entryMeasurement.contentRect : null
      const priorRect = previous?.contentRect ?? this.measuredEntryRect ?? inheritedRect
      // Preview metadata and decoded dimensions can differ by native pixel rounding.
      // Keep the already-owned endpoint within the same one-pixel measurement
      // tolerance used above; real movement must still cancel the flight.
      const moved = priorRect !== null && !ReaderEntryGeometryGate.sameRect(priorRect, rect, context.px2vp(1) + 0.000001)
      if (priorRect !== null && !moved) rect = priorRect.copy()
      const oldClip = previous?.clipRect ?? null
      const clipChanged = previous !== null && ((oldClip === null) !== (target.clipRect === null) ||
        (oldClip !== null && target.clipRect !== null &&
        (oldClip.x !== target.clipRect.x || oldClip.y !== target.clipRect.y ||
        oldClip.width !== target.clipRect.width || oldClip.height !== target.clipRect.height)))
      if (clipChanged && transition.phase !== 'layout') { transition.cancel(); return }
      if (moved && transition.phase !== 'layout') { transition.cancel(); return }
      const sameIdentity = previous !== null && previous.selectionId === target.selectionId &&
        previous.topologyRevision === target.topologyRevision && previous.navigationRevision === target.navigationRevision &&
        previous.slotId === target.slotId && previous.requestId === target.requestId &&
        previous.assetRequestId === target.assetRequestId
      // A publication redraws the optional presenter. Identical leaf reports
      // must not feed that redraw back into another target publication.
      if (sameIdentity && !moved && !clipChanged && previous !== null && previous.geometryReady &&
        previous.decodedReady === target.decodedReady && !previous.failed) return
      if (previous === null || moved || clipChanged || !sameIdentity) {
        target.layoutRevision = ReaderEntryLayoutRevision.next(target.layoutRevision)
      }
      this.entryLayoutRevision = target.layoutRevision
      this.measuredEntryRect = rect.copy()
      target.contentRect = rect
      target.geometryReady = true
      if (position !== null && (this.continuousEntry !== position || !position.isCurrent())) return
      transition.publishTarget(target)
      // Rejected retired-leaf callbacks must not replace the next leaf's baseline.
      if (this.entryMeasurement !== null && transition.target?.layoutRevision === target.layoutRevision &&
        transition.target.requestId === target.requestId && transition.target.assetRequestId === target.assetRequestId) {
        this.entryMeasurement.entryId = transition.entryId
        this.entryMeasurement.contentRect = rect.copy()
      }
    } catch (_error) {
      transition.cancel()
    }
  }

  private reportVisible(): void {
    if (this.active && this.fullyVisible && this.decoded && this.frame.asset.kind === 'original' &&
      this.decodedGeometryIdentity === this.originalGeometryIdentity() &&
      (!(this.guardUndecodedOriginal || this.quarantineOriginal) ||
        this.stableDrawableIdentity === this.originalGeometryIdentity()) &&
      (this.entryTransition === null || !this.entryTransition.pending())) {
      this.onVisible(this.selectionId, this.slotId, this.assetRequestId, this.renderedFragment)
    }
  }

  private completed(width: number, height: number): void {
    const thumbnail = this.frame.asset.page?.thumbnail
    if (this.frame.asset.kind === 'thumbnail' && thumbnail?.kind === 'sprite' &&
      Number.isFinite(width) && Number.isFinite(height) && width > 0 && height > 0 &&
      (this.sheetWidth !== width || this.sheetHeight !== height)) {
      this.sheetWidth = width
      this.sheetHeight = height
      console.info(`[ReaderViewport] sprite_pixels slot=${this.slotId} request=${this.assetRequestId} real=${width}x${height} parsed=${thumbnail.spriteWidth}x${thumbnail.spriteHeight} crop=${thumbnail.width}x${thumbnail.height}`)
    }
    this.decoded = true
    this.decodedRequestId = this.assetRequestId
    this.decodedWidth = width
    this.decodedHeight = height
    this.decodedDrawableIdentity = this.drawableIdentity()
    this.pendingDecodedIdentity = ''
    if (this.entryMounted && this.frame.asset.kind === 'original' &&
      ReaderEntryGeometryGate.dimensions(width, height) === 'ready') {
      const page = this.frame.asset.page
      const hasRatio = page !== null && page.width > 0 && page.height > 0
      const sameRatio = hasRatio && Math.abs(page!.width / page!.height - width / height) <= 0.000001
      if (this.alignGeometryBeforeVisible && !sameRatio) {
        // The loading slot has no real ratio yet. Publish native dimensions to
        // Core before exposing its pixels, so a placeholder cannot resize them.
        this.pendingDecodedIdentity = this.decodedDrawableIdentity
      } else {
        this.onDecodedOriginal(this.decodedDrawableIdentity)
      }
    }
    this.decodedGeometryIdentity = this.originalGeometryReady() ? this.originalGeometryIdentity() : ''
    this.scheduleNativeStability()
    this.reportInvalidDecodedMetrics()
    this.publishEntryTarget()
    this.schedulePresentation()
  }

  /** Metadata can catch up without changing the rounded native layout. A prior
   * composed-frame receipt must still finish the same native decode in that case;
   * presentation deduplication is not permission to leave its placeholder pending. */
  private publishPendingDecoded(): void {
    const identity = this.pendingDecodedIdentity
    const page = this.frame.asset.page
    if (identity.length === 0 || !this.entryMounted || !this.decoded ||
      this.frame.asset.kind !== 'original' || this.frame.asset.phase !== 'displayed' ||
      this.decodedRequestId !== this.assetRequestId || identity !== this.drawableIdentity() ||
      !this.originalGeometryReady() || page === null || page.width <= 0 || page.height <= 0 ||
      Math.abs(page.width / page.height - this.decodedWidth / this.decodedHeight) > 0.000001) return
    this.pendingDecodedIdentity = ''
    this.onDecodedOriginal(identity)
  }

  /** Revalidate layout on the same decoded native Image; resizing is not a new load. */
  private schedulePresentation(): void {

    if (!this.entryMounted || !this.decoded || this.decodedRequestId !== this.assetRequestId ||
      this.decodedDrawableIdentity !== this.drawableIdentity() ||
      (this.frame.asset.kind === 'original' && !this.originalGeometryReady())) return
    const width = this.decodedWidth
    const height = this.decodedHeight
    const requestId: number = this.assetRequestId
    const geometryIdentity = this.originalGeometryIdentity()
    const drawableIdentity = this.decodedDrawableIdentity
    if (this.scheduledPresentationRequestId === requestId &&
      this.scheduledPresentationGeometryIdentity === geometryIdentity) return
    this.scheduledPresentationRequestId = requestId
    this.scheduledPresentationGeometryIdentity = geometryIdentity
    // onComplete means decoded, not that pixels reached a composed frame. Keep
    // the prior image above this candidate for one frame, then let the session
    // publish displayed and swap the layers only if this leaf is still current.
    this.getUIContext().postFrameCallback(new ReaderEntryAfterLayout((): void => {
      const rejectMounted = !this.entryMounted
      const rejectDecoded = !this.decoded
      const rejectRequest = this.assetRequestId !== requestId || this.frame.asset.assetRequestId !== requestId ||
        drawableIdentity !== this.drawableIdentity()
      const rejectGeometry = this.frame.asset.kind === 'original' &&
        (!this.originalGeometryReady() || geometryIdentity !== this.originalGeometryIdentity())
      if (rejectMounted || rejectDecoded || rejectRequest || rejectGeometry) {
        if (this.scheduledPresentationRequestId === requestId &&
          this.scheduledPresentationGeometryIdentity === geometryIdentity) {
          this.scheduledPresentationRequestId = 0
          this.scheduledPresentationGeometryIdentity = ''
        }
        if (!rejectMounted && !rejectDecoded && !rejectRequest && rejectGeometry) this.schedulePresentation()
        return
      }
      this.decodedGeometryIdentity = geometryIdentity
      this.onPresented(this.slotId, requestId, true, width, height)
      const page = this.frame.asset.page
      const ratioApplied = !this.alignGeometryBeforeVisible || (page !== null &&
        page.width > 0 && page.height > 0 && Math.abs(page.width / page.height - width / height) <= 0.000001)
      // onPresented publishes dimensions into Core, but the current @Param and
      // parent row still describe the preceding layout. Expose only the later
      // matching layout receipt; paging never opts into this continuous-row rule.
      if (this.pendingDecodedIdentity === drawableIdentity && ratioApplied) {
        this.pendingDecodedIdentity = ''
        this.onDecodedOriginal(drawableIdentity)
      }
      this.scheduleNativeStability()
      this.reportVisible()
    }))
  }

  private failed(): void {
    this.decoded = false
    this.decodedRequestId = 0
    this.pendingDecodedIdentity = ''
    this.decodedGeometryIdentity = ''
    this.stableNativeIdentity = ''
    this.stableDrawableIdentity = ''
    this.scheduledNativeIdentity = ''
    this.publishEntryTarget(true)
    this.onFailed(this.selectionId, this.slotId, this.assetRequestId, this.renderedFragment)
  }

  private spriteScale(): number {
    const thumbnail = this.frame.asset.page?.thumbnail
    if (thumbnail === undefined || thumbnail.width <= 0 || thumbnail.height <= 0) return 1
    return this.thumbnailCover && this.frame.asset.kind === 'thumbnail'
      ? Math.max(this.renderWidth() / thumbnail.width, this.renderHeight() / thumbnail.height)
      : Math.min(this.renderWidth() / thumbnail.width, this.renderHeight() / thumbnail.height)
  }

  private paintWidth(): number { return this.allocatedWidth > 1 ? this.allocatedWidth : this.viewportWidth }
  private paintHeight(): number { return this.allocatedHeight > 1 ? this.allocatedHeight : this.viewportHeight }
  private renderWidth(): number { return this.rotateClockwise ? this.paintHeight() : this.paintWidth() }
  private renderHeight(): number { return this.rotateClockwise ? this.paintWidth() : this.paintHeight() }

  // One immutable geometry projection per input; Image consumes it for size
  // and position, and an unrelated page update does not recalculate the crop.
  @Computed
  private get cropRegion(): ReaderImageCropRegion { return this.frame.crop.region(this.frame.part) }

  @Computed
  private get decodeModifier(): ReaderImageDecodeModifier {
    if (this.pagedDecode === 'default') return ReaderImageDecodeModifier.defaultDecode
    if (this.pagedDecode === 'original') return ReaderImageDecodeModifier.original
    const frame = this.frame
    const size = frame.asset.pixelSize
    const continuous = this.continuousDecodeWidth > 0
    const archiveFit = !continuous && frame.asset.kind === 'original' && frame.asset.preferSharedMemoryDecode &&
      this.allocatedWidth > 1 && this.allocatedHeight > 1
    if (size === null || !Number.isFinite(size.width) || !Number.isFinite(size.height) ||
      size.width <= 0 || size.height <= 0 || (!continuous &&
      ((!this.fitDecodeToContent && !archiveFit) || this.rotateClockwise ||
        frame.part.fragment !== 'whole' || frame.crop.applied()))) {
      return ReaderImageDecodeModifier.fit
    }
    // Single whole pages can start in a viewport-sized fallback before their
    // catalog geometry settles. Choose a decode level for the visible pixels,
    // using the actual asset size even on the first layout of an enhancement.
    const context = this.getUIContext()
    // A continuous row is full-width. Use the List's measured width on its
    // first decode so the Image's later area callback does not change the tier.
    const rowWidth = this.continuousDecodeWidth > 1 ? this.continuousDecodeWidth : this.paintWidth()
    const rowHeight = this.paintHeight()
    const region = frame.crop.region(frame.part)
    const decodeWidth = (this.rotateClockwise ? rowHeight : rowWidth) / region.width
    const decodeHeight = (this.rotateClockwise ? rowWidth : rowHeight) / region.height
    const fitScale = Math.min(context.vp2px(decodeWidth) / size.width, context.vp2px(decodeHeight) / size.height)
    if (!Number.isFinite(fitScale) || fitScale <= 0 || fitScale > (continuous ? 7 / 8 : 0.5)) {
      return ReaderImageDecodeModifier.fit
    }
    if (archiveFit) {
      // Use each cell's measured physical pixels for whole archive JPEGs.
      // Keep the native file Image and its cache. Zoom still uses the full file.
      return new ReaderImageDecodeModifier('fit', context.px2vp(Math.ceil(size.width * fitScale)),
        context.px2vp(Math.ceil(size.height * fitScale)))
    }
    // Shared PixelMaps can request the measured viewport density directly.
    // Using a half-size JPEG tier for a quarter-width viewport creates a much
    // larger texture at every page change. Zoom still requests the full file.
    let level = fitScale
    if (!continuous || !frame.asset.preferSharedMemoryDecode) {
      // Keep the native file Image's established decode tiers.
      level = fitScale > 0.5 ? Math.ceil(fitScale * 8) / 8 : 0.5
      while (level / 2 >= fitScale) level /= 2
    }
    return new ReaderImageDecodeModifier('fit', context.px2vp(size.width * level), context.px2vp(size.height * level),
      continuous ? level : 1)
  }

  @Computed
  private get sharedDecodeRequest(): ReaderSharedImageRequest | undefined {
    const asset = this.frame.asset
    const size = asset.pixelSize
    if (this.continuousDecodeWidth <= 0 || asset.kind !== 'original' || !asset.preferSharedMemoryDecode ||
      size === null || size.width <= 0 || size.height <= 0 || !asset.uri.startsWith('file://') ||
      !this.originalMountReady()) return undefined
    const scale = this.decodeModifier.continuousPreviewScale
    return new ReaderSharedImageRequest(this.drawableIdentity(), asset.uri.substring(7),
      Math.max(1, Math.ceil(size.width * scale)), Math.max(1, Math.ceil(size.height * scale)),
      size.width, size.height)
  }

  @Monitor('frame', 'pagedDecode', 'continuousDecodeWidth', 'allocatedWidth', 'allocatedHeight',
    'viewportWidth', 'viewportHeight', 'rotateClockwise')
  onSharedDecodeInputsChanged(): void { this.updateSharedDecode() }

  private updateSharedDecode(): void {
    const request = this.sharedDecodeRequest
    const key = request?.key() ?? ''
    if (!this.entryMounted || this.sharedRequestKey === key) return
    this.sharedRequestKey = key
    const generation = ++this.sharedRequestGeneration
    if (request === undefined) return
    const current = (): boolean => this.entryMounted && this.sharedRequestGeneration === generation &&
      this.sharedDecodeRequest?.key() === key
    void decodeReaderSharedImage(request, current).then((pixels: image.PixelMap | undefined): void => {
      if (!current()) {
        void releaseReaderSharedPixels(pixels)
        return
      }
      if (pixels === undefined) {
        this.sharedFallbackKey = key
        return
      }
      this.sharedFallbackKey = ''
      // Leave the preceding pixels behind the native source change until its
      // drawable is ready, including fit-to-zoom and fit-width changes.
      if (this.retiredSharedPixels === undefined) {
        this.retiredSharedPixels = this.sharedPixels
      } else {
        void releaseReaderSharedPixels(this.sharedPixels)
      }
      this.sharedPixels = pixels
      this.sharedPixelsIdentity = request.identity
    })
  }

  private originalImageSource(): string | image.PixelMap {
    const request = this.sharedDecodeRequest
    if (request === undefined || this.sharedFallbackKey === request.key()) return this.frame.asset.uri
    if (this.sharedPixels !== undefined && this.sharedPixelsIdentity === request.identity) return this.sharedPixels
    return ''
  }

  private originalImageCompleted(width: number, height: number): void {
    const source = this.originalImageSource()
    if (source === '') return
    const request = this.sharedDecodeRequest
    if (typeof source !== 'string' && request !== undefined) {
      this.completed(request.sourceWidth, request.sourceHeight)
    } else {
      this.completed(width, height)
    }
    void releaseReaderSharedPixels(this.retiredSharedPixels)
    this.retiredSharedPixels = undefined
    if (typeof source === 'string') {
      void releaseReaderSharedPixels(this.sharedPixels)
      this.sharedPixels = undefined
      this.sharedPixelsIdentity = ''
    }
  }

  private originalImageFailed(): void {
    const source = this.originalImageSource()
    if (source === '') return
    const request = this.sharedDecodeRequest
    if (typeof source !== 'string' && request !== undefined) {
      this.sharedFallbackKey = request.key()
    } else {
      this.failed()
    }
  }

  @Computed
  private get paperTextureSize(): ReaderPaperTextureSize {
    const renderWidth = this.renderWidth()
    const renderHeight = this.renderHeight()
    if (this.frame.part.fragment !== 'whole' || this.frame.crop.applied()) {
      return { width: renderWidth, height: renderHeight }
    }
    // Contain can leave letterbox space even in an otherwise decoded slot.
    const width = this.frame.asset.pixelSize?.width ?? this.frame.asset.page?.width ?? 0
    const height = this.frame.asset.pixelSize?.height ?? this.frame.asset.page?.height ?? 0
    const scale = width > 0 && height > 0 ? Math.min(renderWidth / width, renderHeight / height) : 0
    return { width: width * scale, height: height * scale }
  }

  @Computed
  private get paperReady(): boolean {
    return this.imageEffects.paperTexture !== undefined && this.imageEffects.paperTextureOpacity > 0 &&
      this.frame.asset.kind === 'original' && this.frame.asset.phase === 'displayed' &&
      (this.decodedDrawableIdentity === this.drawableIdentity() ||
        this.pagedPaperIdentity === this.drawableIdentity()) &&
      (!(this.quarantineOriginal || this.guardUndecodedOriginal) ||
        this.stableDrawableIdentity === this.originalGeometryIdentity()) &&
      this.paperTextureSize.width > 0 && this.paperTextureSize.height > 0
  }

  @Computed
  private get resolvedInvertedPaperChannels(): number[] | undefined {
    if (!this.imageEffects.inverted || !this.paperReady || !usesFullscreenPaperTexture(this.imageEffects)) {
      return undefined
    }
    let rgb = this.imageEffects.paperToneChannels
    if (rgb === undefined) {
      // Only manually paired colors need parsing. Keep outer inversion if
      // the host resource is unavailable or its color cannot be resolved.
      const tone = this.imageEffects.paperToneColor
      if (tone === undefined) return undefined
      try {
        const color = ColorMetrics.resourceColor(tone)
        rgb = [color.red, color.green, color.blue]
      } catch (_) {
        return undefined
      }
    }
    for (let i = 0; i < 3; i++) {
      if (!Number.isInteger(rgb[i]) || rgb[i] < 0 || rgb[i] > 255) return undefined
    }
    return rgb
  }

  @Computed
  private get invertsBeforePaperTone(): boolean {
    return this.resolvedInvertedPaperChannels !== undefined
  }

  @Computed
  private get drawablePaperFilter(): ColorFilter | undefined {
    if (!this.paperReady) return undefined
    const rgb = this.resolvedInvertedPaperChannels
    if (rgb === undefined) return this.imageEffects.paperColorFilter
    // Inverting a warm, filtered white would leave blue ink. Fold inversion
    // into both native images as k * (1 - x), then grayscale as on the canvas.
    const r = rgb[0] / 255
    const g = rgb[1] / 255
    const b = rgb[2] / 255
    return new ColorFilter([
      -r, 0, 0, 0, r,
      0, -g, 0, 0, g,
      0, 0, -b, 0, b,
      0, 0, 0, 1, 0,
    ])
  }

  @Computed
  private get drawableModifier(): ReaderImageDecodeModifier {
    return this.decodeModifier.withColorFilter(this.drawablePaperFilter)
  }

  build() {
    // Native Image is draggable by default. Disable only its drag preview when
    // holds are off. Blocking the Stack also blocks the ancestor tap and zoom.
    // Apply grayscale and inversion to the existing measured content. An
    // outer blend group still isolates tint/dim from loading, chrome and siblings.
    Stack() {
      Stack() {
        if (this.frame.asset.uri.length > 0 && this.frame.asset.kind === 'thumbnail' &&
          this.frame.asset.page?.thumbnail.kind === 'sprite') {
          Stack({ alignContent: Alignment.TopStart }) {
            Image(this.frame.asset.uri)
              .draggable(!this.ignoreHeldTap)
              // Parsed extents describe the occupied cells, not necessarily the entire canvas.
              // Keep one pixel scale on both axes, including any decoded sheet padding.
              .width((this.sheetWidth || this.frame.asset.page.thumbnail.spriteWidth) * this.spriteScale())
              .height((this.sheetHeight || this.frame.asset.page.thumbnail.spriteHeight) * this.spriteScale())
              .objectFit(ImageFit.Fill)
              .position({
                x: -this.frame.asset.page.thumbnail.offsetX * this.spriteScale(),
                y: -this.frame.asset.page.thumbnail.offsetY * this.spriteScale(),
              })
              .onComplete((event): void => {
                if (event?.loadingStatus === 1) this.completed(event.width, event.height)
              })
              .onError((): void => { this.failed() })
          }
          .width(this.frame.asset.page.thumbnail.width * this.spriteScale())
          .height(this.frame.asset.page.thumbnail.height * this.spriteScale())
          .clip(true)
          .rotate({ angle: this.rotateClockwise ? 90 : 0 })
        } else if (this.originalMountReady() && this.frame.asset.uri.length > 0 &&
          this.frame.asset.kind === 'original') {
          // Full-page and cropped geometry share one native Image owner.
          ReaderOriginalBounds({ ratio: this.nativeRatio, column: this.column }) {
            Stack({ alignContent: Alignment.TopStart }) {
              Image(this.originalImageSource())
                .draggable(!this.ignoreHeldTap)
                .opacity(((this.quarantineOriginal || this.guardUndecodedOriginal) &&
                  this.stableDrawableIdentity !== this.originalGeometryIdentity()) ||
                  (this.hdrVisible && this.hdrOpaquePageKey === this.hdrContentKey()) ? 0 : 1)
                .width(this.bitmapWidth)
                .height(this.bitmapHeight)
                .id(this.entryLeafId())
                .interpolation(this.imageInterpolation)
                .attributeModifier(this.drawableModifier)
                .onSizeChange((_old: SizeOptions, _size: SizeOptions): void => this.markEntryLeafLaidOut())
                .onAreaChange(this.entryTransition?.pending() === true
                  ? (): void => this.publishEntryTarget() : undefined)
                .objectFit(this.frame.part.fragment !== 'whole' || this.frame.crop.applied() ? ImageFit.Fill : ImageFit.Contain)
                .position(this.bitmapPosition)
                .onComplete((event): void => {
                  if (event?.loadingStatus === 1) this.originalImageCompleted(event.width, event.height)
                })
                .onError((): void => { this.originalImageFailed() })
              if (this.hdrVisible && this.frame.asset.phase === 'displayed' &&
                (!(this.quarantineOriginal || this.guardUndecodedOriginal) ||
                  this.stableDrawableIdentity === this.originalGeometryIdentity())) {
                ReaderHdrImage({
                  uri: this.frame.asset.uri, identity: this.drawableIdentity(), logicalPageKey: this.hdrContentKey(),
                  preserveSourceResolution: this.pagedDecode === 'original' || this.hdrPreserveSourceResolution,
                  continuousPreviewScale: this.decodeModifier.continuousPreviewScale,
                  imageFit: this.frame.part.fragment !== 'whole' || this.frame.crop.applied() ? ImageFit.Fill : ImageFit.Contain,
                  imageInterpolation: this.imageInterpolation,
                  paperColorFilter: this.drawablePaperFilter,
                  onReady: (identity: string): void => {
                    if (identity === this.hdrContentKey()) this.hdrReadyPageKey = identity
                  },
                  onOpaque: (identity: string): void => {
                    if (identity === this.hdrContentKey()) this.hdrOpaquePageKey = identity
                  },
                  onClear: (identity: string): void => {
                    if (this.hdrReadyPageKey === identity) this.hdrReadyPageKey = ''
                    if (this.hdrOpaquePageKey === identity) this.hdrOpaquePageKey = ''
                  },
                })
                  .width(this.bitmapWidth)
                  .height(this.bitmapHeight)
                  .position(this.bitmapPosition)
                  .hitTestBehavior(HitTestMode.None)
              }
              // Only legacy hosts need fibers that move and rotate with the page.
              if (this.paperReady && !usesFullscreenPaperTexture(this.imageEffects) &&
                this.imageEffects.paperTexture !== undefined) {
                Column() {}
                  .width(this.fillsOriginalBounds ? '100%' : this.paperTextureSize.width)
                  .height(this.fillsOriginalBounds ? '100%' : this.paperTextureSize.height)
                  .position({
                    x: this.fillsOriginalBounds ? 0 : (this.renderWidth() - this.paperTextureSize.width) / 2,
                    y: this.fillsOriginalBounds ? 0 : (this.renderHeight() - this.paperTextureSize.height) / 2,
                  })
                  .backgroundImage(this.imageEffects.paperTexture, ImageRepeat.XY)
                  .backgroundImageSize({ width: READER_PAPER_TEXTURE_TILE_SIZE, height: READER_PAPER_TEXTURE_TILE_SIZE })
                  .opacity(this.imageEffects.paperTextureOpacity)
                  .hitTestBehavior(HitTestMode.None)
              }
            }
            .width(this.fillsOriginalBounds ? '100%' : this.renderWidth())
            .height(this.fillsOriginalBounds ? '100%' : this.renderHeight())
            .aspectRatio(this.nativeRatio)
            .clip(!this.fittedCell || this.frame.crop.applied())
            .rotate({ angle: this.rotateClockwise ? 90 : 0 })
          }
        } else if (this.frame.asset.uri.length > 0 &&
          (this.frame.asset.kind !== 'original' || this.originalMountReady())) {
          Image(this.frame.asset.uri)
            .draggable(!this.ignoreHeldTap)
            .opacity((this.quarantineOriginal || this.guardUndecodedOriginal) &&
              this.frame.asset.kind === 'original' &&
              this.stableDrawableIdentity !== this.originalGeometryIdentity() ? 0 : 1)
            .width(this.renderWidth()).height(this.renderHeight())
            .interpolation(this.frame.asset.kind === 'original' ? this.imageInterpolation : ImageInterpolation.Low)
            .objectFit(this.thumbnailCover && this.frame.asset.kind === 'thumbnail' ? ImageFit.Cover : ImageFit.Contain)
            .rotate({ angle: this.rotateClockwise ? 90 : 0 })
            .id(this.entryLeafId())
            .onSizeChange((_old: SizeOptions, _size: SizeOptions): void => this.markEntryLeafLaidOut())
            .onAreaChange(this.entryTransition?.pending() === true
              ? (): void => this.publishEntryTarget() : undefined)
            .onComplete((event): void => {
              if (event?.loadingStatus === 1) this.completed(event.width, event.height)
            })
            .onError((): void => { this.failed() })
        }
      }
      .width('100%').height('100%')
      .id(this.entryContentId())
      .scale({ x: this.pressScale, y: this.pressScale, centerX: this.pressAnchorX, centerY: this.pressAnchorY })
      .onTouch((event: TouchEvent): void => { this.onImagePressTouch(event) })
      .clip(this.thumbnailCover && this.frame.asset.kind === 'thumbnail')
      .opacity(this.entryTransition?.opacity(this.frame.part) ?? 1)
      .onVisibleAreaChange([0, 1], (_expanding: boolean, ratio: number): void => {
        this.fullyVisible = ratio >= 1
        this.originalVisible = ratio > 0
        this.updateHdrVisibility()
        this.reportVisible()
      })
      .onSizeChange((_old: SizeOptions, size: SizeOptions): void => this.imageAreaChanged(size))
      .onAreaChange(this.entryTransition?.pending() === true
        ? (): void => this.publishEntryTarget() : undefined)
      .grayscale(this.imageEffects.grayscale ? 1 : 0)
      .invert(this.imageEffects.inverted && !this.invertsBeforePaperTone ? 1 : 0)
      ReaderImageEffectOverlays({ effects: this.imageEffects })
    }.width('100%').height('100%')
      .blendMode(BlendMode.SRC_OVER, this.imageEffects.tint ? BlendApplyType.OFFSCREEN : BlendApplyType.FAST)
  }
}
