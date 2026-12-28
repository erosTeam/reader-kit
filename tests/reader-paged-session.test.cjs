const test = require('node:test')
const assert = require('node:assert/strict')
const load = require('./load-core.cjs')
const { ReaderPagedSession } = load('ReaderPagedSession')
const { ReaderUnitKey, ReaderUnit, ReaderPage, ReaderAsset } = load('ReaderSession')
const { ReaderDisplayPolicy } = load('ReaderDisplayMap')
const { ReaderAutoReadController } = load('ReaderAutoRead')
const tick = () => new Promise(resolve => setImmediate(resolve))

function setup({ count = 5, wide = [], fail = [], deferred = false, preload = false, preloadFailure = false,
  autoReadSource = null, nextUnitPreload = false, nextUnitPreloadFailure = false } = {}) {
  const key = new ReaderUnitKey('source', 'work', 'A')
  const calls = { open: [], load: [], release: [], pending: [], preload: [], nextUnitPreload: [] }
  const catalog = {
    async open(target) { calls.open.push(target.copy()); return new ReaderUnit(target, target.unit, count) },
    async page(unit, index) {
      const page = new ReaderPage(unit.key, `${unit.key.unit}-${index}`, index)
      page.width = wide.includes(index) ? 1800 : 800
      page.height = 1200
      page.thumbnail.width = 200; page.thumbnail.height = 100
      return page
    },
    adjacent(unit, direction) {
      return direction === 'next' && unit.key.unit === 'A' ? new ReaderUnitKey('source', 'work', 'B') : null
    },
  }
  const assets = {
    cancellationMode: 'consumer-only',
    async load(page, kind, cancellation, force) {
      calls.load.push([page.key, kind, force])
      if (fail.includes(page.sourceIndex) && !force) throw Error('sample failure')
      const asset = new ReaderAsset(`${kind}:${page.key}`, () => calls.release.push(`${kind}:${page.key}`))
      if (deferred) return new Promise(resolve => calls.pending.push(() => resolve(asset)))
      return asset
    },
  }
  const preloadHost = preload || preloadFailure || nextUnitPreload ? {
    async preload(page, cancellation) {
      cancellation.check()
      calls.preload.push({ index: page.sourceIndex, cancellation })
      if (preloadFailure) throw new Error('cache unavailable')
    },
  } : null
  if (nextUnitPreload) preloadHost.preloadNextUnit = async (unit, depth, cancellation) => {
    cancellation.check()
    calls.nextUnitPreload.push({ unit, depth, cancellation })
    if (nextUnitPreloadFailure) throw Error('next chapter unavailable')
  }
  const session = new ReaderPagedSession(catalog, assets, preloadHost, null, autoReadSource)
  session.setViewportActive(true)
  return { session, key, calls, catalog }
}
function policy(changes) { return Object.assign(new ReaderDisplayPolicy(), changes) }
function decode(session, frame, width = 0, height = 0) {
  session.reportPresentation(frame.slotId, frame.asset.assetRequestId, true, width, height)
}

test('continuous original presentation publishes measured geometry with the displayed asset', async () => {
  const { session, key } = setup({ count: 102 })
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  const pending = session.snapshot().frames[0]
  assert.equal(pending.asset.phase, 'decoding')
  const published = []
  session.subscribe(snapshot => published.push(snapshot))
  published.length = 0

  decode(session, pending, 1000, 6000)
  assert.equal(published.length, 1)
  const displayed = published[0]
  assert.equal(displayed.frames[0].asset.phase, 'displayed')
  assert.equal(displayed.frames[0].asset.assetRequestId, pending.asset.assetRequestId)
  assert.equal(displayed.continuousPage(0).height, 6000)
  assert.equal(displayed.continuousPage(0).bodySourceReady, true)
  assert.equal(displayed.observedAnchor, null)
  decode(session, pending, 1000, 6000)
  assert.equal(published.length, 1)
  decode(session, pending, 1000, 6100)
  assert.equal(published.length, 2)
  assert.equal(published[1].continuousPage(0).height, 6100)
  const olderPage = displayed.continuousPages[0]
  assert.equal(olderPage.height, 6000)
  olderPage.height = 1
  assert.equal(published[1].continuousPage(0).height, 6100)
  assert.equal(session.snapshot().continuousPage(0).height, 6100)
  session.close()
})

test('spread presentation preserves source anchor, fragment, axis and topology but retires old navigation', async () => {
  for (const layout of ['single', 'spread']) for (const direction of ['ltr', 'rtl']) {
    const { session, key } = setup({ count: 5, wide: [0] })
    session.setPolicy(policy({ layout, direction, pagingAxis: 'vertical', splitWidePages: true }))
    await session.open(key); await tick()
    if (layout === 'single') { session.move('next'); await tick() }
    const before = session.snapshot()
    const next = before.policy.copy(); next.spreadLayout = 'split'
    session.setPolicy(next); await tick()
    const after = session.snapshot()
    assert.equal(after.policy.spreadLayout, 'split')
    assert.equal(after.policy.pagingAxis, 'vertical')
    assert.equal(after.policy.splitWidePages, true)
    assert.equal(after.topologyRevision, before.topologyRevision)
    assert.ok(after.navigationRevision > before.navigationRevision)
    assert.deepEqual(after.anchor, before.anchor)
    assert.deepEqual(after.displayKeys, before.displayKeys)
    assert.deepEqual(after.frames.map(f => [f.part.sourceIndex, f.part.fragment]),
      before.frames.map(f => [f.part.sourceIndex, f.part.fragment]))
    assert.equal(session.selectDisplay(0, before.topologyRevision, before.navigationRevision), false)
    const restore = after.policy.copy(); restore.spreadLayout = 'joined'
    session.setPolicy(restore); await tick()
    assert.deepEqual(session.snapshot().anchor, before.anchor)
    assert.equal(session.snapshot().topologyRevision, before.topologyRevision)
    session.close()
  }
})

test('automatic paging defers a newly known wide boundary and preserves the original page across viewport changes', async () => {
  const { session, key, catalog } = setup({ count: 7, wide: [2] })
  const loadPage = catalog.page
  catalog.page = async (unit, index) => {
    const page = await loadPage(unit, index)
    if (index === 4) { page.width = 0; page.height = 0 }
    return page
  }
  const settleLayout = () => new Promise(resolve => setTimeout(resolve, 0))
  try {
    session.setNeighborPreload(true)
    session.setPagedPreloadDepth(4)
    session.setAutomaticPagingViewport(1000, 700)
    session.setPolicy(policy({ automaticPaging: true, direction: 'rtl', splitWidePages: true }))
    await session.open(key); await tick(); await settleLayout(); await tick()
    const initial = session.snapshot()
    assert.deepEqual(initial.frames.map(frame => frame.part.sourceIndex), [1, 0])
    assert.ok(initial.displayKeys.includes('2:whole'))
    assert.ok(initial.displayKeys.includes('3:whole+4:whole'))
    const currentFrame = initial.frames.find(frame => frame.part.sourceIndex === 0)
    decode(session, currentFrame, 800, 1200)
    assert.equal(session.reportVisible(initial.selectionId, currentFrame.slotId, currentFrame.asset.assetRequestId, 'whole'), true)

    const late = new ReaderPage(key, 'A-4', 4)
    late.width = 1800; late.height = 1200
    session.setAutomaticPagingBusy(true)
    session.reportAutomaticPageSize(late)
    await settleLayout()
    assert.deepEqual(session.snapshot().displayKeys, initial.displayKeys)
    session.setAutomaticPagingBusy(false)
    await settleLayout()
    const regrouped = session.snapshot()
    assert.ok(!regrouped.displayKeys.includes('3:whole+4:whole'))
    assert.ok(regrouped.displayKeys.includes('4:whole'))
    assert.equal(regrouped.selectionId, initial.selectionId)
    assert.equal(regrouped.observedAnchor.sourceIndexHint, 0)

    session.move('next'); await tick()
    const wide = session.snapshot()
    assert.equal(wide.anchor.sourceIndexHint, 2)
    assert.deepEqual(wide.frames.map(frame => frame.part.fragment), ['whole'])
    session.setAutomaticPagingViewport(700, 1000)
    await settleLayout()
    const portrait = session.snapshot()
    assert.equal(portrait.anchor.sourceIndexHint, 2)
    assert.deepEqual(portrait.frames.map(frame => frame.part.fragment), ['right'])
    assert.ok(portrait.displayKeys.includes('2:left'))
  } finally {
    session.close()
  }
})

test('a portrait size arriving with different proportions keeps the selected RTL slots and navigation', async () => {
  const { session, key, catalog } = setup({ count: 18, wide: [7] })
  const loadPage = catalog.page
  catalog.page = async (unit, index) => {
    const page = await loadPage(unit, index)
    if (index === 9) { page.width = 0; page.height = 0 }
    return page
  }
  try {
    catalog.spreadMetadata = (unit) => {
      const wide = new ReaderPage(unit.key, 'A-7', 7)
      wide.width = 1800; wide.height = 1200
      return [wide]
    }
    session.setNeighborPreload(true)
    session.setPagedPreloadDepth(2)
    session.setAutomaticPagingViewport(1000, 700)
    session.setPolicy(policy({ automaticPaging: true, direction: 'rtl' }))
    await session.open(key, 8); await tick()
    const initial = session.snapshot()
    assert.deepEqual(initial.frames.map(frame => frame.part.sourceIndex), [9, 8])
    const frame = initial.frames.find(frame => frame.part.sourceIndex === 8)
    decode(session, frame, 800, 1200)
    assert.equal(session.reportVisible(initial.selectionId, frame.slotId, frame.asset.assetRequestId, 'whole'), true)
    const observed = session.snapshot()
    const neighbor = new ReaderPage(key, 'A-9', 9)
    neighbor.width = 960; neighbor.height = 1200
    session.reportAutomaticPageSize(neighbor)
    await new Promise(resolve => setTimeout(resolve, 0))
    assert.equal(session.snapshot().topologyRevision, initial.topologyRevision)
    assert.equal(session.snapshot().selectionId, observed.selectionId)
    session.move('previous'); await tick()
    session.move('next'); await tick()
    assert.deepEqual(session.snapshot().frames.map(frame => frame.part.sourceIndex), [9, 8])
    assert.equal(session.snapshot().anchor.sourceIndexHint, 8)
  } finally {
    session.close()
  }
})

test('a late earlier page does not change the alignment of a spread already read', async () => {
  const { session, key, catalog } = setup({ count: 7, wide: [1] })
  const loadPage = catalog.page
  catalog.page = async (unit, index) => {
    const page = await loadPage(unit, index)
    if (index === 2) { page.width = 0; page.height = 0 }
    return page
  }
  const settleLayout = () => new Promise(resolve => setTimeout(resolve, 0))
  try {
    session.setNeighborPreload(true)
    session.setPagedPreloadDepth(3)
    session.setAutomaticPagingViewport(1000, 700)
    session.setPolicy(policy({ automaticPaging: true, direction: 'rtl' }))
    await session.open(key, 3); await tick(); await settleLayout(); await tick()
    const spread = session.snapshot()
    assert.deepEqual(spread.frames.map(frame => frame.part.sourceIndex), [3, 2])
    const frame = spread.frames.find(frame => frame.part.sourceIndex === 3)
    decode(session, frame, 800, 1200)
    assert.equal(session.reportVisible(spread.selectionId, frame.slotId, frame.asset.assetRequestId, 'whole'), true)
    const previous = new ReaderPage(key, 'A-2', 2)
    previous.width = 800; previous.height = 1200
    session.reportAutomaticPageSize(previous)
    await settleLayout()
    session.move('next'); await tick(); await settleLayout()
    session.move('previous'); await tick()
    assert.deepEqual(session.snapshot().frames.map(frame => frame.part.sourceIndex), [3, 2])
    assert.equal(session.snapshot().anchor.sourceIndexHint, 2)
  } finally {
    session.close()
  }
})

test('paging axis retires native topology while preserving original anchor and split fragment', async () => {
  for (const direction of ['ltr', 'rtl']) {
    const { session, key } = setup({ count: 4, wide: [0] })
    session.setPolicy(policy({ splitWidePages: true, direction }))
    await session.open(key); await tick()
    session.move('next'); await tick()
    const before = session.snapshot()
    const changed = before.policy.copy(); changed.pagingAxis = 'vertical'
    session.setPolicy(changed); await tick()
    const after = session.snapshot()
    assert.ok(after.topologyRevision > before.topologyRevision)
    assert.deepEqual(after.anchor, before.anchor)
    assert.deepEqual(after.displayKeys, before.displayKeys)
    assert.equal(after.displayIndex, before.displayIndex)
    assert.equal(after.policy.pagingAxis, 'vertical')
    assert.equal(session.selectDisplay(0, before.topologyRevision, after.navigationRevision), false)
    assert.equal(session.selectDisplay(0, after.topologyRevision, before.navigationRevision), false)
    session.move('next'); await tick()
    assert.equal(session.snapshot().anchor.sourceIndexHint, 1)
    session.move('previous'); await tick()
    assert.equal(session.snapshot().anchor.sourceIndexHint, before.anchor.sourceIndexHint)
    assert.equal(session.snapshot().anchor.fragment, before.anchor.fragment)
    session.close()
  }
})

test('continuous ignores paging axis for native topology and keeps its source anchor', async () => {
  const { session, key } = setup()
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key, 2); await tick()
  const before = session.snapshot()
  const changed = before.policy.copy(); changed.pagingAxis = 'vertical'
  session.setPolicy(changed); await tick()
  const after = session.snapshot()
  assert.equal(after.topologyRevision, before.topologyRevision)
  assert.deepEqual(after.anchor, before.anchor)
  session.close()
})

test('one-page spread shift uses logical start, preserves overlap and re-pairs both directions', async () => {
  for (const direction of ['ltr', 'rtl']) {
    const { session, key, calls } = setup({ count: 7 })
    session.setPolicy(policy({ layout: 'spread', direction }))
    await session.open(key, 1); await tick()
    const before = session.snapshot()
    const overlap = before.frames.find(f => f.part.sourceIndex === 1)
    assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), true)
    await tick()
    let after = session.snapshot()
    assert.equal(after.anchor.sourceIndexHint, 1)
    assert.equal(after.policy.firstPageAlone, true)
    assert.deepEqual(after.frames.map(f => f.part.sourceIndex), direction === 'rtl' ? [2, 1] : [1, 2])
    assert.equal(after.frames.find(f => f.part.sourceIndex === 1).slotId, overlap.slotId)
    assert.equal(after.observedAnchor, null)
    assert.equal(calls.open.length, 1)
    assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), false)
    session.move('next'); await tick()
    assert.equal(session.snapshot().anchor.sourceIndexHint, 3)
    session.move('previous'); await tick()
    after = session.snapshot()
    assert.equal(session.shiftSpread(key, after.topologyRevision, after.navigationRevision), true)
    await tick()
    assert.equal(session.snapshot().policy.firstPageAlone, false)
    assert.equal(session.snapshot().anchor.sourceIndexHint, 2)
    session.close()
  }
})

