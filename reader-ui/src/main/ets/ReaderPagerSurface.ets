import { hasSplitWideSeam, normalizedReaderPageGap, pagedTransitionOffset } from './ReaderPageGap'
import { FrameCallback, UIUtils } from '@kit.ArkUI'
import { ReaderImagePressFeedback } from './ReaderTapSequence'
import { ReaderEmptyPaper } from './ReaderPaperSheet'
import { ReaderImageEffects } from './ReaderImageEffects'
import { ReaderPagedSnapshot, ReaderFragment, ReaderPagedFrame, ReaderPagedItemSnapshot } from '@reader-kit/core'
import { ReaderPagedViewport } from './ReaderPagedViewport'
import { ReaderImagePlaceholder, ReaderImagePresentation } from './ReaderImagePlaceholder'
import { ReaderEntryTransition } from './ReaderEntryTransition'
import { ReaderBoundaryDirection, ReaderBoundarySwipe } from './ReaderBoundarySwipe'
import { ReaderZoomResetCommand } from './ReaderZoomResetCommand'
import { readerElementKey } from './ReaderElementKey'
import { ReaderPagerIdentityMap, ReaderPagerItemIdentity } from './ReaderPagerIdentityMap'
import { sameSettledOriginal } from './ReaderContinuousCellSnapshot'

/** One host-requested pager move. The native pager consumes each serial at most once.
 * A command may target a non-adjacent display item: the legacy readers commit an
 * arbitrary target through the animated pager (NextE `jumpToPage`/`animateReaderPagerToIndex`
 * -> `changeIndex(target, true)`), so the native owner animates the whole delta instead
 * of hard-cutting or dropping the jump. */
export class ReaderPagerCommand {
  serial: number
  targetIndex: number
  topologyRevision: number
  navigationRevision: number
  targetKey: string

  constructor(serial: number, targetIndex: number, topologyRevision: number, navigationRevision: number, targetKey: string = '') {
    this.serial = serial
    this.targetIndex = targetIndex
    this.topologyRevision = topologyRevision
    this.navigationRevision = navigationRevision
    this.targetKey = targetKey
  }
}

/** Observable render data keeps its native identity across regrouping. */
@ObservedV2
class ReaderPagerRenderItem {
  @Trace key: string
  nativeKey: string
  @Trace snapshot: ReaderPagedSnapshot
  @Trace selected: boolean = false
  @Trace turnOffset: number = 0

  publish(source: ReaderPagedSnapshot, displayIndex: number): void {
    const previous = this.snapshot
    const frames = source.pagerWindow.find((item: ReaderPagedItemSnapshot): boolean => item.key === this.key)?.frames ?? []
    const selected = source.pagerKeys[source.pagerIndex] === this.key
    const selection = selected ? source.selectionId : 0
    const navigation = selected ? source.navigationRevision : 0
    const anchor = selected ? source.anchor : null
    const samePolicy = previous.policy.equals(source.policy)
    const unchangedFrames = previous.frames.length === frames.length &&
      previous.frames.every((frame: ReaderPagedFrame, index: number): boolean =>
        frame === frames[index] || sameSettledOriginal(frame, frames[index]))
    if (this.selected !== selected) this.selected = selected
    if (samePolicy && unchangedFrames &&
      previous.displayIndex === displayIndex && previous.phase === source.phase && previous.kind === source.kind &&
      previous.selectionId === selection && previous.navigationRevision === navigation &&
      previous.topologyRevision === source.topologyRevision &&
      previous.anchor?.sourceIndexHint === anchor?.sourceIndexHint && previous.anchor?.pageKey === anchor?.pageKey) {
      // Visible receipts and another cell's load progress do not change this
      // render input. Keep the viewport's native geometry and active gesture.
      return
    }
    const next = new ReaderPagedSnapshot()
    next.displayIndex = displayIndex
    next.phase = source.phase
    next.kind = source.kind
    next.policy = samePolicy ? previous.policy : source.policy
    next.selectionId = selection
    next.navigationRevision = navigation
    next.topologyRevision = source.topologyRevision
    next.anchor = anchor
    next.frames = unchangedFrames ? previous.frames :
      frames.map((frame: ReaderPagedFrame): ReaderPagedFrame => {
        const old = previous.frames.find((value: ReaderPagedFrame): boolean =>
          value.slotId === frame.slotId && value.part.fragment === frame.part.fragment)
        return old !== undefined && sameSettledOriginal(old, frame) ? old : frame
      })
    this.snapshot = next
  }

  constructor(identity: ReaderPagerItemIdentity) {
    this.key = identity.key
    this.nativeKey = identity.nativeKey
    this.snapshot = new ReaderPagedSnapshot()
  }
}

