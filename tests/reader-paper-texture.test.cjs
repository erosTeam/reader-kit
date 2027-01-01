const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { ReaderViewportTransform, ReaderViewportGeometry } = require('./load-core.cjs')('ReaderViewportTransform')
const { readerPagedFrameAspectRatio } = require('./load-core.cjs')('ReaderPagedSession')
const { readerPolicyRotatesPage } = require('./load-core.cjs')('ReaderDisplayMap')
const ts = require(process.env.READER_KIT_ETS_TYPESCRIPT ||
  '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript')

// Run the actual builders with recording components. The SDK parser identifies
// ArkUI child blocks so JS can invoke them with their parent active.
const components = ['Stack', 'Column', 'WithTheme', 'Row', 'Text', 'Button', 'LoadingProgress',
  'ReaderContinuousSurface', 'ReaderPagerSurface', 'ReaderChrome', 'ReaderOriginalBounds', 'Image', 'ReaderHdrImage',
  'ReaderAssetNoticePanel', 'ReaderFailurePanel', 'ReaderPagedImage', 'ReaderPagedCell', 'Swiper', 'ReaderPagedViewport', 'ReaderContinuousZoomImage', 'ReaderImagePlaceholder', 'List', 'ListItem', 'Blank', 'ReaderContinuousCell', 'ReaderLoadingStage',
  'TapGesture', 'PanGesture', 'PinchGesture', 'LongPressGesture', 'GestureGroup']
function read(name) {
  const file = path.join(__dirname, '../reader-ui/src/main/ets', name + '.ets')
  const source = ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true,
    ts.ScriptKind.ETS, { ets: { components } })
  assert.deepEqual(source.parseDiagnostics.map(d => d.messageText), [])
  return source.statements
}
function executable(node) {
  const start = node.getStart()
  const edits = []
  function visit(child) {
    if (ts.isEtsComponentExpression(child) && child.body) {
      edits.push([child.body.getStart() - start, '.children(() => '], [child.body.end - start, ')'])
    }
    ts.forEachChild(child, visit)
  }
  visit(node)
  let code = node.getText()
  for (const [pos, insert] of edits.sort(([a], [b]) => b - a)) code = code.slice(0, pos) + insert + code.slice(pos)
  return code.replace(/^@(Computed|Builder)\s+/, '')
}
function subject(nodes, name, methods) {
  const owner = nodes.find(n => n.name?.text === name)
  return 'class ' + name + 'Subject {' + owner.members.filter(m => methods.includes(m.name?.text))
    .map(executable).join('\n') + '}'
}
const viewport = read('ReaderPagedViewport')
const code = [
  ...read('ReaderImageEffects').filter(n => !ts.isStructDeclaration(n)).map(executable),
  ...read('ReaderPageGap').map(executable),
  ...read('ReaderPaperSheet').filter(n => !ts.isImportDeclaration(n)).map(executable),
  subject(read('ReaderPagerSurface'), 'ReaderNativePager', ['build', 'updateSpacing', 'nativeGap', 'clearOffsets', 'scrollItem']),
  subject(read('ReaderContinuousSurface'), 'ReaderContinuousCell', ['build', 'PendingPaper']),
  executable(viewport.find(n => n.name?.text === 'rotatedFrame')),
  subject(viewport, 'ReaderPagedViewport', ['rowTransform', 'pagePaper', 'separatePaper', 'ClippedPage', 'build',
    'contentRatio', 'totalRatio', 'frameHeight', 'equalSlots', 'equalSlotWidth', 'effectivePageGap', 'splitLayout']),
  subject(read('ReaderContinuousZoomImage'), 'ReaderContinuousZoomImage', ['build', 'interactionRegion', 'syncPaperMotion']),
  subject(read('ReaderContinuousSurface'), 'ReaderContinuousList',
    ['Continuation', 'BodyCell', 'WebtoonMargin', 'RenderRow', 'raisedPaper', 'updateRow', 'paperEnabled', 'alignPaper', 'rememberFirst', 'updateRowPresentations', 'build']),
  executable(viewport.find(n => n.name?.text === 'ReaderImageDecodeModifier')),
  subject(viewport, 'ReaderPagedImage', ['paperTextureSize', 'paperReady', 'resolvedInvertedPaperChannels',
    'invertsBeforePaperTone', 'drawablePaperFilter', 'drawableModifier', 'build']),
  subject(read('ReaderHdrImage'), 'ReaderHdrImage', ['paperColorModifier', 'build']),
  subject(read('ReaderSurface'), 'ReaderSurface', ['ReaderScene']),
  'export { ReaderNativePagerSubject, ReaderContinuousCellSubject }',
  'export { ReaderPagedViewportSubject, ReaderContinuousZoomImageSubject, ReaderContinuousListSubject }',
  'export { ReaderImageDecodeModifier, ReaderSurfaceSubject, ReaderPagedImageSubject, ReaderHdrImageSubject }',
].join('\n')
const script = new vm.Script(ts.transpileModule(code, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020, experimentalDecorators: true }
}).outputText)

