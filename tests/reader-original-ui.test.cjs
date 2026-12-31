const test = require('node:test'), assert = require('node:assert/strict')
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm')
const ts = require('/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript')
const load = require('./load-core.cjs')
const core = { ...load('ReaderSession'), ...load('ReaderPagedSession'), ...load('ReaderDisplayMap'),
  ...load('ReaderImageInformation'), ...load('ReaderImageSave'), ...load('ReaderImageShare') }
const tapModule = { exports: {} }
vm.runInNewContext(ts.transpileModule(fs.readFileSync(
  path.join(__dirname, '../reader-ui/src/main/ets/ReaderTapSequence.ets'), 'utf8'),
{ compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText, tapModule)
const { ReaderImagePressFeedback } = tapModule.exports
// Execute actual interaction methods, not builders or a simulated UI acceptance.
function methods(file, names, globals = {}) {
  const source = fs.readFileSync(path.join(__dirname, '../reader-ui/src/main/ets', file + '.ets'), 'utf8')
  const bodies = names.map(name => {
    const match = new RegExp('^  (?:private )?(?:async )?' + name + '\\(', 'm').exec(source)
    if (match === null) {
      const tree = ts.createSourceFile(file, source.replace(/\bstruct /g, 'class '), ts.ScriptTarget.Latest, true)
      const field = tree.statements.filter(ts.isClassDeclaration)
        .flatMap(owner => [...owner.members]).find(member => ts.isPropertyDeclaration(member) && member.name.getText(tree) === name)
      assert.ok(field, name)
      return field.getText(tree)
    }
    const start = match.index, brace = source.indexOf('{', start); let depth = 1, end = brace + 1
    for (; depth; end++) { if (source[end] === '{') depth++; else if (source[end] === '}') depth-- }
    return source.slice(start, end)
  })
  const menuTypes = file === 'ReaderChrome' ? source.slice(source.indexOf('export class ReaderImageMenuRequest'),
    source.indexOf('const CHROME_ACTION_TOUCH_SIZE')) : file === 'ReaderSurface' ?
    source.slice(source.indexOf('class ReaderChromeAfterFrame'), source.indexOf('/** Reading composition')) : ''
  const context = { ...core, exports: {}, $r: (...args) => args.join(':'), Placement: { BottomRight: 1, BottomLeft: 2 },
    ForEach: (items, build) => items.forEach(build), readerElementKey: id => id,
    MenuItem: options => {
      const item = { options, id() { return this }, enabled() { return this },
        onClick(callback) { context.clicks.push(callback); return this } }
      return item
    },
    clicks: [], FrameCallback: class {},
    ...globals,
  }
  vm.runInNewContext(ts.transpileModule(`${menuTypes}\nexport class Subject {${bodies.join('\n')}}`, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
  }).outputText, context)
  context.exports.Subject.captureClicks = build => {
    context.clicks = []
    build()
    return context.clicks
  }
  context.exports.Subject.ImageMenuRequest = context.exports.ReaderImageMenuRequest
  return context.exports.Subject
}
const Chrome = methods('ReaderChrome', ['canOriginal', 'originalTargetsCurrent', 'openOriginal', 'selectOriginal',
  'informationFrames', 'currentInformationFrame', 'selectInformation', 'openMenu', 'menuImageTarget',
  'menuImageSnapshot', 'menuTargetCurrent', 'menuSelectionCurrent', 'dismissActionMenu', 'onSnapshotChanged',
  'onImageMenuRequested', 'menuSaveTarget', 'selectMoreSave', 'finishMoreMenu', 'isImageMenuAction',
  'pressedFrameCurrent', 'pressedImageOptions',
  'selectHostAction', 'hostActionEnabled', 'MoreHostActions', 'SaveImageAction', 'ImageInformationAction',
  'ShareImageAction', 'menuShareAvailable'])
const Surface = methods('ReaderSurface', ['selectOriginal'])
const PagedViewport = methods('ReaderPagedViewport', ['pressedFrame'])
const tick = () => new Promise(resolve => setImmediate(resolve))
async function fixture(layout = 'spread') {
  const key = new core.ReaderUnitKey('eh', 'work', 'work')
  const provider = { cancellationMode: 'consumer-only', async load() {
    const asset = new core.ReaderAsset('default')
    asset.originalAvailable = true
    asset.information = new core.ReaderImageInformation()
    return asset
  }, informationSupported: true,
  async prepareOriginal(page) { return { page, async load() { return new core.ReaderAsset('original') } } } }
  const session = new core.ReaderPagedSession({ async open(k) { return new core.ReaderUnit(k, 'Title', 4) },
    async page(u, i) { return new core.ReaderPage(u.key, `p${i}`, i) }, adjacent() { return null } }, provider)
  const policy = new core.ReaderDisplayPolicy(); policy.layout = layout; policy.direction = 'rtl'
  session.setPolicy(policy); session.setViewportActive(true); await session.open(key); await tick()
  session.snapshot().frames.forEach(f => session.reportPresentation(f.slotId, f.asset.assetRequestId, true))
  const chrome = new Chrome(), surface = new Surface(), calls = [], toasts = []
  Object.assign(chrome, { active: true, appearance: {}, snapshot: session.snapshot(),
    nextActionMenuId: 0, seekUnit: null, menuOptions: options => options,
    onMenuVisible() {}, onImageMenuRejected() {}, cancelSeek() {},
    onOriginal: (...args) => calls.push(args) })
  Object.assign(surface, { session, active: true, previewIndex: -1,
    getUIContext: () => ({ getPromptAction: () => ({ showToast: value => toasts.push(value.message) }) }) })
  return { session, provider, chrome, surface, calls, toasts }
}
test('RTL original menu captures visual sides and all/mixed state controls batch intent', async () => {
  const f = await fixture(); f.chrome.openOriginal()
  assert.equal(f.chrome.originalMenuShown, true)
  assert.equal(f.chrome.originalFrames[0].part.sourceIndex, 1)
  f.chrome.selectOriginal([f.chrome.originalFrames[0]])
  assert.equal(f.calls[0][0][0].part.sourceIndex, 1); assert.equal(f.calls[0][3], true)
  f.chrome.originalFrames.forEach(frame => { frame.asset.variant = 'original' })
  f.chrome.selectOriginal(f.chrome.originalFrames); assert.equal(f.calls[1][3], false)
  f.chrome.originalFrames[1].asset.variant = 'default'
  f.chrome.selectOriginal(f.chrome.originalFrames); assert.equal(f.calls[2][3], true)
  f.session.close()
})
test('retired menu resource identity cannot toggle a new frame', async () => {
  const f = await fixture(); f.chrome.openOriginal(); const captured = f.chrome.originalFrames
  await f.session.selectOriginal(captured[0].slotId, captured[0].asset.requestId,
    f.chrome.originalUnit, f.chrome.originalNavigation, true)
  f.chrome.snapshot = f.session.snapshot(); f.chrome.selectOriginal(captured)
  assert.equal(f.calls.length, 0); f.session.close()
})

test('captured menu eligibility follows decode readiness without accepting a replacement request', async () => {
  const f = await fixture(), frame = f.chrome.snapshot.frames[0]
  frame.asset.phase = 'decoding'; frame.asset.originalAvailable = false
  f.chrome.openOriginal()
  assert.equal(f.chrome.canOriginal(frame), false)
  f.chrome.snapshot = f.session.snapshot()
  assert.equal(f.chrome.canOriginal(frame), true)
  f.chrome.snapshot.frames[0].asset.requestId++
  assert.equal(f.chrome.canOriginal(frame), false); f.session.close()
})
test('information choice follows current decode and retry facts, not its retained menu frame', async () => {
  const f = await fixture(), captured = f.chrome.snapshot.frames[0], selected = []
  captured.asset.phase = 'decoding'; captured.asset.assetRequestId = 0
  f.chrome.onInformation = frame => selected.push(frame)
  assert.equal(f.chrome.currentInformationFrame(captured.slotId), undefined)
  f.chrome.snapshot = f.session.snapshot()
  const current = f.chrome.snapshot.frames[0]
  current.asset.informationAvailable = true
  f.chrome.openMenu(false)
  f.chrome.selectInformation(captured, f.chrome.actionMenu)
  assert.equal(selected[0], current)
  assert.notEqual(selected[0].asset.assetRequestId, captured.asset.assetRequestId)
  const retry = new core.ReaderPagedFrame(current.slotId, current.part, current.asset)
  retry.asset.assetRequestId++; retry.asset.requestId++
  f.chrome.snapshot.frames = [retry]
  f.chrome.openMenu(false)
  f.chrome.selectInformation(captured, f.chrome.actionMenu)
  assert.equal(selected[1], retry)
  f.chrome.snapshot.frames = []
  f.chrome.openMenu(false)
  f.chrome.selectInformation(captured, f.chrome.actionMenu)
  assert.equal(selected.length, 2)
  assert.equal(f.chrome.currentInformationFrame(captured.slotId), undefined)
  f.session.close()
})

test('native callbacks keep the pressed row across dismissal, failure and reopening', async () => {
  const { session, chrome } = await fixture('continuous')
  let state = session.snapshot()
  session.setContinuousRange(0, 1, state.topologyRevision, state.navigationRevision, 0)
  await tick()
  state = session.snapshot()
  const row = state.window.find(item => item.index === 1)
  const { slotId, asset: { assetRequestId } } = row.frames[0]
  session.reportPresentation(slotId, assetRequestId, true)
  const target = new core.ReaderImageMenuTarget(row.key, state.topologyRevision, state.navigationRevision,
    slotId, assetRequestId)
  const calls = []
  const actions = ['copy', 'cover'].map(id => ({ id, label: id, enabled: true, menuGroup: 'page' }))
  Object.assign(chrome, { appearance: { compactMoreActions: true, mediaActionsInMenu: true },
    saveAvailable: true, shareAvailable: true, informationAvailable: true,
    resolveImageMenuTarget: target => session.imageMenuSnapshot(target),
    onSave: (_, target) => calls.push(['save', target]),
    onHostAction: (id, _, __, index) => calls.push([id, index]),
    onInformation: (frame, target) => calls.push(['info', frame.part.sourceIndex, target]),
    onShare: target => calls.push(['share', target]),
    onMenuVisible: visible => calls.push(['visible', visible]) })
  const open = (pressed = target) => {
    chrome.snapshot = session.snapshot()
    chrome.imageMenuRequest = { x: 0, y: 0, target: pressed }
    chrome.onImageMenuRequested()
    assert.equal(chrome.imageMenuShown, true)
    chrome.imageOptions.aboutToAppear()
    assert.deepEqual(calls.splice(0), [['visible', true]])
    return chrome.imageOptions.onDisappear
  }
  const lateClose = open()
  chrome.imageMenuRequest = null
  chrome.onImageMenuRequested()
  assert.equal(chrome.imageMenuShown, false)
  assert.deepEqual(calls.splice(0), [['visible', false]])
  chrome.openMenu(false)
  chrome.onImageMenuRequested()
  lateClose()
  assert.equal(chrome.moreShown, true)
  chrome.moreOptions.onDisappear()
  calls.length = 0
  const clicks = () => Chrome.captureClicks(() => {
    const menu = chrome.actionMenu
    chrome.MoreHostActions(actions, menu)
    chrome.SaveImageAction(menu)
    chrome.ImageInformationAction(menu)
    chrome.ShareImageAction(menu)
  })
  for (const [index, expected] of [[0, ['copy', 1]], [1, ['cover', 1]], [2, ['save', target]],
    [3, ['info', 1, target]], [4, ['share', target]]]) {
    const close = open()
    clicks()[index]()
    if (index === 4) assert.deepEqual(calls, [])
    close()
    assert.deepEqual(calls.splice(0), index === 4 ? [['visible', false], expected] : [expected, ['visible', false]])
    assert.equal(session.snapshot().anchor.sourceIndexHint, 0)
  }
  const close = open()
  const stale = clicks()
  session.setContinuousRange(0, 0, state.topologyRevision, state.navigationRevision, 0)
  chrome.snapshot = session.snapshot()
  assert.equal(session.imageMenuSnapshot(target), null)
  chrome.onSnapshotChanged()
  assert.equal(chrome.imageMenuShown, false)
  stale.forEach(click => click())
  assert.deepEqual(calls, [])

  chrome.openMenu(false)
  const moreClick = clicks()[0]
  stale.forEach(click => click())
  close()
  assert.deepEqual(calls, [])
  assert.equal(chrome.moreShown, true)
  moreClick()
  assert.deepEqual(calls.splice(0), [['copy', 0]])
  chrome.moreOptions.onDisappear()
  calls.length = 0

  session.setContinuousRange(0, 1, state.topologyRevision, state.navigationRevision, 0)
  await tick()
  state = session.snapshot()
  const shown = state.window.find(item => item.index === 1)
  const frame = shown.frames[0]
  session.reportPresentation(frame.slotId, frame.asset.assetRequestId, true)
  const reopened = new core.ReaderImageMenuTarget(shown.key, state.topologyRevision, state.navigationRevision,
    frame.slotId, frame.asset.assetRequestId)
  const closeNew = open(reopened)
  const replay = clicks()
  stale.forEach(click => click())
  assert.deepEqual(calls, [])
  session.reportCachedRenderFailure(state.topologyRevision, shown.key, frame.slotId, frame.asset.assetRequestId,
    frame.part.fragment)
  assert.equal(session.imageMenuSnapshot(reopened), null)
  chrome.snapshot = session.snapshot()
  chrome.onSnapshotChanged()
  closeNew()
  calls.length = 0
  replay.forEach(click => click())
  assert.deepEqual(calls, [])
  session.close()
})

test('pressed-page focus follows the touched side and skips the gutter at reading zoom', async () => {
  const { session, chrome } = await fixture()
  const snapshot = session.snapshot()
  for (const frame of snapshot.frames) {
    frame.asset.page.width = 620
    frame.asset.page.height = 1500
  }
  const viewport = Object.assign(new PagedViewport(), { snapshot, viewportWidth: 400, viewportHeight: 650,
    equalSlots: () => true, effectivePageGap: () => 12, equalSlotWidth: () => 194 })
  const fitted = { contentCenterX: 0, pageScale: 2 }
  assert.equal(viewport.pressedFrame(fitted, -180, 0), snapshot.frames[0])
  assert.equal(viewport.pressedFrame(fitted, 180, 0), snapshot.frames[1])
  assert.equal(viewport.pressedFrame(fitted, 0, 0), undefined)
  assert.equal(session.snapshot().anchor.sourceIndexHint, 0)
  assert.equal(chrome.appearance.resolveImageContextMenuOptions, undefined)
  session.close()
})

test('continuous pixels compress on a steady hold and cancel on early release, movement or failure', () => {
  const TouchType = { Down: 'down', Move: 'move', Up: 'up', Cancel: 'cancel' }
  const scheduled = new Map()
  let serial = 0
  const ImagePress = methods('ReaderPagedViewport', ['imagePressAvailable', 'onImagePressTouch',
    'cancelImagePress', 'onImagePressAssetChanged', 'restoreImagePress'], {
    TouchType, Curve: { EaseOut: 1 },
    setTimeout: callback => { scheduled.set(++serial, callback); return serial },
    clearTimeout: handle => scheduled.delete(handle),
  })
  const page = Object.assign(new ImagePress(), { active: false, imagePressFeedback: new ReaderImagePressFeedback(), pressFeedbackOwner: null,
    entryContentId: () => 'visible-strip-page',
    pressTimer: -1, pressFinger: -1, pressScale: 1, frame: { asset: { kind: 'original', phase: 'displayed' } },
    getUIContext: () => ({ animateTo: (_, run) => run() }) })
  const finger = { id: 1, x: 80, y: 180, windowX: 120, windowY: 240 }
  const touch = (type, ...touches) => page.onImagePressTouch({ type, touches })
  const tickPress = () => {
    const firings = Array.from(scheduled.values())
    scheduled.clear()
    firings.forEach(callback => callback())
  }
  touch(TouchType.Down, finger)
  assert.equal(page.pressScale, 1)
  touch(TouchType.Up)
  tickPress()
  assert.equal(page.pressScale, 1)

  touch(TouchType.Down, finger)
  tickPress()
  assert.equal(page.pressScale, 0.965)
  touch(TouchType.Move, { ...finger, windowY: 257 })
  assert.equal(page.pressScale, 1)

  touch(TouchType.Down, finger)
  touch(TouchType.Down, finger, { ...finger, id: 2 })
  tickPress()
  assert.equal(page.pressScale, 1)

  touch(TouchType.Down, finger)
  page.frame.asset.phase = 'failed'
  touch(TouchType.Cancel)
  tickPress()
  assert.equal(page.pressScale, 1)

  page.frame.asset.phase = 'displayed'
  touch(TouchType.Down, finger)
  tickPress()
  page.imagePressFeedback.hold('visible-strip-page')
  page.frame.asset.phase = 'failed'
  page.onImagePressAssetChanged()
  assert.equal(page.pressScale, 1)

  page.frame.asset.phase = 'displayed'
  touch(TouchType.Down, finger)
  tickPress()
  page.imagePressFeedback.hold('another-page')
  touch(TouchType.Up)
  assert.equal(page.pressScale, 1)

  touch(TouchType.Down, finger)
  tickPress()
  page.imagePressFeedback.hold('visible-strip-page')
  touch(TouchType.Up)
  assert.equal(page.pressScale, 0.965)
  page.imagePressFeedback.release(false)
  assert.equal(page.pressScale, 1)
})

test('backgrounding during focus preparation releases input and stale callbacks before the next long press', async () => {
  const { session, chrome } = await fixture('single')
  const snapshot = session.snapshot()
  const frame = snapshot.frames[0]
  const ReaderEntryRect = class {
    constructor(x, y, width, height) { Object.assign(this, { x, y, width, height }) }
  }
  const FocusSurface = methods('ReaderSurface', ['imageLongPressActive', 'activeImagePressFeedback',
    'onImageLongPressEnabledChanged', 'openImageMenu', 'imagePressOnChrome', 'pressedImageContentId', 'captureImageFocus', 'imageFocusCurrent',
    'revealImageFocus', 'releaseImageFocus', 'menuBlocksInput', 'updateMenuVisibility', 'onActiveChanged'],
  { ReaderEntryRect, ReaderImageMenuRequest: Chrome.ImageMenuRequest, FrameCallback: class {},
    deviceInfo: { sdkApiVersion: 23 }, Curve: { FastOutSlowIn: 1 } })
  const noop = () => {}
  for (const stopAfter of ['capture', 'frame', 'published', 'disable-capture', 'disable-frame', 'disable-published']) {
    const snaps = [], frames = [], animations = []
    const state = session.snapshot()
    const surface = Object.assign(new FocusSurface(), {
      active: true, imageFocusEpoch: 0, imageFocusAmount: 0, imageFocus: null, previewIndex: -1,
      imagePressFeedback: new ReaderImagePressFeedback(),
      state, imageLongPressEnabled: true, chromeAppearance: { compactMoreActions: true, resolveImageContextMenuOptions: options => options },
      session: { snapshot: () => state, informationSupported: () => true, setViewportActive: noop },
      getUIContext: () => ({
        px2vp: value => value,
        getComponentUtils: () => ({ getRectangleById: () => ({
          windowOffset: { x: 0, y: 0 }, size: { width: 400, height: 700 }, scale: { x: 1 },
        }) }),
        getComponentSnapshot: () => ({ get: () => new Promise(resolve => snaps.push(resolve)) }),
        postFrameCallback: callback => frames.push(() => callback.onIdle(1)),
        animateTo: (options, apply) => { apply(); animations.push(options.onFinish) },
      }),
      pressedImageVisibleRect: () => new ReaderEntryRect(20, 24, 300, 480),
      chromeShown: () => false,
      shareController: { busy: () => false }, saveController: { busy: () => false }, informationPresented: false,
      invalidateChromeShow: noop, flushSaveFeedback: noop, reportInteractionBusy: noop,
      publishChromePresentation: noop, syncPreferredVariant: noop, syncAutoRead: noop,
    })
    let released = 0
    const pixels = { release: async () => { released++ } }
    assert.equal(surface.openImageMenu(200, 320, undefined, frame), true)
    if (!stopAfter.endsWith('capture')) { snaps.shift()(pixels); await tick() }
    if (stopAfter.endsWith('published')) frames.shift()()
    assert.equal(surface.menuBlocksInput(), true)
    if (stopAfter.startsWith('disable-')) {
      assert.equal(surface.activeImagePressFeedback(), surface.imagePressFeedback)
      surface.imageLongPressEnabled = false
      surface.onImageLongPressEnabledChanged()
      assert.equal(surface.activeImagePressFeedback(), null)
      assert.equal(surface.openImageMenu(200, 320, undefined, frame), false)
    } else {
      surface.active = false
      surface.onActiveChanged()
    }
    if (snaps.length) { snaps.shift()(pixels); await tick() }
    if (frames.length) frames.shift()()
    if (animations.length) animations.shift()()
    surface.imageLongPressEnabled = true
    surface.active = true
    surface.onActiveChanged()
    assert.equal(surface.menuBlocksInput(), false, stopAfter)
    assert.equal(surface.imageMenuRequest ?? null, null, stopAfter)
    assert.equal(released, 1, stopAfter)
    assert.equal(surface.openImageMenu(200, 320, undefined, frame), true, stopAfter)
    surface.active = false
    surface.onActiveChanged()
    snaps.shift()(pixels)
    await tick()
  }
  assert.equal(chrome.snapshot.anchor.sourceIndexHint, 0)
  session.close()
})

test('a new reader touch can act during focus return without replaying dismissal or resuming auto-read', () => {
  const TouchType = { Down: 0, Up: 1, Cancel: 2 }
  const Surface = methods('ReaderSurface', ['handleReaderTouch', 'pageTap', 'menuBlocksInput',
    'updateMenuVisibility', 'releaseImageFocus', 'syncAutoRead'], { TouchType, Curve: { FastOutSlowIn: 1 } })
  const state = { policy: { layout: 'continuous' }, navigationRevision: 0, topologyRevision: 0 }
  const automaticPaused = []
  let finish, toggles = 0
  const surface = Object.assign(new Surface(), {
    active: true, menuVisible: true, previewIndex: -1, tapZoneResolver: null, state, inputTopology: 0,
    imageFocus: { pressedScale: .965, pixels: { release: async () => {} } }, imageFocusAmount: 1,
    imageFocusEpoch: 0, imagePressFeedback: new ReaderImagePressFeedback(),
    autoReadPolicy: { available: true }, autoReadController: {
      isEnabled: () => true, update: (_state, _active, paused) => automaticPaused.push(paused),
    },
    session: { snapshot: () => state }, reportInteractionBusy: () => {}, toggleChrome: () => { toggles++ },
    getUIContext: () => ({ animateTo: (options, apply) => { finish = options.onFinish; apply() } }),
  })
  const touch = (type, ...touches) => surface.handleReaderTouch({ type, touches })
  touch(TouchType.Down, {})
  assert.equal(surface.pageTap(.5, .5), 'none')
  surface.updateMenuVisibility(false, true)
  touch(TouchType.Up)
  assert.equal(surface.pageTap(.5, .5), 'none')

  touch(TouchType.Down, {})
  touch(TouchType.Cancel)
  assert.equal(surface.pageTap(.5, .5), 'none')
  touch(TouchType.Down, {})
  touch(TouchType.Up)
  assert.equal(surface.pageTap(.5, .5), 'menu')
  assert.equal(surface.pageTap(.5, .5), 'none')
  assert.equal(toggles, 1)
  assert.ok(surface.imageFocus)
  assert.ok(automaticPaused.length > 0 && automaticPaused.every(Boolean))
  finish()
  assert.equal(Boolean(automaticPaused.at(-1)), false)
  assert.equal(surface.imageFocus, null)
})

test('visible reader controls exclude image-menu requests during native menu teardown', () => {
  const Surface = methods('ReaderSurface', ['imagePressOnChrome'])
  const subject = Object.assign(new Surface(), { chromeShown: () => true,
    getUIContext: () => ({ vp2px: x => x * 3, getComponentUtils: () => ({
      getRectangleById: id => ({
        windowOffset: { x: 0, y: id === 'rkit-chrome-top' ? 120 : 2290 },
        size: { width: 1260, height: id === 'rkit-chrome-top' ? 180 : 430 },
      }),
    }) }) })
  assert.equal(subject.imagePressOnChrome(798 / 3, 2505 / 3), true)
  assert.equal(subject.imagePressOnChrome(100 / 3, 215 / 3), true)
  assert.equal(subject.imagePressOnChrome(500 / 3, 1800 / 3), false)
  subject.chromeShown = () => false
  assert.equal(subject.imagePressOnChrome(798 / 3, 2505 / 3), false)
})
test('batch keeps successful original and reports only failed source without moving anchor', async () => {
  const f = await fixture(), state = f.session.snapshot()
  f.provider.prepareOriginal = async page => {
    if (page.sourceIndex === 1) throw new Error('quota')
    return { page, async load() { return new core.ReaderAsset('original') } }
  }
  await f.surface.selectOriginal(state.frames, state.unit.key, state.navigationRevision, true); await tick()
  assert.equal(f.session.snapshot().frames[0].asset.variant, 'default')
  assert.equal(f.session.snapshot().frames[1].asset.variant, 'original')
  assert.equal(f.session.snapshot().anchor.sourceIndexHint, 0)
  assert.equal(f.toasts[0], 'app.string.rkit_original_failed:2'); f.session.close()
})
test('cancellation immediately clears preparing and late failure produces no current toast', async () => {
  const f = await fixture(), state = f.session.snapshot(); let reject
  f.provider.prepareOriginal = () => new Promise((_resolve, fail) => { reject = fail })
  const pending = f.surface.selectOriginal([state.frames[0]], state.unit.key, state.navigationRevision, true)
  assert.equal(f.session.snapshot().originalPreparing, true)
  f.session.cancelOriginalPreparations()
  assert.equal(f.session.snapshot().originalPreparing, false)
  reject(new Error('late')); await pending
  assert.equal(f.toasts.length, 0); f.session.close()
})

test('already-settled failure cannot toast after navigation or a changed foreground epoch', async () => {
  for (const change of ['navigation', 'epoch']) {
    const f = await fixture(), state = f.session.snapshot()
    f.surface.originalFeedbackEpoch = 1
    f.provider.prepareOriginal = async () => { throw new Error('failed') }
    let prepared = false
    f.session.subscribe(snapshot => {
      if (snapshot.originalPreparing) prepared = true
      else if (prepared) {
        prepared = false
        if (change === 'epoch') f.surface.originalFeedbackEpoch++
        else f.session.move('next')
      }
    })
    await f.surface.selectOriginal([state.frames[0]], state.unit.key, state.navigationRevision, true)
    assert.equal(f.toasts.length, 0, change); f.session.close()
  }
})

test('compact More offers the image submenu independently of long press', () => {
  const items = []
  const More = methods('ReaderChrome', ['MoreMenuItems'], { MenuItem: item => items.push(item) })
  const shown = []
  const menu = {}
  const chrome = Object.assign(new More(), {
    appearance: { compactMoreActions: true }, informationAvailable: true, hostActions: [],
    hasChapterJump: () => false, ReloadSourceAction() {}, ReaderUtilityActions() {}, MoreHostActions() {},
    ImageActionSubmenu: owner => shown.push(owner)
  })
  chrome.MoreMenuItems(menu)
  assert.equal(items[0].content, 'app.string.rkit_image_actions')
  items[0].builder()
  assert.deepEqual(shown, [menu])
})
