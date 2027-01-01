import { ReaderEmptyPaper, ReaderPaperLayer, ReaderPaperStrip } from './ReaderPaperSheet'
import { ReaderImageEffects, usesFullscreenPaperTexture } from './ReaderImageEffects'
import { FrameCallback, LengthMetrics } from '@kit.ArkUI'
import { displaySync } from '@kit.ArkGraphics2D'
import { ReaderPagedSnapshot, ReaderPagedFrame, ReaderImageMenuTarget, ReaderFragment, ReaderAssetNotice, ReaderInputPort, ReaderMoveIntent, readerPolicyRotatesPage, readerPagedFrameAspectRatio } from '@reader-kit/core'
import { ReaderContinuousZoomImage } from './ReaderContinuousZoomImage'
import { ReaderFailurePanel } from './ReaderFailurePanel'
import { ReaderAssetNoticePanel } from './ReaderAssetNoticePanel'
import { ReaderEntryTransition } from './ReaderEntryTransition'
import { ReaderContinuousEntryPosition } from './ReaderContinuousEntryPosition'
import { ReaderTapAction } from './ReaderTapAction'
import { ReaderImagePressFeedback, ReaderTapSequence } from './ReaderTapSequence'
import { ReaderTapArbiter, ReaderTapPoint } from './ReaderTapArbiter'
import { ReaderBoundaryDirection, ReaderBoundarySwipe } from './ReaderBoundarySwipe'
import { normalizedReaderPageGap } from './ReaderPageGap'
import { ReaderLoadingStage } from './ReaderLoadingStage'
import { ReaderImagePlaceholder, ReaderImagePresentation } from './ReaderImagePlaceholder'
import { ReaderZoomResetCommand } from './ReaderZoomResetCommand'
import { readerElementKey } from './ReaderElementKey'
import { ReaderContinuousCellSnapshot, ReaderContinuousCellSnapshots } from './ReaderContinuousCellSnapshot'

export const READER_CONTINUOUS_DEFAULT_TURN_DISTANCE: number = 0.75

type ReaderContinuousBoundaryHandler = (direction: ReaderBoundaryDirection, topology: number,
  navigation: number, edgeKey: string, stillAtEdge: () => boolean) => void

type ReaderContinuousRowKind = 'body' | 'previous' | 'next'

@ObservedV2
class ReaderContinuousRowPresentation {
  readonly key: string
  @Trace paper: ReaderPaperStrip | undefined = undefined
  @Trace kind: ReaderContinuousRowKind = 'body'
  @Trace continuationFailed: boolean = false
  @Trace cell: ReaderContinuousCellSnapshot
  @Trace width: number = 1
  @Trace height: number = 1
  @Trace rotated: boolean = false

  constructor(key: string, cell: ReaderContinuousCellSnapshot) {
    this.key = key
    this.cell = cell
  }
}

class ReaderContinuousIndexSource implements IDataSource {
  private keys: string[]
  private listeners: DataChangeListener[] = []
  constructor(keys: string[]) { this.keys = keys.slice() }
  totalCount(): number { return this.keys.length }
  getData(index: number): string { return this.keys[index] }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((value: DataChangeListener): boolean => value !== listener)
  }
  update(keys: string[]): void {
    // Chapter extension changes only the ends. Never reload/remount the List;
    // ArkUI preserves its visible key/offset with add/delete notifications.
    if (keys.length === this.keys.length &&
      keys.every((key: string, index: number): boolean => key === this.keys[index])) return
    const wanted = new Set<string>(keys)
    for (let index = this.keys.length - 1; index >= 0; index--) {
      if (wanted.has(this.keys[index])) continue
      this.keys.splice(index, 1)
      this.listeners.forEach((listener: DataChangeListener): void => listener.onDataDelete(index))
    }
    for (let index = 0; index < keys.length; index++) {
      if (this.keys[index] === keys[index]) continue
      this.keys.splice(index, 0, keys[index])
      this.listeners.forEach((listener: DataChangeListener): void => listener.onDataAdd(index))
    }
  }
}

class ReaderContinuousAfterLayout extends FrameCallback {
  private action: () => void
  constructor(action: () => void) { super(); this.action = action }
  onIdle(_remaining: number): void { this.action() }
}

