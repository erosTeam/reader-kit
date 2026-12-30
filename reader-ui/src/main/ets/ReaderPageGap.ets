/** Bounded presentation spacing only; hosts retain their own preference names and persistence. */
export function normalizedReaderPageGap(value: number): number {
  if (!Number.isFinite(value)) return 0
  return Math.max(0, Math.min(96, value))
}

const LEFT_END = encodeURIComponent(',"left"]')
const RIGHT_END = encodeURIComponent(',"right"]')

// ReaderDisplayMap encodes each scoped fragment before joining spreads with a literal '+'.
// Compare the complete encoded source identity, including the chapter, in either reading order.
export function isSameSplitWidePageSeam(leftKey: string, rightKey: string): boolean {
  if (leftKey.includes('+') || rightKey.includes('+')) return false
  const leftFirst = leftKey.endsWith(LEFT_END)
  const first = leftFirst ? LEFT_END : RIGHT_END
  const second = leftFirst ? RIGHT_END : LEFT_END
  return leftKey.length > first.length && leftKey.endsWith(first) && rightKey.endsWith(second) &&
    leftKey.slice(0, -first.length) === rightKey.slice(0, -second.length)
}

export function hasSplitWideSeam(keys: string[]): boolean {
  for (let i = 1; i < keys.length; i++) {
    if (isSameSplitWidePageSeam(keys[i - 1], keys[i])) return true
  }
  return false
}

export function pagedSeamGap(keys: string[], leftIndex: number, rightIndex: number, pageGap: number): number {
  if (!Number.isInteger(leftIndex) || !Number.isInteger(rightIndex) ||
    leftIndex < 0 || rightIndex < 0 || leftIndex >= keys.length || rightIndex >= keys.length ||
    Math.abs(leftIndex - rightIndex) !== 1) return 0
  return isSameSplitWidePageSeam(keys[leftIndex], keys[rightIndex]) ? 0 : normalizedReaderPageGap(pageGap)
}

// Swiper reports logical positions one unit apart. Scale both around the origin so
// the visible edges separate by exactly one gap. Only horizontal RTL mirrors x.
export function pagedTransitionOffset(keys: string[], index: number, position: number, pageGap: number,
  vertical: boolean, rtl: boolean): number {
  if (!Number.isFinite(position) || position === 0 || Math.abs(position) >= 1) return 0
  const gap = pagedSeamGap(keys, index, position < 0 ? index + 1 : index - 1, pageGap)
  return gap === 0 ? 0 : position * gap * (rtl && !vertical ? -1 : 1)
}
