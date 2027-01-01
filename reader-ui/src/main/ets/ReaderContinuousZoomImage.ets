import { ReaderPaperLayer, ReaderPaperStrip } from './ReaderPaperSheet'
import { ReaderImageEffects, usesFullscreenPaperTexture } from './ReaderImageEffects'
import { ReaderPagedFrame, ReaderFragment, ReaderViewportGeometry, ReaderViewportTransform } from '@reader-kit/core'
import { ReaderPagedDecode, ReaderPagedImage } from './ReaderPagedViewport'
import { ReaderImagePressFeedback, READER_DOUBLE_TAP_ZOOM_DURATION_MS, READER_IMAGE_LONG_PRESS_MS, ReaderTapSequence } from './ReaderTapSequence'
import { ReaderTapArbiter, ReaderTapPoint } from './ReaderTapArbiter'
import { ReaderEntryTransition } from './ReaderEntryTransition'
import { ReaderContinuousEntryPosition } from './ReaderContinuousEntryPosition'
import { ReaderZoomResetCommand } from './ReaderZoomResetCommand'
import { readerRetainedFrame } from './ReaderRetainedFrame'

/** Image interaction only. The parent List owns scrolling, stacking and visible-position reporting. */
@ComponentV2
export struct ReaderContinuousZoomImage {
  @Param paper: ReaderPaperStrip | undefined = undefined
  @Param raised: ReaderPaperStrip | undefined = undefined
  @Param imageEffects: ReaderImageEffects = new ReaderImageEffects()
  @Param imageInterpolation: ImageInterpolation = ImageInterpolation.Low
  @Param imagePressFeedback: ReaderImagePressFeedback | null = null
  @Param doubleTapEnabled: boolean = true
  @Param ignoreHeldTap: boolean = false
  @Param doubleTapIntervalMs: number = 300
  @Param entryTransition: ReaderEntryTransition | null = null
  @Param entryPosition: ReaderContinuousEntryPosition | null = null
  @Require @Param frame: ReaderPagedFrame
  @Require @Param navigation: number
  @Require @Param imageWidth: number
  @Require @Param imageHeight: number
  @Param rotateClockwise: boolean = false
  @Require @Param active: boolean
  @Require @Param interactionAllowed: boolean
  @Param zoomResetCommand: ReaderZoomResetCommand | null = null
  @Event onTap: (windowX: number, windowY: number) => void = () => {}
  @Param onImageLongPress: ((x: number, y: number, slot: number, request: number, scale?: number) => boolean) | undefined = undefined
  @Event onLock: (identity: string, locked: boolean) => void = () => {}
  @Event onZoomedChange: (identity: string, zoomed: boolean) => void = () => {}
  @Event onDecodedOriginal: (identity: string) => void = () => {}
  @Event onPresented: (slot: number, request: number, success: boolean, width: number, height: number) => void = () => {}
  @Event onFailed: (slot: number, request: number, fragment: ReaderFragment) => void = () => {}
  @Local private imageTransform: ReaderViewportTransform = new ReaderViewportTransform()
  @Local private animating: boolean = false
  @Local private retainedFrameValue: ReaderPagedFrame | null = null
  private componentWidth: number = 1
  private componentHeight: number = 1
  private measuredImageHeight: number = 1
  private identity: string = ''
  private publishedIdentity: string = ''
  private publishedLock: boolean = false
  private animationTimer: number = 0
  private pinching: boolean = false
  private panning: boolean = false
  private pinchAdjusted: boolean = false
  private gestureIdentity: string = ''
  private gestureStart: ReaderViewportTransform = new ReaderViewportTransform()
  private pinchX: number = 0
  private pinchY: number = 0
  private tapSequence: ReaderTapSequence = new ReaderTapSequence()
  private tapIdentity: string = ''
  private tapArbiter: ReaderTapArbiter = new ReaderTapArbiter(
    (point: ReaderTapPoint): void => {
      if (this.canTap() && this.tapIdentity === this.tapOwnerIdentity()) this.onTap(point.windowX, point.windowY)
    },
    (point: ReaderTapPoint): void => {
      if (this.tapIdentity === this.tapOwnerIdentity()) this.doubleTapAt(point.x, point.y)
    })
  private lastZoomResetSerial: number = 0

