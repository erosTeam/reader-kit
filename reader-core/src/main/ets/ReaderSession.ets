import { ReaderUnitKey, ReaderUnit, ReaderPage } from './ReaderContent'
import { ReaderReadingAnchor } from './ReaderDisplayMap'
import { ReaderImageInformation, ReaderImageInformationSource } from './ReaderImageInformation'
import { ReaderImagePixelSize } from './ReaderImageHeaderProbe'
import { ReaderImageCropBounds, ReaderImageCropSource } from './ReaderImageCrop'
export { ReaderUnitKey, ReaderUnit, ReaderPage, ReaderThumbnail } from './ReaderContent'

export type ReaderAssetKind = 'original' | 'thumbnail'
/** Body-image quality is independent from the existing body/thumbnail kind. */
export type ReaderAssetVariant = 'default' | 'original' | 'enhanced' | 'translated'
export type ReaderProcessedAssetVariant = 'enhanced' | 'translated'

/** Host policy result for one source page; it carries no service or persistence ownership. */
export class ReaderVariantPreference {
  variant: ReaderProcessedAssetVariant | 'default'
  identity: string
  temporarilyDisabled: boolean

  constructor(variant: ReaderProcessedAssetVariant | 'default' = 'default', identity: string = '',
    temporarilyDisabled: boolean = false) {
    this.variant = variant
    this.identity = variant === 'default' ? '' : identity
    this.temporarilyDisabled = temporarilyDisabled
  }
}
export type ReaderPhase = 'idle' | 'catalog' | 'asset' | 'decoding' | 'displayed' | 'suppressed' | 'failed' | 'closed'

/** Host-classified acquisition failure. Core retains the code; UI may present the optional host text. */
export class ReaderAssetFailure {
  code: string
  title: string
  hint: string

  constructor(code: string, title: string = '', hint: string = '') {
    this.code = code.length > 0 ? code : 'reader_asset_failed'
    this.title = title
    this.hint = hint
  }

  copy(): ReaderAssetFailure {
    return new ReaderAssetFailure(this.code, this.title, this.hint)
  }
}

/** Host-owned acquisition semantics and localized copy, independent of resource decorators. */
export interface ReaderAssetFailureClassifier {
  classify(error: Error): ReaderAssetFailure
}

/** Host-authored replacement for content that must not be presented as a readable image. */
export class ReaderAssetNotice {
  id: string
  title: string
  message: string
  actionLabel: string
  previewUri: string

  constructor(id: string, title: string, message: string, actionLabel: string, previewUri: string = '') {
    this.id = id
    this.title = title
    this.message = message
    this.actionLabel = actionLabel
    this.previewUri = previewUri
  }

  copy(): ReaderAssetNotice {
    return new ReaderAssetNotice(this.id, this.title, this.message, this.actionLabel, this.previewUri)
  }
}

/** A consumer cancellation fence; adapters must separately declare transport support. */
export class ReaderCancellation {
  private cancelled: boolean = false
  private listeners: Array<() => void> = []

  cancel(): void {
    if (this.cancelled) return
    this.cancelled = true
    const listeners = this.listeners
    this.listeners = []
    listeners.forEach((listener: () => void): void => {
      try { listener() } catch (_error) {}
    })
  }
  isCancelled(): boolean { return this.cancelled }
  /** Hosts may detach an owned transport or processor immediately; the returned function removes the hook. */
  onCancel(listener: () => void): () => void {
    if (this.cancelled) {
      try { listener() } catch (_error) {}
      return (): void => {}
    }
    this.listeners.push(listener)
    let active: boolean = true
    return (): void => {
      if (!active) return
      active = false
      const index = this.listeners.indexOf(listener)
      if (index >= 0) this.listeners.splice(index, 1)
    }
  }
  check(): void {
    if (this.cancelled) throw new Error('reader_request_cancelled')
  }
}

/**
 * File/URI ownership belongs to the provider. The URI content must remain immutable
 * until release(): ArkUI may keep decoding it after a replacement request begins.
 * Releasing a reader never deletes a host-owned download.
 */