function channels(color) {
  if (color.startsWith('#')) return color.slice(-6).match(/../g).map(hex => parseInt(hex, 16))
  return color.match(/\d+/g).map(Number)
}
function parseColor(value) {
  const [red, green, blue] = channels(value)
  return { red, green, blue }
}
function harness(resourceColor = parseColor) {
  const nodes = []
  let parent
  const component = type => (...args) => {
    const node = { type, args, parent }
    nodes.push(node)
    const chain = new Proxy({}, { get: (_, key) => (...values) => {
      if (key === 'children') {
        parent = node
        values[0]()
        parent = node.parent
      } else if (key === 'attributeModifier') {
        values[0].applyNormalAttribute(chain)
      } else node[key] = values
      return chain
    } })
    return chain
  }
  const api = {}
  const names = new Proxy({}, { get: (_, name) => name })
  script.runInNewContext({
    exports: api, ...Object.fromEntries(components.map(type => [type, component(type)])),
    ColorFilter: class { constructor(matrix) { this.matrix = Array.from(matrix) } },
    ColorMetrics: { resourceColor }, ReaderViewportTransform, ReaderViewportGeometry,
    ObservedV2: cls => cls, Trace: () => {}, Monitor: () => () => {}, ForEach: (items, render) => items.forEach(render),
    LazyForEach: (items, render) => items.forEach(render), Axis: names, BarState: names, EdgeEffect: names,
    readerPolicyRotatesPage, readerPagedFrameAspectRatio, UIUtils: { applySync: f => f() }, Direction: names, GestureMode: names, PanDirection: names,
    READER_IMAGE_LONG_PRESS_MS: 500,
    Color: names, BlendMode: names, BlendApplyType: names, HitTestMode: names, ImageRepeat: names,
    Alignment: names, ThemeColorMode: names, FlexAlign: names, ImageFit: names, $r: key => key
  })
  const effects = new api.ReaderImageEffects()
  effects.paperTexture = 'fibers'
  effects.paperTextureOpacity = 0.6
  api.applyReaderPaperTone(effects, [237, 198, 157], 0.6)
  const canvas = { id: 123 }
  function scene(layout, overlays = false) {
    const surface = Object.assign(new api.ReaderSurfaceSubject(), {
      imageEffects: effects, canvasBackground: canvas, canvasBackdropOpacity: 0.4,
      state: { policy: { layout }, error: overlays ? 'failure' : '' },
      hostStatus: overlays ? { text: 'status', busy: true } : null,
      chromeAppearance: {}, entryTransition: null, mediaActions: null, tapZonePreviewVisible: overlays,
      session: { originalSelectionSupported() {}, informationSupported() {} },
      TapZonePreview: component('zones'), PersistentPageStatus: component('counter'), hasPageStatus: () => true
    })
    for (const method of ['OpeningPreview', 'activeImagePressFeedback', 'menuBlocksInput', 'imageLongPressActive',
      'chromeShown', 'thumbnailRailMounted', 'thumbnailRailExpanded', 'showEnhancementStatus', 'enhancementProcessing',
      'enhancementApplied', 'enhancementEnabledForCurrentUnit', 'temporaryVariantToggleAvailable',
      'enhancementSessionToggleAvailable', 'pageStatusBottomMargin']) surface[method] = () => false
    surface.ReaderScene()
  }
  function page(phase = 'displayed') {
    const image = Object.assign(new api.ReaderPagedImageSubject(), {
      imageEffects: effects, hdrVisible: true, decodedDrawableIdentity: 'decoded',
      drawableIdentity: () => 'decoded', hdrContentKey: () => 'page', originalMountReady: () => true,
      originalImageSource: () => 'original', entryLeafId: () => 'leaf', entryContentId: () => 'content',
      renderWidth: () => 100, renderHeight: () => 100, decodeModifier: api.ReaderImageDecodeModifier.defaultDecode,
      frame: { asset: { kind: 'original', uri: 'original', phase, pixelSize: { width: 100, height: 80 } },
        part: { fragment: 'whole' }, crop: { applied: () => false } }
    })
    image.build()
    const hdr = nodes.find(n => n.type === 'ReaderHdrImage')
    if (hdr) {
      parent = hdr
      Object.assign(new api.ReaderHdrImageSubject(), hdr.args[0], {
        page: 'hdr', displayedPageKey: 'page', filter: {}
      }).build()
      parent = undefined
    }
  }
  function mount(owner, instance) {
    parent = owner
    instance.build()
    parent = undefined
  }
  return { api, effects, canvas, nodes, scene, page, mount }
}