test('spread shift accepts final pair to singleton but never crosses unit or non-spread modes', async () => {
  const { session, key, calls } = setup({ count: 4 })
  await session.open(key); await tick()
  let state = session.snapshot()
  assert.equal(state.canShiftSpread, false)
  assert.equal(session.shiftSpread(key, state.topologyRevision, state.navigationRevision), false)
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true })); await tick()
  state = session.snapshot()
  assert.equal(session.shiftSpread(key, state.topologyRevision, state.navigationRevision), true)
  // Single [1] cell: the shift steps the pairing offset and keeps source 0 current
  // (2026-09-22 user-reported defect; the old expectation locked the page jump).
  assert.equal(session.snapshot().anchor.sourceIndexHint, 0)
  assert.equal(session.snapshot().policy.firstPageAlone, false)
  session.setPolicy(policy({ layout: 'spread' }))
  session.seekSource(2, key, session.snapshot().navigationRevision); await tick()
  state = session.snapshot()
  assert.equal(state.canShiftSpread, true)
  session.setViewportActive(false)
  assert.equal(session.shiftSpread(key, state.topologyRevision, state.navigationRevision), false)
  session.setViewportActive(true)
  assert.equal(session.shiftSpread(new ReaderUnitKey('source', 'work', 'B'), state.topologyRevision, state.navigationRevision), false)
  assert.equal(session.shiftSpread(key, state.topologyRevision, state.navigationRevision), true)
  await tick(); state = session.snapshot()
  assert.equal(state.anchor.sourceIndexHint, 3)
  assert.deepEqual(state.frames.map(f => f.part.sourceIndex), [3])
  assert.equal(state.canShiftSpread, false)
  assert.equal(session.shiftSpread(key, state.topologyRevision, state.navigationRevision), false)
  assert.equal(calls.open.length, 1)
  session.close()
})

