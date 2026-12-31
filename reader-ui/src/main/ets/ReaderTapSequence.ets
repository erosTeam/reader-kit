/** A small finger travel is still a tap; anything more is a drag/pinch/pan tail. */
export const READER_TAP_MOVE_TOLERANCE: number = 8
// ArkUI can give Image's drag recognizer priority at the default 500 ms.
export const READER_IMAGE_LONG_PRESS_MS: number = 420

/** Keeps the exact pressed leaf steady until its native menu takes over. */
export class ReaderImagePressFeedback {
  private key: string = ''
  private restore: ((animate: boolean) => void) | null = null
  private held: boolean = false

  begin(key: string, restore: (animate: boolean) => void): boolean {
    if (this.held) return false
    this.restore?.(true)
    this.key = key
    this.restore = restore
    return true
  }

  hold(key: string): void {
    if (this.key === key && this.restore !== null) this.held = true
  }

  holds(restore: (animate: boolean) => void): boolean {
    return this.held && this.restore === restore
  }

  forget(restore: (animate: boolean) => void): void {
    if (this.restore !== restore) return
    this.key = ''
    this.restore = null
    this.held = false
  }

  release(animate: boolean): void {
    if (this.held) this.restore?.(animate)
  }
}

/**
 * A tap belongs to a fresh single-pointer sequence that never moved past the tap
 * tolerance and is never the tail of a pinch or pan. ArkUI's default tap distance
 * threshold only fails once the finger leaves the component hot region, so a
 * cross-axis drag inside a full-bleed viewport would otherwise be reported as a
 * tap. The legacy readers each suppress the tap themselves once the finger travels
 * past a small tolerance; this keeps the shared reader equivalent.
 */
// Keep the double-tap zoom transaction and gesture lock in sync in both layouts.
export const READER_DOUBLE_TAP_ZOOM_DURATION_MS: number = 180

export class ReaderTapSequence {
  private suppressed: boolean = false
  private moved: boolean = false
  private startX: number = 0
  private startY: number = 0
  private downTimeMs: number = 0

  touch(event: TouchEvent, ignoreHeldTap: boolean = false): void {
    if (event.type === TouchType.Down) {
      this.downTimeMs = Date.now()
      this.suppressed = event.touches.length !== 1
      this.moved = false
      const point = event.touches[0]
      if (point !== undefined && !this.suppressed) {
        this.startX = point.x
        this.startY = point.y
      }
      return
    }
    if (event.type === TouchType.Move) {
      if (this.suppressed || this.moved) return
      const point = event.touches[0] ?? event.changedTouches[0]
      if (point === undefined) return
      const dx = point.x - this.startX
      const dy = point.y - this.startY
      if (dx * dx + dy * dy > READER_TAP_MOVE_TOLERANCE * READER_TAP_MOVE_TOLERANCE) this.moved = true
      return
    }
    // Rejecting LongPressGesture alone leaves the parallel TapGesture eligible
    // on release. Only opt-out hosts discard that tail, including a second tap.
    if (ignoreHeldTap && event.type === TouchType.Up &&
      Date.now() - this.downTimeMs >= READER_IMAGE_LONG_PRESS_MS) this.suppress()
    if (event.type === TouchType.Cancel) this.moved = true
  }

  suppress(): void { this.suppressed = true }
  allowed(): boolean { return !this.suppressed && !this.moved }
}