// ArkUI normalizes the bias column. Evaluate all four rows, including alpha.
function pixel(filter, value) {
  const input = [value, value, value, 255, 255]
  return [0, 5, 10, 15].map(i => Math.round(input.reduce((sum, x, j) => sum + x * filter.matrix[i + j], 0)))
}

test('one quantization supplies both white points, preserves ink and clears stale channels and filters', () => {
  const { api, effects } = harness()
  assert.equal(api.READER_PAPER_TEXTURE_TILE_SIZE, 192)
  const invalid = [NaN, Infinity, -Infinity]
  assert.deepEqual(Array.from(api.resolvePaperToneChannels(invalid, 1)), [0, 0, 0])
  assert.deepEqual(Array.from(api.resolvePaperToneChannels(invalid, 0.5)), [128, 128, 128])
  for (const [rgb, strength, expected] of [
    [[237, 198, 157], 0.6, [244, 221, 196]], [[-8, 120, 300], 0.5, [128, 188, 255]],
    [[-8, 120, 300], 2, [0, 120, 255]], [[0, 1, 2], -1, [255, 255, 255]]
  ]) {
    assert.deepEqual(Array.from(api.resolvePaperToneChannels(rgb, strength)), expected)
    if (strength <= 0) continue
    api.applyReaderPaperTone(effects, rgb, strength)
    assert.deepEqual(Array.from(effects.paperToneChannels), expected)
    assert.deepEqual(channels(effects.paperToneColor), expected)
    assert.deepEqual([0, 6, 12, 18].map(i => effects.paperColorFilter.matrix[i]), [...expected.map(x => x / 255), 1])
    assert.deepEqual(pixel(effects.paperColorFilter, 255), [...expected, 255])
    assert.deepEqual(pixel(effects.paperColorFilter, 0), [0, 0, 0, 255])
  }
  for (const [tone, strength] of [[undefined, 1], [[1, 2], 1], [[1, NaN, 3], 1], [[1, 2, 3], 0]]) {
    api.applyReaderPaperTone(effects, [20, 30, 40], 1)
    api.applyReaderPaperTone(effects, tone, strength)
    assert.equal(effects.paperToneColor, undefined)
    assert.equal(effects.paperToneChannels, undefined)
    assert.equal(effects.paperColorFilter, undefined)
  }
})

function inside(node, ancestor) {
  for (let current = node; current; current = current.parent) if (current === ancestor) return true
  return false
}
const fibers = nodes => nodes.filter(n => n.backgroundImage)
const offscreen = nodes => nodes.filter(n => n.blendMode?.[1] === 'OFFSCREEN')

test('only the static canvas is modulated, and the focus snapshot includes moving paper below chrome', () => {
  for (const [layout, type] of [['continuous', 'ReaderContinuousSurface'], ['single', 'ReaderPagerSurface']]) {
    const { api, effects, scene, canvas, nodes } = harness()
    effects.grayscale = true
    assert.equal(api.usesFullscreenPaperTexture(effects), true)
    scene(layout, true)
    const base = nodes.find(n => n.backgroundColor?.[0] === canvas)
    const tone = nodes.find(n => n.blendMode?.[0] === 'MODULATE')
    const [group] = offscreen(nodes)
    assert.equal(offscreen(nodes).length, 1)
    assert.ok(inside(base, group) && inside(tone, group))
    assert.equal(group.blendMode[0], 'SRC_OVER')
    assert.equal(group.opacity[0], 0.4)
    assert.equal(group.grayscale[0], 1)
    assert.equal(tone.backgroundColor[0], effects.paperToneColor)
    const source = nodes.find(n => n.id?.[0] === 'rkit-image-focus-source')
    const pages = nodes.find(n => n.type === type)
    // A fixed sibling in ReaderScene used to survive even when the page moved.
    assert.equal(fibers(nodes).length, 0)
    assert.ok(inside(pages, source) && !inside(pages, group))
    const order = [base, tone, pages].map(n => nodes.indexOf(n))
    assert.ok(order.every((pos, i) => !i || pos > order[i - 1]))
    for (const marker of ['app.string.rkit_catalog_failed', 'status', 'zones', 'ReaderChrome', 'counter']) {
      const overlay = nodes.find(n => n.type === marker || n.args[0] === marker)
      assert.ok(nodes.indexOf(overlay) > nodes.indexOf(pages) && !inside(overlay, source), marker)
    }
    nodes.length = 0
    effects.grayscale = false
    scene(layout)
    assert.equal(offscreen(nodes)[0].grayscale[0], 0)
    assert.equal(fibers(nodes).length, 0)
  }
})