export class ReaderAsset {
  uri: string
  /** Source captured for an explicit user export. Defaults to the displayed URI. */
  saveUri: string
  /** Actual file dimensions, when already known by the asset provider. */
  pixelSize: ReaderImagePixelSize | null = null
  /** Opt-in for archive originals whose native JPEG decode can stall system VSync. */
  preferSharedMemoryDecode: boolean = false
  crop: ReaderImageCropSource | null = null
  originalAvailable: boolean = false
  notice: ReaderAssetNotice | null = null
  private released: boolean = false
  private releaseResource: () => void
  private presented: boolean = false
  private presentResource: () => void
  private noticeAction: (() => Promise<boolean>) | null = null
  private noticeActionRunning: boolean = false

  information: ReaderImageInformationSource | null

  constructor(uri: string, releaseResource: () => void = () => {},
    information: ReaderImageInformationSource | null = null, presentResource: () => void = () => {}) {
    this.uri = uri
    this.saveUri = uri
    this.releaseResource = releaseResource
    this.information = information
    this.presentResource = presentResource
  }

  /** Reports the first successful native presentation to the provider. */
  present(): void {
    if (this.released || this.presented) return
    this.presented = true
    this.presentResource()
  }

  /** The provider owns the action and persistence; the session only stale-guards and reloads on success. */
  setNotice(notice: ReaderAssetNotice, action: () => Promise<boolean>): void {
    this.notice = notice.copy()
    this.noticeAction = action
  }

  async resolveNotice(): Promise<boolean> {
    if (this.released || this.notice === null || this.noticeAction === null || this.noticeActionRunning) return false
    this.noticeActionRunning = true
    try {
      return await this.noticeAction()
    } finally {
      this.noticeActionRunning = false
    }
  }

  release(): void {
    if (this.released) return
    this.released = true
    this.releaseResource()
  }
}

export interface ReaderCatalog {
  /** Speculative opens can fetch a catalog but cannot request host interaction. */
  open(key: ReaderUnitKey, cancellation: ReaderCancellation, interactive?: boolean): Promise<ReaderUnit>
  page(unit: ReaderUnit, index: number, cancellation: ReaderCancellation): Promise<ReaderPage>
  /** Known original dimensions from the already loaded catalog, with no I/O. */
  spreadMetadata?(unit: ReaderUnit): ReaderPage[]
  adjacent(unit: ReaderUnit, direction: 'next' | 'previous'): ReaderUnitKey | null
}

export interface ReaderAssetProvider {
  informationSupported?: boolean
  /** D1 exposes existing service limits instead of claiming detached requests were aborted. */
  cancellationMode: 'consumer-only' | 'transport'
  /** Optional transport progress: real received/total bytes while the asset phase is active. */
  load(page: ReaderPage, kind: ReaderAssetKind, cancellation: ReaderCancellation, forceReload: boolean,
    onProgress?: (loaded: number, total: number) => void): Promise<ReaderAsset>
  /** Resolve only; failure must not replace the currently displayed default image. */
  prepareOriginal?(page: ReaderPage, cancellation: ReaderCancellation): Promise<ReaderOriginalAssetPlan>
  /** Host processing stays outside reader-kit; resolution failure leaves the current body untouched. */
  prepareVariant?(page: ReaderPage, variant: ReaderProcessedAssetVariant, identity: string,
    cancellation: ReaderCancellation): Promise<ReaderVariantAssetPlan>
}

/**
 * Optional host-owned cache warmer. reader-kit selects bounded future source
 * pages, while the host keeps transport, cache lifetime and persistence policy.
 * A successful return is cache readiness only and never presentation evidence.
 */
export interface ReaderPreloadHost {
  preload(page: ReaderPage, cancellation: ReaderCancellation): Promise<void>
  /** Optional verified adjacency only. A zero depth prepares only the first
   * adjacent unit's page list. Positive depths warm up to that many source
   * pages. Neither operation selects the unit or publishes reading progress. */
  preloadNextUnit?(unit: ReaderUnit, depth: number, cancellation: ReaderCancellation,
    onPrepared?: (unit: ReaderUnit, indexes: number[], precedingPages: number) => void): Promise<void>
}

/**
 * Optional host bridge for an automatic-reading target. Unlike cache warming,
 * it returns the refreshed body-source fact so the shared session can publish
 * it without treating a thumbnail as a decoded or resolved body image.
 */
export interface ReaderAutoReadSourceHost {
  prepareAutoReadSource(page: ReaderPage, cancellation: ReaderCancellation): Promise<ReaderPage>
}