  // Only neighbouring clips read this copy. The raised sheet and both
  // image variants below consume the very same imageTransform.
  @Monitor('imageTransform', 'paper', 'imageEffects')
  private syncPaperMotion(): void {
    if (this.paper !== undefined && usesFullscreenPaperTexture(this.imageEffects)) {
      this.paper.motion = this.imageTransform
    }
  }

  @Monitor('doubleTapEnabled', 'doubleTapIntervalMs')
  onTapPreferenceChanged(): void { this.tapArbiter.cancel() }

  aboutToAppear(): void {
    this.lastZoomResetSerial = this.zoomResetCommand?.serial ?? 0
    this.onContentChanged()
  }

  aboutToDisappear(): void {
    this.tapArbiter.cancel()
    this.cancelMotion()
    this.onLock(this.identity, false)
    this.onZoomedChange(this.identity, false)
  }

  @Monitor('frame', 'navigation', 'active', 'interactionAllowed', 'rotateClockwise')
  onContentChanged(): void {
    this.retainedFrameValue = readerRetainedFrame(this.frame, this.retainedFrameValue)
    const asset = this.frame.asset
    const identity = `${this.navigation}:${this.frame.slotId}:${asset.zoomOriginRequestId ?? asset.assetRequestId}:${this.rotateClockwise}`
    if (!this.active || (this.tapIdentity.length > 0 && this.tapIdentity !== this.tapOwnerIdentity())) {
      this.tapArbiter.cancel()
    }
    if (identity !== this.identity || (asset.phase !== 'displayed' &&
      !(asset.phase === 'decoding' && asset.zoomOriginRequestId !== undefined && asset.retainedAssetRequestId > 0))) {
      if (this.identity.length > 0) this.onLock(this.identity, false)
      this.cancelMotion()
      this.identity = identity
      this.imageTransform = new ReaderViewportTransform()
      this.pinchAdjusted = false
    } else if (!this.active || !this.interactionAllowed) {
      // Suspend unfinished gestures, but retain a settled zoom over Home/resume.
      this.cancelMotion()
      this.imageTransform = this.imageTransform.settled(this.geometry())
    }
    this.publishLock()
    this.publishZoomed()
  }

  private geometry(): ReaderViewportGeometry {
    const page = this.frame.asset.page
    const pixels = this.frame.asset.kind === 'original'
      ? (this.rotateClockwise ? (page?.height ?? 0) * this.frame.crop.region(this.frame.part).height :
        (page?.width ?? 0) * this.frame.crop.region(this.frame.part).width) :
      (this.rotateClockwise ? page?.thumbnail.height ?? 0 : page?.thumbnail.width ?? 0)
    return new ReaderViewportGeometry(this.componentWidth, this.componentHeight, this.componentWidth, this.measuredImageHeight,
      pixels > 0 ? pixels / this.componentWidth : 2)
  }

  private tapOwnerIdentity(): string {
    // A tap belongs to this row/navigation, not to a download/decode epoch.
    return `${this.navigation}:${this.frame.slotId}:${this.frame.part.sourceIndex}:${this.rotateClockwise}`
  }

  private canTap(): boolean {
    // The List validates viewport/gesture ownership. Image positioning and decode
    // readiness only gate zoom, never the tap that opens chrome or navigates.
    return this.active && this.componentWidth > 1
  }
  private presentedFrame(): ReaderPagedFrame { return this.retainedFrameValue ?? this.frame }

  private decodeMode(frame: ReaderPagedFrame): ReaderPagedDecode {
    // A provider that supplies the actual asset dimensions allows the row to
    // decode at its visible pixel density. Zoom asks the same Image for all
    // pixels, while providers without dimensions keep native default decoding.
    if (frame.asset.kind !== 'original' || frame.asset.pixelSize === null) return 'default'
    return this.imageTransform.zoomed() ? 'original' : 'fit'
  }

  private canInteract(): boolean {
    return this.active && this.interactionAllowed && this.frame.asset.phase === 'displayed' && this.componentWidth > 1
  }

