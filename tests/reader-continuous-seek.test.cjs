const assert = require('node:assert/strict')
const { test } = require('node:test')
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm')
const ts = require(process.env.READER_KIT_TYPESCRIPT || '/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript')
const load = require('./load-core.cjs')
const core = { ...load('ReaderSession'), ...load('ReaderDisplayMap'), ...load('ReaderPagedSession') }
const root = path.join(__dirname, '../reader-ui/src/main/ets')
const read = name => fs.readFileSync(path.join(root, name + '.ets'), 'utf8')
const listSource = read('ReaderContinuousSurface')
const tick = () => new Promise(resolve => setImmediate(resolve))

function astClass(source, name) {
  const ast = ts.createSourceFile('fixture.ts', source.replace(/\bstruct /g, 'class '), ts.ScriptTarget.Latest, true)
  return { ast, cls: ast.statements.find(node => ts.isClassDeclaration(node) && node.name.text === name) }
}
function methods(source, name, names) {
  const { ast, cls } = astClass(source, name)
  return names.map(name => cls.members.find(member => member.name?.getText(ast) === name).getText(ast)).join('\n')
}
function evaluate(source, globals = {}) {
  const exports = {}
  vm.runInNewContext(ts.transpileModule(source, { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020, experimentalDecorators: true,
  } }).outputText, { exports, Monitor: () => () => {}, ...globals })
  return exports
}
// Run the actual ArkUI event bodies rather than reproducing their branches.
function listCallback(name, next) {
  const start = listSource.indexOf('.' + name + '(') + name.length + 2
  const end = listSource.indexOf('\n    .' + next + '(', start)
  return listSource.slice(start, end).trim().slice(0, -1)
}
const ScrollSource = { DRAG: 0, FLING: 1, SCROLLER: 6, SCROLLER_ANIMATION: 7 }
const ScrollState = { Idle: 0, Scroll: 1, Fling: 2 }
const SliderChangeMode = { Begin: 0, Moving: 1, End: 2, Click: 3 }
const Chrome = evaluate(`export class Chrome {
  ${methods(read('ReaderChrome'), 'ReaderChrome', ['count', 'page', 'value', 'beginSeek', 'commitSeek', 'sliderChanged', 'cancelSeek'])}
}`, { SliderChangeMode }).Chrome
const sourceClass = astClass(listSource, 'ReaderContinuousIndexSource').cls.getText()
const IndexSource = evaluate(sourceClass.replace('class ReaderContinuousIndexSource', 'export class ReaderContinuousIndexSource')).ReaderContinuousIndexSource

test('vertical auto-scroll uses elapsed time and stops at the last row of the current chapter', () => {
  const { List } = evaluate(`export class List {
    ${methods(listSource, 'ReaderContinuousList', ['advanceAutoScroll'])}
  }`)
  const list = new List()
  const moves = []
  let bottom = 845
  let stops = 0
  Object.assign(list, {
    autoFrameTime: 0, autoScrollSpeed: 100, pendingPosition: false, fullyVisible: true,
    lockedKey: '', zoomedKey: '', leadingCatalogRows: 1, first: 4, last: 6,
    viewportExtent: () => 800, itemStart: rect => rect.y, itemExtent: rect => rect.height,
    snapshot: { unit: { pageCount: 4 }, continuousIndex: 4, displayIndex: 2,
      frames: [{ asset: { hasDisplayedPixels: () => true } }] },
    scroller: {
      getItemRect(index) { assert.equal(index, 6); return { y: bottom - 500, height: 500 } },
      scrollBy(x, y) { moves.push([x, y]); bottom -= y },
    },
    onAutoScrollStop() { stops++ },
  })
  list.advanceAutoScroll(100_000_000)
  list.advanceAutoScroll(120_000_000)
  assert.deepEqual(moves, [[0, 2]])
  bottom = 801
  list.advanceAutoScroll(140_000_000)
  assert.deepEqual(moves, [[0, 2], [0, 1]])
  list.advanceAutoScroll(160_000_000)
  assert.equal(stops, 1)
})