/** A host-owned resolved recipe, not a downloaded asset or a persistent reader preference. */
export interface ReaderOriginalAssetPlan {
  page: ReaderPage
  variant?: 'original'
  load(cancellation: ReaderCancellation, forceReload: boolean,
    onProgress?: (loaded: number, total: number) => void): Promise<ReaderAsset>
}

/** A host-owned, already resolved enhanced or translated recipe for one exact source page. */
export interface ReaderVariantAssetPlan {
  page: ReaderPage
  variant: ReaderProcessedAssetVariant
  /** Exact host processing identity, including every setting that can change the output. */
  identity: string
  /** Release an unused recipe; loaded assets retain their own independent lifetime. */
  release?(): void
  load(cancellation: ReaderCancellation, forceReload: boolean,
    onProgress?: (loaded: number, total: number) => void): Promise<ReaderAsset>
}

export type ReaderResolvedAssetPlan = ReaderOriginalAssetPlan | ReaderVariantAssetPlan

export class ReaderSnapshot {
  phase: ReaderPhase = 'idle'
  unit: ReaderUnit | null = null
  page: ReaderPage | null = null
  sourceIndex: number = 0
  kind: ReaderAssetKind = 'original'
  variant: ReaderAssetVariant = 'default'
  variantIdentity: string = ''
  originalAvailable: boolean = false
  uri: string = ''
  /** Host-selected export source; may intentionally differ from the rendered URI. */
  saveUri: string = ''
  /** Previous displayed pixels kept below an exact in-place replacement. */
  retainedUri: string = ''
  retainedAssetRequestId: number = 0
  /** File pixels are independent of chapter geometry and source-page metadata. */
  pixelSize: ReaderImagePixelSize | null = null
  retainedPixelSize: ReaderImagePixelSize | null = null
  preferSharedMemoryDecode: boolean = false
  retainedPreferSharedMemoryDecode: boolean = false
  /** Increments only when a retained candidate is promoted to the foreground claim. */
  visualRevision: number = 0
  requestId: number = 0
  /** Real transport bytes for the in-flight asset request; 0/0 means unknown (never faked). */
  loadProgressLoaded: number = 0
  loadProgressTotal: number = 0
  /** Identity of uri/page, retained while a different unit is only being prepared. */
  assetRequestId: number = 0
  /** Only the viewport follows a same-page enhancement swap. Decode receipts still use assetRequestId. */
  zoomOriginRequestId?: number
  informationAvailable: boolean = false
  notice: ReaderAssetNotice | null = null
  error: string = ''
  failure: ReaderAssetFailure | null = null
  canPreviousUnit: boolean = false
  canNextUnit: boolean = false
  /** Last UI-observed ORIGINAL, possibly from the previous unit while preparing a new one. */
  presentedAnchor: ReaderReadingAnchor | null = null
  presentedRequestId: number = 0

  /** Displayed pixels can belong to the previous epoch while their replacement loads. */
  isAssetLoading(): boolean {
    return this.phase === 'idle' || this.phase === 'asset' || this.phase === 'decoding' ||
      (this.phase === 'displayed' && this.requestId !== this.assetRequestId)
  }

  /** Transport may continue while a prior image remains readable. */
  hasDisplayedPixels(): boolean {
    return (this.phase === 'displayed' && this.uri.length > 0 && this.assetRequestId > 0) ||
      (this.retainedUri.length > 0 && this.retainedAssetRequestId > 0)
  }

  /** The placeholder shares the image's presentation lifetime, not processing-queue lifetime. */
  needsImagePlaceholder(): boolean {
    return this.isAssetLoading() && !this.hasDisplayedPixels()
  }

  copy(page: ReaderPage | null = this.page): ReaderSnapshot {
    const value = new ReaderSnapshot()
    value.phase = this.phase
    value.unit = this.unit === null ? null : this.unit.copy()
    value.page = page === null ? null : page.copy()
    value.sourceIndex = this.sourceIndex
    value.kind = this.kind
    value.variant = this.variant
    value.variantIdentity = this.variantIdentity
    value.originalAvailable = this.originalAvailable
    value.uri = this.uri
    value.saveUri = this.saveUri
    value.retainedUri = this.retainedUri
    value.retainedAssetRequestId = this.retainedAssetRequestId
    value.pixelSize = this.pixelSize
    value.retainedPixelSize = this.retainedPixelSize
    value.preferSharedMemoryDecode = this.preferSharedMemoryDecode
    value.retainedPreferSharedMemoryDecode = this.retainedPreferSharedMemoryDecode
    value.visualRevision = this.visualRevision
    value.requestId = this.requestId
    value.loadProgressLoaded = this.loadProgressLoaded
    value.loadProgressTotal = this.loadProgressTotal
    value.assetRequestId = this.assetRequestId
    value.zoomOriginRequestId = this.zoomOriginRequestId
    value.informationAvailable = this.informationAvailable
    value.notice = this.notice === null ? null : this.notice.copy()
    value.error = this.error
    value.failure = this.failure === null ? null : this.failure.copy()
    value.canPreviousUnit = this.canPreviousUnit
    value.canNextUnit = this.canNextUnit
    value.presentedAnchor = this.presentedAnchor === null ? null : this.presentedAnchor.copy()
    value.presentedRequestId = this.presentedRequestId
    return value
  }
}