test('source seek is not a display index and does not reopen the host catalog', async () => {
  const { session, key, calls } = setup({ count: 8 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await session.open(key); await tick()
  assert.equal(session.seekSource(4, key, session.snapshot().navigationRevision), true)
  await tick()
  const state = session.snapshot()
  assert.equal(state.anchor.sourceIndexHint, 4)
  assert.equal(state.displayIndex, 2)
  assert.deepEqual(state.frames.map(frame => frame.part.sourceIndex), [3, 4])
  assert.equal(calls.open.length, 1)
  assert.equal(state.observedAnchor, null)
  session.close()
})

test('source seek starts on the direction-appropriate wide half even when already on the same source', async () => {
  const { session, key } = setup({ wide: [0] })
  session.setPolicy(policy({ splitWidePages: true }))
  await session.open(key); await tick()
  session.move('next')
  assert.equal(session.snapshot().anchor.fragment, 'right')
  assert.equal(session.seekSource(0, key, session.snapshot().navigationRevision), true)
  assert.equal(session.snapshot().anchor.fragment, 'left')
  session.setPolicy(policy({ splitWidePages: true, direction: 'rtl' }))
  assert.equal(session.seekSource(0, key, session.snapshot().navigationRevision), true)
  assert.equal(session.snapshot().anchor.fragment, 'right')
  session.close()
})

test('source seek rejects invalid indices and stale navigation or unit tokens without mutation', async () => {
  const { session, key } = setup()
  await session.open(key); await tick()
  const before = session.snapshot()
  for (const index of [-1, 5, 0.5, NaN, Infinity]) {
    assert.equal(session.seekSource(index, key, before.navigationRevision), false)
  }
  assert.equal(session.snapshot().navigationRevision, before.navigationRevision)
  session.move('next')
  assert.equal(session.seekSource(3, key, before.navigationRevision), false)
  await session.switchUnit('next'); await tick()
  assert.equal(session.seekSource(3, key, session.snapshot().navigationRevision), false)
  assert.equal(session.snapshot().anchor.sourceIndexHint, 0)
  session.close()
  assert.equal(session.seekSource(0, session.snapshot().unit.key, session.snapshot().navigationRevision), false)
})

test('paged position handoff retains the observed outgoing lease until the target is visible', async () => {
  const { session, key, calls } = setup({ count: 4 })
  await session.open(key, 1); await tick()
  let old = session.snapshot()
  decode(session, old.frames[0])
  old = session.snapshot()
  assert.equal(session.reportVisible(old.selectionId, old.frames[0].slotId,
    old.frames[0].asset.assetRequestId, 'whole'), true)
  assert.equal(session.seekSource(0, key, old.navigationRevision), true)
  await tick()
  let target = session.snapshot()
  assert.equal(target.displayIndex, 0)
  assert.equal(target.observedAnchor.sourceIndexHint, 1)
  assert.deepEqual(target.window.map(item => item.index), [0, 1])
  assert.equal(calls.release.includes('original:A-1'), false)
  assert.equal(session.reportVisible(old.selectionId, old.frames[0].slotId,
    old.frames[0].asset.assetRequestId, 'whole'), false)
  assert.equal(calls.release.includes('original:A-1'), false)
  decode(session, target.frames[0])
  target = session.snapshot()
  assert.equal(session.reportVisible(target.selectionId, target.frames[0].slotId,
    target.frames[0].asset.assetRequestId, 'whole'), true)
  assert.equal(calls.release.filter(value => value === 'original:A-1').length, 1)
  assert.deepEqual(session.snapshot().window.map(item => item.index), [0])
  session.close()
})

test('a second seek keeps the last observed body, not an unpresented intermediate', async () => {
  const { session, key, calls } = setup({ count: 4 })
  await session.open(key, 1); await tick()
  let old = session.snapshot()
  decode(session, old.frames[0])
  old = session.snapshot()
  assert.equal(session.reportVisible(old.selectionId, old.frames[0].slotId,
    old.frames[0].asset.assetRequestId, 'whole'), true)
  assert.equal(session.seekSource(0, key, old.navigationRevision), true)
  await tick()
  const first = session.snapshot()
  assert.equal(session.seekSource(3, key, first.navigationRevision), true)
  await tick()
  let second = session.snapshot()
  assert.deepEqual(second.window.map(item => item.index), [3, 1])
  assert.equal(calls.release.includes('original:A-1'), false)
  assert.equal(session.reportVisible(first.selectionId, first.frames[0].slotId,
    first.frames[0].asset.assetRequestId, 'whole'), false)
  decode(session, second.frames[0])
  second = session.snapshot()
  assert.equal(session.reportVisible(second.selectionId, second.frames[0].slotId,
    second.frames[0].asset.assetRequestId, 'whole'), true)
  assert.equal(calls.release.filter(value => value === 'original:A-1').length, 1)
  session.close()
})

test('an undrawn target cannot retire the old position, including across inactivity', async () => {
  const { session, key, calls } = setup({ count: 3, fail: [0] })
  await session.open(key, 1); await tick()
  let old = session.snapshot()
  decode(session, old.frames[0])
  old = session.snapshot()
  assert.equal(session.reportVisible(old.selectionId, old.frames[0].slotId,
    old.frames[0].asset.assetRequestId, 'whole'), true)
  assert.equal(session.seekSource(0, key, old.navigationRevision), true)
  await tick()
  const failed = session.snapshot()
  assert.equal(failed.frames[0].asset.phase, 'failed')
  assert.equal(calls.release.includes('original:A-1'), false)
  session.setViewportActive(false)
  assert.equal(calls.release.includes('original:A-1'), false)
  session.setViewportActive(true)
  assert.equal(session.reportVisible(failed.selectionId, failed.frames[0].slotId,
    failed.frames[0].asset.assetRequestId, 'whole'), false)
  assert.equal(calls.release.includes('original:A-1'), false)
  session.close()
  assert.equal(calls.release.filter(value => value === 'original:A-1').length, 1)
})

test('seeking the current continuous source resets its row anchor without fabricating observation', async () => {
  const { session, key } = setup()
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  let state = session.snapshot()
  session.setContinuousRange(0, 0, state.topologyRevision, state.navigationRevision)
  const frame = state.frames[0]
  decode(session, frame)
  state = session.snapshot()
  assert.equal(session.reportContinuousVisible(state.topologyRevision, state.navigationRevision,
    state.displayKeys[0], frame.slotId, frame.asset.assetRequestId, 0.5, 0.35), true)
  assert.equal(session.seekSource(0, key, state.navigationRevision), true)
  const after = session.snapshot()
  assert.equal(after.anchor.y, 0)
  assert.equal(after.observedAnchor.y, 0.35)
  assert.notEqual(after.navigationRevision, state.navigationRevision)
  session.close()
})

test('spread owns two assets but opens host catalog only once; RTL changes visual order, not anchor', async () => {
  const { session, key, calls } = setup()
  session.setPolicy(policy({ layout: 'spread' }))
  await session.open(key, 1); await tick()
  assert.equal(calls.open.length, 1)
  assert.deepEqual(calls.load.map(call => call[0]), ['A-0', 'A-1'])
  let state = session.snapshot()
  assert.equal(state.anchor.pageKey, 'A-1')
  assert.equal(state.observedAnchor, null)
  decode(session, state.frames[0])
  assert.equal(session.reportVisible(state.selectionId, state.frames[0].slotId, state.frames[0].asset.assetRequestId, state.frames[0].part.fragment), false)
  decode(session, state.frames[1])
  assert.equal(session.reportVisible(state.selectionId, state.frames[1].slotId, state.frames[1].asset.assetRequestId, state.frames[1].part.fragment), true)
  session.setPolicy(policy({ layout: 'spread', direction: 'rtl' }))
  state = session.snapshot()
  assert.deepEqual(state.frames.map(frame => frame.part.sourceIndex), [1, 0])
  assert.equal(state.anchor.pageKey, 'A-1')
  assert.equal(calls.load.length, 2)
  session.setPolicy(policy({ layout: 'single' }))
  assert.equal(session.snapshot().frames[0].part.sourceIndex, 1)
  assert.deepEqual(calls.release, ['original:A-0'])
  session.close()
})

test('observed spread coverage reports the decoded terminal original without inventing progress', async () => {
  const { session, key } = setup({ count: 4 })
  session.setPolicy(policy({ layout: 'spread' }))
  await session.open(key); await tick()
  session.move('next'); await tick()
  let state = session.snapshot()
  assert.deepEqual(state.frames.map(frame => frame.part.sourceIndex), [2, 3])
  assert.equal(state.observedPosition(), null)
  state.frames.forEach(frame => decode(session, frame))
  state = session.snapshot()
  const anchorFrame = state.frames.find(frame => frame.part.sourceIndex === state.anchor.sourceIndexHint)
  assert.equal(session.reportVisible(state.selectionId, anchorFrame.slotId,
    anchorFrame.asset.assetRequestId, anchorFrame.part.fragment), true)
  const observed = session.snapshot().observedPosition()
  assert.ok(observed)
  assert.deepEqual(observed.displayedSourceIndexes, [2, 3])
  assert.equal(observed.anchor.sourceIndexHint, 2)
  assert.equal(observed.terminalSourceDisplayed, true)
  session.close()
})

test('wide halves navigate without downloading again; collapse and RTL restore physical half', async () => {
  const { session, key, calls } = setup({ wide: [0] })
  session.setPolicy(policy({ splitWidePages: true }))
  await session.open(key); await tick()
  let state = session.snapshot()
  assert.equal(state.frames[0].part.fragment, 'left')
  decode(session, state.frames[0])
  session.move('next')
  state = session.snapshot()
  assert.equal(state.frames[0].part.fragment, 'right')
  assert.equal(state.anchor.x, 0.75)
  assert.equal(calls.load.length, 1)
  session.setPolicy(policy({ splitWidePages: false }))
  assert.equal(session.snapshot().frames[0].part.fragment, 'whole')
  session.setPolicy(policy({ splitWidePages: true, direction: 'rtl' }))
  assert.equal(session.snapshot().frames[0].part.fragment, 'right')
  assert.equal(session.snapshot().displayIndex, 0)
  session.move('next')
  assert.equal(session.snapshot().frames[0].part.fragment, 'left')
  assert.equal(calls.load.length, 1)
  session.close()
})

test('native original metrics refine unknown dimensions, thumbnails never affect split or page aspect', async () => {
  const { session, key, catalog } = setup()
  const originalPage = catalog.page
  catalog.page = async (...args) => { const page = await originalPage(...args); page.width = 0; page.height = 0; return page }
  session.setPolicy(policy({ splitWidePages: true }))
  await session.open(key); await tick()
  decode(session, session.snapshot().frames[0], 1800, 1200)
  assert.equal(session.snapshot().frames[0].part.fragment, 'left')
  const oldSelection = session.snapshot().selectionId
  session.setAssetKind('thumbnail'); await tick()
  decode(session, session.snapshot().frames[0], 200, 100)
  const state = session.snapshot()
  assert.equal(state.frames[0].asset.page.width, 1800)
  assert.equal(state.frames[0].asset.page.height, 1200)
  assert.equal(session.reportVisible(oldSelection, state.frames[0].slotId, state.frames[0].asset.assetRequestId, state.frames[0].part.fragment), false)
  assert.equal(session.reportVisible(state.selectionId, state.frames[0].slotId, state.frames[0].asset.assetRequestId, state.frames[0].part.fragment), false)
  session.close()
})

test('late original from superseded spread is released and cannot become current pixels', async () => {
  const { session, key, calls } = setup({ deferred: true })
  session.setPolicy(policy({ layout: 'spread' }))
  await session.open(key); await tick()
  session.move('next'); await tick()
  calls.pending.forEach(resolve => resolve()); await tick()
  assert.deepEqual(calls.release.sort(), ['original:A-0', 'original:A-1'])
  assert.deepEqual(session.snapshot().frames.map(frame => frame.asset.uri), ['original:A-2', 'original:A-3'])
  session.close()
  assert.equal(calls.release.length, 4)
})

test('failed sibling retries independently without releasing successful original', async () => {
  const { session, key, calls } = setup({ fail: [1] })
  session.setPolicy(policy({ layout: 'spread' }))
  await session.open(key); await tick()
  const first = session.snapshot().frames[0]
  decode(session, first)
  assert.equal(session.snapshot().frames[1].asset.phase, 'failed')
  await session.retry(); await tick()
  assert.equal(session.snapshot().frames[0].slotId, first.slotId)
  assert.equal(session.snapshot().frames[0].asset.phase, 'displayed')
  assert.equal(session.snapshot().frames[1].asset.phase, 'decoding')
  assert.equal(calls.release.length, 0)
  assert.deepEqual(calls.load.at(-1), ['A-1', 'original', true])
  session.close()
})

test('visibility requires current layout revision, decoded selected original and foreground', async () => {
  const { session, key } = setup({ wide: [0] })
  session.setPolicy(policy({ splitWidePages: true }))
  await session.open(key); await tick()
  const before = session.snapshot()
  const frame = before.frames[0]
  assert.equal(session.reportVisible(before.selectionId, frame.slotId, frame.asset.assetRequestId, frame.part.fragment), false)
  decode(session, frame)
  session.move('next')
  assert.equal(session.reportVisible(before.selectionId, frame.slotId, frame.asset.assetRequestId, frame.part.fragment), false)
  const after = session.snapshot()
  session.setViewportActive(false)
  assert.equal(session.reportVisible(after.selectionId, frame.slotId, frame.asset.assetRequestId, 'right'), false)
  session.setViewportActive(true)
  assert.equal(session.reportVisible(after.selectionId, frame.slotId, frame.asset.assetRequestId, 'right'), true)
  assert.equal(session.snapshot().observedAnchor.fragment, 'right')
  const copy = session.snapshot(); copy.anchor.pageKey = 'mutated'; copy.frames[0].asset.page.width = -5
  assert.equal(session.snapshot().anchor.pageKey, 'A-0')
  assert.equal(session.snapshot().frames[0].asset.page.width, 1800)
  const beforeMetadata = session.snapshot()
  copy.pageMetadata.find(page => page.sourceIndex === 0).width = -5
  session.reportPresentation(frame.slotId, frame.asset.assetRequestId, true, 2200, 1200)
  assert.equal(session.snapshot().pageMetadata.find(page => page.sourceIndex === 0).width, 2200)
  assert.equal(beforeMetadata.pageMetadata.find(page => page.sourceIndex === 0).width, 1800)
  session.close()
  assert.equal(session.reportVisible(after.selectionId, frame.slotId, frame.asset.assetRequestId, 'right'), false)
})

test('failed next unit retains old pixels/observed anchor; retry commits only new valid catalog', async () => {
  const { session, key, catalog } = setup()
  await session.open(key); await tick()
  const a = session.snapshot(); decode(session, a.frames[0])
  session.reportVisible(a.selectionId, a.frames[0].slotId, a.frames[0].asset.assetRequestId, a.frames[0].part.fragment)
  const originalOpen = catalog.open
  catalog.open = async key => { if (key.unit === 'B') throw Error('offline'); return originalOpen(key) }
  await session.switchUnit('next')
  assert.equal(session.snapshot().unit.key.unit, 'A')
  assert.equal(session.snapshot().frames[0].asset.uri, 'original:A-0')
  assert.equal(session.snapshot().phase, 'failed')
  assert.equal(session.reportVisible(session.snapshot().selectionId, a.frames[0].slotId, a.frames[0].asset.assetRequestId, a.frames[0].part.fragment), false)
  catalog.open = originalOpen
  await session.retry(); await tick()
  assert.equal(session.snapshot().unit.key.unit, 'B')
  assert.equal(session.snapshot().observedAnchor.unit.unit, 'A')
  session.close()
})

test('final cover-aligned spread stays in unit; invalid ratio policy is rejected', async () => {
  const { session, key } = setup({ count: 4 })
  assert.throws(() => session.setPolicy(policy({ widePageRatio: 0 })), /unsupported/)
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await session.open(key, 3); await tick()
  assert.equal(session.snapshot().displayCount, 3)
  assert.deepEqual(session.snapshot().frames.map(frame => frame.part.sourceIndex), [3])
  session.move('next')
  assert.equal(session.snapshot().unit.key.unit, 'A')
  assert.equal(session.snapshot().anchor.sourceIndexHint, 3)
  session.close()
})

test('current remounted half decode failure is retryable; retired half cannot fail or observe the new side', async () => {
  const { session, key, calls } = setup({ wide: [0] })
  session.setPolicy(policy({ splitWidePages: true }))
  await session.open(key); await tick()
  const left = session.snapshot(); decode(session, left.frames[0])
  session.move('next')
  const right = session.snapshot(), frame = right.frames[0]
  session.reportRenderFailure(left.selectionId, frame.slotId, frame.asset.assetRequestId, 'left')
  session.reportRenderFailure(right.selectionId, frame.slotId, frame.asset.assetRequestId, 'left')
  assert.equal(session.snapshot().frames[0].asset.phase, 'displayed')
  assert.equal(session.reportVisible(right.selectionId, frame.slotId, frame.asset.assetRequestId, 'left'), false)
  session.reportRenderFailure(right.selectionId, frame.slotId, frame.asset.assetRequestId, 'right')
  assert.equal(session.snapshot().frames[0].asset.error, 'reader_decode_failed')
  await session.retry(); await tick()
  assert.equal(session.snapshot().frames[0].asset.phase, 'decoding')
  assert.equal(session.snapshot().frames[0].part.fragment, 'right')
  assert.deepEqual(calls.load.at(-1), ['A-0', 'original', true])
  session.close()
})

test('native pager window owns at most six spread assets and reuses the outgoing/current neighbor', async () => {
  const { session, key, calls } = setup({ count: 10 })
  session.setPolicy(policy({ layout: 'spread' }))
  session.setNeighborPreload(true)
  await session.open(key, 4); await tick()
  let state = session.snapshot()
  assert.equal(calls.open.length, 1)
  assert.equal(state.window.length, 3)
  assert.deepEqual(calls.load.map(c => c[0]), ['A-4', 'A-5', 'A-2', 'A-3', 'A-6', 'A-7'])
  const next = state.window.find(item => item.index === 3)
  const nextSlots = next.frames.map(frame => frame.slotId)
  next.frames.forEach(frame => decode(session, frame))
  assert.equal(session.selectDisplay(3, state.topologyRevision, state.navigationRevision), true)
  await tick(); state = session.snapshot()
  assert.deepEqual(state.frames.map(frame => frame.slotId), nextSlots)
  assert.deepEqual(state.frames.map(frame => frame.asset.phase), ['displayed', 'displayed'])
  assert.deepEqual(calls.release.sort(), ['original:A-2', 'original:A-3'])
  assert.equal(new Set(state.window.flatMap(item => item.frames.map(frame => frame.slotId))).size, 6)
  session.close()
  assert.equal(calls.release.length, 8)
})

test('prefetched decoded page cannot report selection; returning to it reuses the asset', async () => {
  const { session, key, calls } = setup()
  session.setNeighborPreload(true)
  await session.open(key, 1); await tick()
  const state = session.snapshot(), next = state.window.find(item => item.index === 2).frames[0]
  decode(session, next)
  assert.equal(session.reportVisible(state.selectionId, next.slotId, next.asset.assetRequestId, 'whole'), false)
  assert.equal(session.snapshot().observedAnchor, null)
  session.move('next'); await tick()
  const selected = session.snapshot()
  assert.equal(selected.frames[0].slotId, next.slotId)
  assert.equal(session.reportVisible(selected.selectionId, next.slotId, next.asset.assetRequestId, 'whole'), true)
  session.move('previous'); await tick()
  session.move('next'); await tick()
  assert.equal(calls.load.filter(c => c[0] === 'A-2').length, 1)
  assert.equal(session.snapshot().observedAnchor.sourceIndexHint, 2)
  session.close()
})

test('native delayed index is fenced by topology and navigation, not asset decode updates', async () => {
  const { session, key } = setup()
  session.setNeighborPreload(true)
  await session.open(key, 1); await tick()
  const initial = session.snapshot()
  initial.window.forEach(item => item.frames.forEach(frame => decode(session, frame)))
  assert.equal(session.selectDisplay(2, initial.topologyRevision, initial.navigationRevision), true)
  assert.equal(session.selectDisplay(0, initial.topologyRevision, initial.navigationRevision), false)
  const beforePolicy = session.snapshot()
  session.setPolicy(policy({ direction: 'rtl' }))
  assert.equal(session.selectDisplay(0, beforePolicy.topologyRevision, session.snapshot().navigationRevision), false)
  const state = session.snapshot()
  assert.equal(session.selectDisplay(-1, state.topologyRevision, state.navigationRevision), false)
  assert.equal(session.selectDisplay(99, state.topologyRevision, state.navigationRevision), false)
  assert.equal(session.selectDisplay(1.5, state.topologyRevision, state.navigationRevision), false)
  assert.equal(session.snapshot().anchor.sourceIndexHint, 2)
  session.close()
})

test('late neighbor topology preserves the selected original and invalidates retired index maps', async () => {
  const { session, key, catalog } = setup()
  const originalPage = catalog.page
  catalog.page = async (...args) => { const page = await originalPage(...args); page.width = 0; page.height = 0; return page }
  session.setPolicy(policy({ splitWidePages: true }))
  session.setNeighborPreload(true)
  await session.open(key, 2); await tick()
  const state = session.snapshot(), previous = state.window.find(item => item.index === 1).frames[0]
  decode(session, previous, 1800, 1200)
  const refined = session.snapshot()
  assert.equal(refined.anchor.pageKey, 'A-2')
  assert.equal(refined.displayIndex, 3)
  assert.ok(refined.topologyRevision > state.topologyRevision)
  assert.equal(refined.navigationRevision, state.navigationRevision)
  assert.equal(session.selectDisplay(3, state.topologyRevision, state.navigationRevision), false)
  session.close()
})

test('cached decode failures are scoped to rendered item identity; retry concerns only the selected item', async () => {
  const { session, key, calls } = setup({ fail: [0, 2] })
  session.setNeighborPreload(true)
  await session.open(key, 1); await tick()
  let state = session.snapshot()
  assert.equal(state.frames[0].asset.phase, 'decoding')
  await session.retry(); await tick()
  assert.equal(calls.load.length, 3)
  decode(session, state.frames[0])
  const frame = state.frames[0]
  session.reportCachedRenderFailure(state.topologyRevision, '0:whole', frame.slotId, frame.asset.assetRequestId, 'whole')
  assert.equal(session.snapshot().frames[0].asset.phase, 'displayed')
  session.reportCachedRenderFailure(state.topologyRevision, '1:whole', frame.slotId, frame.asset.assetRequestId, 'whole')
  assert.equal(session.snapshot().frames[0].asset.phase, 'failed')
  await session.retry(); await tick()
  assert.deepEqual(calls.load.at(-1), ['A-1', 'original', true])
  state = session.snapshot()
  assert.equal(state.window.find(item => item.index === 2).frames[0].asset.phase, 'failed')
  session.close()
})

test('window projections are detached and disabling preload releases only neighbors', async () => {
  const { session, key, calls } = setup()
  session.setNeighborPreload(true)
  await session.open(key, 2); await tick()
  const state = session.snapshot(), item = state.forItem('1:whole')
  assert.equal(item.frames[0].part.sourceIndex, 1)
  item.frames[0].asset.page.width = -20
  state.displayKeys[0] = 'changed'
  assert.equal(session.snapshot().displayKeys[0], '0:whole')
  assert.equal(session.snapshot().window.find(w => w.index === 1).frames[0].asset.page.width, 800)
  session.setNeighborPreload(false)
  assert.deepEqual(calls.release.sort(), ['original:A-1', 'original:A-3'])
  assert.equal(session.snapshot().frames[0].slotId, state.frames[0].slotId)
  session.close()
})

test('cache preload depth warms future destinations without expanding the native render window', async () => {
  const { session, key, calls } = setup({ count: 10, preload: true })
  session.setNeighborPreload(true)
  session.setPreloadDepth(2)
  await session.open(key, 2); await tick()
  const state = session.snapshot()
  assert.deepEqual(state.window.map(item => item.index), [2, 1, 3])
  assert.deepEqual(calls.preload.map(call => call.index), [3, 4])
  assert.equal(calls.load.length, 3)
  session.close()
})

test('spread preload warms every source in complete future destinations', async () => {
  const { session, key, calls } = setup({ count: 9, preload: true })
  session.setPolicy(policy({ layout: 'spread' }))
  session.setNeighborPreload(true)
  session.setPreloadDepth(2)
  await session.open(key); await tick()
  const state = session.snapshot()
  assert.deepEqual(state.frames.map(frame => frame.part.sourceIndex), [0, 1])
  assert.deepEqual(state.window.map(item => item.index), [0, 1])
  assert.deepEqual(calls.preload.map(call => call.index), [2, 3, 4, 5])
  assert.equal(calls.load.length, 4)
  session.close()
})

test('preload depth is bounded, follows continuous visible end and cancels retired demand', async () => {
  const { session, key, calls } = setup({ count: 24, preload: true })
  session.setPolicy(policy({ layout: 'continuous' }))
  session.setNeighborPreload(true)
  session.setPreloadDepth(20)
  await session.open(key, 2); await tick()
  assert.deepEqual(calls.preload.map(call => call.index), [3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
  const retired = calls.preload[0].cancellation
  const state = session.snapshot()
  assert.equal(session.setContinuousRange(2, 4, state.topologyRevision, state.navigationRevision), true)
  await tick()
  assert.equal(retired.isCancelled(), true)
  assert.deepEqual(calls.preload.slice(10).map(call => call.index), [5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
  assert.deepEqual(session.snapshot().window.map(item => item.index), [2, 3, 4, 1, 5])
  session.setPreloadDepth(0)
  assert.equal(calls.preload.at(-1).cancellation.isCancelled(), true)
  assert.deepEqual(session.snapshot().window.map(item => item.index), [2, 3, 4, 1, 5])
  session.close()
})

test('cache preload failure is isolated from visible session readiness', async () => {
  const { session, key } = setup({ count: 5, preloadFailure: true })
  session.setPreloadDepth(2)
  await session.open(key); await tick()
  assert.equal(session.snapshot().phase, 'ready')
  assert.equal(session.snapshot().frames[0].part.sourceIndex, 0)
  session.close()
})

test('automatic target source preparation works with zero normal preload and publishes resolved body metadata', async () => {
  const preparations = []
  const autoReadSource = {
    async prepareAutoReadSource(page, cancellation) {
      cancellation.check()
      preparations.push(page.sourceIndex)
      // Model NextE's preview/body split: the catalog gave a thumbnail-ready
      // page, and only the host resolver proves its body source is usable.
      assert.equal(page.thumbnail.available, true)
      assert.equal(page.bodySourceReady, false)
      const resolved = page.copy()
      resolved.bodySourceReady = true
      return resolved
    },
  }
  const { session, key, calls } = setup({ count: 4, autoReadSource })
  await session.open(key); await tick()
  assert.equal(calls.preload.length, 0)
  assert.equal(session.snapshot().window.some(item => item.index === 1), false)
  session.requestAutoReadTargetSource(); await tick(); await tick()
  assert.deepEqual(preparations, [1])
  assert.equal(session.snapshot().pageMetadata.find(page => page.sourceIndex === 1)?.bodySourceReady, true)
  assert.equal(session.snapshot().window.some(item => item.index === 1), false)
  session.close()
})

test('stopping or closing fences a late automatic-target resolve', async () => {
  for (const mode of ['stop', 'close']) {
    const pending = []
    const autoReadSource = {
      prepareAutoReadSource(page, cancellation) {
        return new Promise(resolve => pending.push({ page: page.copy(), cancellation, resolve }))
      },
    }
    const { session, key } = setup({ count: 3, autoReadSource })
    await session.open(key); await tick()
    session.requestAutoReadTargetSource(); await tick(); await tick()
    assert.equal(pending.length, 1)
    if (mode === 'stop') session.cancelAutoReadSourcePreparations()
    else session.close()
    assert.equal(pending[0].cancellation.isCancelled(), true)
    const resolved = pending[0].page.copy(); resolved.bodySourceReady = true
    pending[0].resolve(resolved); await tick(); await tick()
    if (mode === 'stop') {
      const page = session.snapshot().pageMetadata.find(page => page.sourceIndex === 1)
      assert.equal(page?.bodySourceReady, false)
      session.close()
    } else assert.equal(session.snapshot().phase, 'closed')
  }
})

test('a target resolve retired by leave and return cannot publish at the same index', async () => {
  const pending = []
  const autoReadSource = {
    prepareAutoReadSource(page, cancellation) {
      return new Promise(resolve => pending.push({ page: page.copy(), cancellation, resolve }))
    },
  }
  const { session, key } = setup({ count: 3, autoReadSource })
  await session.open(key); await tick()
  session.requestAutoReadTargetSource(); await tick(); await tick()
  assert.equal(pending.length, 1)
  session.move('next'); await tick()
  session.move('previous'); await tick()
  assert.equal(pending[0].cancellation.isCancelled(), true)
  const stale = pending[0].page.copy(); stale.bodySourceReady = true
  pending[0].resolve(stale); await tick(); await tick()
  assert.equal(session.snapshot().pageMetadata.find(page => page.sourceIndex === 1)?.bodySourceReady, false)
  session.requestAutoReadTargetSource(); await tick(); await tick()
  assert.equal(pending.length, 2)
  const current = pending[1].page.copy(); current.bodySourceReady = true
  pending[1].resolve(current); await tick(); await tick()
  assert.equal(session.snapshot().pageMetadata.find(page => page.sourceIndex === 1)?.bodySourceReady, true)
  session.close()
})

test('successful manual target retry clears a preheat failure and restarts a fresh automatic dwell', async () => {
  let sourceRequests = 0
  const autoReadSource = {
    async prepareAutoReadSource(page) {
      sourceRequests += 1
      if (sourceRequests === 1) throw new Error('temporary_source_failure')
      const resolved = page.copy(); resolved.bodySourceReady = true
      return resolved
    },
  }
  const { session, key } = setup({ count: 3, fail: [1], autoReadSource })
  await session.open(key); await tick()
  decode(session, session.snapshot().frames[0])
  session.requestAutoReadTargetSource(); await tick(); await tick(); await tick()
  let state = session.snapshot()
  assert.equal(sourceRequests, 1)
  assert.equal(state.pageMetadata.find(page => page.sourceIndex === 1)?.bodySourceFailed, true)

  session.move('next'); await tick()
  state = session.snapshot()
  const failed = state.frames[0]
  assert.equal(failed.asset.phase, 'failed')
  assert.equal(await session.retryItem(state.topologyRevision, state.displayKeys[state.displayIndex],
    failed.slotId, failed.asset.requestId), true)
  const retrying = session.snapshot().frames[0]
  assert.equal(retrying.asset.phase, 'decoding')
  decode(session, retrying)
  state = session.snapshot()
  const recovered = state.pageMetadata.find(page => page.sourceIndex === 1)
  assert.equal(recovered?.bodySourceReady, true)
  assert.equal(recovered?.bodySourceFailed, false)

  session.move('previous'); await tick()
  state = session.snapshot()
  if (state.frames[0].asset.phase === 'decoding') decode(session, state.frames[0])
  state = session.snapshot()
  const timers = new Map(); let timerId = 0; let turns = 0
  const controller = new ReaderAutoReadController(() => { turns += 1; return true }, {
    set(callback, delay) { timers.set(++timerId, { callback, delay }); return timerId },
    clear(id) { timers.delete(id) },
  }, () => { session.requestAutoReadTargetSource() })
  controller.update(state, true, false, 2, 'source'); controller.setEnabled(true)
  assert.equal(timers.size, 1)
  assert.equal([...timers.values()][0].delay, 2000)
  const timer = [...timers.values()][0]; timers.clear(); timer.callback()
  assert.equal(turns, 1)
  assert.equal(sourceRequests, 1)
  session.close()
})

test('continuous demand is the visible range plus neighbors, not the entire catalog', async () => {
  const { session, key, calls } = setup({ count: 30, wide: [2] })
  session.setPolicy(policy({ layout: 'continuous', splitWidePages: true }))
  session.setNeighborPreload(true)
  await session.open(key, 2); await tick()
  let s = session.snapshot()
  assert.equal(s.displayCount, 30)
  assert.equal(session.setContinuousRange(2, 5, s.topologyRevision, s.navigationRevision), true)
  await tick(); s = session.snapshot()
  assert.deepEqual(s.window.map(w => w.index), [2, 3, 4, 5, 1, 6])
  assert.equal(calls.load.length, 6)
  assert.equal(calls.open.length, 1)
  assert.equal(s.observedAnchor, null)
  const slot = s.window.find(w => w.index === 5).frames[0].slotId
  assert.equal(session.setContinuousRange(5, 5, s.topologyRevision, s.navigationRevision), true)
  await tick(); s = session.snapshot()
  assert.deepEqual(s.window.map(w => w.index), [5, 4, 6])
  assert.equal(s.frames[0].slotId, slot)
  assert.deepEqual(calls.release.sort(), ['original:A-1', 'original:A-2', 'original:A-3'])
  assert.equal(s.pageMetadata.find(p => p.sourceIndex === 2).width, 1800)
  s.pageMetadata[0].width = -5
  assert.ok(session.snapshot().pageMetadata.every(p => p.width > 0))
  session.close()
})

test('continuous observations require decoded active first-visible original and valid point', async () => {
  const { session, key } = setup()
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key); await tick()
  let s = session.snapshot()
  session.setContinuousRange(0, 1, s.topologyRevision, s.navigationRevision)
  await tick(); s = session.snapshot()
  const current = s.frames[0], next = s.window.find(w => w.index === 1).frames[0]
  const observe = (f, index, y) => session.reportContinuousVisible(s.topologyRevision, s.navigationRevision,
    s.displayKeys[index], f.slotId, f.asset.assetRequestId, 0.5, y)
  assert.equal(observe(current, 0, 0.25), false)
  decode(session, current); decode(session, next)
  assert.equal(session.snapshot().observedAnchor, null)
  assert.equal(observe(next, 1, 0), false)
  for (const y of [-0.1, 1.1, NaN, Infinity]) assert.equal(observe(current, 0, y), false)
  assert.equal(session.reportVisible(s.selectionId, current.slotId, current.asset.assetRequestId, 'whole'), false)
  assert.equal(observe(current, 0, 0.25), true)
  assert.equal(session.snapshot().anchor.y, 0.25)
  assert.equal(session.snapshot().observedAnchor.y, 0.25)
  assert.equal(observe(current, 0, 0.75), true)
  session.setViewportActive(false)
  assert.equal(observe(current, 0, 0.9), false)
  assert.equal(session.snapshot().observedAnchor.y, 0.75)
  session.close()
})

test('fractional continuous movement keeps exact progress without rebuilding presentation snapshots', async () => {
  const { session, key } = setup({ count: 800 })
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  let full = 0
  const positions = []
  session.subscribe(() => { full += 1 }, (anchor, selection) => positions.push([anchor.y, selection]))
  let s = session.snapshot()
  session.setContinuousRange(0, 0, s.topologyRevision, s.navigationRevision)
  await tick(); s = session.snapshot()
  const frame = s.frames[0]
  decode(session, frame)
  const observe = y => session.reportContinuousVisible(s.topologyRevision, s.navigationRevision,
    s.displayKeys[0], frame.slotId, frame.asset.assetRequestId, 0.5, y)
  assert.equal(observe(0), true)
  const baseline = full
  for (let step = 1; step <= 120; step += 1) assert.equal(observe(step / 121), true)
  assert.equal(full, baseline)
  assert.equal(positions.length, 120)
  assert.equal(session.snapshot().observedAnchor.y, 120 / 121)
  assert.equal(session.snapshot().anchor.y, 120 / 121)
  assert.ok(positions.every(value => value[1] === s.selectionId))
  // Range, decoding and explicit navigation remain full presentation updates.
  session.setContinuousRange(1, 1, s.topologyRevision, s.navigationRevision)
  await tick()
  assert.ok(full > baseline)
  const retired = positions.length
  assert.equal(observe(0.5), false)
  assert.equal(positions.length, retired)
  session.close()
})

test('continuous observed coverage excludes a decoded prefetch neighbor and includes a visible terminal row', async () => {
  const { session, key } = setup({ count: 5 })
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key); await tick()
  let state = session.snapshot()
  session.setContinuousRange(2, 3, state.topologyRevision, state.navigationRevision)
  await tick(); state = session.snapshot()
  state.window.flatMap(item => item.frames).forEach(frame => decode(session, frame))
  state = session.snapshot()
  let current = state.window.find(item => item.index === 2).frames[0]
  assert.equal(session.reportContinuousVisible(state.topologyRevision, state.navigationRevision,
    state.displayKeys[2], current.slotId, current.asset.assetRequestId, 0.5, 0.2), true)
  let observed = session.snapshot().observedPosition()
  assert.ok(observed)
  assert.deepEqual(observed.displayedSourceIndexes, [2, 3])
  assert.equal(observed.terminalSourceDisplayed, false)

  state = session.snapshot()
  session.setContinuousRange(3, 4, state.topologyRevision, state.navigationRevision)
  await tick(); state = session.snapshot()
  state.window.flatMap(item => item.frames).forEach(frame => decode(session, frame))
  state = session.snapshot()
  current = state.window.find(item => item.index === 3).frames[0]
  assert.equal(session.reportContinuousVisible(state.topologyRevision, state.navigationRevision,
    state.displayKeys[3], current.slotId, current.asset.assetRequestId, 0.5, 0.4), true)
  observed = session.snapshot().observedPosition()
  assert.deepEqual(observed.displayedSourceIndexes, [3, 4])
  assert.equal(observed.terminalSourceDisplayed, true)
  session.close()
})

test('old continuous demand and geometry cannot undo a navigation or mode command', async () => {
  const { session, key } = setup()
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  let s = session.snapshot(); session.setContinuousRange(0, 0, s.topologyRevision, s.navigationRevision)
  decode(session, s.frames[0]); s = session.snapshot()
  const f = s.frames[0]
  session.move('next'); await tick()
  assert.equal(session.setContinuousRange(0, 0, s.topologyRevision, s.navigationRevision), false)
  assert.equal(session.reportContinuousVisible(s.topologyRevision, s.navigationRevision,
    s.displayKeys[0], f.slotId, f.asset.assetRequestId, 0.5, 0.4), false)
  assert.equal(session.snapshot().anchor.sourceIndexHint, 1)
  const newer = session.snapshot()
  session.setPolicy(policy({ layout: 'single' }))
  assert.equal(session.setContinuousRange(1, 1, newer.topologyRevision, newer.navigationRevision), false)
  session.close()
})

test('continuous normalized original anchor survives thumbnail and layout transitions', async () => {
  const { session, key } = setup()
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  let s = session.snapshot();session.setContinuousRange(0, 0, s.topologyRevision, s.navigationRevision)
  decode(session, s.frames[0]);s = session.snapshot()
  assert.equal(session.reportContinuousVisible(s.topologyRevision, s.navigationRevision,
    s.displayKeys[0], s.frames[0].slotId, s.frames[0].asset.assetRequestId, 0.5, 0.6), true)
  session.setAssetKind('thumbnail');await tick()
  s = session.snapshot();session.setContinuousRange(0, 0, s.topologyRevision, s.navigationRevision)
  decode(session, s.frames[0]);s = session.snapshot()
  assert.equal(session.reportContinuousVisible(s.topologyRevision, s.navigationRevision,
    s.displayKeys[0], s.frames[0].slotId, s.frames[0].asset.assetRequestId, 0.5, 0), false)
  assert.equal(session.snapshot().observedAnchor.y, 0.6)
  session.setAssetKind('original'); await tick()
  assert.equal(session.snapshot().anchor.y, 0.6)
  session.setPolicy(policy({ layout: 'spread' }))
  assert.equal(session.snapshot().anchor.y, 0.6)
  session.setPolicy(policy({ layout: 'continuous' }))
  assert.equal(session.snapshot().anchor.y, 0.6)
  session.close()
})

test('continuous range rejects invalid or inactive demand without acquiring resources', async () => {
  const { session, key, calls } = setup()
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  const s = session.snapshot()
  for (const [start, end] of [[-1, 0], [2, 1], [0, 5], [0.5, 1], [0, Infinity]]) {
    assert.equal(session.setContinuousRange(start, end, s.topologyRevision, s.navigationRevision), false)
  }
  session.setViewportActive(false)
  assert.equal(session.setContinuousRange(1, 2, s.topologyRevision, s.navigationRevision), false)
  assert.equal(calls.load.length, 1)
  assert.equal(session.snapshot().anchor.sourceIndexHint, 0)
  session.close()
})

test('visible neighbor failure retries exactly that request without changing the continuous anchor', async () => {
  const { session, key, calls } = setup({ fail: [1] })
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key); await tick()
  let s = session.snapshot(); session.setContinuousRange(0, 1, s.topologyRevision, s.navigationRevision)
  decode(session, s.frames[0]); s = session.snapshot()
  session.reportContinuousVisible(s.topologyRevision, s.navigationRevision, s.displayKeys[0],
    s.frames[0].slotId, s.frames[0].asset.assetRequestId, 0.5, 0.8)
  s = session.snapshot()
  const failed = s.window.find(w => w.index === 1).frames[0]
  assert.equal(failed.asset.phase, 'failed'); assert.equal(failed.asset.assetRequestId, 0)
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId), true)
  const recovered = session.snapshot()
  assert.equal(recovered.displayIndex, 0)
  assert.equal(recovered.observedAnchor.y, 0.8)
  assert.equal(recovered.frames[0].slotId, s.frames[0].slotId)
  assert.equal(recovered.frames[0].asset.phase, 'displayed')
  assert.equal(recovered.window.find(w => w.index === 1).frames[0].asset.phase, 'decoding')
  assert.deepEqual(calls.load.filter(c => c[2]), [['A-1', 'original', true]])
  assert.equal(calls.release.length, 0); assert.equal(calls.open.length, 1)
  session.close()
})

test('item retry rejects cached-only, wrong, duplicate, retired and inactive requests', async () => {
  const { session, key, calls } = setup({ fail: [1] })
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key); await tick()
  let s = session.snapshot(); session.setContinuousRange(0, 0, s.topologyRevision, s.navigationRevision)
  let failed = s.window.find(w => w.index === 1).frames[0]
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId), false)
  session.setContinuousRange(0, 1, s.topologyRevision, s.navigationRevision); await tick()
  s = session.snapshot(); failed = s.window.find(w => w.index === 1).frames[0]
  for (const args of [[s.topologyRevision + 1, s.displayKeys[1], failed.slotId, failed.asset.requestId],
    [s.topologyRevision, s.displayKeys[0], failed.slotId, failed.asset.requestId],
    [s.topologyRevision, s.displayKeys[1], failed.slotId + 100, failed.asset.requestId],
    [s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId + 100]]) {
    assert.equal(await session.retryItem(...args), false)
  }
  session.setViewportActive(false)
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId), false)
  session.setViewportActive(true)
  const retry = session.retryItem(s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId)
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId), false)
  assert.equal(await retry, true)
  const current = session.snapshot().window.find(w => w.index === 1).frames[0]
  decode(session, current)
  session.reportCachedRenderFailure(s.topologyRevision, s.displayKeys[1], current.slotId, current.asset.assetRequestId, 'whole')
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[1], failed.slotId, failed.asset.requestId), false)
  session.move('next'); session.move('next'); session.move('next'); await tick()
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[1], current.slotId, current.asset.requestId), false)
  assert.equal(calls.load.filter(c => c[2]).length, 1)
  session.close()
})