// The native boundary is intentionally virtual: scrollToIndex is a request, a
// later layout applies it against native keys, and frame/timer queues are independent.
// No onWillScroll is manufactured for an unanimated scrollToIndex (per ArkUI).
async function fixture({ start = 3, previous = false, heights = [250, 300, 1000, 1200, 300] } = {}) {
  const key = new core.ReaderUnitKey('source', 'work', 'chapter')
  const prior = new core.ReaderUnitKey('source', 'work', 'previous')
  let finishPrevious
  const catalog = {
    async open(unit) {
      if (unit.equals(prior)) return new Promise(resolve => { finishPrevious = () => resolve(new core.ReaderUnit(prior, 'previous', 3)) })
      return new core.ReaderUnit(unit, 'chapter', heights.length)
    },
    async page(unit, index) {
      const page = new core.ReaderPage(unit.key, unit.key.unit + '-' + index, index)
      page.width = 400; page.height = unit.key.equals(key) ? heights[index] : (400 / .75)
      return page
    },
    adjacent(unit, direction) { return previous && unit.key.equals(key) && direction === 'previous' ? prior : null },
  }
  const session = new core.ReaderPagedSession(catalog, {
    cancellationMode: 'consumer-only',
    async load(page) { return new core.ReaderAsset('file://' + page.key, () => {}) },
  })
  const policy = new core.ReaderDisplayPolicy(); policy.layout = 'continuous'
  session.setViewportActive(true); session.setPolicy(policy); await session.open(key, start); await tick()
  const timers = [], cancelled = new Set(), frames = [], scrolls = [], ranges = [], visible = [], previews = []
  const List = evaluate(`export class List {
    ${methods(listSource, 'ReaderContinuousList', ['horizontal', 'rtl', 'viewportExtent', 'webtoonImageWidth',
      'itemStart', 'itemExtent', 'imageAspectRatio', 'imageExtent', 'imageWidth', 'imageHeight', 'rotates',
      'nativeKeys', 'onSnapshotChanged', 'updateListOptions', 'updateRowPresentations', 'invalidatePosition', 'releasePosition', 'schedulePosition',
      'moveViewport', 'viewportTurnDistance', 'scrollOffset',
      'rememberFirst', 'scheduleMeasure', 'measuredPosition', 'rememberContinuation', 'onRowGeometry', 'refreshEntryPosition',
      'refreshEntryAnchorGeometry', 'waitingForEntryAnchor'])}
    willScroll(offset, state, source) { (${listCallback('onWillScroll', 'onDidScroll')})(offset, state, source) }
    didScroll(offset, state) { (${listCallback('onDidScroll', 'onScrollStop')})(offset, state) }
    scrollIndex(start, end) { (${listCallback('onScrollIndex', 'onWillScroll')})(start, end) }
  }`, {
    clearTimeout: id => cancelled.add(id),
    setTimeout: fn => { timers.push(fn); return timers.length },
    ReaderContinuousAfterLayout: class { constructor(action) { this.action = action } },
    LengthMetrics: { vp: v => v }, ScrollAlign: { START: 'start' }, ScrollSource, ScrollState,
    readerPolicyRotatesPage: core.readerPolicyRotatesPage,
    readerPagedFrameAspectRatio: core.readerPagedFrameAspectRatio,
    READER_CONTINUOUS_DEFAULT_TURN_DISTANCE: 0.75,
  }).List
  const list = new List(), chrome = new Chrome()
  const state = session.snapshot()
  Object.assign(list, { snapshot: state, source: new IndexSource([]), active: true, disposed: false,
    viewWidth: 400, viewHeight: 800, appliedWebtoonWidthRatio: 1, widthAnchorInset: null,
    webtoonTurnDistanceRatio: 0.75, pageTurnAnimation: false,
    fullyVisible: true, createdRevision: state.topologyRevision, lastNavigation: state.navigationRevision,
    first: state.continuousIndex, last: state.continuousIndex, pendingPosition: true,
    positionInFlight: false, positionTimer: 0, positionEpoch: 0, positionTarget: -1, positionX: .5, positionY: 0,
    measureTimer: 0, geometryRevision: 0, rowGeometry: new Map(), nativeReady: new Map(), displayedRows: new Map(),
    entryAnchorKey: '', entryTransition: null, entryPosition: null, moving: false,
    continuationAnchorKey: '', continuationAnchorEdge: 0, continuationAnchorAtEnd: false,
    leadingCatalogRows: state.continuousPredecessorKey ? 1 : 0,
    cropRegions: new Map(), cropModeEnabled: false, lockedKey: '', zoomedKey: '',
    boundarySwipe: { cancel() {} }, boundaryIntent: 0,
    getUIContext: () => ({ vp2px: v => v, px2vp: v => v, postFrameCallback: callback => frames.push(callback.action) }),
    onRange: (...args) => { ranges.push(args); return session.setContinuousRange(...args) },
    onVisible: (...args) => { visible.push(args); return session.reportContinuousVisible(...args) },
  })
  Object.assign(chrome, { snapshot: state, active: true, preview: -1, seekUnit: null, seekNavigation: -1,
    onPreview: (...args) => previews.push(args),
    onSeek: (...args) => assert.equal(session.seekSource(...args), true),
  })
  list.source.update(list.nativeKeys())
  let offset = 0
  const sizes = () => Array.from({ length: list.source.totalCount() }, (_, i) => {
    const key = list.source.getData(i)
    const index = list.snapshot.displayKeys.indexOf(key)
    return index < 0 ? 800 : list.imageExtent(index)
  })
  const rect = index => {
    const values = sizes()
    return { x: 0, width: 400, y: values.slice(0, index).reduce((a, b) => a + b, 0) - offset, height: values[index] || 0 }
  }
  const hit = (_x, y) => sizes().findIndex((_value, index) => { const r = rect(index); return r.y <= y && r.y + r.height > y })
  list.scroller = {
    scrollToIndex(index, smooth, _align, options) { assert.equal(smooth, false); scrolls.push([index, options.extraOffset]) },
    getItemIndex: hit, getItemRect: rect,
    currentOffset: () => ({ xOffset: 0, yOffset: offset }),
    isAtEnd: () => offset + 800 >= sizes().reduce((a, b) => a + b, 0),
    scrollBy(_x, y) {
      list.willScroll(y, ScrollState.Scroll, ScrollSource.SCROLLER)
      layout(0, offset + y)
    },
  }
  function paramOnly() { list.snapshot = chrome.snapshot = session.snapshot() }
  function sync() { paramOnly(); list.onSnapshotChanged() }
  function run(id, stale = false) { assert.ok(id > 0); if (stale || !cancelled.has(id)) timers[id - 1]() }
  function layout(index, extra = 0) {
    const values = sizes()
    const wanted = values.slice(0, index).reduce((a, b) => a + b, 0) + extra
    offset = Math.max(0, Math.min(wanted, values.reduce((a, b) => a + b, 0) - 800))
    const shown = values.map((_v, i) => i).filter(i => { const r = rect(i); return r.y < 800 && r.y + r.height > 0 })
    list.scrollIndex(shown[0], shown.at(-1)); list.didScroll(0, ScrollState.Idle)
  }
  async function present() {
    await tick(); paramOnly()
    for (const item of list.snapshot.window) {
      const frame = item.frames[0]
      if (frame.asset.phase === 'decoding') session.reportPresentation(frame.slotId, frame.asset.assetRequestId, true,
        frame.asset.page.width, frame.asset.page.height)
      if (frame.asset.assetRequestId > 0) list.nativeReady.set(item.key, `${frame.slotId}:${frame.asset.assetRequestId}`)
    }
    sync()
  }
  function observe() { if (list.measureTimer) run(list.measureTimer); paramOnly() }
  function dragTo(page) {
    chrome.sliderChanged(chrome.page(), SliderChangeMode.Begin)
    chrome.sliderChanged(page, SliderChangeMode.Moving)
    chrome.sliderChanged(page, SliderChangeMode.End)
    sync()
  }
  function land() { layout(...scrolls.at(-1)); frames.shift()() }
  async function settle() {
    // Native dimensions may replace an estimate during the first command.
    // Run the actual re-positioning branch before checking observations.
    for (let pass = 0; list.pendingPosition && pass < 5; pass++) {
      await present()
      if (list.positionTimer) run(list.positionTimer)
      assert.ok(frames.length, 'pending target has a native frame to complete')
      land()
    }
    assert.equal(list.pendingPosition, false)
    observe(); await present(); observe()
  }
  await settle()
  // Opening already positioned and observed the resume page. Separate that
  // command from the slider operations under test.
  scrolls.length = 0
  return { session, key, prior, list, chrome, timers, cancelled, frames, scrolls, ranges, visible, previews,
    run, sync, paramOnly, layout, present, observe, dragTo, land, settle, rect,
    finishPrevious: () => { assert.ok(finishPrevious); finishPrevious() } }
}

