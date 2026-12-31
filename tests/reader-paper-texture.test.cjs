const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const ts = require(process.env.READER_KIT_ETS_TYPESCRIPT ||
  '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript')

// Run the actual builders with recording components. The SDK parser identifies
// ArkUI child blocks so JS can invoke them with their parent active.
const components = ['Stack', 'Column', 'WithTheme', 'Row', 'Text', 'Button', 'LoadingProgress',
  'ReaderContinuousSurface', 'ReaderPagerSurface', 'ReaderChrome', 'ReaderOriginalBounds', 'Image', 'ReaderHdrImage']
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
  executable(viewport.find(n => n.name?.text === 'ReaderImageDecodeModifier')),
  subject(viewport, 'ReaderPagedImage', ['paperTextureSize', 'paperReady', 'resolvedInvertedPaperChannels',
    'invertsBeforePaperTone', 'drawablePaperFilter', 'drawableModifier', 'build']),
  subject(read('ReaderHdrImage'), 'ReaderHdrImage', ['paperColorModifier', 'build']),
  subject(read('ReaderSurface'), 'ReaderSurface', ['ReaderScene']),
  'export { ReaderImageDecodeModifier, ReaderSurfaceSubject, ReaderPagedImageSubject, ReaderHdrImageSubject }',
].join('\n')
const script = new vm.Script(ts.transpileModule(code, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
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
    ColorMetrics: { resourceColor },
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
  return { api, effects, canvas, nodes, scene, page }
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

test('both layouts capture one fixed texture over the pages and isolate only the static backdrop', () => {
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
    const [texture] = fibers(nodes)
    assert.equal(fibers(nodes).length, 1)
    assert.ok(inside(pages, source) && inside(texture, source) && !inside(texture, pages))
    assert.ok(!inside(pages, group) && !inside(texture, group))
    assert.deepEqual(texture.backgroundImage, ['fibers', 'XY'])
    assert.deepEqual([texture.width[0], texture.height[0]], ['100%', '100%'])
    assert.deepEqual({ ...texture.backgroundImageSize[0] }, { width: 192, height: 192 })
    assert.equal(texture.opacity[0], 0.6)
    assert.equal(texture.hitTestBehavior[0], 'None')
    assert.equal(texture.accessibilityLevel[0], 'no')
    const order = [base, tone, pages, texture].map(n => nodes.indexOf(n))
    assert.ok(order.every((pos, i) => !i || pos > order[i - 1]))
    for (const marker of ['app.string.rkit_catalog_failed', 'status', 'zones', 'ReaderChrome', 'counter']) {
      const overlay = nodes.find(n => n.type === marker || n.args[0] === marker)
      assert.ok(nodes.indexOf(overlay) > nodes.indexOf(texture) && !inside(overlay, source), marker)
    }
    nodes.length = 0
    effects.grayscale = false
    scene(layout)
    assert.equal(offscreen(nodes)[0].grayscale[0], 0)
    assert.equal(fibers(nodes).length, 1)
  }
})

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
  const { api, effects, scene, page, nodes } = harness()
  effects.paperTextureOpacity = 0
  api.applyReaderPaperTone(effects, [237, 198, 157], 0)
  assert.equal(api.usesFullscreenPaperTexture(effects), false)
  scene('continuous')
  page()
  assert.equal(fibers(nodes).length, 0)
  assert.equal(offscreen(nodes).length, 0)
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
