import test from 'node:test'
import assert from 'node:assert/strict'
import { PreviewCache } from './preview-cache.mjs'

test('a second card receives the completed preview without a new request', async () => {
  const cache = new PreviewCache()
  const first = [], second = []
  const a = cache.subscribe('https://example.com', data => first.push(data))
  assert.equal(a.request, true)
  const card = { title: 'Video', video: 'abcdefghijk' }
  cache.receive('https://example.com', card)
  const b = cache.subscribe('https://example.com', data => second.push(data))
  assert.equal(b.request, false)
  await Promise.resolve()
  assert.deepEqual(first, [card])
  assert.deepEqual(second, [card])
  a.unsubscribe()
  b.unsubscribe()
  assert.equal(cache.subscribe('https://example.com', () => {}).request, true)
})