function paperBounds(nodes) {
  assert.equal(fibers(nodes).length, 1)
  const [texture] = fibers(nodes)
  assert.deepEqual(texture.backgroundImage, ['fibers', 'XY'])
  assert.deepEqual({ ...texture.backgroundImageSize[0] }, { width: 192, height: 192 })
  assert.equal(texture.opacity[0], 0.6)
  assert.equal(texture.hitTestBehavior[0], 'None')
  assert.equal(texture.accessibilityLevel[0], 'no')
  const motion = texture.scale ? texture : texture.parent
  const clip = motion.parent
  assert.equal(clip.clip[0], true)
  const { x, y } = clip.position[0]
  const width = clip.width[0], height = clip.height[0], scale = motion.scale[0].x
  const tx = motion.translate[0].x, ty = motion.translate[0].y
  const rotated = texture.rotate[0].angle === 90
  assert.ok((rotated ? texture.height : texture.width)[0] * scale >= width + 2 * Math.abs(tx) - 1e-8)
  assert.ok((rotated ? texture.width : texture.height)[0] * scale >= height + 2 * Math.abs(ty) - 1e-8)
  return { x: x + 0, y: y + 0, width, height, scale, rotated, cx: x + width / 2 + tx, cy: y + height / 2 + ty,
    phase: texture.backgroundImagePosition[0] }
}

test('SDR and HDR invert using the stored bytes without parsing colors or doubling fibers', t => {
  const resourceColor = t.mock.fn(parseColor)
  for (const inverted of [false, true]) for (const grayscale of [false, true]) {
    const { effects, page, nodes } = harness(resourceColor)
    Object.assign(effects, { inverted, grayscale })
    page()
    assert.equal(resourceColor.mock.callCount(), 0)
    assert.equal(fibers(nodes).length, 0)
    assert.equal(offscreen(nodes).length, 0)
    const images = nodes.filter(n => n.type === 'Image')
    assert.deepEqual(images.map(n => n.args[0]), ['original', 'hdr'])
    for (const image of images) {
      const filter = image.colorFilter[0]
      if (!inverted) assert.equal(filter, effects.paperColorFilter)
      assert.deepEqual(pixel(filter, inverted ? 255 : 0), [0, 0, 0, 255])
      assert.deepEqual(pixel(filter, inverted ? 0 : 255), [244, 221, 196, 255])
      const content = nodes.find(n => n.grayscale && inside(image, n))
      assert.equal(content.grayscale[0], Number(grayscale))
      assert.equal(content.invert[0], 0)
    }
  }
})

test('manual paper colors disable outer inversion only when their channels resolve', t => {
  for (const result of ['valid', 401, 180003, 'invalid']) {
    const resourceColor = t.mock.fn(value => {
      if (typeof result === 'number') throw Object.assign(new Error('Color lookup failed'), { code: result })
      return result === 'valid' ? parseColor(value) : { red: 12, green: NaN, blue: 34 }
    })
    const { effects, page, nodes } = harness(resourceColor)
    Object.assign(effects, { inverted: true, paperToneChannels: undefined, paperToneColor: '#FFF4DDC4' })
    assert.doesNotThrow(() => page())
    assert.equal(resourceColor.mock.calls[0].arguments[0], effects.paperToneColor)
    assert.equal(nodes.find(n => n.invert).invert[0], result === 'valid' ? 0 : 1)
    const images = nodes.filter(n => n.type === 'Image')
    assert.deepEqual(images.map(n => n.args[0]), ['original', 'hdr'])
    for (const image of images) {
      const filter = image.colorFilter[0]
      if (result === 'valid') assert.deepEqual(pixel(filter, 0), [244, 221, 196, 255])
      else assert.equal(filter, effects.paperColorFilter)
    }
  }
})