test('drag preview stays local; a trailing fling cannot cancel a committed first-page seek', async () => {
  const f = await fixture()
  try {
    const old = f.session.snapshot()
    assert.equal(old.observedAnchor.sourceIndexHint, 3)
    assert.ok(f.rect(0).y + f.rect(0).height <= 0, 'page one is not in the old viewport')
    f.chrome.sliderChanged(4, SliderChangeMode.Begin)
    f.chrome.sliderChanged(1, SliderChangeMode.Moving)
    assert.equal(f.chrome.value(), 1)
    assert.equal(f.session.snapshot().anchor.sourceIndexHint, 3)
    assert.equal(f.session.snapshot().navigationRevision, old.navigationRevision)
    assert.equal(f.scrolls.length, 0)
    f.chrome.sliderChanged(1, SliderChangeMode.End); f.sync()
    assert.equal(f.session.snapshot().anchor.sourceIndexHint, 0, 'command is not proof of a displayed frame')
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 3)
    assert.ok(f.rect(0).y + f.rect(0).height <= 0, 'command anchor may precede the native landing')
    const pending = f.list.positionTimer
    // A previous List fling frame can still arrive after the new command, before
    // its timer submits scrollToIndex. This is not a new user gesture.
    f.list.willScroll(30, ScrollState.Fling, ScrollSource.FLING)
    assert.equal(f.list.pendingPosition, true, 'old motion must not release the new target')
    assert.equal(f.cancelled.has(pending), false)
    f.run(pending); assert.deepEqual(f.scrolls.at(-1), [0, 0])
    await f.settle()
    assert.equal(f.rect(0).y, 0, 'native viewport actually landed on page one')
    assert.equal(f.list.positionTarget, 0)
    assert.equal(f.session.snapshot().anchor.sourceIndexHint, 0)
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 0)
    // A fresh user gesture after confirmation may own the next observation.
    assert.equal(f.list.pendingPosition, false)
    assert.equal(f.list.positionInFlight, false)
    f.list.willScroll(50, ScrollState.Scroll, ScrollSource.DRAG)
    f.list.didScroll(50, ScrollState.Scroll)
    assert.equal(f.list.positionTarget, -1, 'fresh drag releases the confirmed seek')
    assert.equal(f.list.moving, true)
    f.layout(2); f.observe(); await f.present(); f.observe()
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 2)
    // Subsequent real user inertia follows the new geometry, not the seek.
    f.list.willScroll(50, ScrollState.Fling, ScrollSource.FLING)
    f.list.didScroll(50, ScrollState.Fling)
    assert.equal(f.list.moving, true)
    f.layout(3); f.observe(); await f.present(); f.observe()
    assert.equal(f.list.positionTarget, -1)
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 3)
  } finally { f.session.close() }
})