  private imageLongPress(event?: GestureEvent): void {
    const finger = event?.fingerList.find((value: FingerInfo) => value !== undefined)
    if (this.onImageLongPress === undefined || finger === undefined || !this.canInteract() ||
      !this.tapSequence.allowed() || this.pinching || this.panning || this.entryTransition?.pending() === true) return
    if (this.onImageLongPress(finger.globalX, finger.globalY, this.frame.slotId, this.frame.asset.assetRequestId,
      this.imageTransform.scale)) {
      this.tapSequence.suppress()
      this.tapArbiter.cancel()
    }
  }

  private interactionRegion(): Rectangle {
    if (!this.imageTransform.zoomed()) return { x: 0, y: 0, width: '100%', height: '100%' }
    // The row stays unscaled for List positioning. Its gesture region must also
    // include the raised image where it visibly overlaps an adjacent row.
    const imageWidth = this.componentWidth * this.imageTransform.scale
    const imageHeight = this.imageHeight * this.imageTransform.scale
    const left = Math.min(0, (this.componentWidth - imageWidth) / 2 + this.imageTransform.x)
    const top = Math.min(0, (this.componentHeight - imageHeight) / 2 + this.imageTransform.y)
    const right = Math.max(this.componentWidth, (this.componentWidth + imageWidth) / 2 + this.imageTransform.x)
    const bottom = Math.max(this.componentHeight, (this.componentHeight + imageHeight) / 2 + this.imageTransform.y)
    return { x: left, y: top, width: right - left, height: bottom - top }
  }

  private publishLock(): void {
    const locked = this.imageTransform.zoomed() || this.animating || this.pinching
    if (this.identity === this.publishedIdentity && locked === this.publishedLock) return
    this.publishedIdentity = this.identity
    this.publishedLock = locked
    this.onLock(this.identity, locked)
  }

  private publishZoomed(): void { this.onZoomedChange(this.identity, this.imageTransform.zoomed()) }

  @Monitor('zoomResetCommand')
  onZoomResetCommandChanged(): void {
    const command = this.zoomResetCommand
    if (command === null || command.serial <= this.lastZoomResetSerial) return
    this.lastZoomResetSerial = command.serial
    if (!this.active || command.navigationRevision !== this.navigation) return
    this.cancelMotion()
    this.pinchAdjusted = false
    this.imageTransform = new ReaderViewportTransform()
    this.publishLock()
    this.publishZoomed()
    this.log('menu-reset')
  }

  private cancelMotion(): void {
    if (this.animationTimer !== 0) clearTimeout(this.animationTimer)
    this.animationTimer = 0
    this.animating = false
    this.pinching = false
    this.panning = false
    this.gestureIdentity = ''
  }

  private log(action: string): void {
    console.info(`[ReaderContinuousZoom] action=${action} identity=${this.identity} page=${this.frame.part.sourceIndex + 1} scale=${this.imageTransform.scale.toFixed(3)} x=${this.imageTransform.x.toFixed(2)} y=${this.imageTransform.y.toFixed(2)}`)
  }

  private doubleTapAt(x: number, y: number): void {
    if (!this.doubleTapEnabled || !this.canInteract() || this.pinching) return
    this.cancelMotion()
    const geometry = this.geometry()
    const target = this.imageTransform.doubleTapScale(geometry, this.pinchAdjusted)
    this.pinchAdjusted = false
    this.animating = true
    // A zero-duration animation still flushes pending layout on ArkUI. Start
    // this transaction only for a real double tap, never for a new List row.
    // Publish the raised strip before the transaction so neighbouring
    // clips animate with the image. Legacy hosts keep the original timing.
    const hasPaper = this.paper !== undefined
    if (hasPaper) this.publishLock()
    this.getUIContext().animateTo({ duration: READER_DOUBLE_TAP_ZOOM_DURATION_MS, curve: Curve.FastOutSlowIn }, (): void => {
      this.imageTransform = target === 1 ? new ReaderViewportTransform() : this.imageTransform.zoom(geometry, target,
        x, y)
    })
    if (!hasPaper) this.publishLock()
    this.publishZoomed()
    this.animationTimer = setTimeout((): void => {
      this.animationTimer = 0
      this.animating = false
      this.publishLock()
      this.log('double-tap')
    }, READER_DOUBLE_TAP_ZOOM_DURATION_MS)
  }