test('zero strength and opacity turn off both fiber layers without a per-image fallback', () => {
  const h = harness()
  const { api, effects, scene, page, nodes } = h
  effects.paperTextureOpacity = 0
  api.applyReaderPaperTone(effects, [237, 198, 157], 0)
  assert.equal(api.usesFullscreenPaperTexture(effects), false)
  scene('continuous')
  page()
  assert.equal(fibers(nodes).length, 0)
  assert.equal(offscreen(nodes).length, 0)
  assert.equal(fibers(renderPage(h)).length, 0)
  assert.equal(fibers(renderList(h)).length, 0)
})

test('legacy hosts keep local fibers and inversion, disabled paper leaves the canvas and pages alone', () => {
  for (const change of [{ paperToneColor: undefined }, { paperTexture: undefined }, { paperTextureOpacity: 0 }]) {
    const { api, effects, scene, page, nodes, canvas } = harness()
    Object.assign(effects, change, { inverted: true })
    assert.equal(api.usesFullscreenPaperTexture(effects), false)
    scene('single')
    assert.equal(fibers(nodes).length, 0)
    assert.equal(offscreen(nodes).length, 0)
    assert.equal(nodes.find(n => n.backgroundColor?.[0] === canvas).opacity[0], 0.4)
    page()
    const legacy = effects.paperToneColor === undefined
    assert.equal(fibers(nodes).length, legacy ? 1 : 0)
    if (legacy) {
      const texture = fibers(nodes)[0]
      assert.equal(texture.height[0], 80)
      assert.deepEqual({ ...texture.backgroundImageSize[0] }, { width: 192, height: 192 })
    }
    assert.equal(nodes.find(n => n.invert).invert[0], 1)
    for (const image of nodes.filter(n => n.type === 'Image')) {
      assert.equal(image.colorFilter?.[0], legacy ? effects.paperColorFilter : undefined)
    }
  }
})

function paperFrame(wide) {
  return {
    part: { fragment: 'whole' }, asset: { kind: 'original',
      page: { width: wide ? 200 : 75, height: 100, hasWholePagePreviewGeometry: () => false } },
    crop: { applied: () => false, region: () => ({ width: 1, height: 1 }) }
  }
}

function renderPage(h, { policy = {}, index = 1, keys = ['a', 'b', 'c'], zoom = new ReaderViewportTransform(),
  start = new ReaderViewportTransform(), geometry = new ReaderViewportGeometry(400, 720, 400, 720), rotated = false, measured = false, position = 0, mixed = false, frames, settle = false } = {}) {
  const { api, effects, scene, nodes, mount } = h
  nodes.length = 0
  scene('single')
  if (rotated) policy = { ...policy, rotateWidePages: true, widePageRatio: 1.2 }
  const snapshot = { policy, pagerKeys: keys, displayIndex: index, frames: frames ?? [paperFrame(rotated)] }
  const item = { snapshot, turnOffset: 0 }
  const pager = Object.assign(new api.ReaderNativePagerSubject(), {
    snapshot, pageSource: Object.assign([item], { rendered: i => i === index ? item : undefined }), viewportWidth: 400, viewportHeight: 720,
    imageEffects: effects, pageGap: 18, active: true, shifted: new Set()
  })
  pager.updateSpacing()
  assert.equal(pager.mixedGaps, mixed)
  pager.scrollItem(index, index, position, policy.pagingAxis === 'vertical' ? 720 : 400)
  if (settle) pager.clearOffsets()
  mount(nodes.find(n => n.type === 'ReaderPagerSurface'), pager)
  const leaf = nodes.find(n => n.type === 'ReaderPagedViewport')
  mount(leaf, Object.assign(new api.ReaderPagedViewportSubject(), leaf.args[0], {
    zoomState: zoom, pageGeometry: geometry, pageScale: geometry.pageScale, pageStart: () => start, measuredPageRatio: measured ? 1 : undefined,
    pageGap: 18, fitWholePageInViewport: () => !frames, contentId: () => 'body'
  }))
  return nodes
}