/**
 * D1 read-only session: deliberately has no settings/progress/tracker persistence port.
 * Commands select content; only a matching native-image callback marks it displayed.
 */
export class ReaderSession {
  private readonly catalog: ReaderCatalog
  private readonly assets: ReaderAssetProvider
  private readonly failures: ReaderAssetFailureClassifier | null
  private state: ReaderSnapshot = new ReaderSnapshot()
  private listener: ((snapshot: ReaderSnapshot) => void) | null = null
  private cancellation: ReaderCancellation = new ReaderCancellation()
  private asset: ReaderAsset | null = null
  private retiredAsset: ReaderAsset | null = null
  private reusableDefaultAsset: ReaderAsset | null = null
  private decodedAssetRequestId: number = 0
  private originalPlan: ReaderResolvedAssetPlan | null = null
  private epoch: number = 0
  private disposed: boolean = false
  private pendingUnit: ReaderUnitKey | null = null
  private pendingIndex: number = 0
  private viewportActive: boolean = false

  constructor(catalog: ReaderCatalog, assets: ReaderAssetProvider,
    failures: ReaderAssetFailureClassifier | null = null) {
    this.catalog = catalog
    this.assets = assets
    this.failures = failures
  }

  subscribe(listener: (snapshot: ReaderSnapshot) => void): void {
    this.listener = listener
    listener(this.snapshot())
  }

  snapshot(page?: ReaderPage): ReaderSnapshot {
    // The paged catalog can refine this source page while the same asset is
    // mounted. Project the detached current metadata directly into the frame.
    const value = this.state.copy(this.state.page === null ? null : page ?? this.state.page)
    const size = this.asset?.pixelSize
    const retained = this.retiredAsset?.pixelSize
    value.pixelSize = size != null ? { width: size.width, height: size.height } : null
    value.retainedPixelSize = retained != null ? { width: retained.width, height: retained.height } : null
    value.preferSharedMemoryDecode = this.asset?.preferSharedMemoryDecode ?? false
    value.retainedPreferSharedMemoryDecode = this.retiredAsset?.preferSharedMemoryDecode ?? false
    return value
  }

  /** Validation for a native receipt does not need a detached render snapshot. */
  hasAssetRequest(requestId: number): boolean {
    return requestId > 0 && this.state.assetRequestId === requestId
  }

  displayedOriginalKey(requestId: number): string | null {
    if (!this.hasAssetRequest(requestId) || this.state.phase !== 'displayed' || this.state.kind !== 'original') return null
    return this.state.page?.key ?? null
  }

  /** Native decode can expose pixels before the composed-frame receipt. Keep
   * that lease across a fast replacement without inventing displayed progress. */
  reportDecoded(requestId: number): void {
    if (!this.current(requestId) || requestId !== this.state.assetRequestId || this.asset === null ||
      (this.state.phase !== 'decoding' && this.state.phase !== 'displayed')) return
    this.decodedAssetRequestId = requestId
  }

  /** Discard an unpresented enhanced/translated replacement while retaining the displayed fallback. */
  cancelRetainedProcessedReplacement(): boolean {
    const target = this.originalPlan
    if ((target?.variant !== 'enhanced' && target?.variant !== 'translated') ||
      this.state.phase !== 'displayed' || this.state.requestId === this.state.assetRequestId) return false
    this.cancellation.cancel()
    this.epoch += 1
    // The retained fallback is still the displayed asset. Give it the newly
    // current request identity as well: the cancelled candidate must fail its
    // epoch fence, while crop and image-information reads remain eligible for
    // the fallback that stayed on screen.
    this.state.requestId = this.epoch
    if (target.variant === 'enhanced') {
      this.state.zoomOriginRequestId = this.state.zoomOriginRequestId ?? this.state.assetRequestId
    } else {
      this.state.zoomOriginRequestId = undefined
    }
    this.state.assetRequestId = this.epoch
    this.originalPlan = null
    this.emit()
    return true
  }

