const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const ts = require('/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript')

const source = fs.readFileSync(path.join(__dirname,
  '../reader-ui/src/main/ets/ReaderPageGap.ets'), 'utf8')
const context = { exports: {} }
vm.runInNewContext(ts.transpileModule(source, { compilerOptions: {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020,
} }).outputText, context)
const normalize = context.exports.normalizedReaderPageGap

test('host page gap is finite, nonnegative and bounded', () => {
  assert.equal(normalize(Number.NaN), 0)
  assert.equal(normalize(-4), 0)
  assert.equal(normalize(18), 18)
  assert.equal(normalize(200), 96)
})

test('surface forwards one host gap to both native layout owners', () => {
  const surface = fs.readFileSync(path.join(__dirname,
    '../reader-ui/src/main/ets/ReaderSurface.ets'), 'utf8')
  const pager = fs.readFileSync(path.join(__dirname,
    '../reader-ui/src/main/ets/ReaderPagerSurface.ets'), 'utf8')
  assert.match(surface, /@Param pageGap: number = 0/)
  assert.match(surface, /ReaderContinuousSurface\(\{[\s\S]*?pageGap: this\.pageGap/)
  assert.match(surface, /ReaderPagerSurface\(\{[\s\S]*?pageGap: this\.pageGap/)
  assert.match(pager, /ReaderPagedViewport\(\{[\s\S]*?pageGap: this\.pageGap/)
})

const { isSameSplitWidePageSeam, hasSplitWideSeam, pagedSeamGap, pagedTransitionOffset } = context.exports
const key = (index, part = 'whole', unit = 'a+b') =>
  encodeURIComponent(JSON.stringify(['scope', '作品', unit, index, part]))
const left = key(1, 'left'), right = key(1, 'right')
const pages = [key(0), left, right, key(2)]

test('only complementary fragments of one scoped source have a seamless join', () => {
  for (const pair of [[left, right], [right, left]]) {
    assert.equal(hasSplitWideSeam(pair), true)
    assert.equal(pagedSeamGap(pair, 1, 0, 18), 0)
    assert.equal(pagedTransitionOffset(pair, 0, -0.5, 18, false, true), 0)
  }
  for (const other of [left, key(1), key(2, 'right'), key(1, 'right', 'other'), key(0) + '+' + right]) {
    assert.equal(isSameSplitWidePageSeam(left, other), false)
    assert.equal(pagedSeamGap([left, other], 0, 1, 200), 96)
  }
  const spreads = [key(0) + '+' + left, right + '+' + key(2)]
  assert.equal(hasSplitWideSeam(spreads), false)
  assert.equal(pagedSeamGap(spreads, 0, 1, 18), 18)
  assert.equal(hasSplitWideSeam([key(0), key(1)]), false)
})

test('both edges move outward by one gap in total in LTR, RTL and vertical paging', () => {
  for (const [vertical, rtl, sign] of [[false,false,1], [false,true,-1], [true,true,1], [true,false,1]]) {
    for (const i of [0, 1, 2]) {
      for (const progress of [0.001, 0.25, 0.5, 0.999]) {
        const a = pagedTransitionOffset(pages, i, -progress, 18, vertical, rtl)
        const b = pagedTransitionOffset(pages, i + 1, 1 - progress, 18, vertical, rtl)
        assert.ok(sign * a <= 0 && sign * b >= 0)
        assert.ok(Math.abs(sign * (b - a) - (i === 1 ? 0 : 18)) < 1e-8)
      }
    }
  }
})

test('rest, overscroll, disabled spacing and invalid indices never displace a page', () => {
  for (const [index, position, gap = 18] of [[0,0], [0,0.2], [3,-0.1], [1,1], [0,-1.1], [1,NaN], [1,0.5,0]]) {
    assert.equal(pagedTransitionOffset(pages, index, position, gap, false, false), 0)
  }
  for (const pair of [[-1,0], [3,4], [1,1], [1,3], [0.5,1.5]]) assert.equal(pagedSeamGap(pages, ...pair, 18), 0)
})