/** Publish the keyed data synchronously before Swiper consumes a new index. */
class ReaderPagerDataSource implements IDataSource {
  // Swiper needs the complete identity list for insertion and regrouping.
  // Only LazyForEach knows which pages actually need observable render data.
  private items: ReaderPagerRenderItem[] = []
  private latest: ReaderPagedSnapshot = new ReaderPagedSnapshot()
  private identities: ReaderPagerItemIdentity[] = []
  private indexesByKey: Map<string, number> = new Map()
  private windowKeys: Set<string> = new Set()
  private listeners: DataChangeListener[] = []
  totalCount(): number { return this.identities.length }
  getData(index: number): ReaderPagerRenderItem {
    const identity = this.identities[index]
    if (identity !== undefined && this.items[index] === undefined) {
      const item = new ReaderPagerRenderItem(identity)
      item.publish(this.latest, index)
      this.items[index] = item
      this.indexesByKey.set(identity.key, index)
    }
    return this.items[index]
  }
  // A scroll notification must never materialize an offscreen LazyForEach item.
  rendered(index: number): ReaderPagerRenderItem | undefined {
    return this.items[index]
  }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((value: DataChangeListener): boolean => value !== listener)
  }
  update(identities: ReaderPagerItemIdentity[], snapshot: ReaderPagedSnapshot): void {
    this.latest = snapshot
    const windowKeys = new Set<string>(snapshot.pagerWindow.map((item: ReaderPagedItemSnapshot): string => item.key))
    const selectedKey = snapshot.pagerKeys[snapshot.pagerIndex]
    if (selectedKey !== undefined) windowKeys.add(selectedKey)
    if (identities === this.identities) {
      // Only the bounded resource window has pixel state. Reconcile its old
      // and new members so leaving pages release stale frames and selection.
      this.windowKeys.forEach((key: string): void => {
        if (!windowKeys.has(key)) this.publishItem(key, snapshot)
      })
      windowKeys.forEach((key: string): void => { this.publishItem(key, snapshot) })
      this.windowKeys = windowKeys
      return
    }
    const old = this.identities
    const previous: Map<string, ReaderPagerRenderItem> = new Map<string, ReaderPagerRenderItem>()
    this.indexesByKey.forEach((index: number): void => {
      const item = this.items[index]
      previous.set(item.nativeKey, item)
    })
    this.identities = identities
    this.windowKeys = windowKeys
    this.items = []
    this.indexesByKey.clear()
    // A retained native viewport must receive the new index and frames
    // before a synchronous dataset callback can ask for it.
    if (previous.size > 0) {
      identities.forEach((identity: ReaderPagerItemIdentity, index: number): void => {
        const item = previous.get(identity.nativeKey)
        if (item === undefined) return
        if (item.key !== identity.key) item.key = identity.key
        item.publish(snapshot, index)
        this.items[index] = item
        this.indexesByKey.set(identity.key, index)
      })
    }
    // Compare all keys, including pages never requested by the native list.
    if (identities.length === old.length && old.every((item: ReaderPagerItemIdentity, index: number): boolean =>
      identities[index].nativeKey === item.nativeKey)) return
    const start = old.length === 0 ? -1 : identities.findIndex((item: ReaderPagerItemIdentity): boolean =>
      item.nativeKey === old[0].nativeKey)
    const insertion = start >= 0 && identities.length >= start + old.length &&
      old.every((item: ReaderPagerItemIdentity, index: number): boolean =>
        identities[start + index].nativeKey === item.nativeKey)
    // A whole chapter is one dataset insertion, not many independent adds.
    // Swiper's visible-position owner must receive the complete count at once.
    // ArkUI forbids mixing onDatasetChange with the legacy callbacks, including
    // reload, so this source publishes all structural changes through one API.
    const operations: DataOperation[] = []
    if (insertion) {
      if (start > 0) operations.push({ type: DataOperationType.ADD, index: 0, count: start })
      const tail = identities.length - start - old.length
      if (tail > 0) operations.push({ type: DataOperationType.ADD, index: start + old.length, count: tail })
    } else operations.push({ type: DataOperationType.RELOAD })
    this.listeners.forEach((listener: DataChangeListener): void => listener.onDatasetChange(operations))
  }

  private publishItem(key: string, snapshot: ReaderPagedSnapshot): void {
    const index = this.indexesByKey.get(key)
    if (index !== undefined) this.items[index].publish(snapshot, index)
  }
}