  async imageCrop(requestId: number): Promise<ReaderImageCropBounds | null> {
    const asset = this.asset
    const eligible = (): boolean => this.current(requestId) && this.state.assetRequestId === requestId &&
      this.asset === asset && this.state.kind === 'original' &&
      (this.state.phase === 'decoding' || this.state.phase === 'displayed')
    if (asset === null || asset.crop === null || !eligible()) return null
    try {
      const bounds = await asset.crop.read()
      return eligible() ? bounds.copy() : null
    } catch (_error) {
      return null
    }
  }
  async imageInformation(requestId: number): Promise<ReaderImageInformation | null> {
    const asset = this.asset
    if (!this.current(requestId) || this.state.phase !== 'displayed' || this.state.kind !== 'original' ||
      this.state.assetRequestId !== requestId || asset?.information === null || asset === null) return null
    try {
      const information = await asset.information.read()
      return this.current(requestId) && this.asset === asset && this.state.phase === 'displayed'
        ? information.copy() : null
    } catch (_error) {
      // Metadata failure is not an image load failure.
      return null
    }
  }

  async resolveNotice(requestId: number, noticeId: string): Promise<boolean> {
    const asset = this.asset
    const index = this.state.sourceIndex
    const kind = this.state.kind
    const plan = this.originalPlan
    const eligible = (): boolean => this.current(requestId) && this.state.assetRequestId === requestId &&
      this.asset === asset && this.state.phase === 'suppressed' && this.state.notice?.id === noticeId
    if (asset === null || !eligible()) return false
    let resolved: boolean = false
    try {
      resolved = await asset.resolveNotice()
    } catch (_error) {
      return false
    }
    if (!resolved || !eligible()) return false
    await this.show(index, kind, true, plan)
    return true
  }
  cancellationMode(): string { return this.assets.cancellationMode }
  setViewportActive(active: boolean): void { this.viewportActive = !this.disposed && active }

  private emit(): void {
    if (this.listener !== null) this.listener(this.snapshot())
  }

  private begin(): number {
    this.cancellation.cancel()
    this.cancellation = new ReaderCancellation()
    this.epoch += 1
    this.state.requestId = this.epoch
    this.state.error = ''
    this.state.failure = null
    return this.epoch
  }

  private current(epoch: number): boolean {
    return !this.disposed && epoch === this.epoch
  }

  async open(key: ReaderUnitKey, index: number = 0): Promise<void> {
    if (this.disposed) return
    const epoch = this.begin()
    const cancellation = this.cancellation
    const requestedKey = key.copy()
    this.pendingUnit = requestedKey
    this.pendingIndex = index
    this.state.phase = 'catalog'
    this.emit()
    try {
      const unit = (await this.catalog.open(requestedKey.copy(), cancellation)).copy()
      if (!this.current(epoch)) return
      if (!unit.key.equals(requestedKey) || !Number.isInteger(unit.pageCount) || unit.pageCount < 1) {
        throw new Error('reader_catalog_unavailable')
      }
      this.state.unit = unit
      this.pendingUnit = null
      this.state.canPreviousUnit = this.catalog.adjacent(unit, 'previous') !== null
      this.state.canNextUnit = this.catalog.adjacent(unit, 'next') !== null
      await this.load(unit, this.boundedIndex(index, unit), 'original', epoch, cancellation)
    } catch (_error) {
      this.fail(epoch, 'reader_catalog_failed')
    }
  }

  async show(index: number, kind: ReaderAssetKind = 'original', forceReload: boolean = false,
    assetPlan: ReaderResolvedAssetPlan | null = null): Promise<void> {
    if (this.disposed || this.state.unit === null) return
    const unit = this.state.unit
    this.pendingUnit = null
    const epoch = this.begin()
    await this.load(unit, this.boundedIndex(index, unit), kind, epoch, this.cancellation, forceReload, assetPlan)
  }