  private beginPinch(event?: GestureEvent): void {
    if (!this.canInteract() || event === undefined) return
    this.tapArbiter.cancel()
    this.tapSequence.suppress()
    this.cancelMotion()
    this.pinching = true
    this.gestureIdentity = this.identity
    this.gestureStart = this.imageTransform
    this.pinchX = event.pinchCenterX
    this.pinchY = event.pinchCenterY
    this.publishLock()
  }

  private updatePinch(event?: GestureEvent): void {
    if (!this.pinching || !this.canInteract() || event === undefined || this.gestureIdentity !== this.identity) return
    this.pinchAdjusted = true
    this.imageTransform = this.gestureStart.zoom(this.geometry(), this.gestureStart.scale * event.scale,
      this.pinchX, this.pinchY, event.pinchCenterX, event.pinchCenterY, true)
  }

  private endPinch(): void {
    if (!this.pinching) return
    this.pinching = false
    this.imageTransform = this.imageTransform.settled(this.geometry())
    this.publishLock()
    this.publishZoomed()
    this.log('pinch')
  }

  private beginPan(): void {
    this.panning = !this.pinching && this.canInteract() && this.imageTransform.zoomed()
    if (!this.panning) return
    this.tapArbiter.cancel()
    this.tapSequence.suppress()
    if (this.animationTimer !== 0) clearTimeout(this.animationTimer)
    this.animationTimer = 0
    this.animating = false
    this.gestureIdentity = this.identity
    this.gestureStart = this.imageTransform
    this.publishLock()
  }

  private updatePan(event?: GestureEvent): void {
    if (!this.panning || this.pinching || !this.canInteract() || event === undefined ||
      this.gestureIdentity !== this.identity) return
    this.imageTransform = this.gestureStart.pan(this.geometry(), event.offsetX, event.offsetY)
  }

  private endPan(): void {
    if (this.panning) this.log('pan')
    this.panning = false
  }