test('item retry can target one failed spread pane and leaves the other failure untouched', async () => {
  const { session, key, calls } = setup({ fail: [0, 1] })
  session.setPolicy(policy({ layout: 'spread', direction: 'rtl' }))
  await session.open(key); await tick()
  const s = session.snapshot(), right = s.frames.find(f => f.part.sourceIndex === 0)
  assert.equal(await session.retryItem(s.topologyRevision, s.displayKeys[0], right.slotId, right.asset.requestId), true)
  const current = session.snapshot()
  assert.equal(current.frames.find(f => f.part.sourceIndex === 0).asset.phase, 'decoding')
  assert.equal(current.frames.find(f => f.part.sourceIndex === 1).asset.phase, 'failed')
  assert.deepEqual(calls.load.filter(c => c[2]), [['A-0', 'original', true]])
  assert.equal(current.observedAnchor, null)
  session.close()
})

test('manual reload targets one exact spread pane and force-refreshes only its source', async () => {
  const { session, key, calls } = setup({ count: 4 })
  session.setPolicy(policy({ layout: 'spread', direction: 'rtl' }))
  await session.open(key); await tick()
  let s = session.snapshot()
  s.frames.forEach(frame => decode(session, frame))
  s = session.snapshot()
  const right = s.frames.find(frame => frame.part.sourceIndex === 0)
  assert.equal(await session.reloadItem(s.topologyRevision, s.navigationRevision,
    s.displayKeys[s.displayIndex], right.slotId, right.asset.requestId), true)
  const current = session.snapshot()
  assert.equal(current.frames.find(frame => frame.part.sourceIndex === 0).asset.phase, 'decoding')
  assert.equal(current.frames.find(frame => frame.part.sourceIndex === 1).asset.phase, 'displayed')
  assert.deepEqual(calls.load.filter(call => call[2]), [['A-0', 'original', true]])
  assert.equal(await session.reloadItem(s.topologyRevision, s.navigationRevision,
    s.displayKeys[s.displayIndex], right.slotId, right.asset.requestId), false)
  session.close()
})

