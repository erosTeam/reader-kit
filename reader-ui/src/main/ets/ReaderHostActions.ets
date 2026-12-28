import { ReaderImageMenuTarget, ReaderUnitKey } from '@reader-kit/core'
import { ReaderHostAction } from './ReaderHostAction'

/** Host-authored overflow actions with one identity-preserving dispatcher. */
export class ReaderHostActions {
  private readonly values: ReaderHostAction[]
  private readonly onRequest: (id: string, source: ReaderUnitKey, navigation: number, sourceIndex: number, imageTarget?: ReaderImageMenuTarget) => void

  constructor(values: ReaderHostAction[],
    onRequest: (id: string, source: ReaderUnitKey, navigation: number, sourceIndex: number, imageTarget?: ReaderImageMenuTarget) => void) {
    this.values = values.map((value: ReaderHostAction): ReaderHostAction =>
      new ReaderHostAction(value.id, value.label, value.enabled, value.checked, value.busy, value.menuGroup, value.badge))
    this.onRequest = onRequest
  }

  items(): ReaderHostAction[] {
    return this.values.map((value: ReaderHostAction): ReaderHostAction =>
      new ReaderHostAction(value.id, value.label, value.enabled, value.checked, value.busy, value.menuGroup, value.badge))
  }

  request(id: string, source: ReaderUnitKey, navigation: number, sourceIndex: number, imageTarget?: ReaderImageMenuTarget): void {
    if (imageTarget === undefined) this.onRequest(id, source.copy(), navigation, sourceIndex)
    else this.onRequest(id, source.copy(), navigation, sourceIndex, imageTarget)
  }
}