/** Native page container only. Session ownership and diagnostic chrome stay outside. */
@ComponentV2
export struct ReaderPagerSurface {
  @Local private tapWidth: number = 0
  @Local private tapHeight: number = 0
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Param pageGap: number = 0
  @Param fitPagedImageDecode: boolean = false
  @Param imageScaleType: number = 1
  @Param zoomStart: number = 1
  @Require @Param snapshot: ReaderPagedSnapshot
  @Require @Param active: boolean
  @Param command: ReaderPagerCommand | null = null
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Param entryTransition: ReaderEntryTransition | null = null
  @Event onViewportChange: (width: number, height: number) => void = () => {}
  @Event onInputLockChange: (locked: boolean, topology: number) => void = () => {}
  @Event onZoomedChange: (zoomed: boolean, topology: number, navigation: number) => void = () => {}
  @Event onTap: (xFraction: number, yFraction: number) => void = () => {}
  @Param onImageLongPress: ((windowX: number, windowY: number, frame?: ReaderPagedFrame, scale?: number) => boolean) | undefined = undefined
  @Event onBoundary: (direction: ReaderBoundaryDirection, topologyRevision: number,
    navigationRevision: number) => void = () => {}
  @Event onSelect: (index: number, topologyRevision: number, navigationRevision: number) => void = () => {}
  @Event onPrepareTarget: (index: number, topologyRevision: number, navigationRevision: number,
    adjacentEdge?: 'retire-spare' | 'prepare') => void = () => {}
  @Event onDecodedOriginal: (slotId: number, requestId: number) => void = () => {}
  @Event onPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onVisible: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onFailed: (topologyRevision: number, itemKey: string, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onRetry: (topologyRevision: number, itemKey: string, slotId: number, requestId: number) => void = () => {}
  @Event onNoticeAction: (topologyRevision: number, navigationRevision: number, itemKey: string,
    slotId: number, requestId: number, noticeId: string) => Promise<boolean> =
    async (_topologyRevision: number, _navigationRevision: number, _itemKey: string,
      _slotId: number, _requestId: number, _noticeId: string): Promise<boolean> => false

  build() {
    Stack() {
      if (this.snapshot.pagerKeys.length > 0) {
        ReaderNativePager({
          imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects, loadingInk: this.loadingInk,
          imagePressFeedback: this.imagePressFeedback,
          ignoreHeldTap: this.ignoreHeldTap,
          doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
          pageGap: this.pageGap, fitPagedImageDecode: this.fitPagedImageDecode,
          imageScaleType: this.imageScaleType, zoomStart: this.zoomStart,
          snapshot: this.snapshot, active: this.active,
          command: this.command,
          zoomResetCommand: this.zoomResetCommand,
          entryTransition: this.entryTransition,
          onViewportChange: this.onViewportChange,
          onInputLockChange: this.onInputLockChange,
          onZoomedChange: this.onZoomedChange,
          onBoundary: this.onBoundary,
          onPrepareTarget: this.onPrepareTarget,
          onSelect: this.onSelect, onDecodedOriginal: this.onDecodedOriginal,
          onPresented: this.onPresented, onVisible: this.onVisible, onFailed: this.onFailed,
          onRetry: this.onRetry, onNoticeAction: this.onNoticeAction,
          onTap: this.onTap, onImageLongPress: this.onImageLongPress,
        })
      } else {
        ReaderEmptyPaper({ effects: this.imageEffects })
        if (this.snapshot.phase === 'idle' || this.snapshot.phase === 'catalog') {
          LoadingProgress().width(32).height(32)
        }
      }
    }
    .width('100%').height('100%').clip(true)
    .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
      this.tapWidth = Number(size.width); this.tapHeight = Number(size.height)
    })
    .onClick((event: ClickEvent): void => {
      // Before a page owns input, the existing catalog canvas routes taps.
      // No transparent overlay is placed over the native pager.
      if (this.active && this.snapshot.pagerKeys.length === 0 && this.tapWidth > 0 && this.tapHeight > 0) {
        this.onTap(event.x / this.tapWidth, event.y / this.tapHeight)
      }
    })
  }
}

class ReaderNativeTurn {
  readonly sourceKey: string
  readonly targetKey: string
  readonly topology: number
  navigation: number
  readonly serial: number

  constructor(sourceKey: string, targetKey: string, topology: number, navigation: number, serial: number) {
    this.sourceKey = sourceKey
    this.targetKey = targetKey
    this.topology = topology
    this.navigation = navigation
    this.serial = serial
  }
}

class ReaderPagerIdle extends FrameCallback {
  private readonly prepare: (available: number) => void

  constructor(prepare: (available: number) => void) {
    super()
    this.prepare = prepare
  }

  onIdle(available: number): void { this.prepare(available) }
}

