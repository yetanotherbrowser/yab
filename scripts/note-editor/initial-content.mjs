// TabNote can receive appends before the editor has published its first
// document. Parse just the original Markdown, outside the undo history.
export function restoreMarkdown({ editor }) {
  const doc = editor.options.content
  if (doc?.yabMarkdown !== true || !Array.isArray(doc.content)) return
  const [source, ...blocks] = doc.content
  const text = source?.content?.[0]
  if (source?.type !== 'paragraph' || source.content?.length !== 1 ||
      text?.type !== 'text' || typeof text.text !== 'string') return
  const parsed = editor.markdown.parse(text.text)
  if (parsed.content?.length) {
    editor.options.content = { type: 'doc', content: [...parsed.content, ...blocks] }
  }
}