  /** Asset slot entry for an already prepared catalog; does not reopen the host unit. */
  async openPrepared(unit: ReaderUnit, index: number, kind: ReaderAssetKind,
    assetPlan: ReaderResolvedAssetPlan | null = null): Promise<void> {
    if (this.disposed) return
    if (!Number.isSafeInteger(unit.pageCount) || unit.pageCount < 1) throw new Error('reader_catalog_unavailable')
    const epoch = this.begin()
    this.pendingUnit = null
    this.state.unit = unit.copy()
    await this.load(this.state.unit, this.boundedIndex(index, unit), kind, epoch, this.cancellation, false, assetPlan)
  }

  async switchUnit(direction: 'next' | 'previous'): Promise<void> {
    if (this.disposed || this.state.unit === null) return
    const target = this.catalog.adjacent(this.state.unit, direction)
    if (target !== null) await this.open(target)
  }

  async retry(): Promise<void> {
    if (this.pendingUnit !== null) {
      await this.open(this.pendingUnit, this.pendingIndex)
    } else {
      await this.show(this.state.sourceIndex, this.state.kind, true, this.originalPlan)
    }
  }

  private boundedIndex(index: number, unit: ReaderUnit): number {
    const safe = Number.isFinite(index) ? Math.floor(index) : 0
    return Math.max(0, Math.min(unit.pageCount - 1, safe))
  }