@ComponentV2
struct ReaderNativePager {
  @Param loadingInk: ResourceColor = Color.White
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Param pageGap: number = 0
  @Param fitPagedImageDecode: boolean = false
  @Param imageScaleType: number = 1
  @Param zoomStart: number = 1
  @Require @Param snapshot: ReaderPagedSnapshot
  @Require @Param active: boolean
  @Param command: ReaderPagerCommand | null = null
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Param entryTransition: ReaderEntryTransition | null = null
  @Event onViewportChange: (width: number, height: number) => void = () => {}
  @Event onInputLockChange: (locked: boolean, topology: number) => void = () => {}
  @Event onZoomedChange: (zoomed: boolean, topology: number, navigation: number) => void = () => {}
  @Event onTap: (xFraction: number, yFraction: number) => void = () => {}
  @Param onImageLongPress: ((windowX: number, windowY: number, frame?: ReaderPagedFrame, scale?: number) => boolean) | undefined = undefined
  @Event onBoundary: (direction: ReaderBoundaryDirection, topologyRevision: number,
    navigationRevision: number) => void = () => {}
  @Event onSelect: (index: number, topologyRevision: number, navigationRevision: number) => void = () => {}
  @Event onPrepareTarget: (index: number, topologyRevision: number, navigationRevision: number,
    adjacentEdge?: 'retire-spare' | 'prepare') => void = () => {}
  @Event onDecodedOriginal: (slotId: number, requestId: number) => void = () => {}
  @Event onPresented: (slotId: number, requestId: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onVisible: (selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onFailed: (topologyRevision: number, itemKey: string, slotId: number, requestId: number, fragment: ReaderFragment) => void = () => {}
  @Event onRetry: (topologyRevision: number, itemKey: string, slotId: number, requestId: number) => void = () => {}
  @Event onNoticeAction: (topologyRevision: number, navigationRevision: number, itemKey: string,
    slotId: number, requestId: number, noticeId: string) => Promise<boolean> =
    async (_topologyRevision: number, _navigationRevision: number, _itemKey: string,
      _slotId: number, _requestId: number, _noticeId: string): Promise<boolean> => false
  private identities: ReaderPagerIdentityMap = new ReaderPagerIdentityMap()
  private pageSource: ReaderPagerDataSource = new ReaderPagerDataSource()

  @Local private mixedGaps: boolean = false
  private gapIdentities: ReaderPagerItemIdentity[] = []
  private shifted: Set<ReaderPagerRenderItem> = new Set()

  private clearOffsets(): void {
    if (this.shifted.size === 0) return
    this.shifted.forEach((item: ReaderPagerRenderItem): void => { item.turnOffset = 0 })
    this.shifted.clear()
  }

  @Monitor('pageGap')
  updateSpacing(): void {
    this.clearOffsets()
    const keys = this.snapshot.pagerKeys
    this.mixedGaps = normalizedReaderPageGap(this.pageGap) > 0 && hasSplitWideSeam(keys)
  }

  @Computed
  private get nativeGap(): number {
    return this.mixedGaps ? 0 : normalizedReaderPageGap(this.pageGap)
  }

  // Native spacing would clip the incoming half before it could be pulled back
  // into view. Start flush and only push ordinary seams outwards.
  private readonly scrollItem: ContentDidScrollCallback =
    (_selectedIndex: number, index: number, position: number, mainAxisLength: number): void => {
      if (!this.mixedGaps || !this.active || mainAxisLength <= 0) return
      const item = this.pageSource.rendered(index)
      if (item === undefined) return
      const policy = this.snapshot.policy
      const offset = pagedTransitionOffset(this.snapshot.pagerKeys, index, position, this.pageGap,
        policy.pagingAxis === 'vertical', policy.direction === 'rtl')
      if (item.turnOffset === offset) return
      this.shifted.add(item)
      UIUtils.applySync((): void => { item.turnOffset = offset })
    }

  private syncPageItems(): void {
    const unit = this.snapshot.unit?.key
    const identities = this.identities.update(this.snapshot.pagerKeys, this.snapshot.pagerIndex,
      this.snapshot.topologyRevision, JSON.stringify(unit === undefined ? [] : [unit.scope, unit.work]))
    if (identities !== this.gapIdentities) {
      this.gapIdentities = identities
      this.updateSpacing()
    }
    this.pageSource.update(identities, this.snapshot)
  }
  private controller: SwiperController = new SwiperController()
  @Local private viewportWidth: number = 1
  @Local private viewportHeight: number = 1
  @Local private inputLocked: boolean = false
  @Local private moving: boolean = false
  private gestureTopology: number = -1
  private gestureNavigation: number = -1
  private gestureSerial: number = 0
  private swipeSerial: number = -1
  private swipeSourceKey: string = ''
  private carriedSwipeSourceKey: string = ''
  private claimedTurn: ReaderNativeTurn | null = null
  private lastTopology: number = -1
  private lastNavigation: number = -1
  private lastCommandSerial: number = 0
  private pendingChange: number = 0
  private boundarySwipe: ReaderBoundarySwipe = new ReaderBoundarySwipe()
  private boundaryTopology: number = -1
  private boundaryNavigation: number = -1

  private handleBoundaryTouch(event: TouchEvent): void {
    if (!this.active || this.snapshot.phase !== 'ready' || event.touches.length > 1 ||
      event.changedTouches.length === 0) {
      this.boundarySwipe.cancel()
      return
    }
    const point = event.changedTouches[0]
    if (event.type === TouchType.Down) {
      if (this.inputLocked) {
        this.boundarySwipe.cancel()
        return
      }
      this.gestureSerial += 1
      // Param propagation can trail our just-published native selection.
      this.gestureNavigation = this.gestureTopology === this.snapshot.topologyRevision ?
        Math.max(this.gestureNavigation, this.snapshot.navigationRevision) : this.snapshot.navigationRevision
      this.gestureTopology = this.snapshot.topologyRevision
      if (this.moving) {
        this.boundarySwipe.cancel()
        return
      }
      this.boundaryTopology = this.snapshot.topologyRevision
      this.boundaryNavigation = this.snapshot.navigationRevision
      this.boundarySwipe.begin(point.windowX, point.windowY,
        this.snapshot.pagerIndex === 0,
        this.snapshot.pagerIndex + 1 === this.snapshot.pagerKeys.length)
      return
    }
    if (event.type === TouchType.Cancel) {
      if (this.claimedTurn?.serial === this.gestureSerial) this.claimedTurn = null
      this.swipeSerial = -1
      this.carriedSwipeSourceKey = ''
      this.gestureTopology = -1
      this.gestureNavigation = -1
      this.boundarySwipe.cancel()
      return
    }
    if (event.type !== TouchType.Up) return
    const direction = this.boundarySwipe.finishNative(point.windowX, point.windowY,
      this.snapshot.policy.pagingAxis === 'vertical' ? 'vertical' : 'horizontal',
      this.snapshot.policy.direction)
    if (direction !== null && this.active && this.snapshot.phase === 'ready' &&
      this.boundaryTopology === this.snapshot.topologyRevision &&
      this.boundaryNavigation === this.snapshot.navigationRevision) {
      this.onBoundary(direction, this.boundaryTopology, this.boundaryNavigation)
    }
  }

  aboutToAppear(): void {
    this.syncPageItems()
    this.lastTopology = this.snapshot.topologyRevision
    this.lastNavigation = this.snapshot.navigationRevision
    this.reportExternalLock()
  }
  aboutToDisappear(): void {
    this.clearOffsets()
    if (this.pendingChange !== 0) clearTimeout(this.pendingChange)
    this.pendingChange = 0
    this.claimedTurn = null
  }

  @Monitor('inputLocked', 'moving', 'active', 'snapshot')
  reportExternalLock(): void {
    this.onInputLockChange(!this.active || this.inputLocked || this.moving, this.snapshot.topologyRevision)
  }

  @Monitor('snapshot')
  onNavigationChanged(): void {
    this.syncPageItems()
    if (this.lastTopology !== this.snapshot.topologyRevision) {
      this.lastTopology = this.snapshot.topologyRevision
      if (this.pendingChange !== 0) clearTimeout(this.pendingChange)
      this.pendingChange = 0
      this.inputLocked = false
      this.moving = false
      this.gestureTopology = -1
      this.gestureNavigation = -1
      this.swipeSerial = -1
      this.carriedSwipeSourceKey = ''
      this.claimedTurn = null
      this.boundarySwipe.cancel()
    }
    if (this.lastNavigation !== this.snapshot.navigationRevision) {
      // Native commits advance their live stamp before publication. Every other
      // navigation supersedes the interaction, even when the map is unchanged.
      if (this.gestureNavigation !== this.snapshot.navigationRevision) {
        this.gestureTopology = -1
        this.gestureNavigation = -1
      }
      if (this.claimedTurn !== null && this.claimedTurn.navigation !== this.snapshot.navigationRevision) {
        this.claimedTurn = null
      }
      this.lastNavigation = this.snapshot.navigationRevision
      this.carriedSwipeSourceKey = ''
      this.inputLocked = false
      this.boundarySwipe.cancel()
    }
  }

  @Monitor('active')
  onActiveChanged(): void {
    if (!this.active) {
      // An interrupted Swiper can lose its final scroll and animation callbacks.
      this.clearOffsets()
      this.inputLocked = false
      this.moving = false
      this.gestureTopology = -1
      this.gestureNavigation = -1
      this.swipeSerial = -1
      this.carriedSwipeSourceKey = ''
      this.claimedTurn = null
      if (this.pendingChange !== 0) clearTimeout(this.pendingChange)
      this.pendingChange = 0
    }
  }

  @Monitor('command')
  onCommandChanged(): void {
    const command = this.command
    if (command === null || command.serial <= this.lastCommandSerial) return
    this.lastCommandSerial = command.serial
    // An asynchronously prepended chapter changes native indices, never this destination's identity.
    const target = command.targetKey.length > 0 ? this.snapshot.pagerKeys.indexOf(command.targetKey) : command.targetIndex
    if (!this.active || this.inputLocked || this.moving || command.topologyRevision !== this.snapshot.topologyRevision ||
      command.navigationRevision !== this.snapshot.navigationRevision ||
      target < 0 || target >= this.snapshot.pagerKeys.length || target === this.snapshot.pagerIndex) return
    this.gestureSerial += 1
    this.gestureTopology = command.topologyRevision
    this.gestureNavigation = command.navigationRevision
    this.claimedTurn = new ReaderNativeTurn(this.snapshot.pagerKeys[this.snapshot.pagerIndex], this.snapshot.pagerKeys[target], this.gestureTopology,
      this.gestureNavigation, this.gestureSerial)
    this.beginMotion()
    try {
      this.controller.changeIndex(target, true)
      console.info(`[ReaderPager] command=${command.serial} target=${command.targetIndex} ` +
        `topology=${command.topologyRevision} navigation=${command.navigationRevision}`)
    } catch (error) {
      this.moving = false
      this.gestureTopology = -1
      this.gestureNavigation = -1
      this.claimedTurn = null
      console.warn(`[ReaderPager] command_failed=${command.serial} ${(error as Error).message}`)
    }
  }

  private beginMotion(): void {
    this.entryTransition?.cancel()
    this.moving = true
  }

  private acceptsNativeSwipeSource(key: string): boolean {
    return this.active && this.gestureTopology === this.snapshot.topologyRevision &&
      (this.gestureNavigation === this.snapshot.navigationRevision ||
        (this.gestureNavigation === this.snapshot.navigationRevision + 1 && key === this.carriedSwipeSourceKey))
  }

  private noteNativeSwipe(index: number): void {
    const key = this.snapshot.pagerKeys[index]
    if (key === undefined || !this.acceptsNativeSwipeSource(key)) return
    this.swipeSerial = this.gestureSerial
    this.swipeSourceKey = key
  }

  private claimNativeSwipe(index: number, targetIndex: number): void {
    if (this.swipeSerial !== this.gestureSerial || this.snapshot.pagerKeys[index] !== this.swipeSourceKey ||
      !this.acceptsNativeSwipeSource(this.swipeSourceKey)) return
    this.swipeSerial = -1
    const source = this.swipeSourceKey
    const target = this.snapshot.pagerKeys[targetIndex]
    if (target === undefined) return
    if (source === target) {
      if (this.claimedTurn?.sourceKey === source) this.claimedTurn = null
      return
    }
    this.claimedTurn = new ReaderNativeTurn(source, target, this.gestureTopology, this.gestureNavigation, this.gestureSerial)
  }

  private warmClaimedSpread(turn: ReaderNativeTurn,
    stage: 'retire-spare' | 'prepare' = 'retire-spare', attempt: number = 0): void {
    this.getUIContext().postFrameCallback(new ReaderPagerIdle((available: number): void => {
      if (!this.active || !this.moving || this.claimedTurn !== turn || this.gestureSerial !== turn.serial ||
        this.snapshot.topologyRevision !== turn.topology || this.snapshot.navigationRevision !== turn.navigation ||
        this.snapshot.pagerKeys[this.snapshot.pagerIndex] !== turn.sourceKey) return
      if (available < 4_000_000) {
        if (attempt < 2) this.warmClaimedSpread(turn, stage, attempt + 1)
        return
      }
      const target = this.snapshot.pagerKeys.indexOf(turn.targetKey)
      if (target < 0) return
      this.onPrepareTarget(target, turn.topology, turn.navigation, stage)
      if (stage === 'retire-spare') this.warmClaimedSpread(turn, 'prepare')
    }))
  }

  private finishNativeAnimation(index: number): void {
    this.moving = false
    // An interrupted older animation can finish on its source without a change.
    // End has no turn identity; a previous End at a new turn's source must not
    // revoke the latest turn. Same-turn rebound and Cancel retire their own claim.
    const turn = this.claimedTurn
    if (turn !== null && turn.serial < this.gestureSerial && turn.sourceKey === this.snapshot.pagerKeys[index]) {
      this.claimedTurn = null
    }
  }

  private queueSelection(index: number): void {
    // A Down only opens an interaction. Only a real Swiper animation target,
    // or an explicit controller command, can own a subsequent index change.
    // A newer Down cannot make an old resource/layout echo its own selection.
    const turn = this.claimedTurn
    const itemKey = this.snapshot.pagerKeys[index]
    if (turn === null || itemKey !== turn.targetKey || turn.topology !== this.snapshot.topologyRevision ||
      turn.navigation !== this.snapshot.navigationRevision) return
    const topology = turn.topology
    const navigation = turn.navigation
    const gesture = turn.serial
    this.claimedTurn = null
    if (this.pendingChange !== 0) clearTimeout(this.pendingChange)
    if (index === this.snapshot.pagerIndex) {
      // A real reverse turn can return to the already published page before
      // the preceding turn's deferred callback. An unclaimed echo cannot.
      this.pendingChange = 0
      if (this.gestureSerial === gesture) {
        this.gestureTopology = -1
        this.gestureNavigation = -1
        this.carriedSwipeSourceKey = ''
      }
      return
    }
    // LazyForEach cannot refresh its children recursively from native onChange.
    this.pendingChange = setTimeout((): void => {
      this.pendingChange = 0
      if (!this.active || topology !== this.snapshot.topologyRevision ||
        navigation !== this.snapshot.navigationRevision) return
      const target = this.snapshot.pagerKeys.indexOf(itemKey)
      if (target < 0) return
      // Consume this motion before publishing: later layout/resource echoes must
      // not become another selection. Only a newer Down owns the next navigation.
      if (this.gestureSerial === gesture) {
        this.gestureTopology = -1
        this.gestureNavigation = -1
        this.carriedSwipeSourceKey = ''
      } else if (this.gestureTopology === topology && this.gestureNavigation === navigation) {
        this.gestureNavigation = navigation + 1
        // The next gesture may already be following the just-selected native
        // page while ArkUI still holds the old snapshot. Only that source can
        // claim the next turn early; onChange still needs the live revision.
        this.carriedSwipeSourceKey = itemKey
        if (this.claimedTurn?.serial === this.gestureSerial &&
          this.claimedTurn.topology === topology && this.claimedTurn.navigation === navigation &&
          this.claimedTurn.sourceKey === itemKey) {
          this.claimedTurn.navigation = navigation + 1
        }
      }
      this.onSelect(target, topology, navigation)
      console.info(`[ReaderPager] selected=${index} topology=${topology} navigation=${navigation}`)
    }, 0)
  }

  build() {
    Stack() {
    Swiper(this.controller) {
      LazyForEach(this.pageSource, (item: ReaderPagerRenderItem) => {
        ReaderPagedViewport({
          imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects, loadingInk: this.loadingInk,
          imagePressFeedback: this.imagePressFeedback,
          ignoreHeldTap: this.ignoreHeldTap,
          doubleTapEnabled: this.doubleTapEnabled, doubleTapIntervalMs: this.doubleTapIntervalMs,
          pageGap: this.pageGap, fitPagedImageDecode: this.fitPagedImageDecode,
          imageScaleType: this.imageScaleType, zoomStart: this.zoomStart,
          viewportWidth: this.viewportWidth, viewportHeight: this.viewportHeight,
          snapshot: item.snapshot, turnOffset: item.turnOffset,
          paperGap: this.nativeGap,
          lastPage: item.snapshot.displayIndex === this.snapshot.pagerKeys.length - 1,
          entryTransition: item.selected ? this.entryTransition : null,
          selected: item.selected,
          active: this.active && !this.moving && item.selected,
          zoomResetCommand: this.zoomResetCommand,
          onInputLockChange: (locked: boolean): void => {
            if (item.snapshot.topologyRevision === this.snapshot.topologyRevision &&
              item.snapshot.navigationRevision === this.snapshot.navigationRevision &&
              item.key === this.snapshot.pagerKeys[this.snapshot.pagerIndex]) this.inputLocked = locked
          },
          onZoomedChange: (zoomed: boolean): void => {
            if (item.snapshot.topologyRevision === this.snapshot.topologyRevision &&
              item.snapshot.navigationRevision === this.snapshot.navigationRevision &&
              item.key === this.snapshot.pagerKeys[this.snapshot.pagerIndex]) {
              this.onZoomedChange(zoomed, this.snapshot.topologyRevision, this.snapshot.navigationRevision)
            }
          },
          onDecodedOriginal: this.onDecodedOriginal, onPresented: this.onPresented,
          onTap: this.onTap, onImageLongPress: this.onImageLongPress,
          onVisible: this.onVisible,
          onRetry: (slotId: number, requestId: number): void => {
            this.onRetry(this.snapshot.topologyRevision, item.key, slotId, requestId)
          },
          onNoticeAction: (slotId: number, requestId: number, noticeId: string): Promise<boolean> => {
            return this.onNoticeAction(this.snapshot.topologyRevision, this.snapshot.navigationRevision,
              item.key, slotId, requestId, noticeId)
          },
          onFailed: (_selectionId: number, slotId: number, requestId: number, fragment: ReaderFragment): void => {
            this.onFailed(this.snapshot.topologyRevision, item.key, slotId, requestId, fragment)
          },
        })
      // Keep the visible native viewport when its source pages are regrouped.
      }, (item: ReaderPagerRenderItem): string => readerElementKey(item.nativeKey))
    }
    .index(this.snapshot.pagerIndex)
    .itemSpace(this.nativeGap)
    .onContentDidScroll(this.mixedGaps ? this.scrollItem : undefined)
    .vertical(this.snapshot.policy.pagingAxis === 'vertical')
    .direction(this.snapshot.policy.pagingAxis !== 'vertical' && this.snapshot.policy.direction === 'rtl' ?
      Direction.Rtl : Direction.Ltr)
    // Window resources resolve after cached cells are created. Keep those cells
    // on the render tree so their Image branches decode before a swipe reveals them.
    .loop(false).indicator(false).cachedCount(this.snapshot.nativeCacheDepth, true)
    .maintainVisibleContentPosition(true)
    .disableSwipe(!this.active || this.snapshot.phase !== 'ready' || this.inputLocked)
    .width('100%').height('100%').id('rkit-native-pager')
    .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
      this.viewportWidth = Math.max(1, Number(size.width))
      this.viewportHeight = Math.max(1, Number(size.height))
      this.onViewportChange(this.viewportWidth, this.viewportHeight)
    })
    .onTouch((event: TouchEvent): void => { this.handleBoundaryTouch(event) })
    .onGestureSwipe((index: number, info: SwiperAnimationEvent): void => {
      this.noteNativeSwipe(index)
      if (index === this.snapshot.pagerIndex && this.boundaryTopology === this.snapshot.topologyRevision &&
        this.boundaryNavigation === this.snapshot.navigationRevision) {
        this.boundarySwipe.observeNative(info.currentOffset)
      }
      this.beginMotion()
    })
    .onAnimationStart((index: number, targetIndex: number): void => {
      this.claimNativeSwipe(index, targetIndex)
      this.beginMotion()
      if (this.active && this.gestureTopology === this.snapshot.topologyRevision &&
        this.gestureNavigation === this.snapshot.navigationRevision) {
        const turn = this.claimedTurn
        if (turn !== null && this.snapshot.policy.automaticPaging && this.snapshot.policy.layout === 'spread' &&
          Math.abs(targetIndex - this.snapshot.pagerIndex) === 1 && this.snapshot.nativeCacheDepth > 0 &&
          this.snapshot.pagerWindow.some((item: ReaderPagedItemSnapshot): boolean => item.index === targetIndex)) {
          this.warmClaimedSpread(turn)
        } else {
          this.onPrepareTarget(targetIndex, this.gestureTopology, this.gestureNavigation)
        }
      }
    })
    .onScrollStateChanged((state: ScrollState): void => {
      if (state !== ScrollState.Idle) this.entryTransition?.cancel()
      if (state === ScrollState.Idle) this.clearOffsets()
      this.moving = state !== ScrollState.Idle
    })
    .onAnimationEnd((index: number): void => {
      this.clearOffsets()
      this.finishNativeAnimation(index)
    })
    .onChange((index: number): void => { this.queueSelection(index) })
    // 9791242 keeps child geometry tied to the measured Swiper. Before that
    // first area callback, its 1x1 children cannot display their own feedback
    // (E078). Reuse the same feedback only during this measurement handoff;
    // never invent viewport dimensions or cover already drawable page pixels.
    if (this.viewportWidth <= 1 || this.viewportHeight <= 1) {
      ReaderEmptyPaper({ effects: this.imageEffects })
      ReaderImagePlaceholder({
        loadingInk: this.loadingInk,
        presentation: new ReaderImagePresentation(this.snapshot.frames[0] ?? null, '', this.entryTransition),
        frame: this.snapshot.frames[0] ?? null,
        entryTransition: this.entryTransition,
      })
    }
    }.width('100%').height('100%')
  }
}
