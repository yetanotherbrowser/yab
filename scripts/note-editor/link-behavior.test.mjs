import test from 'node:test'
import assert from 'node:assert/strict'
import { linkModeForClick } from './link-behavior.mjs'

test('the configured Peek modifier opens a link in Peek', () => {
  assert.equal(linkModeForClick({ shiftKey: true }, 'shift'), 'peek')
  assert.equal(linkModeForClick({ altKey: true }, 'option'), 'peek')
})

test('the other modifier and combined modifiers keep a normal tab open', () => {
  assert.equal(linkModeForClick({ altKey: true }, 'shift'), 'tab')
  assert.equal(linkModeForClick({ shiftKey: true }, 'option'), 'tab')
  assert.equal(linkModeForClick({ shiftKey: true, altKey: true }, 'shift'), 'tab')
})