test('Swiper owns each sheet, including native, RTL and mixed split seams, through zoom and layout pan', () => {
  const h = harness()
  const keys = ['a', ...['left', 'right'].map(side => encodeURIComponent(JSON.stringify([1, side]))), 'b']
  for (const [axis, rtl, mixed, index, expected] of [['horizontal', false, false, 1, 18],
    ['horizontal', true, true, 2, 0], ['vertical', false, true, 1, 0]]) {
    const policy = { pagingAxis: axis, direction: rtl ? 'rtl' : 'ltr' }
    const offset = mixed ? h.api.pagedTransitionOffset(keys, index, -0.5, 18, axis === 'vertical', rtl) : 0
    const nodes = renderPage(h, { policy, mixed, index, keys: mixed ? keys : undefined, position: -0.5 })
    const swiper = nodes.find(n => n.type === 'Swiper')
    const [fiber] = fibers(nodes)
    assert.ok(inside(fiber, swiper) && inside(swiper, nodes.find(n => n.id?.[0] === 'rkit-image-focus-source')))
    assert.equal(swiper.itemSpace[0], mixed ? 0 : 18)
    const b = paperBounds(nodes)
    // Swiper.itemSpace is zero on mixed chapters. A half turn moves this
    // cell 9 vp, not the old 18 vp prefix assumed even for a flush seam.
    assert.equal(b.x, rtl ? -offset : 0)
    const span = axis === 'vertical' ? 720 : 400
    const origin = (rtl ? -1 : 1) * (span + swiper.itemSpace[0]) * index + offset
    const phase = axis === 'vertical' ? b.phase.y : b.phase.x
    assert.ok(Math.abs((origin + span / 2 + phase) % 192) < 1e-8)
    assert.equal(axis === 'vertical' ? b.height - 720 : b.width - 400, expected)
    const slide = nodes.find(n => n.id?.[0]?.includes('viewport-'))
    assert.ok(inside(nodes.find(n => n.type === 'Row'), slide))
    assert.equal(slide.translate[0][axis === 'vertical' ? 'y' : 'x'], offset)
  }
  for (const mode of [1, 2, 3, 4, 5, 6]) {
    const g = new ReaderViewportGeometry(400, 720, 400, 60).scaledPage(mode, 3, 9)
    const start = g.pageStart(3, true, false)
    for (const scale of [0.8, 1, g.maxScale()]) {
      const zoom = new ReaderViewportTransform(scale, 1e6, -1e6).constrained(g)
      const nodes = renderPage(h, { start, zoom, geometry: g, measured: mode > 1, rotated: mode === 4 })
      const row = nodes.find(n => n.type === 'Row')
      const b = paperBounds(nodes)
      assert.equal(b.scale, row.scale[0].x)
      assert.equal(b.rotated, mode === 4)
      assert.equal(b.cx, 200 + start.x + row.translate[0].x)
      assert.equal(b.cy, 360 + start.y + row.translate[0].y)
      const fitted = renderPage(h, { zoom, geometry: g })
      assert.equal(paperBounds(fitted).scale, g.pageScale * zoom.scale)
    }
  }
})

function renderList(h, motion = new ReaderViewportTransform(), pixels = true) {
  const { api, effects, scene, nodes, mount } = h
  nodes.length = 0
  scene('continuous')
  const source = ['a', 'b', 'next']
  const frame = { asset: { phase: 'displayed' }, part: {} }
  const rows = new Map(source.map(key => [key, { key }]))
  const list = Object.assign(new api.ReaderContinuousListSubject(), {
    imageEffects: effects, displayedRows: rows, viewWidth: 400, viewHeight: 720, pageGap: 12,
    source: Object.assign(source, { totalCount: () => source.length, getData: i => source[i] }), snapshot: { continuousContinuationKey: 'next' },
    cellSnapshots: { forItem: (_, key) => ({ displayIndex: source.indexOf(key), frames: [frame] }) },
    leadingCatalogRows: 0, imageExtent: () => 293, horizontal: () => false, rtl: () => false,
    viewportExtent: () => 720, webtoonImageWidth: () => 300, appliedWebtoonWidthRatio: 0.75,
    rotates: () => false, rowPresentation: key => rows.get(key), waitingForEntryAnchor: () => false,
    lockedKey: motion.zoomed() ? 'b' : ''
  })
  h.list = list
  rows.forEach(row => list.updateRow(row))
  list.alignPaper()
  // Flush the raised row's monitor before recording its neighbours.
  Object.assign(new api.ReaderContinuousZoomImageSubject(), {
    imageEffects: effects, paper: rows.get('b').paper, imageTransform: motion
  }).syncPaperMotion()
  mount(nodes.find(n => n.type === 'ReaderContinuousSurface'), list)
  for (const cell of nodes.filter(n => n.type === 'ReaderContinuousCell')) {
    mount(cell, Object.assign(new api.ReaderContinuousCellSubject(), cell.args[0], { imagePresentation: () => ({ pixels }) }))
    const leaf = nodes.find(n => n.type === 'ReaderContinuousZoomImage' && inside(n, cell))
    const zoom = Object.assign(new api.ReaderContinuousZoomImageSubject(), leaf.args[0], {
      imageTransform: cell.args[0].snapshot.displayIndex ? motion : new ReaderViewportTransform(),
      componentWidth: 300, componentHeight: 293, retainedFrameValue: null, decodeMode: () => 'fit', presentedFrame: () => frame
    })
    zoom.syncPaperMotion()
    mount(leaf, zoom)
  }
  return nodes
}