  private async load(
    unit: ReaderUnit, index: number, kind: ReaderAssetKind,
    epoch: number, cancellation: ReaderCancellation, forceReload: boolean = false,
    assetPlan: ReaderResolvedAssetPlan | null = null,
  ): Promise<void> {
    const targetVariantPlan = kind === 'original' ? assetPlan : null
    // A cached derivative may supersede a source reload before native decode.
    // Keep the last presented lease/epoch through that chain: dropping it can
    // retarget the stable Image to the same URI without a new native callback.
    const retainingReplacement = this.state.phase === 'decoding' && this.retiredAsset !== null &&
      this.state.retainedUri.length > 0 && this.state.retainedAssetRequestId > 0
    const decodedOriginal = this.state.phase === 'decoding' && this.state.assetRequestId > 0 &&
      this.decodedAssetRequestId === this.state.assetRequestId
    const hasPresentedAsset = (this.state.phase === 'displayed' || retainingReplacement || decodedOriginal) && this.asset !== null
    const isReplacingVariant = this.originalPlan !== targetVariantPlan &&
      this.state.unit !== null && this.state.unit.key.equals(unit.key) && this.state.sourceIndex === index &&
      this.state.kind === kind && hasPresentedAsset
    const retainDisplayed = (forceReload || isReplacingVariant) && hasPresentedAsset && this.state.unit !== null &&
      this.state.unit.key.equals(unit.key) && this.state.sourceIndex === index && this.state.kind === kind
    this.originalPlan = kind === 'original' ? assetPlan : null
    const variant: ReaderAssetVariant = this.originalPlan?.variant ?? (this.originalPlan === null ? 'default' : 'original')
    const variantIdentity: string = this.originalPlan?.variant === 'enhanced' || this.originalPlan?.variant === 'translated'
      ? this.originalPlan.identity : ''
    if (forceReload || !retainDisplayed || (variant !== 'enhanced' && variant !== 'default')) this.clearReusableDefault()
    if (!retainDisplayed) {
      this.state.phase = 'asset'
      this.state.loadProgressLoaded = 0
      this.state.loadProgressTotal = 0
      this.state.sourceIndex = index
      this.state.kind = kind
      this.state.variant = variant
      this.state.variantIdentity = variantIdentity
      this.state.originalAvailable = false
      this.state.page = null
      this.state.informationAvailable = false
      this.state.notice = null
      this.state.uri = ''
      this.state.saveUri = ''
      this.state.retainedUri = ''
      this.state.retainedAssetRequestId = 0
      this.state.assetRequestId = 0
      this.state.zoomOriginRequestId = undefined
      this.releaseRetiredAsset()
      this.releaseAsset()
      this.emit()
    } else {
      // Publish acquisition without changing the displayed source or its lease.
      this.state.loadProgressLoaded = 0
      this.state.loadProgressTotal = 0
      this.emit()
    }
    const reportProgress = (loaded: number, total: number): void => {
      if (this.disposed || epoch !== this.epoch ||
        (this.state.phase !== 'asset' && !(retainDisplayed && this.state.phase === 'displayed'))) return
      if (!Number.isFinite(loaded) || !Number.isFinite(total) || loaded < 0 || total <= 0) return
      if (this.state.loadProgressLoaded === loaded && this.state.loadProgressTotal === total) return
      this.state.loadProgressLoaded = loaded
      this.state.loadProgressTotal = total
      this.emit()
    }
    try {
      const page = (await this.catalog.page(unit.copy(), index, cancellation)).copy()
      if (!this.current(epoch)) return
      if (!page.unit.equals(unit.key) || page.sourceIndex !== index || page.key.length === 0) {
        throw new Error('reader_page_identity_mismatch')
      }
      if (!retainDisplayed) {
        this.state.page = page
        this.emit()
      }
      const plan = this.originalPlan
      if (plan !== null && (!plan.page.unit.equals(page.unit) || plan.page.key !== page.key ||
        plan.page.sourceIndex !== page.sourceIndex)) throw new Error('reader_original_plan_identity_mismatch')
      const samePage = retainDisplayed && this.state.page?.key === page.key
      if (!samePage) this.clearReusableDefault()
      // Keep one source-file lease in this native slot for temporary enhancement
      // switches. The existing decode and composed-frame handoff still owns pixels.
      const reusable = plan === null && this.reusableDefaultAsset !== this.asset &&
        this.reusableDefaultAsset !== this.retiredAsset ? this.reusableDefaultAsset : null
      const asset = reusable ?? (plan === null ? await this.assets.load(page.copy(), kind, cancellation, forceReload, reportProgress) :
        await plan.load(cancellation, forceReload, reportProgress))
      if (!this.current(epoch)) {
        asset.release()
        return
      }
      if (asset.uri.length === 0 && asset.notice === null) {
        asset.release()
        throw new Error('reader_empty_asset')
      }
      if (retainDisplayed) {
        if (!forceReload && samePage && !retainingReplacement && variant === 'enhanced' &&
          this.state.variant === 'default' && this.state.phase === 'displayed') {
          this.clearReusableDefault()
          this.reusableDefaultAsset = this.asset
        }
        // Double-buffer against the most recently displayed native source. A
        // consecutive replacement must retain the source that actually owned
        // the immediately preceding frame, not an older fallback whose Image
        // node has already left the active presentation chain.
        if (retainingReplacement) {
          // The current asset never presented; it cannot replace the fallback.
          this.releaseAsset()
        } else {
          this.releaseRetiredAsset()
          this.retiredAsset = this.asset
          this.state.retainedUri = this.state.uri
          this.state.retainedAssetRequestId = this.state.assetRequestId
        }
      }
      const previous = this.state.variant
      const comparing = samePage && !forceReload && asset.notice === null &&
        (variant === 'enhanced' || previous === 'enhanced') && variant !== 'translated' && previous !== 'translated'
      this.state.zoomOriginRequestId = comparing
        ? this.state.zoomOriginRequestId ?? this.state.assetRequestId : undefined
      this.asset = asset
      this.state.sourceIndex = index
      this.state.kind = kind
      this.state.variant = variant
      this.state.variantIdentity = variantIdentity
      this.state.page = page
      this.state.uri = asset.uri
      this.state.saveUri = asset.saveUri.length > 0 ? asset.saveUri : asset.uri
      this.state.informationAvailable = asset.information !== null
      this.state.notice = asset.notice === null ? null : asset.notice.copy()
      this.state.originalAvailable = this.state.variant === 'original' || asset.originalAvailable
      this.state.assetRequestId = epoch
      this.state.phase = asset.notice === null ? 'decoding' : 'suppressed'
      if (asset.notice !== null) {
        this.releaseRetiredAsset()
        this.state.retainedUri = ''
        this.state.retainedAssetRequestId = 0
      }
      this.emit()
    } catch (error) {
      const failure = this.classifyFailure('reader_asset_failed', error as Error)
      this.fail(epoch, failure.code, failure)
    }
  }

  /**
   * Single host-owned classification port for every failure the panel can present:
   * acquisition errors carry their real Error; decode/render failures pass a
   * synthetic one so the host can still supply localized copy.
   */
  private classifyFailure(fallbackCode: string, error: Error | null = null): ReaderAssetFailure {
    return this.failures?.classify(error ?? new Error(fallbackCode)) ??
      new ReaderAssetFailure(fallbackCode)
  }