  build() {
    Stack() {
      ReaderPagedImage({
        imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
        ignoreHeldTap: this.ignoreHeldTap,
        imagePressFeedback: this.active && this.interactionAllowed ? this.imagePressFeedback : null,
        pagedDecode: this.decodeMode(this.presentedFrame()), continuousDecodeWidth: this.imageWidth,
        hdrPreserveSourceResolution: this.imageTransform.zoomed(),
        frame: this.presentedFrame(), slotId: this.frame.slotId, assetRequestId: this.presentedFrame().asset.assetRequestId,
        allocatedWidth: this.componentWidth, allocatedHeight: this.imageHeight,
        alignGeometryBeforeVisible: this.retainedFrameValue === null,
        selectionId: 0, renderedFragment: this.frame.part.fragment, active: false,
        rotateClockwise: this.rotateClockwise,
        entryTransition: this.retainedFrameValue === null ? this.entryTransition : null, continuousEntry: this.entryPosition,
        onPresented: (slot: number, request: number, success: boolean, width: number, height: number): void => {
          if (this.retainedFrameValue === null) this.onPresented(slot, request, success, width, height)
        },
        onDecodedOriginal: (identity: string): void => {
          if (this.retainedFrameValue === null) this.onDecodedOriginal(identity)
        },
        onFailed: (_selection: number, slot: number, request: number, fragment: ReaderFragment): void => {
          if (this.retainedFrameValue === null) this.onFailed(slot, request, fragment)
        },
      })
        .width('100%').height('100%')
        .scale({ x: this.imageTransform.scale, y: this.imageTransform.scale })
        .translate({ x: this.imageTransform.x, y: this.imageTransform.y })
        .zIndex(this.retainedFrameValue !== null &&
          (this.imageEffects.hdrBrightness || this.frame.asset.phase === 'decoding') ? 1 : 0)
      if (this.retainedFrameValue !== null) {
        ReaderPagedImage({
          imageInterpolation: this.imageInterpolation, imageEffects: this.imageEffects,
          ignoreHeldTap: this.ignoreHeldTap,
          imagePressFeedback: this.active && this.interactionAllowed ? this.imagePressFeedback : null,
          pagedDecode: this.decodeMode(this.frame), continuousDecodeWidth: this.imageWidth,
          hdrWaitForSelection: true,
          frame: this.frame, slotId: this.frame.slotId, assetRequestId: this.frame.asset.assetRequestId,
          allocatedWidth: this.componentWidth, allocatedHeight: this.imageHeight,
          alignGeometryBeforeVisible: true,
          selectionId: 0, renderedFragment: this.frame.part.fragment, active: false,
          rotateClockwise: this.rotateClockwise,
          entryTransition: this.entryTransition, continuousEntry: this.entryPosition,
          onDecodedOriginal: this.onDecodedOriginal,
          onPresented: this.onPresented,
          onFailed: (_selection: number, slot: number, request: number, fragment: ReaderFragment): void => {
            this.onFailed(slot, request, fragment)
          },
        })
          .width('100%').height('100%')
          .scale({ x: this.imageTransform.scale, y: this.imageTransform.scale })
          .translate({ x: this.imageTransform.x, y: this.imageTransform.y })
          .zIndex(!this.imageEffects.hdrBrightness && this.frame.asset.phase === 'displayed' ? 1 : 0)
      }
      if (this.paper !== undefined && usesFullscreenPaperTexture(this.imageEffects)) {
        ReaderPaperLayer({ effects: this.imageEffects,
          sheet: this.paper.sheet(this.raised, this.rotateClockwise, this.imageTransform) })
      }
    }
    .width('100%').height('100%')
    .responseRegion(this.interactionRegion())
    .onTouch((event: TouchEvent): void => {
      this.tapSequence.touch(event, this.ignoreHeldTap)
      if (event.type === TouchType.Down && this.tapSequence.allowed()) {
        const point = event.touches[0]
        if (point !== undefined) this.tapArbiter.down(point.x, point.y)
      } else if (!this.tapSequence.allowed()) this.tapArbiter.cancel()
    })
    .onAreaChange((_old: Area, area: Area): void => {
      const width = Math.max(1, Number(area.width))
      const height = Math.max(1, Number(area.height))
      if (this.componentWidth === width && this.componentHeight === height &&
        this.measuredImageHeight === this.imageHeight) return
      const previous = this.geometry()
      this.cancelMotion()
      this.componentWidth = width
      this.componentHeight = height
      this.measuredImageHeight = this.imageHeight
      this.imageTransform = this.imageTransform.reflow(previous, this.geometry())
      this.publishLock()
      this.publishZoomed()
      if (this.imageTransform.zoomed()) this.log('reflow')
    })
    .onGestureJudgeBegin((info: GestureInfo): GestureJudgeResult =>
      info.type === GestureControl.GestureType.LONG_PRESS_GESTURE && this.onImageLongPress === undefined
        ? GestureJudgeResult.REJECT : GestureJudgeResult.CONTINUE)
    .gesture(GestureGroup(GestureMode.Parallel,
      TapGesture({ count: 1 }).onAction((event?: GestureEvent): void => {
        const location = event?.tapLocation
        if (this.canTap() && !this.pinching && this.tapSequence.allowed() && location !== undefined &&
          Number.isFinite(location.x) && Number.isFinite(location.y) &&
          Number.isFinite(location.windowX) && Number.isFinite(location.windowY)) {
          this.tapIdentity = this.tapOwnerIdentity()
          this.tapArbiter.tap(new ReaderTapPoint(location.x, location.y, location.windowX, location.windowY),
            this.doubleTapEnabled, this.doubleTapIntervalMs)
        }
      }),
      LongPressGesture({ fingers: 1, duration: READER_IMAGE_LONG_PRESS_MS }).onAction((event?: GestureEvent): void => { this.imageLongPress(event) }),
      PinchGesture({ fingers: 2 })
        .onActionStart((event?: GestureEvent): void => { this.beginPinch(event) })
        .onActionUpdate((event?: GestureEvent): void => { this.updatePinch(event) })
        .onActionEnd((): void => { this.endPinch() })
        .onActionCancel((): void => { this.endPinch() }),
      PanGesture({ fingers: 1, direction: PanDirection.All, distance: this.imageTransform.zoomed() ? 1 : 10000 })
        .onActionStart((): void => { this.beginPan() })
        .onActionUpdate((event?: GestureEvent): void => { this.updatePan(event) })
        .onActionEnd((): void => { this.endPan() })
        .onActionCancel((): void => { this.endPan() }),
    ))
  }
}