test('manual reload rejects inactive, stale navigation and offscreen targets', async () => {
  const { session, key, calls } = setup({ count: 5 })
  session.setNeighborPreload(true)
  await session.open(key); await tick()
  let s = session.snapshot()
  s.frames.forEach(frame => decode(session, frame))
  const visible = s.frames[0]
  const neighbor = s.window.find(item => item.index === 1).frames[0]
  assert.equal(await session.reloadItem(s.topologyRevision, s.navigationRevision + 1,
    s.displayKeys[s.displayIndex], visible.slotId, visible.asset.requestId), false)
  assert.equal(await session.reloadItem(s.topologyRevision, s.navigationRevision,
    s.displayKeys[1], neighbor.slotId, neighbor.asset.requestId), false)
  session.setViewportActive(false)
  assert.equal(await session.reloadItem(s.topologyRevision, s.navigationRevision,
    s.displayKeys[s.displayIndex], visible.slotId, visible.asset.requestId), false)
  assert.equal(calls.load.filter(call => call[2]).length, 0)
  session.close()
})

test('late metrics for a previous continuous row preserve the core current original point', async () => {
  const { session, key, catalog } = setup()
  const originalPage = catalog.page
  catalog.page = async (...args) => { const page = await originalPage(...args); page.width = 0; page.height = 0; return page }
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key, 1); await tick()
  let s = session.snapshot()
  session.setContinuousRange(1, 1, s.topologyRevision, s.navigationRevision)
  const previous = s.window.find(w => w.index === 0).frames[0]
  decode(session, previous)
  decode(session, s.frames[0], 800, 1200)
  s = session.snapshot()
  session.reportContinuousVisible(s.topologyRevision, s.navigationRevision, s.displayKeys[1],
    s.frames[0].slotId, s.frames[0].asset.assetRequestId, 0.5, 0.35)
  decode(session, previous, 1200, 700)
  const refined = session.snapshot()
  assert.equal(refined.displayIndex, 1)
  assert.equal(refined.anchor.pageKey, 'A-1'); assert.equal(refined.anchor.y, 0.35)
  assert.equal(refined.observedAnchor.y, 0.35)
  assert.equal(refined.navigationRevision, s.navigationRevision)
  assert.equal(refined.topologyRevision, s.topologyRevision)
  assert.equal(refined.pageMetadata.find(p => p.sourceIndex === 0).height, 700)
  session.close()
})

test('paged retry keeps the selected physical half and rejects the other half action', async () => {
  const { session, key, calls } = setup({ wide: [0] })
  session.setPolicy(policy({ splitWidePages: true })); session.setNeighborPreload(true)
  await session.open(key); await tick()
  decode(session, session.snapshot().frames[0]); session.move('next')
  const before = session.snapshot(), frame = before.frames[0]
  assert.equal(frame.part.fragment, 'right')
  session.reportCachedRenderFailure(before.topologyRevision, '0:right', frame.slotId,
    frame.asset.assetRequestId, 'right')
  const failed = session.snapshot().frames[0]
  assert.equal(failed.asset.phase, 'failed')
  assert.equal(await session.retryItem(before.topologyRevision, '0:left', failed.slotId, failed.asset.requestId), false)
  assert.equal(await session.retryItem(before.topologyRevision, '0:right', failed.slotId, failed.asset.requestId), true)
  const after = session.snapshot()
  assert.equal(after.displayIndex, before.displayIndex)
  assert.equal(after.anchor.fragment, 'right'); assert.equal(after.anchor.x, 0.75)
  assert.equal(after.frames[0].slotId, frame.slotId)
  session.reportCachedRenderFailure(before.topologyRevision, '0:right', frame.slotId,
    frame.asset.assetRequestId, 'right')
  assert.equal(session.snapshot().frames[0].asset.phase, after.frames[0].asset.phase)
  assert.equal(session.snapshot().frames[0].asset.assetRequestId, after.frames[0].asset.assetRequestId)
  assert.deepEqual(calls.load.filter(call => call[2]), [['A-0', 'original', true]])
  decode(session, after.frames[0])
  assert.equal(session.reportVisible(after.selectionId, after.frames[0].slotId,
    after.frames[0].asset.assetRequestId, 'right'), true)
  session.close()
})

test('paged neighbor retry retains the healthy selected original and its observed anchor', async () => {
  const { session, key, calls } = setup()
  session.setPolicy(policy({ layout: 'spread' })); await session.open(key); await tick()
  const initial = session.snapshot()
  initial.frames.forEach(frame => decode(session, frame))
  const before = session.snapshot(), healthy = before.frames[0], other = before.frames[1]
  assert.equal(session.reportVisible(before.selectionId, healthy.slotId, healthy.asset.assetRequestId, 'whole'), true)
  session.reportCachedRenderFailure(before.topologyRevision, before.displayKeys[before.displayIndex],
    other.slotId, other.asset.assetRequestId, 'whole')
  const failed = session.snapshot().frames[1]
  assert.equal(await session.retryItem(before.topologyRevision, before.displayKeys[before.displayIndex],
    failed.slotId, failed.asset.requestId), true)
  const after = session.snapshot()
  assert.equal(after.anchor.pageKey, 'A-0'); assert.equal(after.observedAnchor.pageKey, 'A-0')
  assert.equal(after.frames[0].slotId, healthy.slotId)
  assert.equal(after.frames[0].asset.assetRequestId, healthy.asset.assetRequestId)
  assert.equal(after.frames[0].asset.phase, 'displayed')
  assert.deepEqual(calls.load.filter(call => call[2]), [['A-1', 'original', true]])
  assert.equal(calls.open.length, 1)
  session.close()
})

// User-reported defect (2026-09-22): with first-page-alone spread ([1] | [2,3] | ...),
// tapping the shift-spread button on the single [1] cell must only step the pairing
// offset: the current source page index stays 0 and the page joins the new pair [1,2].
// The old behavior left firstPageAlone unchanged (target=1 is odd, so 1%2===1 was a
// no-op) while moving the anchor to source 1 — a pure page jump, pairing unchanged.
test('single-cell shift steps pairing offset while keeping the current source page', async () => {
  const { session, key } = setup({ count: 6 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await session.open(key); await tick()
  const before = session.snapshot()
  assert.equal(before.policy.firstPageAlone, true)
  assert.equal(before.anchor.sourceIndexHint, 0)
  assert.deepEqual(before.displayKeys, ['0:whole', '1:whole+2:whole', '3:whole+4:whole', '5:whole'])
  assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), true)
  const after = session.snapshot()
  assert.equal(after.policy.firstPageAlone, false, 'the pairing offset must step (flip firstPageAlone)')
  assert.equal(after.anchor.sourceIndexHint, 0, 'the current source page index must not move')
  assert.deepEqual(after.displayKeys, ['0:whole+1:whole', '2:whole+3:whole', '4:whole+5:whole'])
  assert.deepEqual(after.frames.map(frame => frame.part.sourceIndex), [0, 1],
    'the unchanged current page must sit in the left slot of its new pair')
  assert.ok(after.navigationRevision > before.navigationRevision)
  session.close()
})

// Regression locks for the double-cell branches: these are the previously-normal
// behaviors and must stay byte-identical. Pairing always flips; a left-slot page
// advances to its right sibling, a right-slot page keeps its source index.
test('double-cell shift regression: alone-pairing left slot advances to its sibling', async () => {
  const { session, key } = setup({ count: 6 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await session.open(key); await tick()
  const start = session.snapshot()
  assert.equal(session.seekSource(1, key, start.navigationRevision), true); await tick()
  const before = session.snapshot()
  assert.equal(before.anchor.sourceIndexHint, 1)
  assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), true)
  const after = session.snapshot()
  assert.equal(after.policy.firstPageAlone, false)
  assert.equal(after.anchor.sourceIndexHint, 2)
  assert.deepEqual(after.displayKeys, ['0:whole+1:whole', '2:whole+3:whole', '4:whole+5:whole'])
  session.close()
})

test('double-cell shift regression: alone-pairing right slot keeps its source index', async () => {
  const { session, key } = setup({ count: 6 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await session.open(key); await tick()
  const start = session.snapshot()
  assert.equal(session.seekSource(2, key, start.navigationRevision), true); await tick()
  const before = session.snapshot()
  assert.equal(before.anchor.sourceIndexHint, 2)
  assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), true)
  const after = session.snapshot()
  assert.equal(after.policy.firstPageAlone, false)
  assert.equal(after.anchor.sourceIndexHint, 2)
  assert.deepEqual(after.displayKeys, ['0:whole+1:whole', '2:whole+3:whole', '4:whole+5:whole'])
  session.close()
})

test('double-cell shift regression: plain-pairing left slot advances to its sibling', async () => {
  const { session, key } = setup({ count: 6 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: false }))
  await session.open(key); await tick()
  const before = session.snapshot()
  assert.equal(before.anchor.sourceIndexHint, 0)
  assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), true)
  const after = session.snapshot()
  assert.equal(after.policy.firstPageAlone, true)
  assert.equal(after.anchor.sourceIndexHint, 1)
  assert.deepEqual(after.displayKeys, ['0:whole', '1:whole+2:whole', '3:whole+4:whole', '5:whole'])
  session.close()
})

test('double-cell shift regression: plain-pairing right slot keeps its source index', async () => {
  const { session, key } = setup({ count: 6 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: false }))
  await session.open(key); await tick()
  const start = session.snapshot()
  assert.equal(session.seekSource(1, key, start.navigationRevision), true); await tick()
  const before = session.snapshot()
  assert.equal(before.anchor.sourceIndexHint, 1)
  assert.equal(session.shiftSpread(key, before.topologyRevision, before.navigationRevision), true)
  const after = session.snapshot()
  assert.equal(after.policy.firstPageAlone, true)
  assert.equal(after.anchor.sourceIndexHint, 1)
  assert.deepEqual(after.displayKeys, ['0:whole', '1:whole+2:whole', '3:whole+4:whole', '5:whole'])
  session.close()
})

test('shift-spread stays disabled at the single-page and stale-revision boundaries', async () => {
  const only = setup({ count: 1 })
  only.session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await only.session.open(only.key); await tick()
  const single = only.session.snapshot()
  assert.equal(single.canShiftSpread, false)
  assert.equal(only.session.shiftSpread(only.key, single.topologyRevision, single.navigationRevision), false)
  only.session.close()

  const { session, key } = setup({ count: 6 })
  session.setPolicy(policy({ layout: 'spread', firstPageAlone: true }))
  await session.open(key); await tick()
  const ready = session.snapshot()
  assert.equal(session.shiftSpread(key, ready.topologyRevision, ready.navigationRevision + 1), false)
  assert.equal(session.shiftSpread(key, ready.topologyRevision + 1, ready.navigationRevision), false)
  session.close()
})

test('explicit paged depth prepares complete neighboring cells once and reuses slots on selection', async () => {
  const {session,key,calls}=setup({count:12,preload:true})
  session.setNeighborPreload(true); session.setPagedPreloadDepth(2); session.setPreloadDepth(2)
  await session.open(key,4); await tick()
  let s=session.snapshot()
  assert.equal(s.nativeCacheDepth,2)
  assert.deepEqual(s.window.map(w=>w.index),[4,3,5,2,6])
  assert.equal(calls.load.length,5); assert.deepEqual(calls.preload,[])
  const target=s.window.find(w=>w.index===5).frames[0]
  assert.equal(session.selectDisplay(5,s.topologyRevision,s.navigationRevision),true); await tick()
  s=session.snapshot()
  assert.equal(s.frames[0].slotId,target.slotId)
  assert.equal(s.frames[0].asset.assetRequestId,target.asset.assetRequestId)
  assert.equal(calls.load.length,6)
  assert.equal(calls.load.filter(c=>c[0]==='A-5').length,1)
  assert.equal(s.forItem(s.displayKeys[5]).nativeCacheDepth,3)
  session.close()
})

test('explicit paged depth clamps demand and preserves the observed outgoing lease', async () => {
  const {session,key,calls}=setup({count:20,preload:true})
  session.setNeighborPreload(true); session.setPagedPreloadDepth(99)
  await session.open(key,8); await tick()
  let s=session.snapshot(); assert.equal(s.nativeCacheDepth,5); assert.equal(s.window.length,11)
  const frame=s.frames[0]; decode(session,frame)
  s=session.snapshot(); session.reportVisible(s.selectionId,frame.slotId,frame.asset.assetRequestId,frame.part.fragment)
  session.setPagedPreloadDepth(0); s=session.snapshot()
  assert.equal(s.nativeCacheDepth,0); assert.equal(s.window.length,1)
  session.selectDisplay(16,s.topologyRevision,s.navigationRevision); await tick()
  s=session.snapshot(); assert.deepEqual(s.window.map(w=>w.index),[16,8])
  session.setPagedPreloadDepth(NaN); assert.equal(session.snapshot().nativeCacheDepth,0)
  session.close(); const count=calls.load.length
  session.setPagedPreloadDepth(5); await tick(); assert.equal(calls.load.length,count)
})