test('old native measurements cannot take the navigation revision that the List has not adopted', async () => {
  const f = await fixture()
  try {
    const old = f.session.snapshot()
    f.chrome.sliderChanged(1, SliderChangeMode.Click)
    f.paramOnly() // Param publication precedes its Monitor in this fixture.
    assert.notEqual(f.list.lastNavigation, f.list.snapshot.navigationRevision)
    const rangeCount = f.ranges.length
    f.list.didScroll(0, ScrollState.Fling)
    if (f.list.measureTimer) f.run(f.list.measureTimer)
    assert.equal(f.ranges.length, rangeCount, 'old rectangles may not use the new revision')
    assert.equal(f.session.snapshot().anchor.sourceIndexHint, 0)
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, old.observedAnchor.sourceIndexHint)
    f.sync(); await f.settle()
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 0)
  } finally { f.session.close() }
})

test('a reserved head expanding before the seek layout must retain the requested source row identity', async () => {
  const f = await fixture({ start: 1, previous: true, heights: [400 / .75, 400 / .75, 400 / .75, 400 / .75] })
  try {
    assert.ok(f.list.snapshot.continuousPredecessorKey)
    f.dragTo(1); f.run(f.list.positionTimer)
    const target = f.list.snapshot.displayKeys[f.list.positionTarget]
    assert.deepEqual(f.scrolls.at(-1), [1, 0], 'native index includes the reserved head')
    f.finishPrevious(); await tick(); await f.present()
    assert.equal(f.list.snapshot.continuousPredecessorKey, '')
    assert.equal(f.list.snapshot.displayKeys[f.list.positionTarget], target)
    assert.equal(f.list.positionTarget, 3)
    // A queued numeric native index is no longer the selected key after prepend.
    // Equal row extents mean only key/index validation can reject this frame.
    f.land()
    assert.equal(f.list.pendingPosition, true, 'old index cannot complete the current seek')
    f.run(f.list.positionTimer); assert.deepEqual(f.scrolls.at(-1), [3, 0])
    await f.settle()
    assert.equal(f.rect(3).y, 0)
    assert.equal(f.session.snapshot().unit.key.unit, 'chapter')
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 0)
  } finally { f.session.close() }
})