/** Continuous layout only. Host navigation, commands and resource ownership stay outside. */
@ComponentV2
export struct ReaderContinuousSurface {
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Param pageGap: number = 0
  @Param webtoonWidthRatio: number = 1
  @Param webtoonTurnDistanceRatio: number = READER_CONTINUOUS_DEFAULT_TURN_DISTANCE
  @Param pageTurnAnimation: boolean = false
  @Param input: ReaderInputPort | null = null
  @Param entryTransition: ReaderEntryTransition | null = null
  @Require @Param snapshot: ReaderPagedSnapshot
  @Require @Param active: boolean
  @Param autoScrollSpeed: number = 0
  @Param autoScrollPaused: boolean = false
  @Event onAutoScrollStop: () => void = () => {}
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Event onInputLockChange: (locked: boolean, topology: number) => void = () => {}
  @Event onZoomedChange: (zoomed: boolean, topology: number, navigation: number) => void = () => {}
  @Event onTap: (xFraction: number, yFraction: number) => ReaderTapAction = () => 'none'
  @Param onImageLongPress: ((x: number, y: number, target: ReaderImageMenuTarget, scale?: number) => boolean) | undefined = undefined
  @Event onRange: (start: number, end: number, topology: number, navigation: number, position?: number) => void = () => {}
  @Event onDecodedOriginal: (slot: number, request: number) => void = () => {}
  @Event onPresented: (slot: number, request: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onVisible: (topology: number, navigation: number, key: string, slot: number, request: number, x: number, y: number) => void = () => {}
  @Event onFailed: (topology: number, key: string, slot: number, request: number, fragment: ReaderFragment) => void = () => {}
  @Event onRetry: (topology: number, key: string, slot: number, request: number) => void = () => {}
  @Event onNoticeAction: (topology: number, navigation: number, key: string, slot: number,
    request: number, noticeId: string) => Promise<boolean> =
    async (_topology: number, _navigation: number, _key: string, _slot: number,
      _request: number, _noticeId: string): Promise<boolean> => false
  @Event onBoundary: ReaderContinuousBoundaryHandler = () => {}
  @Event onContinuationRetry: (key: string, topology: number, navigation: number) => void = () => {}

  @Local private measuredViewportWidth: number = 0
  @Local private measuredViewportHeight: number = 0

  build() {
    Stack() {
      if (this.snapshot.displayKeys.length === 0 || this.measuredViewportWidth <= 1 || this.measuredViewportHeight <= 1) {
        ReaderEmptyPaper({ effects: this.imageEffects })
      }
      if (this.snapshot.displayKeys.length > 0) {
        if (this.measuredViewportWidth > 1 && this.measuredViewportHeight > 1) {
          ForEach([this.snapshot.topologyRevision], (revision: number) => {
            ReaderContinuousList({
              imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects, loadingInk: this.loadingInk,
              imagePressFeedback: this.imagePressFeedback,
              ignoreHeldTap: this.ignoreHeldTap,
              doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
              pageGap: this.pageGap, pageTurnAnimation: this.pageTurnAnimation, input: this.input,
              webtoonWidthRatio: this.webtoonWidthRatio, webtoonTurnDistanceRatio: this.webtoonTurnDistanceRatio,
              snapshot: this.snapshot,
              autoScrollSpeed: this.autoScrollSpeed, onAutoScrollStop: this.onAutoScrollStop,
              autoScrollPaused: this.autoScrollPaused,
              active: this.active && this.snapshot.phase === 'ready' &&
                revision === this.snapshot.topologyRevision,
              createdRevision: revision, initialViewportWidth: this.measuredViewportWidth,
              initialViewportHeight: this.measuredViewportHeight,
              zoomResetCommand: this.zoomResetCommand,
              entryTransition: this.entryTransition,
              onInputLockChange: this.onInputLockChange,
              onZoomedChange: this.onZoomedChange,
              onBoundary: this.onBoundary,
              onContinuationRetry: this.onContinuationRetry,
              onRange: this.onRange, onDecodedOriginal: this.onDecodedOriginal,
              onPresented: this.onPresented, onVisible: this.onVisible, onFailed: this.onFailed,
              onRetry: this.onRetry, onNoticeAction: this.onNoticeAction,
              onTap: this.onTap, onImageLongPress: this.onImageLongPress,
            })
          }, (revision: number): string => `${revision}`)
        }
      } else if (this.snapshot.phase === 'idle' || this.snapshot.phase === 'catalog') {
        ReaderLoadingStage({ label: $r('app.string.rkit_loading_resolving'), loadingInk: this.loadingInk })
      }
    }.width('100%').height('100%').clip(true)
      .onAreaChange((_old: Area, area: Area): void => {
        const width = Number(area.width)
        if (Number.isFinite(width) && width > 1) this.measuredViewportWidth = width
        this.measuredViewportHeight = Number(area.height)
      })
      .onClick((event: ClickEvent): void => {
        if (this.active && this.snapshot.displayKeys.length === 0 &&
          this.measuredViewportWidth > 0 && this.measuredViewportHeight > 0) {
          this.onTap(event.x / this.measuredViewportWidth, event.y / this.measuredViewportHeight)
        }
      })
  }
}

@ComponentV2
struct ReaderContinuousList {
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Param pageGap: number = 0
  @Param webtoonWidthRatio: number = 1
  @Param webtoonTurnDistanceRatio: number = READER_CONTINUOUS_DEFAULT_TURN_DISTANCE
  @Param pageTurnAnimation: boolean = false
  @Param input: ReaderInputPort | null = null
  @Param entryTransition: ReaderEntryTransition | null = null
  @Local private entryPosition: ReaderContinuousEntryPosition | null = null
  @Require @Param snapshot: ReaderPagedSnapshot
  @Require @Param active: boolean
  @Param autoScrollSpeed: number = 0
  @Param autoScrollPaused: boolean = false
  @Event onAutoScrollStop: () => void = () => {}
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Event onInputLockChange: (locked: boolean, topology: number) => void = () => {}
  @Event onZoomedChange: (zoomed: boolean, topology: number, navigation: number) => void = () => {}
  @Event onTap: (xFraction: number, yFraction: number) => ReaderTapAction = () => 'none'
  @Param onImageLongPress: ((x: number, y: number, target: ReaderImageMenuTarget, scale?: number) => boolean) | undefined = undefined
  @Require @Param initialViewportWidth: number
  @Require @Param initialViewportHeight: number
  @Require @Param createdRevision: number
  @Event onRange: (start: number, end: number, topology: number, navigation: number, position?: number) => void = () => {}
  @Event onDecodedOriginal: (slot: number, request: number) => void = () => {}
  @Event onPresented: (slot: number, request: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onVisible: (topology: number, navigation: number, key: string, slot: number, request: number, x: number, y: number) => void = () => {}
  @Event onFailed: (topology: number, key: string, slot: number, request: number, fragment: ReaderFragment) => void = () => {}
  @Event onRetry: (topology: number, key: string, slot: number, request: number) => void = () => {}
  @Event onNoticeAction: (topology: number, navigation: number, key: string, slot: number,
    request: number, noticeId: string) => Promise<boolean> =
    async (_topology: number, _navigation: number, _key: string, _slot: number,
      _request: number, _noticeId: string): Promise<boolean> => false
  @Event onBoundary: ReaderContinuousBoundaryHandler = () => {}
  @Event onContinuationRetry: (key: string, topology: number, navigation: number) => void = () => {}
  private inputConnection: number = 0
  private source: ReaderContinuousIndexSource = new ReaderContinuousIndexSource([])
  private cellSnapshots: ReaderContinuousCellSnapshots = new ReaderContinuousCellSnapshots()
  private displayedRows: Map<string, ReaderContinuousRowPresentation> = new Map()
  private initialNativeIndex: number = 0
  @Local private renderHorizontal: boolean = false
  @Local private renderRtl: boolean = false
  @Local private renderReady: boolean = false
  @Local private renderCacheDepth: number = 1
  private scroller: ListScroller = new ListScroller()
  private autoScrollFrames: displaySync.DisplaySync | null = null
  private autoFrameTime: number = 0

  @Monitor('autoScrollSpeed', 'autoScrollPaused', 'active')
  private syncAutoScroll(): void {
    if (!this.active || this.disposed || this.horizontal() || this.autoScrollPaused || this.autoScrollSpeed <= 0) {
      this.stopAutoScrollFrames()
      return
    }
    if (this.autoScrollFrames !== null) return
    const frames = displaySync.create()
    this.autoScrollFrames = frames
    frames.on('frame', (info: displaySync.IntervalInfo): void => {
      if (this.autoScrollFrames === frames) this.advanceAutoScroll(info.timestamp)
    })
    frames.start()
  }

  private stopAutoScrollFrames(): void {
    const frames = this.autoScrollFrames
    this.autoScrollFrames = null
    this.autoFrameTime = 0
    if (frames === null) return
    frames.stop()
    frames.off('frame')
  }

  private advanceAutoScroll(time: number): void {
    const seconds = this.autoFrameTime === 0 ? 0 : Math.min(0.05, (time - this.autoFrameTime) / 1e9)
    this.autoFrameTime = time
    const unit = this.snapshot.unit
    if (seconds <= 0 || unit === null || this.pendingPosition || !this.fullyVisible ||
      this.lockedKey.length > 0 || this.zoomedKey.length > 0 || !this.snapshot.frames[0]?.asset.hasDisplayedPixels()) return
    const lastInChapter = this.leadingCatalogRows + this.snapshot.continuousIndex +
      unit.pageCount - 1 - this.snapshot.displayIndex
    const distance = this.autoScrollSpeed * seconds
    if (lastInChapter >= this.first && lastInChapter <= this.last) {
      const lastRect = this.scroller.getItemRect(lastInChapter)
      const remaining = this.itemStart(lastRect) + this.itemExtent(lastRect) - this.viewportExtent()
      if (this.itemExtent(lastRect) > 0 && remaining <= 0.5) {
        this.onAutoScrollStop()
        return
      }
      if (remaining > 0) {
        this.scroller.scrollBy(0, Math.min(distance, remaining))
        return
      }
    }
    this.scroller.scrollBy(0, distance)
  }
  private nativeReady: Map<string, string> = new Map()
  @Local private viewWidth: number = 1
  @Local private appliedWebtoonWidthRatio: number = 1
  // Non-null only while a width change is preserving an already visible row.
  private widthAnchorInset: number | null = null
  @Local private entryAnchorKey: string = ''
  @Local private viewHeight: number = 1
  @Local private fullyVisible: boolean = false
  private lastNavigation: number = -1
  @Local private pendingPosition: boolean = true
  private positionTimer: number = 0
  private positionInFlight: boolean = false
  private positionEpoch: number = 0
  private positionTarget: number = -1
  private positionX: number = 0.5
  private positionY: number = 0
  private rowGeometry: Map<string, number> = new Map()
  private geometryRevision: number = 0
  private disposed: boolean = false
  private measureTimer: number = 0
  private first: number = 0
  private paperAnchorKey: string = ''
  private last: number = 0
  @Local private lockedKey: string = ''
  @Local private moving: boolean = false
  private lockedIdentity: string = ''
  private zoomedKey: string = ''
  private zoomedIdentity: string = ''
  private cropRegions: Map<string, string> = new Map()
  private cropModeEnabled: boolean = false
  private boundarySwipe: ReaderBoundarySwipe = new ReaderBoundarySwipe()
  private boundaryTopology: number = -1
  private boundaryNavigation: number = -1
  private boundaryIntent: number = 0
  private continuationAnchorKey: string = ''
  private continuationAnchorEdge: number = 0
  private continuationAnchorAtEnd: boolean = false
  // Native indices include the reserved head; the core uses real pages only.
  private leadingCatalogRows: number = 0

  private horizontal(): boolean { return this.snapshot.policy.continuousAxis === 'horizontal' }
  private rtl(): boolean { return this.horizontal() && this.snapshot.policy.direction === 'rtl' }
  private viewportExtent(): number { return this.horizontal() ? this.viewWidth : this.viewHeight }

  private requestedWebtoonWidth(): number {
    const value = this.webtoonWidthRatio
    return Number.isFinite(value) && value > 0 ? Math.min(1, value) : 1
  }

  private webtoonImageWidth(): number {
    if (this.appliedWebtoonWidthRatio === 1) return this.viewWidth
    const context = this.getUIContext()
    return context.px2vp(Math.max(1, Math.round(context.vp2px(this.viewWidth * this.appliedWebtoonWidthRatio))))
  }

  private viewportTurnDistance(): number {
    const ratio = this.webtoonTurnDistanceRatio
    return !this.horizontal() && Number.isFinite(ratio) && ratio > 0 ? Math.min(1, ratio) :
      READER_CONTINUOUS_DEFAULT_TURN_DISTANCE
  }

  @Monitor('webtoonWidthRatio')
  onWebtoonWidthChanged(): void {
    const width = this.requestedWebtoonWidth()
    if (this.appliedWebtoonWidthRatio === width) return
    if (!this.horizontal()) {
      this.captureWebtoonWidthAnchor()
      this.invalidatePosition()
    }
    this.appliedWebtoonWidthRatio = width
    if (!this.horizontal()) this.schedulePosition()
  }

  private captureWebtoonWidthAnchor(): void {
    if (this.widthAnchorInset !== null || this.pendingPosition || !this.fullyVisible) return
    const hit = this.scroller.getItemIndex(this.viewWidth / 2, 1)
    const first = Math.max(this.leadingCatalogRows, hit >= 0 ? hit : this.first)
    const index = first - this.leadingCatalogRows
    if (index >= this.snapshot.displayKeys.length) return
    const rect = this.scroller.getItemRect(first)
    const start = this.itemStart(rect), extent = this.itemExtent(rect)
    if (extent <= 0 || start >= this.viewHeight || start + extent <= 0) return
    const crop = this.snapshot.continuousCrop(index)
    const fraction = Math.max(0, Math.min(1, -start / extent))
    this.positionTarget = index
    const rotated = this.rotates(index)
    this.positionX = rotated ? crop.left + fraction * (1 - crop.left - crop.right) : 0.5
    this.positionY = rotated ? 0 : crop.top + fraction * (1 - crop.top - crop.bottom)
    this.paperAnchorKey = this.source.getData(first)
    this.widthAnchorInset = Math.max(0, start)
    this.continuationAnchorKey = ''
  }

  private scrollOffset(): number {
    const offset = this.scroller.currentOffset()
    return this.horizontal() ? offset.xOffset : offset.yOffset
  }

  private itemExtent(rect: RectResult): number { return this.horizontal() ? rect.width : rect.height }

  // Native List keeps indices and scroll offsets in reading order. Item
  // rectangles and hit tests still use the physical viewport coordinates.
  private itemStart(rect: RectResult): number {
    return this.horizontal() ? this.rtl() ? this.viewWidth - rect.x - rect.width : rect.x : rect.y
  }

  private handleBoundaryTouch(event: TouchEvent): void {
    if (!this.active || this.snapshot.phase !== 'ready' || event.touches.length > 1 ||
      event.changedTouches.length === 0) {
      this.boundarySwipe.cancel()
      return
    }
    const point = event.changedTouches[0]
    if (event.type === TouchType.Down) {
      this.boundaryIntent += 1
      if (this.continuationAnchorKey.length > 0) this.releasePosition()
      if (this.pendingPosition || this.positionInFlight || this.moving || this.lockedKey.length > 0) {
        this.boundarySwipe.cancel()
        return
      }
      let atStart = false
      let atEnd = false
      try {
        atStart = this.first === 0 && this.scrollOffset() <= 0.5
        atEnd = this.last + 1 >= this.source.totalCount() && this.scroller.isAtEnd()
      } catch (_) {
        this.boundarySwipe.cancel()
        return
      }
      this.boundaryTopology = this.snapshot.topologyRevision
      this.boundaryNavigation = this.snapshot.navigationRevision
      this.boundarySwipe.begin(point.windowX, point.windowY, atStart, atEnd)
      return
    }
    if (event.type === TouchType.Cancel) {
      this.boundarySwipe.cancel()
      return
    }
    if (event.type !== TouchType.Up) return
    const direction = this.boundarySwipe.finish(point.windowX, point.windowY,
      this.snapshot.policy.continuousAxis, this.snapshot.policy.direction)
    if (direction !== null && this.active && this.snapshot.phase === 'ready' &&
      this.createdRevision === this.snapshot.topologyRevision && this.boundaryTopology === this.snapshot.topologyRevision &&
      this.boundaryNavigation === this.snapshot.navigationRevision) {
      this.requestBoundary(direction)
    }
  }

  private requestBoundary(direction: ReaderBoundaryDirection): void {
    const reserved = direction === 'previous' ? this.snapshot.continuousPredecessorKey : this.snapshot.continuousContinuationKey
    if (reserved.length > 0) return
    const topology = this.createdRevision
    const navigation = this.snapshot.navigationRevision
    const intent = ++this.boundaryIntent
    const edge = this.snapshot.displayKeys[direction === 'next' ? this.snapshot.displayKeys.length - 1 : 0]
    if (edge === undefined) return
    try {
      if (direction === 'next' && !this.scroller.isAtEnd()) return
      const offset = this.scrollOffset()
      this.onBoundary(direction, topology, navigation, edge, (): boolean => {
        if (this.disposed || !this.active || this.boundaryIntent !== intent || this.pendingPosition ||
          this.lockedKey.length > 0 || topology !== this.snapshot.topologyRevision ||
          navigation !== this.snapshot.navigationRevision) return false
        try { return Math.abs(this.scrollOffset() - offset) <= 0.5 }
        catch (_) { return false }
      })
    } catch (_) { /* The native list has not laid out an edge yet. */ }
  }

  aboutToAppear(): void {
    // First native layout needs the measured cross-axis size and initialIndex.
    this.viewWidth = this.initialViewportWidth
    this.appliedWebtoonWidthRatio = this.requestedWebtoonWidth()
    this.viewHeight = this.initialViewportHeight

    this.inputConnection = this.input?.connect((intent: ReaderMoveIntent): boolean => this.moveViewport(intent)) ?? 0
    this.source = new ReaderContinuousIndexSource(this.nativeKeys())
    this.leadingCatalogRows = this.snapshot.continuousPredecessorKey.length > 0 ? 1 : 0
    this.lastNavigation = this.snapshot.navigationRevision
    this.rememberFirst(this.snapshot.continuousIndex + this.leadingCatalogRows)
    this.last = this.first
    this.initialNativeIndex = this.first
    this.updateListOptions()
    this.entryAnchorKey = this.entryTransition === null && this.snapshot.kind === 'original'
      ? this.snapshot.displayKeys[this.snapshot.continuousIndex] ?? '' : ''
    this.reportExternalLock()
    this.syncAutoScroll()
  }

  aboutToDisappear(): void {
    this.disposed = true
    this.stopAutoScrollFrames()
    this.displayedRows.clear()
    this.input?.disconnect(this.inputConnection)
    this.positionTarget = -1
    this.entryTransition?.cancel()
    this.entryPosition = null
    this.positionEpoch += 1
    if (this.positionTimer !== 0) clearTimeout(this.positionTimer)
    if (this.measureTimer !== 0) clearTimeout(this.measureTimer)
  }

  @Monitor('lockedKey', 'pendingPosition', 'moving', 'active')
  reportExternalLock(): void {
    this.onInputLockChange(!this.active || this.pendingPosition || this.moving || this.lockedKey.length > 0,
      this.createdRevision)
  }

  @Monitor('snapshot', 'active')
  onSnapshotChanged(): void {
    const positionedKey = this.positionTarget >= 0
      ? this.source.getData(this.positionTarget + this.leadingCatalogRows) ?? '' : ''
    this.leadingCatalogRows = this.snapshot.continuousPredecessorKey.length > 0 ? 1 : 0
    this.updateListOptions()
    this.source.update(this.nativeKeys())
    this.updateRowPresentations()
    if (positionedKey.length > 0) this.positionTarget = this.snapshot.displayKeys.indexOf(positionedKey)
    if (this.continuationAnchorKey.length > 0 && this.lastNavigation === this.snapshot.navigationRevision) {
      const continued = this.snapshot.displayKeys.indexOf(this.continuationAnchorKey)
      if (continued >= 0 && positionedKey !== this.continuationAnchorKey) {
        // The fling has already landed here. Keep that physical row anchored
        // while the catalog and late image dimensions replace estimates.
        this.positionTarget = continued
        this.positionX = 0.5
        this.positionY = 0
        this.invalidatePosition()
      } else if (continued < 0 && this.continuationAnchorKey !== this.snapshot.continuousContinuationKey &&
        this.continuationAnchorKey !== this.snapshot.continuousPredecessorKey) {
        this.continuationAnchorKey = ''
      }
    }
    const entryFrame = this.snapshot.frames.find((frame: ReaderPagedFrame): boolean =>
      this.entryTransition?.matches(frame.part) === true)
    if (entryFrame?.asset.phase === 'failed') this.entryTransition?.cancel()
    if (this.entryPosition !== null && entryFrame !== undefined &&
      (this.entryPosition.width !== this.imageWidth(this.snapshot.continuousIndex) ||
        this.entryPosition.height !== this.imageHeight(this.snapshot.continuousIndex))) this.invalidatePosition()
    if (this.positionTarget >= 0) {
      const targetFrame = this.snapshot.forItem(this.snapshot.displayKeys[this.positionTarget]).frames[0]
      if (targetFrame?.asset.phase === 'failed' || targetFrame?.asset.phase === 'suppressed') this.releasePosition()
    }
    const cropModeChanged = this.cropModeEnabled !== this.snapshot.cropEnabled
    this.cropModeEnabled = this.snapshot.cropEnabled
    if (this.snapshot.cropEnabled || this.cropRegions.size > 0) {
      let cropChanged = false
      const regions = new Map<string, string>()
      this.snapshot.forEachContinuousCrop((crop, index: number): void => {
        const key = this.snapshot.displayKeys[index]
        if (key === undefined) return
        const value = `${crop.left}:${crop.top}:${crop.right}:${crop.bottom}`
        if (this.cropRegions.get(key) !== value) cropChanged = true
        regions.set(key, value)
      })
      if (cropChanged || Array.from(this.cropRegions.keys()).some((key: string): boolean => !regions.has(key))) {
        // An arriving neighbor's crop changes its own row. Only an explicit
        // anchor in flight needs to reposition; normal scrolling owns itself.
        if (cropModeChanged || this.positionTarget >= 0 || this.pendingPosition) this.invalidatePosition()
      }
      this.cropRegions = regions
    }
    // A host sheet/background suspends input, not the current explicit page.
    // User movement, a new navigation, failure or disposal still retires it.
    if (!this.active) {
      this.moving = false
      this.boundaryIntent += 1
    }
    if (this.lockedKey.length > 0) {
      const frame = this.snapshot.forItem(this.lockedKey).frames[0]
      if (frame === undefined || !frame.asset.hasDisplayedPixels() ||
        this.lockedIdentity !== this.imageIdentity(this.lockedKey, frame)) {
        this.lockedKey = ''
        this.lockedIdentity = ''
      }
    }
    if (this.zoomedKey.length > 0) {
      const frame = this.snapshot.forItem(this.zoomedKey).frames[0]
      if (frame === undefined || !frame.asset.hasDisplayedPixels() ||
        this.zoomedIdentity !== this.imageIdentity(this.zoomedKey, frame)) {
        this.zoomedKey = ''
        this.zoomedIdentity = ''
        this.onZoomedChange(false, this.createdRevision, this.snapshot.navigationRevision)
      }
    }
    if (this.lastNavigation !== this.snapshot.navigationRevision) {
      this.lastNavigation = this.snapshot.navigationRevision
      this.entryAnchorKey = ''
      this.continuationAnchorKey = ''
      this.widthAnchorInset = null
      this.positionTarget = -1
      this.rowGeometry.clear()
      this.boundarySwipe.cancel()
      this.invalidatePosition()
    }
    this.refreshEntryAnchorGeometry()
    if (this.pendingPosition) this.schedulePosition()
    else { this.refreshEntryPosition(); this.scheduleMeasure() }
  }

  private refreshEntryPosition(): void {
    const entry = this.entryTransition
    if (entry === null || !entry.pending() || this.disposed || !this.active || this.pendingPosition ||
      this.positionInFlight || this.moving || this.lockedKey.length > 0 || this.snapshot.phase !== 'ready') return
    const frame = this.snapshot.forItem(this.snapshot.displayKeys[this.snapshot.continuousIndex]).frames[0]
    if (frame === undefined || !entry.matches(frame.part)) return
    if (frame.asset.phase === 'failed') { entry.cancel(); return }
    const width = this.imageWidth(this.snapshot.continuousIndex)
    const height = this.imageHeight(this.snapshot.continuousIndex)
    const previous = this.entryPosition
    if (previous !== null && previous.matches(this.snapshot) && previous.width === width && previous.height === height) return
    const epoch = this.positionEpoch
    const token: ReaderContinuousEntryPosition = new ReaderContinuousEntryPosition(epoch, this.snapshot, frame, width, height, entry, (): boolean =>
      this.entryPosition === token && !this.disposed && this.active && !this.pendingPosition &&
      !this.positionInFlight && !this.moving && this.lockedKey.length === 0 && this.positionEpoch === epoch && token.matches(this.snapshot) &&
      this.imageWidth(this.snapshot.continuousIndex) === width && this.imageHeight(this.snapshot.continuousIndex) === height)
    this.entryPosition = token
  }

  private imageTap(key: string, windowX: number, windowY: number): void {
    if (!this.active || this.disposed || !this.fullyVisible ||
      this.moving || (this.lockedKey.length > 0 && this.lockedKey !== key) || this.snapshot.phase !== 'ready' ||
      this.createdRevision !== this.snapshot.topologyRevision ||
      !Number.isFinite(windowX) || !Number.isFinite(windowY)) return
    const frame = this.snapshot.forItem(key).frames[0]
    if (frame === undefined && key !== this.snapshot.continuousContinuationKey &&
      key !== this.snapshot.continuousPredecessorKey) return
    const navigation = this.snapshot.navigationRevision
    try {
      const context = this.getUIContext()
      const rect = context.getComponentUtils().getRectangleById('rkit-continuous-list')
      const width = context.px2vp(rect.size.width), height = context.px2vp(rect.size.height)
      const x = windowX - context.px2vp(rect.windowOffset.x)
      const y = windowY - context.px2vp(rect.windowOffset.y)
      if (!Number.isFinite(width) || !Number.isFinite(height) || !Number.isFinite(x) || !Number.isFinite(y) ||
        width <= 0 || height <= 0 ||
        x < 0 || y < 0 || x > width || y > height) return
      const action = this.onTap(x / width, y / height)
      if (!this.active || this.disposed ||
        this.lockedKey.length > 0 || navigation !== this.snapshot.navigationRevision) return
      if (action === 'previous' || action === (this.rtl() ? 'right' : 'left')) this.moveViewport('previous')
      else if (action === 'next' || action === (this.rtl() ? 'left' : 'right')) this.moveViewport('next')
    } catch (_) { /* A missing current viewport is not permission to infer a tap position. */ }
  }

  /** Explicit taps and hardware keys share the viewport step. Existing hosts
   * and horizontal continuous navigation retain the established 25% overlap. */
  private moveViewport(intent: ReaderMoveIntent): boolean {
    if (!this.active || this.disposed || !this.fullyVisible ||
      this.moving || this.lockedKey.length > 0 || this.snapshot.phase !== 'ready' ||
      this.createdRevision !== this.snapshot.topologyRevision || this.viewportExtent() <= 1) return false
    // An explicit navigation supersedes a pending automatic entry position.
    if (this.pendingPosition || this.positionInFlight) this.releasePosition()
    if (this.entryTransition?.phase === 'layout') this.entryTransition.cancel()
    try {
      this.boundaryIntent += 1
      const offset = this.scrollOffset()
      const previous = intent === 'previous'
      this.releasePosition()
      if ((previous && this.first === 0 && offset <= 0.5) ||
        (!previous && this.last + 1 >= this.source.totalCount() && this.scroller.isAtEnd())) {
        this.requestBoundary(intent)
      } else {
        const delta = (previous ? -1 : 1) * this.viewportExtent() * this.viewportTurnDistance()
        if (this.pageTurnAnimation) {
          const target = Math.max(0, offset + delta)
          this.scroller.scrollTo({ xOffset: this.horizontal() ? target : 0,
            yOffset: this.horizontal() ? 0 : target, animation: true })
        } else {
          this.scroller.scrollBy(this.horizontal() ? delta : 0, this.horizontal() ? 0 : delta)
        }
      }
      return true
    } catch (_) { return false }
  }

  private imageAspectRatio(index: number): number {
    const page = this.snapshot.continuousPage(index)
    const frame = this.snapshot.window.find((item) => item.index === index)?.frames[0]
    const crop = this.snapshot.continuousCrop(index)
    if (this.snapshot.kind === 'original' && frame !== undefined && frame.asset.page !== null &&
      frame.part.fragment === 'whole' &&
      !frame.crop.applied() && !crop.applied() &&
      !readerPolicyRotatesPage(this.snapshot.policy, page ?? null)) {
      const ratio = readerPagedFrameAspectRatio(frame, this.snapshot.policy)
      // The continuous list needs space for each loading row; this estimate is
      // local to that placeholder and is never a source-image measurement.
      return ratio > 0 ? ratio : 0.75
    }
    const usePreview = this.snapshot.kind === 'original' && page?.hasWholePagePreviewGeometry() === true &&
      ((page?.width ?? 0) <= 0 || (page?.height ?? 0) <= 0) &&
      crop.left === 0 && crop.top === 0 && crop.right === 0 && crop.bottom === 0
    const width = this.snapshot.kind === 'thumbnail' ? page?.thumbnail.width ?? 0 :
      usePreview ? page?.previewWidth ?? 0 : page?.width ?? 0
    const height = this.snapshot.kind === 'thumbnail' ? page?.thumbnail.height ?? 0 :
      usePreview ? page?.previewHeight ?? 0 : page?.height ?? 0
    const heightRatio = this.snapshot.kind === 'original'
      ? (1 - crop.top - crop.bottom) / (1 - crop.left - crop.right) : 1
    const ratio = width > 0 && height > 0 ? width / height / heightRatio : 0.75
    if (!readerPolicyRotatesPage(this.snapshot.policy, page ?? null)) return ratio
    const originalRatio = page !== null && page.width > 0 && page.height > 0
      ? page.width / page.height / ((1 - crop.top - crop.bottom) / (1 - crop.left - crop.right)) : 0
    return originalRatio > 0 ? 1 / originalRatio : 0.75
  }

  private rotates(index: number): boolean {
    const page = this.snapshot.continuousPage(index)
    return readerPolicyRotatesPage(this.snapshot.policy, page ?? null)
  }

  private imageWidth(index: number): number { return this.horizontal() ? this.imageExtent(index) : this.webtoonImageWidth() }
  private imageHeight(index: number): number { return this.horizontal() ? this.viewHeight : this.imageExtent(index) }

  private imageExtent(index: number): number {
    const context = this.getUIContext()
    const ratio = this.imageAspectRatio(index)
    const extent = this.horizontal() ? this.viewHeight * ratio : this.webtoonImageWidth() / ratio
    // Use the same physical pixel size for the native List, image and position observer.
    return context.px2vp(Math.max(1, Math.round(context.vp2px(extent))))
  }

  private imageIdentity(key: string, frame: ReaderPagedFrame): string {
    const origin = frame.asset.zoomOriginRequestId ?? frame.asset.assetRequestId
    return `${this.snapshot.navigationRevision}:${frame.slotId}:${origin}:` +
      `${this.rotates(this.snapshot.displayKeys.indexOf(key))}`
  }

  private onImageLock(key: string, identity: string, locked: boolean): void {
    const frame = this.snapshot.forItem(key).frames[0]
    if (frame === undefined || identity !== this.imageIdentity(key, frame)) return
    if (locked) {
      if (frame.asset.phase !== 'displayed' || (this.lockedKey.length > 0 && this.lockedKey !== key)) return
      this.entryTransition?.cancel()
      this.releasePosition()
      this.lockedKey = key
      this.lockedIdentity = identity
    } else if (this.lockedKey === key && this.lockedIdentity === identity) {
      this.lockedKey = ''
      this.lockedIdentity = ''
      this.scheduleMeasure()
    }
  }

  private onImageZoomed(key: string, identity: string, zoomed: boolean): void {
    const frame = this.snapshot.forItem(key).frames[0]
    if (frame === undefined || identity !== this.imageIdentity(key, frame)) return
    if (zoomed) {
      if (frame.asset.phase !== 'displayed' || (this.zoomedKey.length > 0 && this.zoomedKey !== key)) return
      this.zoomedKey = key
      this.zoomedIdentity = identity
      this.onZoomedChange(true, this.createdRevision, this.snapshot.navigationRevision)
    } else if (this.zoomedKey === key && this.zoomedIdentity === identity) {
      this.zoomedKey = ''
      this.zoomedIdentity = ''
      this.onZoomedChange(false, this.createdRevision, this.snapshot.navigationRevision)
    }
  }

  private invalidatePosition(): void {
    if (this.entryTransition?.phase !== 'layout') this.entryTransition?.cancel()
    this.entryPosition = null
    if (this.positionTimer !== 0) clearTimeout(this.positionTimer)
    if (this.measureTimer !== 0) clearTimeout(this.measureTimer)
    this.positionTimer = 0
    this.measureTimer = 0
    this.positionInFlight = false
    this.positionEpoch += 1
    this.pendingPosition = true
  }

  private onRowGeometry(key: string, height: number): void {
    if (!Number.isFinite(height) || height <= 0) return
    const previous = this.rowGeometry.get(key)
    this.rowGeometry.set(key, height)
    if (key === this.entryAnchorKey) this.refreshEntryAnchorGeometry()
    if (previous === height || this.positionTarget < 0 || this.disposed || !this.active) return
    const index = this.snapshot.displayKeys.indexOf(key)
    if (index < 0 || index > this.positionTarget) return
    this.geometryRevision += 1
    if (this.pendingPosition || this.positionInFlight) return
    this.invalidatePosition()
    this.schedulePosition()
  }

  private refreshEntryAnchorGeometry(): void {
    const key = this.entryAnchorKey
    if (!key || this.disposed) return
    const index = this.snapshot.displayKeys.indexOf(key)
    const frame = this.snapshot.window.find((item) => item.key === key)?.frames[0]
    if (index < 0 || this.snapshot.kind !== 'original' ||
      frame?.asset.phase === 'failed' || frame?.asset.phase === 'suppressed') {
      this.entryAnchorKey = ''
      return
    }
    const page = frame?.asset.page
    if (frame === undefined || frame.cropPending || page === undefined || page === null ||
      !Number.isFinite(page.width) || !Number.isFinite(page.height) || page.width <= 0 || page.height <= 0) return
    const measured = this.rowGeometry.get(key)
    if (measured === undefined) return
    const context = this.getUIContext()
    // A guessed height may put a decoded neighbor on screen that the real anchor
    // will push away. Decode still runs in that row; pixels wait for actual layout.
    // Release on the first measured anchor only, including genuinely short pages.
    if (Math.round(context.vp2px(measured)) === Math.round(context.vp2px(this.imageExtent(index)))) {
      this.entryAnchorKey = ''
    }
  }

  private waitingForEntryAnchor(key: string): boolean {
    return this.entryAnchorKey !== '' && this.entryAnchorKey !== key
  }

  private releasePosition(): void {
    this.entryAnchorKey = ''
    this.continuationAnchorKey = ''
    this.widthAnchorInset = null
    this.positionTarget = -1
    this.positionEpoch += 1
    if (this.positionTimer !== 0) clearTimeout(this.positionTimer)
    this.positionTimer = 0
    this.positionInFlight = false
    this.pendingPosition = false
  }

  private schedulePosition(): void {
    if (this.positionTimer !== 0 || this.positionInFlight || this.disposed ||
      (!this.active && this.widthAnchorInset === null) || this.viewWidth <= 1 || this.viewHeight <= 1 || this.snapshot.phase !== 'ready') return
    const navigation = this.snapshot.navigationRevision
    const epoch = this.positionEpoch
    this.positionTimer = setTimeout((): void => {
      if (this.disposed || epoch !== this.positionEpoch || navigation !== this.snapshot.navigationRevision) return
      this.positionTimer = 0
      if (!this.active && this.widthAnchorInset === null) return
      if (this.positionTarget < 0) {
        this.positionTarget = this.snapshot.continuousIndex
        this.positionX = this.snapshot.anchor?.x ?? 0.5
        this.positionY = this.snapshot.anchor?.y ?? 0
      }
      const index = this.positionTarget
      const key = this.snapshot.displayKeys[index]
      const nativeIndex = index + this.leadingCatalogRows
      const crop = this.snapshot.continuousCrop(index)
      const sourceX = this.positionX
      const sourceY = this.positionY
      const rotated = this.rotates(index)
      const defaultStart = sourceX === 0.5 && sourceY === 0
      const sourceUsesX = this.horizontal() !== rotated
      const start = sourceUsesX ? crop.left : crop.top
      const end = sourceUsesX ? crop.right : crop.bottom
      const sourcePosition = sourceUsesX ? sourceX : sourceY
      const fraction = (sourcePosition - start) / (1 - start - end)
      const fromEnd = this.horizontal() && this.rtl() !== rotated
      const position = this.snapshot.kind === 'original' && !defaultStart
        ? Math.max(0, Math.min(1, fromEnd ? 1 - fraction : fraction)) : 0
      const geometryRevision = this.geometryRevision
      const viewport = this.viewportExtent()
      const extent = this.imageExtent(index)
      const anchorStart = this.widthAnchorInset ?? (this.continuationAnchorKey === this.snapshot.displayKeys[index]
        ? this.continuationAnchorEdge - (this.continuationAnchorAtEnd ? extent : 0) : 0)
      // A minimum inset would scroll past a short image.
      this.positionInFlight = true
      this.scroller.scrollToIndex(nativeIndex, false, ScrollAlign.START,
        { extraOffset: LengthMetrics.vp(extent * position - anchorStart) })
      // scrollToIndex schedules native layout; old getItemRect data is not the
      // requested position. Keep input/observations gated until a frame finishes.
      this.getUIContext().postFrameCallback(new ReaderContinuousAfterLayout((): void => {
        if (this.disposed || epoch !== this.positionEpoch || navigation !== this.snapshot.navigationRevision) return
        // A reserved predecessor can become several real rows without changing
        // the navigation revision or their extents. Reissue for the remapped key.
        if (index !== this.positionTarget || key !== this.snapshot.displayKeys[index] ||
          nativeIndex !== index + this.leadingCatalogRows || geometryRevision !== this.geometryRevision ||
          viewport !== this.viewportExtent() || extent !== this.imageExtent(index)) {
          this.invalidatePosition()
          this.schedulePosition()
          return
        }
        this.positionInFlight = false
        if (!this.active && this.widthAnchorInset === null) return
        this.widthAnchorInset = null
        this.pendingPosition = false
        this.refreshEntryPosition()
        this.scheduleMeasure()
      }))
    }, 0)
  }

  /** Match the established webtoon page-end rule from actual body rectangles.
   * A fully visible short last page can own progress while an earlier page still
   * peeks above it. No isAtEnd or total-scroll estimate grants an observation.
   */
  private measuredPosition(start: number, end: number): number {
    // Native row start, size and viewport can round independently in vp.
    // Allow one float32 relative step at the trailing edge, well below a
    // physical pixel. A genuinely clipped following page must still wait.
    const viewport = this.viewportExtent()
    const trailing = viewport + viewport * (2 ** -23)
    for (let index = end; index >= start; index--) {
      const rect = this.scroller.getItemRect(index + this.leadingCatalogRows)
      // This row's aspect-ratio Stack is the drawable body. Native layout
      // rounds its height to pixels; recomputing width / ratio can put a fully
      // visible last row fractionally beyond the viewport and strand progress.
      const start = this.itemStart(rect)
      const extent = this.itemExtent(rect)
      const end = start + extent
      if (extent > 0 && start < viewport && end > 0 && (end <= trailing || start < 0)) return index
    }
    return start
  }

  private scheduleMeasure(): void {
    if (this.measureTimer !== 0 || !this.active || this.pendingPosition || !this.fullyVisible ||
      this.lockedKey.length > 0 || this.lastNavigation !== this.snapshot.navigationRevision) return
    const navigation = this.snapshot.navigationRevision
    this.measureTimer = setTimeout((): void => {
      this.measureTimer = 0
      if (!this.active || this.pendingPosition || !this.fullyVisible || this.lockedKey.length > 0 || navigation !== this.snapshot.navigationRevision ||
        this.snapshot.phase !== 'ready') return
      const trailing = Math.max(1, this.viewportExtent() - 1)
      const leadingX = this.rtl() ? trailing : 1
      const trailingX = this.rtl() ? 1 : trailing
      const hit = this.horizontal() ? this.scroller.getItemIndex(leadingX, this.viewHeight / 2) :
        this.scroller.getItemIndex(this.viewWidth / 2, 1)
      if (hit >= 0) this.rememberFirst(hit)
      const endHit = this.horizontal() ? this.scroller.getItemIndex(trailingX, this.viewHeight / 2) :
        this.scroller.getItemIndex(this.viewWidth / 2, trailing)
      if (endHit >= 0) this.last = endHit
      if (!this.moving) {
        this.rememberContinuation(this.snapshot.continuousPredecessorKey, 0, true)
        this.rememberContinuation(this.snapshot.continuousContinuationKey,
          this.snapshot.displayKeys.length + this.leadingCatalogRows, false)
      }
      // Only catalog-confirmed rows can select a page or report an observation.
      const start = Math.max(0, this.first - this.leadingCatalogRows)
      const last = Math.min(this.last - this.leadingCatalogRows, this.snapshot.displayKeys.length - 1)
      if (start > last) return
      let first = this.measuredPosition(start, last)
      const target = this.positionTarget
      if (target >= start && target <= last) {
        const targetRect = this.scroller.getItemRect(target + this.leadingCatalogRows)
        const targetStart = this.itemStart(targetRect)
        const targetExtent = this.itemExtent(targetRect)
        if (targetExtent > 0 && targetStart < this.viewportExtent() && targetStart + targetExtent > 0) first = target
      }
      this.onRange(start, last, this.createdRevision, navigation, first)
      const key = this.snapshot.displayKeys[first]
      // Visibility reads one frame from the current window. A full render
      // projection copies policy, request arrays and frames on every scroll sample.
      const frame = this.snapshot.window.find((item) => item.key === key)?.frames[0]
      if (this.waitingForEntryAnchor(key) ||
        frame === undefined || frame.cropPending || frame.asset.kind !== 'original' || frame.asset.phase !== 'displayed' ||
        this.nativeReady.get(key) !== `${frame.slotId}:${frame.asset.assetRequestId}`) return
      const rect = this.scroller.getItemRect(first + this.leadingCatalogRows)
      const extent = this.imageExtent(first)
      const imageStart = this.itemStart(rect) + (this.itemExtent(rect) - extent) / 2
      if (this.itemExtent(rect) <= 0 || imageStart >= this.viewportExtent() || imageStart + extent <= 0) return
      const position = Math.max(0, Math.min(1, -imageStart / extent))
      const region = frame.crop.region(frame.part)
      const rotated = this.rotates(first)
      const sourceUsesX = this.horizontal() !== rotated
      const fromEnd = this.horizontal() && this.rtl() !== rotated
      const fraction = fromEnd ? 1 - position : position
      this.onVisible(this.createdRevision, navigation, key, frame.slotId, frame.asset.assetRequestId,
        region.sourceX(sourceUsesX ? fraction : 0.5), region.sourceY(sourceUsesX ? 0.5 : fraction))
    }, 0)
  }

  private rememberContinuation(key: string, index: number, atEnd: boolean): void {
    if (key.length === 0 || index < this.first || index > this.last || this.continuationAnchorKey === key) return
    const rect = this.scroller.getItemRect(index)
    const center = this.viewportExtent() / 2
    const start = this.itemStart(rect)
    const extent = this.itemExtent(rect)
    if (extent <= 0 || start > center || start + extent <= center) return
    // Hold the chapter seam as the waiting row becomes a real image.
    this.continuationAnchorKey = key
    this.continuationAnchorEdge = atEnd ? start + extent : start
    this.continuationAnchorAtEnd = atEnd
  }

  private updateListOptions(): void {
    this.renderHorizontal = this.horizontal()
    this.renderRtl = this.rtl()
    this.renderReady = this.snapshot.phase === 'ready'
    this.renderCacheDepth = this.snapshot.nativeCacheDepth
  }

  @Computed
  private get paperEnabled(): boolean { return usesFullscreenPaperTexture(this.imageEffects) }

  @Monitor('viewWidth', 'viewHeight', 'appliedWebtoonWidthRatio', 'entryTransition.phase', 'pageGap', 'imageEffects')
  updateRowPresentations(): void {
    this.displayedRows.forEach((row: ReaderContinuousRowPresentation): void => this.updateRow(row))
    if (this.paperEnabled) this.alignPaper()
  }

  private rememberFirst(index: number): void {
    this.first = index
    this.paperAnchorKey = this.source.getData(index) ?? ''
  }

  // List preserves the visible key across inserts/deletes, while the first
  // mounted strip can be an offscreen estimate. Keep the locked or visible
  // strip fixed and join outwards using only current, contiguous List rows.
  private alignPaper(): void {
    const strips: ReaderPaperStrip[] = []
    this.displayedRows.forEach((row: ReaderContinuousRowPresentation): void => {
      if (row.paper !== undefined && this.source.getData(row.paper.index) === row.key) strips.push(row.paper)
    })
    strips.sort((a: ReaderPaperStrip, b: ReaderPaperStrip): number => a.index - b.index)
    const anchor = this.raisedPaper() ?? this.displayedRows.get(this.paperAnchorKey)?.paper
    const pivot = anchor === undefined ? -1 : strips.indexOf(anchor)
    const start = pivot >= 0 ? pivot : Math.max(0, strips.findIndex((strip: ReaderPaperStrip): boolean =>
      strip.index >= this.first))
    for (let i = start - 1; i >= 0; i--) {
      if (strips[i].index + 1 === strips[i + 1].index) strips[i].join(strips[i + 1])
    }
    for (let i = start + 1; i < strips.length; i++) {
      if (strips[i].index === strips[i - 1].index + 1) strips[i].join(strips[i - 1])
    }
  }

  private raisedPaper(): ReaderPaperStrip | undefined {
    return this.lockedKey.length > 0 ? this.displayedRows.get(this.lockedKey)?.paper : undefined
  }

  private rowPresentation(key: string): ReaderContinuousRowPresentation {
    const existing = this.displayedRows.get(key)
    if (existing !== undefined) return existing
    const row = new ReaderContinuousRowPresentation(key,
      this.cellSnapshots.forItem(this.snapshot, key, this.entryTransition?.pending() !== true))
    this.attachRow(row)
    return row
  }

  private attachRow(row: ReaderContinuousRowPresentation): void {
    this.displayedRows.set(row.key, row)
    this.updateRow(row)
    if (row.paper === undefined) return
    const index = row.paper.index
    const previous = index > 0 ? this.displayedRows.get(this.source.getData(index - 1))?.paper : undefined
    const next = index + 1 < this.source.totalCount() ?
      this.displayedRows.get(this.source.getData(index + 1))?.paper : undefined
    const adjacent = previous ?? next
    if (adjacent !== undefined) row.paper.join(adjacent)
    if (previous !== undefined && next !== undefined) this.alignPaper()
  }

  private detachRow(row: ReaderContinuousRowPresentation): void {
    if (this.displayedRows.get(row.key) === row) this.displayedRows.delete(row.key)
  }

  private updateRow(row: ReaderContinuousRowPresentation): void {
    // The List observes only the inputs of each mounted row. Selection or decode
    // changes elsewhere still reach commands and leases through the full snapshot.
    const key = row.key
    const snapshot = this.snapshot
    const previous = snapshot.continuousPredecessorKey === key
    const next = snapshot.continuousContinuationKey === key
    row.kind = previous ? 'previous' : next ? 'next' : 'body'
    row.continuationFailed = previous ? snapshot.continuousPredecessorFailed :
      next && snapshot.continuousContinuationFailed
    const cell = this.cellSnapshots.forItem(snapshot, key, this.entryTransition?.pending() !== true)
    const index = cell.displayIndex
    const horizontal = this.horizontal()
    const extent = this.imageExtent(index)
    row.width = horizontal ? previous || next ? Math.max(this.viewWidth, extent) : extent :
      previous || next ? this.viewWidth : this.webtoonImageWidth()
    row.height = horizontal ? this.viewHeight : previous || next ? Math.max(this.viewHeight, extent) : extent
    row.rotated = this.rotates(index)
    row.cell = cell
    if (this.paperEnabled) {
      const strip = row.paper ?? new ReaderPaperStrip()
      strip.index = previous ? 0 : next ? this.source.totalCount() - 1 : index + this.leadingCatalogRows
      strip.width = row.width
      strip.height = row.height
      strip.horizontal = horizontal
      strip.rtl = this.rtl()
      strip.margin = horizontal ? 0 : (this.viewWidth - row.width) / 2
      // The last strip also covers unused space in a short List. No
      // padding, extra ListItem or change to getItemRect / scroll range.
      strip.gap = strip.index + 1 === this.source.totalCount() ? this.viewportExtent() :
        normalizedReaderPageGap(this.pageGap)
      row.paper = strip
    } else {
      row.paper = undefined
    }
  }

  private nativeKeys(): string[] {
    const previous = this.snapshot.continuousPredecessorKey
    const next = this.snapshot.continuousContinuationKey
    const pages = previous.length > 0 ? [previous].concat(this.snapshot.displayKeys) : this.snapshot.displayKeys
    return next.length > 0 ? pages.concat(next) : pages
  }

  @Builder
  private Continuation(row: ReaderContinuousRowPresentation) {
    Stack() {
      if (row.paper !== undefined) {
        ReaderPaperLayer({ effects: this.imageEffects, sheet: row.paper.sheet(this.raisedPaper()) })
      }
      if (row.continuationFailed) {
        ReaderFailurePanel({
          page: 1, catalog: true, compact: true, retryEnabled: this.active,
          onRetry: (): void => {
            this.onContinuationRetry(row.key, this.createdRevision, this.snapshot.navigationRevision)
          },
        })
      } else {
        ReaderLoadingStage({ label: $r('app.string.rkit_loading_resolving'), loadingInk: this.loadingInk })
      }
    // Reserve enough room for the current chapter to leave the viewport.
    }.width(row.width)
      .height(row.height)
      .id(row.kind === 'previous' ? 'rkit-continuous-previous-catalog' : 'rkit-continuous-next-catalog')
      .gesture(TapGesture({ count: 1 }).onAction((event?: GestureEvent): void => {
        const location = event?.tapLocation
        if (location !== undefined) this.imageTap(row.key, location.windowX, location.windowY)
      }))
  }

  @Builder
  private BodyCell(row: ReaderContinuousRowPresentation, key: string) {
    ReaderContinuousCell({
      imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects, loadingInk: this.loadingInk,
      imagePressFeedback: this.imagePressFeedback,
      ignoreHeldTap: this.ignoreHeldTap,
      doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
      snapshot: row.cell, paper: row.paper, raised: this.raisedPaper(),
      entryTransition: this.entryTransition,
      entryPosition: this.entryPosition?.key === key ? this.entryPosition : null,
      waitingForEntryAnchor: this.waitingForEntryAnchor(key),
      active: this.active,
      zoomResetCommand: this.zoomResetCommand?.topologyRevision === this.createdRevision ? this.zoomResetCommand : null,
      onTap: (x: number, y: number): void => this.imageTap(key, x, y),
      onImageLongPress: this.onImageLongPress === undefined ? undefined :
        (x: number, y: number, slot: number, request: number, scale?: number): boolean => {
          if (!this.active || this.disposed || this.moving || this.pendingPosition || this.positionInFlight ||
            this.snapshot.topologyRevision !== this.createdRevision) return false
          return this.onImageLongPress?.(x, y,
            new ReaderImageMenuTarget(key, this.createdRevision, this.snapshot.navigationRevision, slot, request), scale) ?? false
        },
      interactionAllowed: !this.pendingPosition && this.fullyVisible &&
        (this.lockedKey.length === 0 || this.lockedKey === key),
      onLock: (identity: string, locked: boolean): void => { this.onImageLock(key, identity, locked) },
      onZoomedChange: (identity: string, zoomed: boolean): void => { this.onImageZoomed(key, identity, zoomed) },
      imageWidth: row.width, imageHeight: row.height, rotateClockwise: row.rotated,
      onRetry: (slot: number, request: number): void => {
        this.onRetry(this.createdRevision, key, slot, request)
      },
      onNoticeAction: (slot: number, request: number, noticeId: string): Promise<boolean> => {
        return this.onNoticeAction(this.createdRevision, this.snapshot.navigationRevision,
          key, slot, request, noticeId)
      },
      onPresented: (slot: number, request: number, success: boolean, width: number, height: number): void => {
        const current = this.snapshot.window.find((item) => item.key === key)?.frames[0]
        if (current === undefined || current.slotId !== slot || current.asset.assetRequestId !== request) return
        if (!success) this.nativeReady.delete(key)
        this.onPresented(slot, request, success, width, height)
        this.scheduleMeasure()
      },
      onDecodedOriginal: (slot: number, request: number): void => {
        const current = this.snapshot.window.find((item) => item.key === key)?.frames[0]
        if (current === undefined || current.slotId !== slot || current.asset.assetRequestId !== request) return
        this.onDecodedOriginal(slot, request)
        this.nativeReady.set(key, `${slot}:${request}`)
        this.scheduleMeasure()
      },
      onRetired: (slot: number, request: number): void => {
        if (this.nativeReady.get(key) === `${slot}:${request}`) this.nativeReady.delete(key)
      },
      onFailed: (slot: number, request: number, fragment: ReaderFragment): void => {
        if (this.nativeReady.get(key) === `${slot}:${request}`) this.nativeReady.delete(key)
        this.onFailed(this.createdRevision, key, slot, request, fragment)
      },
    })
  }

  @Builder
  private WebtoonMargin(row: ReaderContinuousRowPresentation) {
    Blank()
      .layoutWeight(1)
      .height(row.height)
      .gesture(TapGesture({ count: 1 }).onAction((event?: GestureEvent): void => {
        const location = event?.tapLocation
        if (location !== undefined) this.imageTap(row.key, location.windowX, location.windowY)
      }))
  }

  @Builder
  private RenderRow(row: ReaderContinuousRowPresentation) {
    ListItem() {
      if (row.kind !== 'body') {
        this.Continuation(row)
      } else {
        // Keep the cell mounted when toggling between fitted and full
        // width. Margins are siblings, so they never compete with zoom.
        Row() {
          if (!this.renderHorizontal && this.appliedWebtoonWidthRatio < 1) this.WebtoonMargin(row)
          this.BodyCell(row, row.key)
          if (!this.renderHorizontal && this.appliedWebtoonWidthRatio < 1) this.WebtoonMargin(row)
        }
        .width(this.renderHorizontal ? row.width : this.viewWidth)
      }
    }
      .zIndex(this.lockedKey === row.key ? 1 : 0)
      .onAppear((): void => { this.attachRow(row) })
      .onDisAppear((): void => { this.detachRow(row) })
      .onAreaChange((_old: Area, area: Area): void => {
        this.onRowGeometry(row.key, Number(this.horizontal() ? area.width : area.height))
      })
  }

  build() {
    List({ initialIndex: this.initialNativeIndex, scroller: this.scroller,
      space: normalizedReaderPageGap(this.pageGap) }) {
      LazyForEach(this.source, (key: string) => {
        this.RenderRow(this.rowPresentation(key))
      }, (key: string): string => readerElementKey(key))
    }
    .width('100%').height('100%')
    // A cached row can still own visible fibers after its body has left
    // the clip. Keep the session's native depth and request window intact.
    .cachedCount(this.renderCacheDepth, this.paperEnabled && normalizedReaderPageGap(this.pageGap) > 0)
    .listDirection(this.renderHorizontal ? Axis.Horizontal : Axis.Vertical)
    .direction(this.renderHorizontal ? this.renderRtl ? Direction.Rtl : Direction.Ltr : Direction.Auto)
    .scrollBar(BarState.Off).edgeEffect(EdgeEffect.None)
    .maintainVisibleContentPosition(true)
    .enableScrollInteraction(this.active && this.renderReady && !this.pendingPosition && this.lockedKey.length === 0)
    .id('rkit-continuous-list')
    .onTouch((event: TouchEvent): void => { this.handleBoundaryTouch(event) })
    .onAreaChange((_old: Area, area: Area): void => {
      const width = Math.max(1, Number(area.width))
      const height = Math.max(1, Number(area.height))
      if (this.viewWidth !== width ||
        ((this.horizontal() || this.entryTransition?.pending() === true) && this.viewHeight !== height)) {
        if (this.viewWidth > 1 && this.entryTransition?.target !== null) this.entryTransition?.cancel()
        if (!this.horizontal() && this.appliedWebtoonWidthRatio < 1) this.captureWebtoonWidthAnchor()
        this.invalidatePosition()
      }
      this.viewWidth = width
      this.viewHeight = height
      if (this.pendingPosition) this.schedulePosition()
      else this.scheduleMeasure()
    })
    .onVisibleAreaChange([0, 1], (_expanding: boolean, ratio: number): void => {
      this.fullyVisible = ratio >= 1
      this.scheduleMeasure()
    })
    .onScrollIndex((start: number, end: number): void => {
      this.rememberFirst(start)
      this.last = end
      this.scheduleMeasure()
    })
    .onWillScroll((offset: number, _state: ScrollState, source: ScrollSource): void => {
      if (this.autoScrollSpeed > 0 && offset !== 0 &&
        (source === ScrollSource.DRAG || source === ScrollSource.OTHER_USER_INPUT)) this.onAutoScrollStop()
      // The List disables new scroll interaction while positioning. A queued
      // scroll notification from the previous motion cannot retire that command;
      // explicit tap/key navigation still releases it in moveViewport().
      if (this.pendingPosition || this.positionInFlight || this.lastNavigation !== this.snapshot.navigationRevision) return
      if (source === ScrollSource.SCROLLER && this.widthAnchorInset !== null) return
      if (this.continuationAnchorKey.length === 0 || source !== ScrollSource.SCROLLER) this.releasePosition()
    })
    .onDidScroll((_offset: number, state: ScrollState): void => {
      if (!this.pendingPosition && !this.positionInFlight && state !== ScrollState.Idle) this.entryTransition?.cancel()
      const nextMoving = state !== ScrollState.Idle
      if (this.moving !== nextMoving) this.moving = nextMoving
      this.scheduleMeasure()
    })
    .onScrollStop((): void => {
      if (this.moving) this.moving = false
      this.scheduleMeasure()
    })
  }

}

@ComponentV2
struct ReaderContinuousCell {
  @Param paper: ReaderPaperStrip | undefined = undefined
  @Param raised: ReaderPaperStrip | undefined = undefined
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Param entryTransition: ReaderEntryTransition | null = null
  @Param entryPosition: ReaderContinuousEntryPosition | null = null
  @Param waitingForEntryAnchor: boolean = false
  @Require @Param snapshot: ReaderContinuousCellSnapshot
  @Require @Param imageWidth: number
  @Require @Param imageHeight: number
  @Param rotateClockwise: boolean = false
  @Require @Param active: boolean
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Event onTap: (windowX: number, windowY: number) => void = () => {}
  @Param onImageLongPress: ((x: number, y: number, slot: number, request: number, scale?: number) => boolean) | undefined = undefined
  @Require @Param interactionAllowed: boolean
  @Event onLock: (identity: string, locked: boolean) => void = () => {}
  @Event onZoomedChange: (identity: string, zoomed: boolean) => void = () => {}
  @Event onPresented: (slot: number, request: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onFailed: (slot: number, request: number, fragment: ReaderFragment) => void = () => {}
  // Core may receive dimensions before the row has applied them. Only this
  // actual drawable receipt allows continuous visibility and old-chapter retirement.
  @Event onDecodedOriginal: (slot: number, request: number) => void = () => {}
  @Event onRetired: (slot: number, request: number) => void = () => {}
  @Event onRetry: (slot: number, request: number) => void = () => {}
  @Event onNoticeAction: (slot: number, request: number, noticeId: string) => Promise<boolean> =
    async (_slot: number, _request: number, _noticeId: string): Promise<boolean> => false
  @Local private noticeActionBusy: boolean = false
  @Local private decodedOriginalIdentity: string = ''
  private terminalTapSequence: ReaderTapSequence = new ReaderTapSequence()
  private terminalTapIdentity: string = ''
  private terminalTapArbiter: ReaderTapArbiter = new ReaderTapArbiter(
    (point: ReaderTapPoint): void => {
      if (this.active && this.interactionAllowed && this.terminalTapIdentity === this.terminalIdentity()) {
        this.onTap(point.windowX, point.windowY)
      }
    }, (_point: ReaderTapPoint): void => {})

  private terminalIdentity(): string {
    return `${this.snapshot.navigationRevision}:${this.snapshot.displayIndex}:` +
      `${this.snapshot.frames[0]?.slotId ?? -1}:${this.snapshot.frames[0]?.asset.assetRequestId ?? -1}`
  }

  @Monitor('snapshot', 'active', 'interactionAllowed')
  onTerminalStateChanged(): void {
    if (!this.active || !this.interactionAllowed || this.terminalTapIdentity !== this.terminalIdentity()) {
      this.terminalTapArbiter.cancel()
    }
  }

  @Monitor('doubleTapEnabled', 'doubleTapIntervalMs')
  onTerminalPreferenceChanged(): void { this.terminalTapArbiter.cancel() }

  aboutToDisappear(): void { this.terminalTapArbiter.cancel() }

  private terminalTouch(event: TouchEvent): void {
    this.terminalTapSequence.touch(event)
    if (event.type === TouchType.Down && this.terminalTapSequence.allowed()) {
      const point = event.touches[0]
      if (point !== undefined) this.terminalTapArbiter.down(point.x, point.y)
    } else if (!this.terminalTapSequence.allowed()) this.terminalTapArbiter.cancel()
  }

  private originalDrawableIdentity(): string {
    const frame = this.snapshot.frames[0]
    if (frame === undefined) return ''
    return `${frame.slotId}:${frame.asset.assetRequestId}:` +
      `${frame.part.sourceIndex}:${frame.part.fragment}:${frame.asset.visualRevision}`
  }

  private originalDecoded(identity: string): void {
    if (this.snapshot.frames[0]?.asset.kind === 'original' && identity === this.originalDrawableIdentity()) {
      const frame = this.snapshot.frames[0]
      this.onDecodedOriginal(frame.slotId, frame.asset.assetRequestId)
      this.decodedOriginalIdentity = identity
    }
  }

  private imagePresentation(): ReaderImagePresentation {
    return new ReaderImagePresentation(this.snapshot.frames[0] ?? null, this.decodedOriginalIdentity,
      this.entryTransition, this.waitingForEntryAnchor)
  }

  private loadingVisible(): boolean { return this.imagePresentation().loading }

  private terminalTap(event?: GestureEvent): void {
    const location = event?.tapLocation
    if (this.active && this.interactionAllowed && this.terminalTapSequence.allowed() &&
      location !== undefined && Number.isFinite(location.x) && Number.isFinite(location.y) &&
      Number.isFinite(location.windowX) && Number.isFinite(location.windowY)) {
      this.terminalTapIdentity = this.terminalIdentity()
      this.terminalTapArbiter.tap(new ReaderTapPoint(location.x, location.y, location.windowX, location.windowY),
        this.doubleTapEnabled, this.doubleTapIntervalMs)
    }
  }

  private async resolveNoticeAction(frame: ReaderPagedFrame): Promise<void> {
    const notice = frame.asset.notice
    if (notice === null || this.noticeActionBusy) return
    this.noticeActionBusy = true
    try {
      await this.onNoticeAction(frame.slotId, frame.asset.assetRequestId, notice.id)
    } finally {
      this.noticeActionBusy = false
    }
  }

  @Builder
  private PendingPaper() {
    if (this.paper !== undefined) {
      ReaderPaperLayer({ effects: this.imageEffects, sheet: this.paper.sheet(this.raised, this.rotateClockwise) })
    }
  }

  build() {
    if (this.snapshot.frames[0]?.asset.phase === 'suppressed' && this.snapshot.frames[0].asset.notice !== null) {
      Stack() {
        ForEach(this.snapshot.frames, (frame: ReaderPagedFrame) => {
          ReaderAssetNoticePanel({
            notice: frame.asset.notice as ReaderAssetNotice,
            page: frame.part.sourceIndex + 1,
            compact: true,
            actionBusy: this.noticeActionBusy,
            onAction: (): void => { void this.resolveNoticeAction(frame) },
          })
        }, (frame: ReaderPagedFrame): string =>
          readerElementKey(`${frame.slotId}:${frame.asset.assetRequestId}`))
        this.PendingPaper()
      }.width(this.imageWidth).height(this.imageHeight).id(`rkit-continuous-page-${this.snapshot.displayIndex}`)
        .onTouch((event: TouchEvent): void => { this.terminalTouch(event) })
        .gesture(TapGesture({ count: 1 }).onAction((event?: GestureEvent): void => { this.terminalTap(event) }))
    } else if (this.snapshot.frames[0]?.asset.phase === 'failed') {
      Stack() {
        ForEach(this.snapshot.frames, (frame: ReaderPagedFrame) => {
          ReaderFailurePanel({
            page: frame.part.sourceIndex + 1, compact: true, retryEnabled: this.active,
            failure: frame.asset.failure,
            // Failed acquisition can keep assetRequestId=0 across attempts; read the current epoch.
            onRetry: (): void => { this.onRetry(frame.slotId, this.snapshot.frames[0].asset.requestId) },
          })
        }, (frame: ReaderPagedFrame): string =>
          readerElementKey(`${frame.slotId}:${frame.asset.assetRequestId}`))
        this.PendingPaper()
      }.width(this.imageWidth).height(this.imageHeight).id(`rkit-continuous-page-${this.snapshot.displayIndex}`)
        .onTouch((event: TouchEvent): void => { this.terminalTouch(event) })
        .gesture(TapGesture({ count: 1 }).onAction((event?: GestureEvent): void => { this.terminalTap(event) }))
    } else {
      Stack() {
        ForEach(this.snapshot.frames, (frame: ReaderPagedFrame) => {
          ReaderContinuousZoomImage({
            paper: this.imagePresentation().pixels ? this.paper : undefined, raised: this.raised,
            imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
            imagePressFeedback: this.imagePressFeedback,
            ignoreHeldTap: this.ignoreHeldTap,
            doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
            frame: this.snapshot.frames[0], navigation: this.snapshot.navigationRevision,
            entryTransition: this.entryTransition, entryPosition: this.entryPosition,
            imageWidth: this.imageWidth, imageHeight: this.imageHeight,
            active: this.active, interactionAllowed: this.interactionAllowed,
            zoomResetCommand: this.zoomResetCommand,
            rotateClockwise: this.rotateClockwise,
            onLock: this.onLock,
            onZoomedChange: this.onZoomedChange,
            onTap: this.onTap, onImageLongPress: this.onImageLongPress,
            onDecodedOriginal: (identity: string): void => { this.originalDecoded(identity) },
            onPresented: this.onPresented,
            onFailed: this.onFailed,
          })
            .opacity(this.imagePresentation().pixels ? 1 : 0)
            .onDisAppear((): void => { this.onRetired(frame.slotId, frame.asset.assetRequestId) })
        }, (frame: ReaderPagedFrame): string =>
          readerElementKey(`${frame.slotId}`))
        if (!this.imagePresentation().pixels || this.snapshot.frames.length === 0) {
          this.PendingPaper()
        }
        ReaderImagePlaceholder({ loadingInk: this.loadingInk, presentation: this.imagePresentation(),
          frame: this.snapshot.frames[0] ?? null,
          entryTransition: this.entryTransition }).zIndex(2)
      }.width(this.imageWidth).height(this.imageHeight)
        .id(`rkit-continuous-page-${this.snapshot.displayIndex}`)
    }
  }
}