// The approved two-level cache candidate supersedes f260c8a only for continuous
// native depth. Transport lookahead, nearby reverse leases and paged tests stay.
test('continuous near-screen leases retain reverse neighbors while five future files stay warm', async () => {
  const {session,key,calls}=setup({count:20,preload:true})
  session.setPolicy(policy({layout:'continuous'})); session.setNeighborPreload(true)
  session.setPagedPreloadDepth(5); session.setPreloadDepth(5)
  await session.open(key,4); await tick()
  let s=session.snapshot(); assert.equal(s.nativeCacheDepth,1)
  assert.deepEqual(s.window.map(w=>w.index),[4,3,5])
  assert.deepEqual(calls.preload.map(c=>c.index),[6,7,8,9])
  const retired=calls.preload[0].cancellation
  const original=s.frames[0]; decode(session,original)
  session.setContinuousRange(4,6,s.topologyRevision,s.navigationRevision); await tick()
  s=session.snapshot(); assert.deepEqual(s.window.map(w=>w.index),[4,5,6,3,7])
  assert.deepEqual(calls.preload.slice(-4).map(c=>c.index),[8,9,10,11])
  assert.equal(retired.isCancelled(),true)
  session.setContinuousRange(5,7,s.topologyRevision,s.navigationRevision); await tick()
  s=session.snapshot(); session.setContinuousRange(4,6,s.topologyRevision,s.navigationRevision); await tick()
  s=session.snapshot(); assert.equal(s.frames[0].slotId,original.slotId)
  assert.deepEqual(s.window.map(w=>w.index),[4,5,6,3,7,8])
  assert.equal(s.nativeCacheDepth,2,'native cache must cover the one retained reverse edge')
  assert.equal(s.frames[0].asset.assetRequestId,original.asset.assetRequestId)
  assert.equal(s.frames[0].asset.phase,'displayed')
  assert.equal(calls.load.filter(call=>call[0]==='A-4').length,1)
  assert.equal(calls.release.includes('original:A-4'),false)
  session.setContinuousRange(14,15,s.topologyRevision,s.navigationRevision); await tick()
  s=session.snapshot(); assert.deepEqual(s.window.map(w=>w.index),[14,15,13,16])
  assert.equal(calls.release.includes('original:A-4'),true)
  assert.ok(calls.load.every(call=>call[2]!==true),'window movement never forces file reload')
  session.setPagedPreloadDepth(0); await tick(); s=session.snapshot()
  assert.equal(s.nativeCacheDepth,0); assert.deepEqual(s.window.map(w=>w.index),[14,15])
  assert.deepEqual(calls.preload.slice(-4).map(c=>c.index),[16,17,18,19])
  const pending=calls.preload.at(-1).cancellation
  session.close(); assert.equal(pending.isCancelled(),true)
})

// 133's reverse-scroll blank reopens one bounded, already-leased edge only.
// A retained processed source must keep its existing demand, not re-prepare it.
test('continuous reverse edge keeps its processing consumer until it leaves the near-screen bound', async () => {
  const { ReaderProcessingPolicy } = load('ReaderProcessingCoordinator')
  const { ReaderVariantPreference } = load('ReaderSession')
  const { session, key, calls } = setup({count:20,preload:true})
  session.setPolicy(policy({layout:'continuous'})); session.setNeighborPreload(true)
  session.setPagedPreloadDepth(5); session.setPreloadDepth(5)
  session.setProcessingPolicy(new ReaderProcessingPolicy('existing',false,()=>new ReaderVariantPreference()))
  await session.open(key,8); await tick()
  let s=session.snapshot(); session.setContinuousRange(8,10,s.topologyRevision,s.navigationRevision); await tick()
  const edge=session.snapshot().window.find(w=>w.index===10).frames[0]
  const demand=calls.preload.find(c=>c.index===10).cancellation
  const future=calls.preload.find(c=>c.index===11).cancellation
  s=session.snapshot(); session.setContinuousRange(7,8,s.topologyRevision,s.navigationRevision); await tick()
  s=session.snapshot(); const retained=s.window.find(w=>w.index===10)
  assert.ok(retained,'only the adjacent exited edge survives a reversal')
  assert.equal(retained.frames[0].slotId,edge.slotId)
  assert.equal(demand.isCancelled(),false,'retaining a slot must retain its processing/file consumer')
  assert.equal(future.isCancelled(),false,'a retired native slot inside file lookahead still owns file demand')
  s=session.snapshot(); session.setContinuousRange(2,3,s.topologyRevision,s.navigationRevision); await tick()
  assert.equal(session.snapshot().window.some(w=>w.index===10),false)
  assert.equal(demand.isCancelled(),true)
  session.close()
})

test('explicit paging prepares spread sources once and honors neighbor disable', async () => {
  const {session,key,calls}=setup({count:12,preload:true})
  session.setPolicy(policy({layout:'spread'})); session.setNeighborPreload(true)
  session.setPagedPreloadDepth(2); session.setPreloadDepth(2)
  await session.open(key); await tick()
  assert.deepEqual(session.snapshot().window.map(w=>w.index),[0,1,2])
  assert.equal(calls.load.length,6); assert.deepEqual(calls.preload,[])
  session.setNeighborPreload(false); await tick()
  assert.equal(session.snapshot().window.length,1); assert.equal(session.snapshot().nativeCacheDepth,0)
  session.close()
})

test('automatic spreads keep adjacent full-size pages ready while warming farther originals as files', async () => {
  const {session,key,calls}=setup({count:24,preload:true})
  session.setNeighborPreload(true)
  session.setPagedPreloadDepth(4)
  session.setPreloadDepth(4)
  session.setAutomaticPagingViewport(1000,700)
  session.setPolicy(policy({automaticPaging:true,direction:'rtl'}))
  await session.open(key,8); await tick()
  const initial=session.snapshot()
  assert.equal(initial.nativeCacheDepth,1)
  assert.deepEqual(initial.window.map(item=>item.index),[4,3,5])
  assert.deepEqual(calls.preload.map(call=>call.index),[12,13,14,15,16,17])
  const next=initial.window.find(item=>item.index===5).frames.map(frame=>frame.slotId)
  const {topologyRevision, navigationRevision}=initial
  assert.equal(session.preparePagerTarget(5,topologyRevision,navigationRevision),true)
  assert.deepEqual(session.snapshot().window.map(item=>item.index),[4,3,5])
  assert.equal(session.preparePagerTarget(5,topologyRevision,navigationRevision,'retire-spare'),true)
  assert.deepEqual(session.snapshot().window.map(item=>item.index),[4,3,5])
  assert.equal(session.preparePagerTarget(5,topologyRevision,navigationRevision,'prepare'),true)
  await tick()
  const warming=session.snapshot()
  assert.deepEqual(warming.window.map(item=>item.index),[4,3,5,6])
  assert.equal(warming.anchor.sourceIndexHint,initial.anchor.sourceIndexHint)
  assert.equal(warming.observedAnchor,initial.observedAnchor)
  assert.equal(warming.selectionId,initial.selectionId)
  const edge=warming.window.find(item=>item.index===6).frames.map(frame=>frame.slotId)
  session.move('next'); await tick()
  assert.deepEqual(session.snapshot().frames.map(frame=>frame.slotId),next)
  assert.deepEqual(session.snapshot().window.find(item=>item.index===6).frames.map(frame=>frame.slotId),edge)
  assert.equal(session.preparePagerTarget(5,topologyRevision,navigationRevision,'prepare'),false)
  const landed=session.snapshot()
  let published = 0
  const observed = []
  session.subscribe(() => { published++ }, (anchor, selectionId) => {
    observed.push([anchor.sourceIndexHint, selectionId])
  })
  const current = landed.frames.find(frame => frame.part.sourceIndex === landed.anchor.sourceIndexHint)
  decode(session, current)
  const beforeReceipt = published
  assert.equal(session.reportVisible(landed.selectionId, current.slotId, current.asset.assetRequestId, current.part.fragment),true)
  assert.deepEqual(observed, [[landed.anchor.sourceIndexHint,landed.selectionId]])
  assert.equal(published,beforeReceipt,'confirming a cached landing does not republish its images')
  assert.equal(session.preparePagerTarget(4,landed.topologyRevision,landed.navigationRevision,'prepare'),true)
  await tick()
  assert.deepEqual(session.snapshot().window.map(item=>item.index),[5,4,6,3])
  session.move('previous'); await tick()
  assert.deepEqual(session.snapshot().frames.map(frame=>frame.slotId),initial.frames.map(frame=>frame.slotId))
  session.close()
})

test('rapid reversals reuse the exited preload edge without growing the leased window', async () => {
  for (const layout of ['single', 'spread']) {
    const { session, key, calls } = setup({ count: 80 })
    session.setPolicy(policy({ layout }))
    session.setNeighborPreload(true)
    session.setPagedPreloadDepth(5)
    await session.open(key, layout === 'spread' ? 16 : 8); await tick()
    const start = session.snapshot().displayIndex
    const initialSlots = new Map(session.snapshot().window.flatMap(item =>
      item.frames.map(frame => [frame.part.sourceIndex, frame.slotId])))
    for (let step = 0; step < 12; step++) {
      const before = session.snapshot()
      assert.equal(session.selectDisplay(start + (step % 2 === 0 ? 1 : 0),
        before.topologyRevision, before.navigationRevision), true)
      await tick()
      const current = session.snapshot()
      assert.ok(current.window.length <= 12)
      for (const item of current.window) for (const frame of item.frames) {
        if (initialSlots.has(frame.part.sourceIndex)) {
          assert.equal(frame.slotId, initialSlots.get(frame.part.sourceIndex))
        }
      }
    }
    const uniqueLoads = new Set(calls.load.map(call => call[0]))
    assert.equal(calls.load.length, uniqueLoads.size, 'a reverse swipe must not reload an already leased edge')
    for (let index = start + 2; index < start + 12; index++) {
      const before = session.snapshot()
      session.selectDisplay(index, before.topologyRevision, before.navigationRevision)
      await tick()
      assert.ok(session.snapshot().window.length <= 12, 'forward travel must release older edges')
    }
    assert.ok(calls.release.length > 0)
    session.setNeighborPreload(false)
    assert.equal(session.snapshot().window.length, 1)
    session.close()
    assert.equal(calls.release.length, calls.load.length)
  }
})


test('motion preparation loads the next cache item before selection without advancing progress', async () => {
  const { session, key, calls } = setup({ count: 10 })
  session.setNeighborPreload(true)
  await session.open(key); await tick(); await tick()
  const initial = session.snapshot()
  assert.deepEqual(initial.window.map(item => item.index), [0, 1])
  assert.equal(session.preparePagedTarget(1, initial.topologyRevision, initial.navigationRevision), true)
  await tick(); await tick()
  const preparing = session.snapshot()
  assert.deepEqual(preparing.window.map(item => item.index), [0, 1, 2])
  assert.equal(calls.load.some(call => call[0] === 'A-2'), true)
  assert.equal(preparing.displayIndex, initial.displayIndex)
  assert.equal(preparing.navigationRevision, initial.navigationRevision)
  assert.equal(preparing.anchor.sourceIndexHint, initial.anchor.sourceIndexHint)
  assert.equal(preparing.observedAnchor, null)
  const nextSlot = preparing.window.find(item => item.index === 2).frames[0].slotId
  assert.equal(session.selectDisplay(1, preparing.topologyRevision, preparing.navigationRevision), true)
  await tick()
  const committed = session.snapshot()
  assert.equal(committed.displayIndex, 1)
  assert.equal(committed.window.find(item => item.index === 2).frames[0].slotId, nextSlot)
  assert.equal(session.preparePagedTarget(7, initial.topologyRevision, initial.navigationRevision), false)
  assert.equal(committed.observedAnchor, null)
  session.close()
})

test('motion preparation stays bounded and rejects cancellation/background/retired layout targets', async () => {
  const { session, key, calls } = setup({ count: 10 })
  session.setNeighborPreload(true)
  await session.open(key); await tick(); await tick()
  let s = session.snapshot()
  assert.equal(session.preparePagedTarget(7, s.topologyRevision, s.navigationRevision), true)
  await tick(); await tick()
  s = session.snapshot()
  assert.deepEqual(s.window.map(item => item.index), [0, 1, 7, 6, 8])
  assert.equal(s.displayIndex, 0)
  assert.equal(session.preparePagedTarget(0, s.topologyRevision, s.navigationRevision), true)
  assert.deepEqual(session.snapshot().window.map(item => item.index), [0, 1])
  assert.equal(calls.release.includes('original:A-7'), true)
  assert.equal(session.preparePagedTarget(-1, s.topologyRevision, s.navigationRevision), false)
  assert.equal(session.preparePagedTarget(10, s.topologyRevision, s.navigationRevision), false)
  assert.equal(session.preparePagedTarget(1, s.topologyRevision - 1, s.navigationRevision), false)
  assert.equal(session.preparePagedTarget(1, s.topologyRevision, s.navigationRevision), true)
  session.setViewportActive(false)
  assert.equal(session.preparePagedTarget(2, s.topologyRevision, s.navigationRevision), false)
  assert.deepEqual(session.snapshot().window.map(item => item.index), [0, 1])
  session.close()
  assert.equal(session.preparePagedTarget(1, s.topologyRevision, s.navigationRevision), false)
})


test('continuous demand retains preceding rows while a proven terminal row owns observation', async () => {
  const { session, key } = setup({ count: 5 })
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  let s = session.snapshot()
  assert.equal(session.setContinuousRange(3, 4, s.topologyRevision, s.navigationRevision, 4), true)
  await tick(); s = session.snapshot()
  assert.equal(s.displayIndex, 4)
  assert.equal(s.anchor.sourceIndexHint, 4)
  assert.ok(s.window.some(item => item.index === 3))
  const first = s.window.find(item => item.index === 3).frames[0]
  const last = s.window.find(item => item.index === 4).frames[0]
  decode(session, first); decode(session, last)
  const observe = (index, frame, topology = s.topologyRevision, navigation = s.navigationRevision,
    request = frame.asset.assetRequestId) => session.reportContinuousVisible(topology, navigation,
    s.displayKeys[index], frame.slotId, request, 0.5, 0.25)
  assert.equal(observe(3, first), false)
  assert.equal(observe(4, last, s.topologyRevision - 1), false)
  assert.equal(observe(4, last, s.topologyRevision, s.navigationRevision - 1), false)
  assert.equal(observe(4, last, s.topologyRevision, s.navigationRevision, last.asset.assetRequestId + 1), false)
  assert.equal(observe(4, last), true)
  assert.equal(session.snapshot().observedAnchor.sourceIndexHint, 4)
  for (const position of [2, 5, 3.5, NaN]) {
    assert.equal(session.setContinuousRange(3, 4, s.topologyRevision, s.navigationRevision, position), false)
    assert.equal(session.snapshot().displayIndex, 4)
  }
  // Same demand range still accepts a different selected position; omission keeps legacy start semantics.
  assert.equal(session.setContinuousRange(3, 4, s.topologyRevision, s.navigationRevision), true)
  assert.equal(session.snapshot().displayIndex, 3)
  assert.equal(observe(4, last), false)
  assert.equal(observe(3, first), true)
  session.move('previous'); await tick()
  assert.equal(observe(3, first), false)
  session.close()
})