test('short last-page clamp remains valid; a retired positioning frame cannot complete a newer seek', async () => {
  const f = await fixture()
  try {
    f.dragTo(1); f.run(f.list.positionTimer)
    const oldFrame = f.frames.shift()
    f.dragTo(5); f.run(f.list.positionTimer)
    oldFrame()
    assert.equal(f.list.pendingPosition, true)
    assert.equal(f.list.positionTarget, 4)
    await f.settle()
    assert.ok(f.rect(4).y > 0, 'short last page cannot align with top')
    assert.equal(f.rect(4).y + f.rect(4).height, 800)
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 4)
  } finally { f.session.close() }
})


test('ordinary resume pins a short first page; explicit viewport navigation can still replace a pending seek', async () => {
  const f = await fixture({ start: 0 })
  try {
    assert.equal(f.rect(0).y, 0)
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 0)
    f.dragTo(5)
    const pending = f.list.positionTimer
    assert.equal(f.list.moveViewport('next'), true)
    assert.equal(f.cancelled.has(pending), true)
    assert.equal(f.list.pendingPosition, false)
    assert.equal(f.list.positionTarget, -1)
    assert.equal(f.rect(0).y, -600, 'tap or hardware navigation still uses its native viewport step')
    f.run(pending, true)
    assert.equal(f.scrolls.length, 0, 'retired seek cannot pull the viewport back')
    f.observe(); await f.present(); f.observe()
    assert.equal(f.session.snapshot().observedAnchor.sourceIndexHint, 2)
  } finally { f.session.close() }
})
