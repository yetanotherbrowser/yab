import test from 'node:test'
import assert from 'node:assert/strict'
import { Editor } from '@tiptap/core'
import { Markdown } from '@tiptap/markdown'
import StarterKit from '@tiptap/starter-kit'
import { restoreMarkdown } from './initial-content.mjs'

function open(content) {
  const editor = new Editor({
    element: null, extensions: [StarterKit, Markdown], content, onBeforeCreate: restoreMarkdown,
  })
  try {
    return editor.getJSON()
  } finally {
    editor.destroy()
  }
}

const paragraph = text => ({ type: 'paragraph', content: [{ type: 'text', text }] })

test('only the original Markdown is parsed, including after a second append', () => {
  const literal = paragraph('# Plain **text**')
  const link = paragraph('Source')
  link.content[0].marks = [{ type: 'link', attrs: { href: 'https://example.com' } }]
  const quote = { type: 'blockquote', content: [paragraph('Quote'), link] }
  const doc = open({
    type: 'doc', yabMarkdown: true, content: [paragraph('# Title\n\n**bold**'), literal, quote],
  })
  const [heading, bold, appended, captured] = doc.content
  assert.equal(heading.type, 'heading')
  assert.equal(heading.attrs.level, 1)
  assert.equal(heading.content[0].text, 'Title')
  assert.equal(bold.content[0].marks[0].type, 'bold')
  assert.equal(bold.content[0].text, 'bold')
  assert.deepEqual(appended, literal)
  assert.equal(captured.type, 'blockquote')
  assert.equal(captured.content[1].content[0].marks[0].attrs.href, 'https://example.com')
  assert.deepEqual(open(doc), doc)
})

test('existing paragraphs that look like Markdown remain literal', () => {
  const doc = { type: 'doc', content: [paragraph('# Title'), paragraph('**bold**')] }
  assert.deepEqual(open(doc), doc)
})

test('an unfinished code fence cannot absorb the appended paragraph', () => {
  const last = paragraph('outside')
  const doc = open({ type: 'doc', yabMarkdown: true, content: [paragraph('~~~\ncode'), last] })
  assert.equal(doc.content[0].type, 'codeBlock')
  assert.deepEqual(doc.content[1], last)
})