test('background chronology refresh keeps the current image and anchor while enabling adjacency', async () => {
  const { session, key, calls } = setup({ count: 1 })
  let ready = false
  session.catalog.adjacent = (unit, direction) => ready && direction === 'next'
    ? new ReaderUnitKey(unit.key.scope, unit.key.work, 'B') : null
  await session.open(key); await tick()
  const before = session.snapshot(), loaded = calls.load.length, released = calls.release.length
  assert.equal(before.canNextUnit, false)
  ready = true
  session.refreshAdjacency()
  const after = session.snapshot()
  assert.equal(after.canNextUnit, true)
  assert.deepEqual(after.anchor, before.anchor)
  assert.equal(after.topologyRevision, before.topologyRevision)
  assert.equal(calls.load.length, loaded)
  assert.equal(calls.release.length, released)
  session.close()
})

test('next-unit metadata starts before the image budget and grows without cancelling the first page', async () => {
  // Advance catalogue preparation as requested for the last few pages.
  // Image warming still spends only the remaining lookahead budget.
  const { session, key, calls } = setup({ count: 10, nextUnitPreload: true })
  session.setPreloadDepth(2)
  await session.open(key, 5); await tick()
  assert.equal(calls.nextUnitPreload.length, 0)
  session.seekSource(6, key, session.snapshot().navigationRevision); await tick()
  assert.deepEqual(calls.nextUnitPreload.map(call => call.depth), [0])
  session.seekSource(8, key, session.snapshot().navigationRevision); await tick()
  session.seekSource(9, key, session.snapshot().navigationRevision); await tick()
  assert.deepEqual(calls.nextUnitPreload.map(call => call.depth), [0, 1, 2])
  const active = calls.nextUnitPreload[0].cancellation
  assert.ok(calls.nextUnitPreload.every(call => call.unit.key.unit === 'A' && call.cancellation === active))
  assert.equal(active.isCancelled(), false)
  assert.equal(calls.open.length, 1)
  assert.equal(session.snapshot().unit.key.unit, 'A')
  assert.equal(session.snapshot().anchor.sourceIndexHint, 9)
  session.seekSource(5, key, session.snapshot().navigationRevision); await tick()
  assert.equal(active.isCancelled(), true)
  session.close()
})
test('continuous next-unit lead follows visible end and still works with ordinary processing enabled', async () => {
  const { ReaderProcessingPolicy } = load('ReaderProcessingCoordinator')
  const { ReaderVariantPreference } = load('ReaderSession')
  const { session, key, calls } = setup({ count: 10, nextUnitPreload: true })
  session.setPolicy(policy({ layout: 'continuous' }))
  session.setProcessingPolicy(new ReaderProcessingPolicy('original', false, () => new ReaderVariantPreference()))
  session.setPreloadDepth(2)
  await session.open(key, 5); await tick()
  assert.equal(calls.nextUnitPreload.length, 0)
  const before = session.snapshot()
  session.setContinuousRange(5, 8, before.topologyRevision, before.navigationRevision); await tick()
  assert.equal(calls.nextUnitPreload.length, 1)
  assert.equal(session.snapshot().unit.key.unit, 'A')
  session.close()
})
test('pausing, zero depth, unit replacement and close retire next-unit consumers', async () => {
  const { session, key, calls } = setup({ count: 10, nextUnitPreload: true })
  session.setPreloadDepth(2); await session.open(key, 9); await tick()
  session.setViewportActive(false)
  assert.equal(calls.nextUnitPreload[0].cancellation.isCancelled(), true)
  session.setViewportActive(true); await tick()
  assert.equal(calls.nextUnitPreload.length, 2)
  session.setProcessingActive(false)
  assert.equal(calls.nextUnitPreload[1].cancellation.isCancelled(), true)
  session.setProcessingActive(true); await tick()
  session.setPreloadDepth(0)
  assert.equal(calls.nextUnitPreload[2].cancellation.isCancelled(), true)
  session.setPreloadDepth(2); await tick()
  const retiring = calls.nextUnitPreload.at(-1)
  await session.open(new ReaderUnitKey('source', 'work', 'B')); await tick()
  assert.equal(retiring.cancellation.isCancelled(), true)
  await session.open(key, 9); await tick()
  session.close()
  assert.equal(calls.nextUnitPreload.at(-1).cancellation.isCancelled(), true)
})
test('unavailable next-unit preparation leaves the visible session ready and unchanged', async () => {
  const { session, key, calls } = setup({ count: 10, nextUnitPreload: true, nextUnitPreloadFailure: true })
  session.setPreloadDepth(2); await session.open(key, 9); await tick()
  assert.equal(calls.nextUnitPreload.length, 1)
  assert.equal(calls.open.length, 1)
  assert.equal(session.snapshot().phase, 'ready')
  assert.equal(session.snapshot().unit.key.unit, 'A')
  assert.equal(session.snapshot().anchor.sourceIndexHint, 9)
  session.close()
})


test('next single-page chapter prepares enhancement before navigation and promotes the same in-flight task', async () => {
  const { ReaderProcessingPolicy } = load('ReaderProcessingCoordinator')
  const { ReaderVariantPreference } = load('ReaderSession')
  const calls = [], releases = []
  let finishB, bCancellation
  const key = new ReaderUnitKey('source', 'work', 'A')
  const catalog = {
    async open(target) { return new ReaderUnit(target, target.unit, 1) },
    async page(unit, index) { const page = new ReaderPage(unit.key, `${unit.key.unit}-${index}`, index)
      page.width = 800; page.height = 1200; return page },
    adjacent(unit, direction) { return direction === 'next' && unit.key.unit === 'A'
      ? new ReaderUnitKey('source', 'work', 'B') : null },
  }
  const assets = {
    cancellationMode: 'consumer-only',
    async load(page) { return new ReaderAsset(`original:${page.key}`) },
    async prepareVariant(page, variant, identity, cancellation) {
      calls.push(page.unit.unit)
      const make = () => ({ page: page.copy(), variant, identity,
        async load() { return new ReaderAsset(`enhanced:${page.key}`, () => releases.push(page.key)) } })
      if (page.unit.unit !== 'B') return make()
      bCancellation = cancellation
      return new Promise(resolve => { finishB = () => resolve(make()) })
    },
  }
  const preload = {
    async preload() {},
    async preloadNextUnit(unit, depth, cancellation, onPrepared) {
      if (unit.key.unit === 'A' && depth > 0) onPrepared(new ReaderUnit(new ReaderUnitKey('source', 'work', 'B'), 'B', 1), [0], 0)
    },
  }
  const session = new ReaderPagedSession(catalog, assets, preload)
  session.setViewportActive(true); session.setNeighborPreload(true); session.setPreloadDepth(1)
  session.setProcessingPolicy(new ReaderProcessingPolicy('enhancement', false,
    () => new ReaderVariantPreference('enhanced', 'model')))
  await session.open(key); await tick(); await tick()
  assert.equal(calls.filter(value => value === 'B').length, 1)
  assert.equal(bCancellation.priority, 'prefetch')
  await session.open(new ReaderUnitKey('source', 'work', 'B')); await tick()
  assert.equal(bCancellation.isCancelled(), false)
  assert.equal(bCancellation.priority, 'current')
  finishB(); await tick(); await tick()
  assert.equal(calls.filter(value => value === 'B').length, 1)
  assert.equal(session.snapshot().frames[0].asset.variant, 'enhanced')
  session.close()
  assert.ok(releases.includes('B-0'))
})


test('automatic translation prepares only the immediate next page across chapters', async () => {
  const { ReaderProcessingPolicy } = load('ReaderProcessingCoordinator')
  const { ReaderVariantPreference } = load('ReaderSession')
  const calls = [], key = new ReaderUnitKey('source', 'work', 'A')
  const catalog = {
    async open(target) { return new ReaderUnit(target, target.unit, 1) },
    async page(unit, index) { const page = new ReaderPage(unit.key, `${unit.key.unit}-${index}`, index)
      page.width = 800; page.height = 1200; return page },
    adjacent(unit, direction) { return direction === 'next' && unit.key.unit !== 'C'
      ? new ReaderUnitKey('source', 'work', String.fromCharCode(unit.key.unit.charCodeAt(0) + 1)) : null },
  }
  const assets = {
    cancellationMode: 'consumer-only',
    async load(page) { return new ReaderAsset(`original:${page.key}`) },
    async prepareVariant(page, variant, identity) {
      calls.push(page.unit.unit)
      return { page: page.copy(), variant, identity, async load() { return new ReaderAsset(`translated:${page.key}`) } }
    },
  }
  const preload = { async preload() {}, async preloadNextUnit(unit, depth, cancellation, onPrepared) {
    if (unit.key.unit !== 'A') return
    onPrepared(new ReaderUnit(new ReaderUnitKey('source', 'work', 'B'), 'B', 1), [0], 0)
    if (depth > 1) onPrepared(new ReaderUnit(new ReaderUnitKey('source', 'work', 'C'), 'C', 1), [0], 1)
  } }
  const session = new ReaderPagedSession(catalog, assets, preload)
  session.setViewportActive(true); session.setNeighborPreload(true); session.setPreloadDepth(2)
  session.setProcessingPolicy(new ReaderProcessingPolicy('auto', true,
    (_page, automatic) => new ReaderVariantPreference(automatic ? 'translated' : 'default', automatic ? 'configured' : '')))
  await session.open(key); await tick(); await tick()
  assert.deepEqual(calls.sort(), ['A', 'B'])
  assert.equal(session.snapshot().unit.key.unit, 'A')
  await session.open(new ReaderUnitKey('source', 'work', 'B')); await tick()
  assert.equal(calls.filter(value => value === 'B').length, 1)
  assert.equal(session.snapshot().frames[0].asset.variant, 'translated')
  session.close()
})


// The user's 197 v3 counterexample invalidated the two retained-overlay tests:
// swapping whole chapters without black frames is still not continuous reading.
test('continuous adjacent chapters share one topology and advance only from real visible rows', async () => {
  const { session, key, calls } = setup({ count: 1 })
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key); await tick(); await tick()
  let state = session.snapshot()
  assert.equal(state.displayKeys.length, 2)
  assert.equal(new Set(state.displayKeys).size, 2, 'chapter-local page zero must have distinct identities')
  const topology = state.topologyRevision, navigation = state.navigationRevision
  const first = state.frames[0]
  const next = state.window.find(item => item.index === 1).frames[0]
  decode(session, first); decode(session, next)
  session.setContinuousRange(0, 1, topology, navigation, 0)
  assert.equal(session.reportContinuousVisible(topology, navigation, state.displayKeys[0],
    first.slotId, first.asset.assetRequestId, .5, .7), true)
  assert.equal(session.snapshot().unit.key.unit, 'A')
  session.setContinuousRange(1, 1, topology, navigation, 1)
  assert.equal(session.snapshot().observedPosition(), null, 'demand is not observation')
  assert.equal(session.reportContinuousVisible(topology, navigation, state.displayKeys[1],
    next.slotId, next.asset.assetRequestId, .5, .1), true)
  state = session.snapshot()
  assert.equal(state.unit.key.unit, 'B')
  assert.equal(state.anchor.unit.unit, 'B'); assert.equal(state.anchor.sourceIndexHint, 0)
  assert.equal(state.continuousIndex, 1); assert.equal(state.displayIndex, 0)
  assert.equal(state.topologyRevision, topology); assert.equal(state.navigationRevision, navigation)
  assert.equal(state.observedPosition().anchor.unit.unit, 'B')
  assert.deepEqual(state.observedPosition().displayedSourceIndexes, [0])
  assert.equal(calls.load.filter(call => call[0] === 'A-0').length, 1)
  session.setContinuousRange(0, 1, topology, navigation, 0)
  assert.equal(session.reportContinuousVisible(topology, navigation, state.displayKeys[0],
    first.slotId, first.asset.assetRequestId, .5, .6), true)
  assert.equal(session.snapshot().unit.key.unit, 'A')
  session.close(); session.close()
  assert.deepEqual(calls.release.sort(), ['original:A-0', 'original:B-0'])
})


test('changing chapter eligibility replaces a preloaded neighbor and keeps the selected pixels and offset', async () => {
  const { session, key, catalog } = setup({ count: 1 })
  session.setPolicy(policy({ layout: 'continuous' })); session.setNeighborPreload(true)
  await session.open(key); await tick(); await tick()
  const before = session.snapshot()
  const original = before.frames[0]
  assert.equal(before.continuousPage(1).unit.unit, 'B')
  decode(session, original)
  session.setContinuousRange(0, 0, before.topologyRevision, before.navigationRevision, 0)
  assert.equal(session.reportContinuousVisible(before.topologyRevision, before.navigationRevision, before.displayKeys[0],
    original.slotId, original.asset.assetRequestId, .5, .65), true)
  catalog.adjacent = (unit, direction) => direction === 'next' && unit.key.unit === 'A'
    ? new ReaderUnitKey('source', 'work', 'C') : null
  session.refreshAdjacency(true)
  await tick(); await tick()
  const after = session.snapshot()
  assert.equal(after.anchor.y, .65)
  assert.equal(after.frames[0].asset.assetRequestId, original.asset.assetRequestId)
  assert.equal(after.continuousPage(1, true).unit.unit, 'C')
  assert.notEqual(after.navigationRevision, before.navigationRevision)
  session.close()
})

test('continuous end is returned only for a current forward attempt still at the last row', async () => {
  const { session, key, catalog } = setup({ count: 3 })
  catalog.adjacent = () => null
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key, 2); await tick()
  const { topologyRevision: topology, navigationRevision: navigation, displayKeys } = session.snapshot()
  const stationary = () => true
  assert.equal(session.requestContinuousBoundary(topology, navigation, 'next', displayKeys[1], stationary), null)
  assert.equal(session.requestContinuousBoundary(topology, navigation - 1, 'next', displayKeys[2], stationary), null)
  assert.equal(session.requestContinuousBoundary(topology, navigation, 'next', displayKeys[2], () => false), null)
  assert.ok(session.requestContinuousBoundary(topology, navigation, 'next', displayKeys[2], stationary)?.equals(key))
  session.close()
})

test('a continuous edge swipe retries a failed silent warmup with foreground interaction', async () => {
  const { session, key, catalog } = setup({ count: 3 })
  const open = catalog.open
  const interaction = []
  let rejectWarmup
  catalog.open = async (target, cancellation, interactive = true) => {
    if (target.equals(key)) return open(target, cancellation)
    interaction.push(interactive)
    if (!interactive) await new Promise((_resolve, reject) => { rejectWarmup = reject })
    return open(target, cancellation)
  }
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key, 2)
  await tick()
  assert.deepEqual(interaction, [false])

  const state = session.snapshot()
  const frame = state.frames[0]
  decode(session, frame, 800, 1200)
  session.setContinuousRange(2, 2, state.topologyRevision, state.navigationRevision)
  session.requestContinuousBoundary(state.topologyRevision, state.navigationRevision, 'next', state.displayKeys[2], () => true)
  assert.deepEqual(interaction, [false])
  rejectWarmup(new Error('challenge required'))
  await tick()
  assert.deepEqual(interaction, [false, true])
  assert.equal(session.snapshot().unit.key.unit, 'B')
  session.close()
})