test('scrolling rows, margins, gap and continuation share one 192 vp grid and partition raised pixels', () => {
  const h = harness()
  for (const pixels of [false, true]) {
    const nodes = renderList(h, undefined, pixels)
    const list = nodes.find(n => n.type === 'List')
    assert.equal(list.args[0].space, 12)
    assert.equal(list.cachedCount[1], true)
    assert.ok(inside(list, nodes.find(n => n.id?.[0] === 'rkit-image-focus-source')))
    const rows = nodes.filter(n => n.type === 'ListItem')
    assert.equal(rows.length, 3)
    for (const [i, row] of rows.entries()) {
      assert.ok(inside(row, list))
      const b = paperBounds(nodes.filter(n => inside(n, row)))
      assert.equal(b.width, 400)
      assert.equal(b.x, i === 2 ? 0 : -50)
      assert.equal(b.y, 0)
      if (i < 2) assert.equal(b.height, 305)
      assert.equal((i * 305 + b.cy + b.phase.y) % 192, 0)
    }
  }
  const nodes = renderList(h, new ReaderViewportTransform(2, 90, -30))
  const [a, b, c] = nodes.filter(n => n.type === 'ListItem').map(row => paperBounds(nodes.filter(n => inside(n, row))))
  assert.equal(a.y + a.height, 305 + b.y)
  assert.equal(b.y + b.height, 305 + c.y)
  assert.deepEqual([b.cx, b.cy, b.scale], [240, 116.5, 2])

  // Mounting a previous RTL row must not reset the phase of the visible one.
  const strip = index => Object.assign(new h.api.ReaderPaperStrip(), {
    index, horizontal: true, rtl: true, width: 177, height: 400, gap: 18
  })
  const left = strip(1), right = strip(0)
  right.join(left)
  const l = left.sheet(undefined), r = right.sheet(undefined)
  assert.equal(left.origin + l.x + l.width, right.origin + r.x)
  assert.equal((r.phaseX - l.phaseX + right.origin - left.origin) % 192, 0)
})

function aligned(v) {
  assert.ok(Math.abs(v - Math.round(v / 192) * 192) < 1e-8, 'tile phase drift: ' + v)
}

test('mixed Swiper clips meet exactly at rest, during ordinary and split turns and after offset reset', () => {
  const h = harness()
  const keys = ['a', ...['left', 'right'].map(side => encodeURIComponent(JSON.stringify([1, side]))), 'b', 'c']
  for (const [pagingAxis, direction] of [['horizontal', 'ltr'], ['horizontal', 'rtl'], ['vertical', 'rtl']]) {
    const vertical = pagingAxis === 'vertical'
    const sign = !vertical && direction === 'rtl' ? -1 : 1
    const span = vertical ? 720 : 400
    const axis = vertical ? 'y' : 'x'
    for (const seam of [1, 2]) {
      for (const progress of [0, 0.001, 0.25, 0.9, 0.999, 1, 0.35, 0]) {
        const edges = [seam, seam + 1].map(index => {
          const position = index - seam - progress
          const nodes = renderPage(h, { policy: { pagingAxis, direction }, index, mixed: true, keys,
            position: progress === 0 ? -0.25 : position, settle: progress === 0 })
          const b = paperBounds(nodes)
          const shift = nodes.find(n => n.id?.[0]?.includes('viewport-')).translate[0][axis]
          const base = sign * index * span + shift
          const length = vertical ? b.height : b.width
          const edge = base + b[axis]
          aligned(base + (vertical ? b.cy : b.cx) + b.phase[axis])
          return [edge, edge + length]
        })
        assert.ok(Math.abs(edges[0][sign > 0 ? 1 : 0] - edges[1][sign > 0 ? 0 : 1]) < 1e-8)
      }
    }
  }
})

