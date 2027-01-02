import test from 'node:test'
import assert from 'node:assert/strict'
import { replaceFirstRemoteNoteImage } from './clipboard-image.mjs'

test('clipboard bitmap replaces the remote image without dropping surrounding note content', () => {
  const content = [
    { type: 'paragraph', content: [{ type: 'text', text: 'Before' }] },
    { type: 'paragraph', content: [{ type: 'noteImage', attrs: { src: 'https://example.com/image.png', alt: 'Image' } }] },
    { type: 'paragraph', content: [{ type: 'text', text: 'After' }] },
  ]

  assert.equal(replaceFirstRemoteNoteImage(content, 'data:image/png;base64,bitmap'), true)
  assert.equal(content[1].content[0].attrs.src, 'data:image/png;base64,bitmap')
  assert.equal(content[0].content[0].text, 'Before')
  assert.equal(content[2].content[0].text, 'After')
})

test('existing data images are preserved', () => {
  const content = [{ type: 'noteImage', attrs: { src: 'data:image/png;base64,existing' } }]
  assert.equal(replaceFirstRemoteNoteImage(content, 'data:image/png;base64,clipboard'), false)
  assert.equal(content[0].attrs.src, 'data:image/png;base64,existing')
})