  reportPresentation(requestId: number, success: boolean): void {
    if (!this.current(requestId) || requestId !== this.state.assetRequestId || this.state.phase !== 'decoding') return
    if (success) {
      this.asset?.present()
      // The candidate has survived one composed frame. Retire the fallback now
      // so the cell returns to its single stable Image site before another
      // exact reload; otherwise the conditional candidate site is reused and
      // ArkUI can compose an empty second replacement for the same page.
      this.releaseRetiredAsset()
      this.state.retainedUri = ''
      this.state.retainedAssetRequestId = 0
    }
    this.state.phase = success ? 'displayed' : 'failed'
    this.state.error = success ? '' : 'reader_decode_failed'
    // A decode failure is a host-presentable failure too: use the same
    // classification port so the panel can show host-owned copy.
    this.state.failure = success ? null : this.classifyFailure('reader_decode_failed')
    if (!success) {
      this.releaseRetiredAsset()
      this.state.retainedUri = ''
      this.state.retainedAssetRequestId = 0
    }
    this.emit()
  }

  /** A current viewport node can fail while reusing an already decoded asset. */
  reportRenderFailure(requestId: number): void {
    if (!this.current(requestId) || requestId !== this.state.assetRequestId ||
      (this.state.phase !== 'displayed' && this.state.phase !== 'decoding')) return
    this.state.phase = 'failed'
    this.state.error = 'reader_decode_failed'
    this.state.failure = this.classifyFailure('reader_decode_failed')
    this.releaseRetiredAsset()
    this.state.retainedUri = ''
    this.state.retainedAssetRequestId = 0
    this.emit()
  }

  /**
   * Single-original viewport observation, separate from asset/decode completion.
   * D1's contain surface reports its fully visible original at top-center.
   * This is an in-memory observation only, not persistence or unit completion.
   */
  reportVisiblePosition(requestId: number, pageKey: string, x: number, y: number): void {
    const page = this.state.page
    if (!this.viewportActive || !this.current(requestId) || requestId !== this.state.assetRequestId ||
      this.state.phase !== 'displayed' || this.state.kind !== 'original' ||
      page === null || page.key !== pageKey || !Number.isFinite(x) || !Number.isFinite(y) ||
      x < 0 || x > 1 || y < 0 || y > 1) return
    const previous = this.state.presentedAnchor
    if (this.state.presentedRequestId === requestId && previous !== null && previous.x === x && previous.y === y) return
    this.state.presentedAnchor = new ReaderReadingAnchor(page.unit, page.key, page.sourceIndex, x, y)
    this.state.presentedRequestId = requestId
    this.emit()
  }

  private fail(epoch: number, code: string, failure: ReaderAssetFailure | null = null): void {
    if (!this.current(epoch)) return
    this.state.phase = 'failed'
    this.state.error = code
    this.state.failure = failure === null ? null : failure.copy()
    this.state.notice = null
    if (this.originalPlan !== null) {
      this.state.variant = this.originalPlan.variant ?? 'original'
      this.state.variantIdentity = this.originalPlan.variant === 'enhanced' || this.originalPlan.variant === 'translated'
        ? (this.originalPlan as ReaderVariantAssetPlan).identity : ''
    }
    this.releaseRetiredAsset()
    this.state.retainedUri = ''
    this.state.retainedAssetRequestId = 0
    this.emit()
  }

  private releaseAsset(): void {
    if (this.asset !== this.reusableDefaultAsset) this.asset?.release()
    this.asset = null
  }

  private releaseRetiredAsset(): void {
    if (this.retiredAsset !== this.reusableDefaultAsset) this.retiredAsset?.release()
    this.retiredAsset = null
  }

  private clearReusableDefault(): void {
    const cached = this.reusableDefaultAsset
    this.reusableDefaultAsset = null
    if (cached !== this.asset && cached !== this.retiredAsset) cached?.release()
  }

  close(): void {
    if (this.disposed) return
    this.disposed = true
    this.viewportActive = false
    this.cancellation.cancel()
    this.epoch += 1
    this.clearReusableDefault()
    this.releaseRetiredAsset()
    this.releaseAsset()
    this.originalPlan = null
    this.state.phase = 'closed'
    this.state.informationAvailable = false
    this.state.notice = null
    this.state.uri = ''
    this.state.saveUri = ''
    this.state.retainedUri = ''
    this.state.retainedAssetRequestId = 0
    this.state.assetRequestId = 0
    this.state.zoomOriginRequestId = undefined
    this.emit()
    this.listener = null
  }
}