test('manual spreads clip the rotated sheet at the transformed cell boundary in physical Row order', () => {
  const h = harness()
  for (const wideFirst of [true, false]) {
    for (const spreadLayout of ['joined', 'split']) {
      for (const direction of ['ltr', 'rtl']) {
        const policy = { layout: 'spread', spreadLayout, automaticPaging: false, splitWidePages: false,
          rotateWidePages: true, widePageRatio: 1.2, direction }
        const nodes = renderPage(h, { policy, frames: [paperFrame(wideFirst), paperFrame(!wideFirst)],
          zoom: new ReaderViewportTransform(1.5, 25, -20) })
        const textures = fibers(nodes)
        assert.equal(textures.length, 2)
        const [left, right] = textures.map(n => paperBounds([n]))
        const seam = 225 + (spreadLayout === 'split' ? 0 : wideFirst ? -60 : 60)
        assert.deepEqual([left.rotated, right.rotated], [wideFirst, !wideFirst])
        // Only the outer Swiper gap mirrors in RTL (reader-page-gap contract).
        const edges = direction === 'rtl' ? [-18, 400] : [0, 418]
        assert.deepEqual([left.x, left.x + left.width, right.x, right.x + right.width], [edges[0], seam, seam, edges[1]])
        for (const b of [left, right]) {
          assert.deepEqual([b.cx, b.cy, b.scale], [225, 340, 1.5])
          const x = 200 + (direction === 'rtl' ? -418 : 418), y = 360
          aligned(b.phase.x + (b.rotated ? y : x))
          aligned(b.phase.y + (b.rotated ? -x : y))
        }
      }
    }
  }
})

test('continuous reflow keeps the visible key through prepend, removal and a locked row change', () => {
  const h = harness()
  const nodes = renderList(h)
  const list = h.list
  list.scheduleMeasure = () => {}
  nodes.find(n => n.type === 'List').onScrollIndex[0](1, 2)
  const rows = list.displayedRows
  const a = rows.get('a').paper, b = rows.get('b').paper, next = rows.get('next').paper
  const origin = b.origin
  let height = 453
  list.imageExtent = i => list.source[i] === 'a' ? height : 293
  for (const change of ['resize', 'prepend', 'remove']) {
    if (change === 'prepend') {
      list.source.unshift('prev')
      rows.set('prev', { key: 'prev' })
    } else if (change === 'remove') {
      list.source.shift()
      rows.delete('prev')
    }
    height += 41
    list.updateRowPresentations()
    assert.equal(b.origin, origin)
    assert.equal(a.origin + height + 12, origin)
    assert.equal(next.origin, origin + 305)
    if (rows.has('prev')) assert.equal(rows.get('prev').paper.origin + 305, a.origin)
  }
  list.lockedKey = 'next'
  const locked = next.origin
  list.imageExtent = () => 397
  list.updateRowPresentations()
  assert.equal(next.origin, locked)
  assert.equal(b.origin + 409, locked)
})

test('cell notices and failures paint before their noninteractive paper', () => {
  for (const [phase, type] of [['suppressed', 'ReaderAssetNoticePanel'], ['failed', 'ReaderFailurePanel']]) {
    const { api, nodes, effects } = harness()
    Object.assign(new api.ReaderContinuousCellSubject(), {
      imageEffects: effects, imageWidth: 320, imageHeight: 500,
      snapshot: { frames: [{ asset: { phase, notice: {} }, part: { sourceIndex: 0 } }] },
      paper: Object.assign(new api.ReaderPaperStrip(), { width: 320, height: 500 })
    }).build()
    const panel = nodes.find(n => n.type === type)
    const [texture] = fibers(nodes)
    assert.ok(panel && inside(texture, panel.parent) && nodes.indexOf(texture) > nodes.indexOf(panel))
    paperBounds(nodes)
  }
})

test('rotation precedes parent zoom and translation, negative coordinates wrap into (-192, 0]', () => {
  const h = harness()
  const nodes = renderPage(h, { rotated: true, zoom: new ReaderViewportTransform(2, 17, -31) })
  const [texture] = fibers(nodes)
  const motion = texture.parent
  assert.equal(texture.rotate[0].angle, 90)
  assert.equal(texture.translate, undefined)
  assert.equal(texture.scale, undefined)
  assert.equal(motion.scale[0].x, 2)
  assert.deepEqual({ ...motion.translate[0] }, { x: 8, y: -31 })
  for (const clockwise of [false, true]) {
    for (const x of [-594.5, -384, 0, 289]) {
      const y = -111.5
      const sheet = new h.api.ReaderPaperSheet(400, 720, new ReaderViewportTransform(), clockwise,
        0, 0, 0, 0, x - 200, y - 360)
      for (const phase of [sheet.phaseX, sheet.phaseY]) assert.ok(phase > -192 && phase <= 0)
      aligned(sheet.phaseX + (clockwise ? y : x))
      aligned(sheet.phaseY + (clockwise ? -x : y))
    }
  }
})