test('a continuous edge swipe survives a pending catalog and moves before the next original loads', async () => {
  for (const atEdge of [true, false]) {
    const a = new ReaderUnitKey('source', 'work', 'A')
    const b = new ReaderUnitKey('source', 'work', 'B')
    let finishCatalog, finishImage
    let nextRequests = 0
    const catalog = {
      async open(key) {
        if (a.equals(key)) return new ReaderUnit(a, 'A', 3)
        nextRequests++
        return new Promise(resolve => { finishCatalog = () => resolve(new ReaderUnit(b, 'B', 3)) })
      },
      async page(unit, index) { return new ReaderPage(unit.key, `${unit.key.unit}-${index}`, index) },
      adjacent(unit, direction) {
        return a.equals(unit.key) && direction === 'next' ? b : b.equals(unit.key) && direction === 'previous' ? a : null
      },
    }
    const assets = {
      cancellationMode: 'consumer-only',
      async load(page) {
        const asset = new ReaderAsset(page.key, () => {})
        if (page.unit.equals(b) && page.sourceIndex === 0) {
          return new Promise(resolve => { finishImage = () => resolve(asset) })
        }
        return asset
      },
    }
    const session = new ReaderPagedSession(catalog, assets)
    session.setViewportActive(true)
    session.setPolicy(policy({ layout: 'continuous' }))
    await session.open(a, 2); await tick()
    let state = session.snapshot()
    const { topologyRevision: topology, navigationRevision: navigation } = state
    assert.equal(state.displayKeys.length, 3)
    const last = state.frames[0]
    decode(session, last)
    session.setContinuousRange(2, 2, topology, navigation)
    const edge = state.displayKeys[2]
    assert.equal(session.reportContinuousVisible(topology, navigation, edge,
      last.slotId, last.asset.assetRequestId, .5, .7), true)
    assert.equal(session.requestContinuousBoundary(topology, navigation, 'next', edge, () => atEdge), null)
    assert.equal(session.snapshot().unit.key.unit, 'A')
    assert.equal(nextRequests, 1, 'the edge should join the running catalog request')
    finishCatalog(); await tick()
    state = session.snapshot()
    assert.equal(state.topologyRevision, topology, 'keep the same continuous list')
    if (atEdge) {
      assert.equal(state.unit.key.unit, 'B')
      assert.equal(state.continuousIndex, 3)
      assert.equal(state.frames[0].asset.phase, 'asset')
      assert.equal(state.observedPosition(), null, 'the loading page cannot commit reading progress')
      finishImage(); await tick()
      state = session.snapshot()
      const first = state.frames[0]
      decode(session, first)
      session.setContinuousRange(3, 3, topology, state.navigationRevision)
      assert.equal(session.reportContinuousVisible(topology, state.navigationRevision, state.displayKeys[3],
        first.slotId, first.asset.assetRequestId, .5, 0), true)
      assert.equal(session.snapshot().observedPosition().anchor.unit.unit, 'B')
    } else {
      assert.equal(state.unit.key.unit, 'A')
      assert.equal(state.navigationRevision, navigation, 'an abandoned edge gesture cannot jump later')
    }
    session.close()
  }
})


test('a continuous tail reserves the next first row without selecting or loading a fictitious page', async () => {
  const { session, key, catalog, calls } = setup({ count: 5 })
  const open = catalog.open
  const successor = new ReaderUnitKey('source', 'work', 'B')
  const successorRow = JSON.stringify(['source', 'work', 'B', 0])
  let fail, finish, attempts = 0
  catalog.open = (target) => {
    if (!target.equals(successor)) return open(target)
    attempts++
    return new Promise((resolve, reject) => {
      fail = () => reject(new Error('sample catalog failure'))
      finish = () => resolve(new ReaderUnit(successor, 'B', 5))
    })
  }
  session.setPolicy(policy({ layout: 'continuous' }))
  await session.open(key); await tick()
  let state = session.snapshot()
  const { topologyRevision: topology, navigationRevision: navigation } = state
  assert.equal(state.continuousContinuationKey, successorRow)
  assert.equal(state.displayKeys.length, 5)
  assert.equal(attempts, 0, 'the reserved row does not start a far-away catalog request')
  assert.equal(session.setContinuousRange(3, 5, topology, navigation), false, 'the reserved row is not observable')
  const adjacent = catalog.adjacent
  catalog.adjacent = () => null
  session.refreshAdjacency()
  assert.equal(session.setContinuousRange(3, 4, topology, navigation), true)
  assert.equal(attempts, 0)
  catalog.adjacent = adjacent
  session.refreshAdjacency()
  await tick()
  assert.equal(attempts, 1)
  assert.equal(calls.load.some(call => call[0].startsWith('B-')), false)
  fail(); await tick()
  state = session.snapshot()
  assert.equal(state.continuousContinuationKey, successorRow)
  assert.equal(state.continuousContinuationFailed, true)
  session.retryContinuousContinuation(successorRow, topology, navigation - 1)
  assert.equal(attempts, 1)
  session.retryContinuousContinuation(successorRow, topology, navigation)
  assert.equal(attempts, 2)
  assert.equal(session.snapshot().continuousContinuationFailed, false)
  finish(); await tick()
  state = session.snapshot()
  assert.equal(state.continuousContinuationKey, '', 'there is no reserved row at the true end')
  assert.equal(state.displayKeys[5], successorRow, 'the native row key survives its replacement')
  assert.equal(state.navigationRevision, navigation, 'the catalog cannot jump the scroller')
  assert.equal(state.unit.key.unit, 'A')
  assert.equal(state.observedPosition(), null)
  session.close()
})


test('resume on either opening page can join the previous chapter without replacing the list', async () => {
  for (const startPage of [0, 1]) {
    const { session, key, catalog, calls } = setup({ count: 5 })
    const previous = new ReaderUnitKey(key.scope, key.work, 'previous')
    let finish, reject, attempts = 0
    const open = catalog.open
    catalog.adjacent = (unit, direction) => unit.key.equals(key) && direction === 'previous' ? previous : null
    catalog.open = (target) => {
      if (!target.equals(previous)) return open(target)
      attempts++
      return new Promise((resolve, fail) => {
        finish = () => resolve(new ReaderUnit(previous, 'previous', 7))
        reject = fail
      })
    }
    session.setPolicy(policy({ layout: 'continuous' }))
    await session.open(key, startPage); await tick()
    const initial = session.snapshot()
    const { topologyRevision: topology, navigationRevision: navigation } = initial
    const reserved = initial.continuousPredecessorKey
    assert.ok(reserved)
    assert.equal(initial.continuousIndex, startPage)
    assert.equal(initial.unit.key.unit, key.unit)
    assert.equal(initial.window.some(item => item.key === reserved), false)
    assert.equal(calls.load.some(([page]) => page.startsWith('previous-')), false)
    assert.equal(attempts, 1)
    if (startPage === 1) {
      reject(new Error('catalog temporarily unavailable')); await tick()
      assert.equal(session.snapshot().continuousPredecessorFailed, true)
      assert.equal(attempts, 1)
      session.retryContinuousContinuation(reserved, topology, navigation)
      assert.equal(attempts, 2)
    }
    finish(); await tick()
    let state = session.snapshot()
    assert.equal(state.continuousPredecessorKey, '')
    assert.equal(state.displayKeys[6], reserved)
    assert.equal(state.continuousIndex, 7 + startPage)
    assert.equal(state.topologyRevision, topology)
    assert.equal(state.navigationRevision, navigation)
    assert.equal(state.unit.key.unit, key.unit)
    assert.equal(state.observedPosition(), null)
    assert.equal(session.setContinuousRange(6, 7, topology, navigation, 6), true)
    await tick()
    const last = session.snapshot().frames[0]
    assert.equal(last.part.sourceIndex, 6)
    assert.equal(last.part.unit.unit, previous.unit)
    decode(session, last)
    assert.equal(session.reportContinuousVisible(topology, navigation, reserved,
      last.slotId, last.asset.assetRequestId, .5, .7), true)
    assert.equal(session.snapshot().observedPosition().anchor.sourceIndexHint, 6)
    session.close()
  }
})

test('continuous file processing spans five single-page units while native leases stay near the viewport', async () => {
  const { ReaderProcessingPolicy } = load('ReaderProcessingCoordinator')
  const { ReaderVariantPreference } = load('ReaderSession')
  const prepared = [], released = []
  const catalog = {
    async open(key) { return new ReaderUnit(key, key.unit, 1) },
    async page(unit, index) {
      const page = new ReaderPage(unit.key, unit.key.unit + '-page', index)
      page.width = 800; page.height = 1200; return page
    },
    adjacent(unit, direction) {
      const value = Number(unit.key.unit) + (direction === 'next' ? 1 : -1)
      return value >= 0 && value < 20 ? new ReaderUnitKey('source', 'work', String(value)) : null
    },
  }
  const assets = {
    cancellationMode: 'consumer-only',
    async load(page) { return new ReaderAsset('original:' + page.unit.unit, () => released.push(page.unit.unit)) },
    async prepareVariant(page, variant, identity) {
      prepared.push(page.unit.unit)
      return { page, variant, identity,
        async load() { return new ReaderAsset('enhanced:' + page.unit.unit, () => {}) } }
    },
  }
  const session = new ReaderPagedSession(catalog, assets)
  session.setViewportActive(true); session.setPolicy(policy({ layout: 'continuous' }))
  session.setNeighborPreload(true); session.setPagedPreloadDepth(5); session.setPreloadDepth(5)
  session.setProcessingPolicy(new ReaderProcessingPolicy('enhance', false,
    page => new ReaderVariantPreference('enhanced', 'enhance:' + page.unit.unit)))
  await session.open(new ReaderUnitKey('source', 'work', '0'))
  for (let count = 0; count < 8; count++) await tick()
  let state = session.snapshot()
  assert.deepEqual([...new Set(prepared)].sort(), ['0','1','2','3','4','5'])
  assert.ok(state.window.length <= 3, 'file/processing lookahead must not mount all native images')
  assert.equal(state.observedPosition(), null)
  const topology = state.topologyRevision, navigation = state.navigationRevision
  session.setContinuousRange(3, 3, topology, navigation)
  for (let count = 0; count < 8; count++) await tick()
  state = session.snapshot()
  assert.equal(state.unit.key.unit, '3')
  // 197 native counterexample: deleting unmeasured preceding rows changes the visible offset.
  assert.ok(state.displayKeys.includes(JSON.stringify(['source', 'work', '0', 0])),
    'reading keeps discovered row metadata; the bounded native/processing owners still retire assets')
  assert.ok(state.window.length <= 4)
  assert.equal(state.topologyRevision, topology); assert.equal(state.navigationRevision, navigation)
  assert.equal(state.observedPosition(), null, 'prepared or demanded future pages cannot write reading progress')
  session.close()
})


// 197 recording 66: chapter replacement cleared the canvas despite warmed files.
// A page in another real unit must be a native neighbor, not a new open().
test('prepared native chapter neighbors retain decoded slots, local progress and the previous final page', async () => {
  for (const direction of ['ltr', 'rtl']) {
    const opens = [], loads = [], releases = []
    const a = new ReaderUnitKey('source', 'work', 'A'), b = new ReaderUnitKey('source', 'work', 'B')
    const catalog = {
      async open(key) { opens.push(key.unit); return new ReaderUnit(key, key.unit, key.unit === 'A' ? 3 : 1) },
      async page(unit, index) {
        const page = new ReaderPage(unit.key, `${unit.key.unit}-${index}`, index)
        page.width = 800; page.height = 1200; return page
      },
      adjacent(unit, d) { return unit.key.unit === 'A' && d === 'next' ? b :
        unit.key.unit === 'B' && d === 'previous' ? a : null },
    }
    const assets = { cancellationMode: 'consumer-only', async load(page) {
      loads.push(page.key); return new ReaderAsset(page.key, () => releases.push(page.key))
    } }
    const preload = { async preload() {}, async preloadNextUnit(unit, depth, cancel, prepared) {
      if (unit.key.unit === 'A' && depth > 0) prepared(new ReaderUnit(b, 'B', 1), [0], 0)
    } }
    const session = new ReaderPagedSession(catalog, assets, preload)
    session.setPolicy(policy({ direction })); session.setViewportActive(true)
    session.setNeighborPreload(true); session.setPagedPreloadDepth(1); session.setPreloadDepth(2)
    await session.open(a, 2); await tick(); await tick()
    let state = session.snapshot()
    assert.equal(state.displayCount, 3)
    assert.equal(state.pagerKeys.length, 4)
    assert.equal(new Set(state.pagerKeys).size, 4)
    const lastA = state.frames[0], next = state.pagerWindow.find(x => x.index === state.pagerIndex + 1).frames[0]
    assert.equal(next.part.unit.unit, 'B'); assert.equal(next.part.sourceIndex, 0)
    decode(session, lastA); decode(session, next)
    state = session.snapshot()
    assert.equal(session.reportVisible(state.selectionId, next.slotId, next.asset.assetRequestId, 'whole'), false,
      'cached chapter decode is not visible progress')
    const nativeKeys = state.pagerKeys.slice(), topology = state.topologyRevision
    assert.equal(session.selectPagerIndex(state.pagerIndex + 1, topology, state.navigationRevision), true)
    state = session.snapshot()
    assert.equal(state.unit.key.unit, 'B'); assert.equal(state.displayIndex, 0); assert.equal(state.displayCount, 1)
    assert.equal(state.frames[0].slotId, next.slotId)
    assert.equal(state.frames[0].asset.phase, 'displayed')
    assert.equal(state.observedPosition(), null)
    assert.deepEqual(state.pagerKeys, nativeKeys); assert.equal(state.topologyRevision, topology)
    assert.equal(session.reportVisible(state.selectionId, lastA.slotId, lastA.asset.assetRequestId, 'whole'), false)
    assert.equal(session.reportVisible(state.selectionId, next.slotId, next.asset.assetRequestId, 'whole'), true)
    assert.equal(session.snapshot().observedPosition().anchor.unit.unit, 'B')
    state = session.snapshot()
    assert.equal(session.selectPagerIndex(state.pagerIndex - 1, topology, state.navigationRevision), true)
    state = session.snapshot()
    assert.equal(state.unit.key.unit, 'A'); assert.equal(state.anchor.sourceIndexHint, 2)
    assert.equal(state.frames[0].slotId, lastA.slotId)
    assert.equal(loads.filter(x => x === 'A-2').length, 1)
    assert.equal(loads.filter(x => x === 'B-0').length, 1)
    assert.deepEqual(opens, ['A'])
    assert.equal(releases.includes('A-2'), false); assert.equal(releases.includes('B-0'), false)
    session.close()
    assert.equal(releases.filter(x => x === 'A-2').length, 1)
    assert.equal(releases.filter(x => x === 'B-0').length, 1)
  }
})
