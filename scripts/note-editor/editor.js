import { Editor, Extension, InputRule, Node } from '@tiptap/core'
import StarterKit from '@tiptap/starter-kit'
import TaskList from '@tiptap/extension-task-list'
import TaskItem from '@tiptap/extension-task-item'
import { Table, TableRow, TableCell, TableHeader } from '@tiptap/extension-table'
import { Markdown } from '@tiptap/markdown'
import { PreviewCache } from './preview-cache.mjs'
import { restoreMarkdown } from './initial-content.mjs'

const send = value => window.webkit.messageHandlers.note.postMessage(value)
let editor
let slash = null
let chosen = 0
let peekModifier = 'shift'
let clipAnchor, clipPreview
let clipFrame = 0
function placeClip() {
  clipFrame = 0
  if (!clipAnchor || !clipPreview) return
  const top = clipAnchor.getBoundingClientRect().top
  clipPreview.classList.toggle('floating', top < 0 || top > innerHeight - 48)
}
function scheduleClip() {
  if (clipPreview && !clipFrame) clipFrame = requestAnimationFrame(placeClip)
}
window.addEventListener('scroll', scheduleClip, true)
window.addEventListener('resize', scheduleClip)
function showClip(value) {
  if (!clipAnchor) return
  clipAnchor.replaceChildren()
  clipPreview = null
  clipAnchor.hidden = !value
  if (!value) return
  const preview = document.createElement('div')
  preview.className = 'clip-preview'
  preview.contentEditable = 'false'
  const quote = document.createElement('blockquote')
  quote.textContent = value.text
  const actions = document.createElement('div')
  actions.className = 'clip-actions'
  for (const [label, action] of [['Add to Note', 'add'], ['Dismiss', 'dismiss']]) {
    const button = document.createElement('button')
    button.type = 'button'
    button.textContent = label
    button.onclick = () => send({ type: 'clipAction', action, floating: preview.classList.contains('floating') })
    actions.append(button)
  }
  preview.append(quote, actions)
  clipAnchor.append(preview)
  clipPreview = preview
  placeClip()
}
const linkPopup = document.querySelector('#link-popover')
const linkInput = linkPopup.querySelector('input')
let linkEdit = null
function openNoteLink(url, mode = 'tab') { send({ type: 'openLink', url, mode }) }
function linkGesture(event, anchor, edit) {
  const url = webURL(anchor.getAttribute('href') || '')
  if (!url) return
  event.preventDefault()
  event.stopPropagation()
  if (event.metaKey || event.button === 1) { hideLinkPopup(); openNoteLink(url); return }
  if ((peekModifier === 'shift' && event.shiftKey && !event.altKey) ||
      (peekModifier === 'option' && event.altKey && !event.shiftKey)) {
    hideLinkPopup(); openNoteLink(url, 'peek'); return
  }
  linkEdit = edit
  linkInput.value = url
  const rect = anchor.getBoundingClientRect()
  Object.assign(linkPopup.style, {
    left: Math.max(8, Math.min(rect.left, innerWidth - 318)) + 'px',
    top: Math.max(8, Math.min(rect.bottom + 6, innerHeight - 100)) + 'px',
  })
  linkPopup.hidden = false
  linkInput.focus()
  linkInput.select()
}
function hideLinkPopup() { linkPopup.hidden = true; linkEdit = null }
linkPopup.onsubmit = event => {
  event.preventDefault()
  const url = webURL(linkInput.value)
  if (!url) { linkInput.setCustomValidity('Enter a valid web address'); linkInput.reportValidity(); return }
  linkEdit?.(url); hideLinkPopup()
}
linkInput.oninput = () => linkInput.setCustomValidity('')
linkPopup.querySelector('[data-link-action="open"]').onclick = () => {
  const url = webURL(linkInput.value)
  if (url) { openNoteLink(url); hideLinkPopup() }
}
linkPopup.querySelector('[data-link-action="remove"]').onclick = () => { linkEdit?.(null); hideLinkPopup() }
document.addEventListener('mousedown', event => {
  if (!linkPopup.contains(event.target)) hideLinkPopup()
})
document.addEventListener('keydown', event => { if (event.key === 'Escape') hideLinkPopup() })
document.addEventListener('click', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  if (!anchor || anchor.closest('.link-preview') || !editor) return
  const pos = editor.view.posAtDOM(anchor, 0)
  const resolved = editor.state.doc.resolve(pos)
  const range = [...resolved.marks(), ...(resolved.nodeAfter?.marks || [])].find(mark => mark.type.name === 'link')
  if (!range) return
  editor.commands.setTextSelection(pos)
  editor.commands.extendMarkRange('link')
  const { from, to } = editor.state.selection
  linkGesture(event, anchor, url => {
    const chain = editor.chain().focus().setTextSelection({ from, to })
    if (url) chain.setLink({ href: url }).run()
    else chain.unsetLink().run()
  })
}, true)
document.addEventListener('auxclick', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  if (anchor && event.button === 1 && !anchor.closest('.link-preview')) linkGesture(event, anchor, null)
}, true)
document.addEventListener('dragstart', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  const url = anchor && webURL(anchor.getAttribute('href') || '')
  if (!url || !event.dataTransfer) return
  event.dataTransfer.setData('text/uri-list', url)
  event.dataTransfer.setData('text/plain', url)
  event.dataTransfer.effectAllowed = 'copyLink'
  event.stopPropagation()
}, true)
const previews = new PreviewCache()
function webURL(text) {
  try {
    if (/\s/.test(text.trim())) return null
    const url = new URL(text.trim())
    return ['http:', 'https:'].includes(url.protocol) && url.hostname.includes('.') ? url.href : null
  } catch { return null }
}
function insertPreview(url) {
  return editor.chain().focus().insertContent([
    { type: 'linkPreview', attrs: { url } }, { type: 'paragraph' },
  ]).run()
}
const LinkPreview = Node.create({
  name: 'linkPreview',
  group: 'block',
  atom: true,
  draggable: true,
  addAttributes() {
    return Object.fromEntries(['url', 'title', 'description', 'site', 'image', 'video']
      .map(key => [key, { default: '' }]))
  },
  parseHTML() { return [{ tag: 'a[data-link-preview]' }] },
  renderHTML({ node }) {
    return ['a', { 'data-link-preview': '', href: node.attrs.url }, node.attrs.title || node.attrs.url]
  },
  renderMarkdown(node) {
    const title = (node.attrs?.title || node.attrs?.url || 'Link').replace(/[\[\]]/g, '')
    return '[' + title + '](' + node.attrs.url + ')'
  },
  addNodeView() {
    return ({ node, getPos, editor }) => {
      let current = node
      let playing = false
      let latest = {}
      const dom = document.createElement('div')
      dom.className = 'link-preview'
      dom.contentEditable = 'false'
      const card = document.createElement('div')
      card.className = 'preview-card'
      const actions = document.createElement('div')
      actions.className = 'preview-actions'
      const back = document.createElement('button')
      back.textContent = 'Show preview'
      back.hidden = true
      back.onclick = () => {
        playing = false
        dom.classList.remove('is-playing')
        dom.replaceChildren(card, actions)
        draw(latest)
        back.hidden = true
      }
      const remove = document.createElement('button')
      remove.textContent = 'Remove'
      remove.onclick = () => {
        const pos = getPos()
        if (typeof pos === 'number') editor.chain().focus().deleteRange({ from: pos, to: pos + current.nodeSize }).run()
      }
      actions.append(back, remove)
      dom.append(card, actions)
      function draw(data = {}) {
        if (playing) return
        const attrs = { ...current.attrs, ...data }
        card.replaceChildren()
        const text = document.createElement('div')
        text.className = 'preview-text'
        const site = document.createElement('div')
        site.className = 'preview-site'
        try { site.textContent = attrs.site || new URL(attrs.url).hostname } catch { site.textContent = 'Link' }
        const title = document.createElement('a')
        title.className = 'preview-title'
        title.href = attrs.url
        title.textContent = attrs.title || attrs.url
        const activate = event => linkGesture(event, title, url => {
          const pos = getPos()
          if (typeof pos !== 'number') return
          if (!url) {
            editor.chain().focus().insertContentAt({ from: pos, to: pos + current.nodeSize },
              { type: 'paragraph', content: [{ type: 'text', text: attrs.title || attrs.url }] }).run()
          } else if (url !== current.attrs.url) {
            editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, { url }))
          }
        })
        title.onclick = activate
        title.onauxclick = event => { if (event.button === 1) activate(event) }
        text.append(site, title)
        if (attrs.description) {
          const description = document.createElement('div')
          description.className = 'preview-description'
          description.textContent = attrs.description
          text.append(description)
        }
        card.append(text)
        if (attrs.thumbnail || attrs.video) {
          const media = document.createElement('button')
          media.className = 'preview-media'
          media.setAttribute('aria-label', attrs.video ? 'Play YouTube video' : 'Open link')
          if (attrs.thumbnail) {
            const image = document.createElement('img')
            image.src = attrs.thumbnail
            image.alt = ''
            media.append(image)
          }
          if (attrs.video && /^[A-Za-z0-9_-]{11}$/.test(attrs.video)) {
            const play = document.createElement('span')
            play.className = 'preview-play'
            play.textContent = '▶'
            media.append(play)
            media.onclick = () => {
              playing = true
              dom.classList.add('is-playing')
              back.hidden = false
              const frame = document.createElement('iframe')
              frame.src = 'https://www.youtube-nocookie.com/embed/' + attrs.video + '?autoplay=1'
              frame.title = attrs.title || 'YouTube video'
              frame.referrerPolicy = 'strict-origin-when-cross-origin'
              frame.allow = 'autoplay; encrypted-media; picture-in-picture; fullscreen'
              frame.allowFullscreen = true
              dom.replaceChildren(frame, actions)
            }
          } else media.onclick = event => activate(event)
          card.append(media)
        }
      }
      function received(data) {
        latest = data
        draw(data)
        const pos = getPos()
        if (typeof pos !== 'number') return
        const attrs = { ...current.attrs }
        for (const key of ['title', 'description', 'site', 'image', 'video']) {
          if (data[key]) attrs[key] = data[key]
        }
        if (Object.keys(attrs).some(key => attrs[key] !== current.attrs[key])) {
          editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, attrs))
        }
      }
      const subscription = previews.subscribe(node.attrs.url, received)
      draw()
      if (subscription.request) {
        send({ type: 'preview', url: node.attrs.url })
      }
      return {
        dom,
        stopEvent: () => true,
        ignoreMutation: () => true,
        update(next) {
          if (next.type !== current.type || next.attrs.url !== current.attrs.url) return false
          current = next
          return true
        },
        destroy() {
          subscription.unsubscribe()
        },
      }
    }
  },
})
function draggedURL(data) {
  if (!data) return null
  const uri = (data.getData('text/uri-list') || '').split(/\r?\n/).find(line => line && !line.startsWith('#'))
  if (uri && webURL(uri)) return webURL(uri)
  const plain = data.getData('text/plain')
  if (plain && webURL(plain)) return webURL(plain)
  const html = data.getData('text/html')
  if (html) {
    const link = new DOMParser().parseFromString(html, 'text/html').querySelector('a[href]')
    if (link) return webURL(link.getAttribute('href'))
  }
  return null
}
function emptyTable(node) {
  let empty = true
  node.descendants(child => {
    if ((child.isText && child.text.trim()) ||
        (child.isAtom && !child.isText && child.type.name !== 'hardBreak')) empty = false
  })
  return empty
}
function backspaceBlock(view, event) {
  if (event.key !== 'Backspace' || event.metaKey || event.altKey || event.ctrlKey || event.shiftKey) return false
  const { selection, doc } = view.state
  if (selection.node && ['table', 'linkPreview'].includes(selection.node.type.name)) {
    event.preventDefault()
    if (selection.node.type.name !== 'table' || emptyTable(selection.node)) editor.commands.deleteSelection()
    return true
  }
  const { $from, empty } = selection
  if (!empty || $from.depth !== 1 || $from.parent.type.name !== 'paragraph' || $from.parent.content.size || $from.parentOffset) return false
  const before = $from.before()
  const previous = doc.resolve(before).nodeBefore
  if (!previous || !['table', 'linkPreview'].includes(previous.type.name)) return false
  event.preventDefault()
  if (previous.type.name !== 'table' || emptyTable(previous)) {
    editor.commands.setNodeSelection(before - previous.nodeSize)
  }
  return true
}
const tools = document.querySelector('#table-tools')
const commands = [
  ['Text', '¶', e => e.setParagraph()],
  ...[1, 2, 3, 4, 5, 6].map(level => ['Heading ' + level, 'H' + level, e => e.toggleHeading({ level })]),
  ['To-do list', '☑', e => e.toggleTaskList()],
  ['Bulleted list', '•', e => e.toggleBulletList()],
  ['Numbered list', '1.', e => e.toggleOrderedList()],
  ['Block quote', '❝', e => e.toggleBlockquote()],
  ['Code block', '⌘', e => e.toggleCodeBlock()],
  ['Table', '▦', e => e.insertTable({ rows: 3, cols: 3, withHeaderRow: false })],
  ['Divider', '―', e => e.setHorizontalRule()],
]
let matches = []
function closeMenu() {
  if (slash) send({ type: 'menu', visible: false })
  slash = null
}
function runSlash(index) {
  if (!slash || !matches[index]) return
  const range = slash
  const command = matches[index][2]
  closeMenu()
  const chain = editor.chain().focus().deleteRange(range)
  command(chain).run()
}
function updateMenu() {
  if (!editor || !editor.isFocused || !editor.state.selection.empty) return closeMenu()
  const { from, $from } = editor.state.selection
  const before = $from.parent.textBetween(0, $from.parentOffset, '\n', '\uFFFC')
  const match = /(?:^|\s)\/([^\s/]*)$/.exec(before)
  if (!match || $from.parent.type.name !== 'paragraph') return closeMenu()
  const next = { from: from - match[1].length - 1, to: from }
  if (!slash || slash.from !== next.from) chosen = 0
  slash = next
  matches = commands.filter(([label]) => label.toLowerCase().includes(match[1].toLowerCase()))
  if (!matches.length) return closeMenu()
  chosen = Math.min(chosen, matches.length - 1)
  const rect = editor.view.coordsAtPos(slash.from)
  const height = Math.min(matches.length * 24 + 12, 260)
  const x = Math.max(8, Math.min(rect.left, innerWidth - 238))
  const y = Math.max(8, Math.min(rect.bottom + 5, innerHeight - height - 8))
  send({ type: 'menu', visible: true, x, y, labels: matches.map(item => item[0]), selected: chosen })
}
function state() {
  if (!editor) return
  const active = ['bold', 'italic', 'strike', 'code', 'blockquote', 'bulletList', 'orderedList', 'taskList', 'codeBlock', 'table'].filter(n => editor.isActive(n))
  if (editor.isActive('paragraph')) active.push('body')
  for (let level = 1; level <= 6; level++) if (editor.isActive('heading', { level })) active.push('h' + level)
  send({ type: 'state', active })
}
function changed() {
  send({ type: 'doc', doc: JSON.stringify(editor.getJSON()), text: editor.getText({ blockSeparator: '\n' }), html: editor.getHTML() })
  state()
}
const Shortcuts = Extension.create({
  name: 'yabNoteShortcuts',
  addInputRules() {
    return [new InputRule({
      find: /^\[\s?\]\s$/,
      handler: ({ range, chain }) => { chain().deleteRange(range).toggleTaskList().run() },
    })]
  },
  addKeyboardShortcuts() {
    return {
      'Mod-Shift-x': () => this.editor.commands.toggleStrike(),
      'Mod-Alt-0': () => this.editor.commands.setParagraph(),
      'Mod-Shift-9': () => this.editor.commands.toggleTaskList(),
      'Backspace': () => {
        const { empty, $from } = this.editor.state.selection
        return empty && $from.parent.type.name === 'heading' && $from.parent.attrs.level === 1 &&
          $from.parentOffset === 0 ? this.editor.commands.setParagraph() : false
      },
    }
  },
})
window.yabNote = {
  peekModifier(value) { peekModifier = value === 'option' ? 'option' : 'shift' },
  preview(url, card) { previews.receive(url, card) },
  init(initial, dark, peek) {
    peekModifier = peek || 'shift'
    document.documentElement.dataset.theme = dark ? 'dark' : 'light'
    editor = new Editor({
      element: document.querySelector('#editor'),
      extensions: [
        StarterKit.configure({ heading: { levels: [1, 2, 3, 4, 5, 6] }, link: { openOnClick: false } }),
        TaskList, TaskItem.configure({ nested: true }),
        Table.configure({ resizable: true, lastColumnResizable: true, allowTableNodeSelection: true }), TableRow, TableCell, TableHeader,
        Markdown, Shortcuts, LinkPreview,
      ],
      content: initial.doc ? JSON.parse(initial.doc) : initial.html || initial.text ||
        { type: 'doc', content: [{ type: 'heading', attrs: { level: 1 } }] },
      ...(initial.doc || initial.html || !initial.text ? {} : { contentType: 'markdown' }),
      onBeforeCreate: restoreMarkdown,
      editorProps: {
        attributes: { 'aria-label': 'Note content', spellcheck: 'true' },
        handleKeyDown(view, event) {
          if (backspaceBlock(view, event)) return true
          const { empty, $from } = view.state.selection
          if (event.key === 'Enter' && !event.shiftKey && empty && $from.depth === 1 &&
              $from.parent.type.name === 'paragraph') {
            const url = webURL($from.parent.textContent)
            if (url && $from.parent.textContent.trim() === $from.parent.textContent) {
              event.preventDefault()
              editor.commands.insertContentAt({ from: $from.start() - 1, to: $from.end() + 1 },
                [{ type: 'linkPreview', attrs: { url } }, { type: 'paragraph' }])
              return true
            }
          }
          if (!slash) return false
          if (event.key === 'Escape') { closeMenu(); return true }
          if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            chosen = (chosen + (event.key === 'ArrowDown' ? 1 : matches.length - 1)) % matches.length
            updateMenu()
            return true
          }
          if (event.key === 'Enter') { runSlash(chosen); return true }
          return false
        },
        handleDOMEvents: { click(view, event) {
          if (event.target.closest('a')) { event.preventDefault(); return true }
          return false
        }, dragover(view, event) {
          const types = Array.from(event.dataTransfer?.types || [])
          if (view.dragging || !types.some(type => ['text/uri-list', 'text/plain', 'text/html'].includes(type))) return false
          event.preventDefault()
          event.dataTransfer.dropEffect = 'copy'
          return true
        }, drop(view, event) {
          if (view.dragging) return false
          const url = draggedURL(event.dataTransfer)
          if (!url) return false
          const at = view.posAtCoords({ left: event.clientX, top: event.clientY })
          if (!at) return false
          event.preventDefault()
          editor.chain().focus().insertContentAt(at.pos, [
            { type: 'linkPreview', attrs: { url } }, { type: 'paragraph' },
          ]).run()
          return true
        }, paste(view, event) {
          const data = event.clipboardData
          const plain = data?.getData('text/plain')
          const url = plain && webURL(plain)
          if (url && view.state.selection.empty && !view.state.selection.$from.parent.textContent) {
            event.preventDefault()
            insertPreview(url)
            return true
          }
          if (!plain || data.getData('text/html') || !/^(?:#{1,6} |[-*+] |\d+\. |> )|\*\*|~~/m.test(plain)) return false
          event.preventDefault()
          editor.commands.insertContent(plain, { contentType: 'markdown' })
          return true
        } },
      },
      onUpdate() { changed(); updateMenu() },
      onTransaction() { state() },
      onSelectionUpdate() { state(); updateMenu() },
      onBlur() { setTimeout(() => { if (!editor?.isFocused) closeMenu() }, 150) },
    })
    clipAnchor = document.createElement('div')
    clipAnchor.className = 'clip-anchor'
    clipAnchor.contentEditable = 'false'
    clipAnchor.hidden = true
    const root = document.querySelector('#editor')
    root.append(clipAnchor)
    root.addEventListener('mousedown', event => {
      if (event.target === root) {
        event.preventDefault()
        editor.commands.focus('end')
      }
    })
    new ResizeObserver(scheduleClip).observe(root)
    state()
    send({ type: 'ready' })
  },
  theme(dark, space, ink) {
    const root = document.documentElement
    root.dataset.theme = dark ? 'dark' : 'light'
    if (space) root.style.setProperty('--space', space)
    if (ink) root.style.setProperty('--space-ink', ink)
  },
  focus() { editor?.commands.focus() },
  clip(value) { showClip(value) },
  append(blocks, scroll) {
    if (!editor || !Array.isArray(blocks)) return
    editor.commands.insertContentAt(editor.state.doc.content.size, [...blocks, { type: 'paragraph' }])
    if (scroll) requestAnimationFrame(() => requestAnimationFrame(() => {
      window.scrollTo({ top: document.documentElement.scrollHeight, behavior: 'smooth' })
    }))
  },
  exportMarkdown(action) { if (editor) send({ type: 'markdown', action, text: editor.getMarkdown() }) },
  choose(index) { runSlash(index) },
  run(action, value) {
    if (!editor) return
    const chain = editor.chain().focus()
    switch (action) {
      case 'bold': chain.toggleBold().run(); break
      case 'italic': chain.toggleItalic().run(); break
      case 'strike': chain.toggleStrike().run(); break
      case 'h': value ? chain.toggleHeading({ level: value }).run() : chain.setParagraph().run(); break
      case 'bullet': chain.toggleBulletList().run(); break
      case 'number': chain.toggleOrderedList().run(); break
      case 'check': chain.toggleTaskList().run(); break
      case 'quote': chain.toggleBlockquote().run(); break
      case 'table': chain.insertTable({ rows: 3, cols: 3, withHeaderRow: false }).run(); break
      case 'row': chain.addRowAfter().run(); break
      case 'column': chain.addColumnAfter().run(); break
      case 'deleteRow': chain.deleteRow().run(); break
      case 'deleteColumn': chain.deleteColumn().run(); break
      case 'deleteTable': chain.deleteTable().run(); break
    }
  },
}
let hoveredTable = null
let hideTable
function placeTableTools() {
  if (!hoveredTable?.isConnected) { tools.hidden = true; return }
  const rect = hoveredTable.getBoundingClientRect()
  if (rect.bottom < 0 || rect.top > innerHeight) { tools.hidden = true; return }
  const row = tools.querySelector('[data-action="row"]')
  const col = tools.querySelector('[data-action="column"]')
  Object.assign(row.style, { left: rect.left + 'px', top: Math.min(innerHeight - 18, rect.bottom + 3) + 'px', width: rect.width + 'px' })
  Object.assign(col.style, { left: Math.min(innerWidth - 18, rect.right + 3) + 'px', top: Math.max(0, rect.top) + 'px', height: Math.min(rect.height, innerHeight - Math.max(0, rect.top)) + 'px' })
  tools.hidden = false
}
document.addEventListener('pointermove', event => {
  const table = event.target.closest?.('.tiptap table')
  if (table) {
    clearTimeout(hideTable)
    hoveredTable = table
    placeTableTools()
  } else if (tools.contains(event.target)) {
    clearTimeout(hideTable)
  } else {
    clearTimeout(hideTable)
    hideTable = setTimeout(() => { tools.hidden = true; hoveredTable = null }, 180)
  }
}, { passive: true })
window.addEventListener('scroll', placeTableTools, true)
window.addEventListener('resize', placeTableTools)
function addTablePart(button, table) {
  if (!editor || !table?.isConnected) return false
  const rows = table.rows
  const cell = button.dataset.action === 'row'
    ? rows[rows.length - 1]?.cells[0] : rows[0]?.cells[rows[0].cells.length - 1]
  if (!cell) return false
  const pos = editor.view.posAtDOM(cell, 0)
  const chain = editor.chain().focus().setTextSelection(pos + 1)
  const added = button.dataset.action === 'row' ? chain.addRowAfter().run() : chain.addColumnAfter().run()
  requestAnimationFrame(placeTableTools)
  return added
}
for (const button of tools.querySelectorAll('button')) {
  let drag = null
  button.onpointerdown = event => {
    if (event.button !== 0 || !hoveredTable) return
    event.preventDefault()
    const row = button.dataset.action === 'row'
    const rect = hoveredTable.getBoundingClientRect()
    const step = row ? Math.max(28, hoveredTable.rows[hoveredTable.rows.length - 1]?.getBoundingClientRect().height || 32)
      : Math.max(64, rect.width / Math.max(1, hoveredTable.rows[0]?.cells.length || 1))
    drag = { id: event.pointerId, x: event.clientX, y: event.clientY + window.scrollY, step, count: 0, table: hoveredTable, moved: false }
    button.setPointerCapture(event.pointerId)
  }
  button.onpointermove = event => {
    if (!drag || event.pointerId !== drag.id) return
    const delta = button.dataset.action === 'row'
      ? event.clientY + window.scrollY - drag.y : event.clientX - drag.x
    if (Math.abs(delta) > 6) drag.moved = true
    const wanted = Math.min(100, Math.max(0, Math.floor((delta + drag.step / 2) / drag.step)))
    while (drag.count < wanted && addTablePart(button, drag.table)) drag.count++
  }
  button.onpointerup = event => {
    if (!drag || event.pointerId !== drag.id) return
    if (!drag.moved && drag.count === 0) addTablePart(button, drag.table)
    drag = null
    if (button.hasPointerCapture(event.pointerId)) button.releasePointerCapture(event.pointerId)
  }
  button.onpointercancel = () => { drag = null }
  button.onclick = event => {
    // Keyboard activation has no pointer event.
    if (event.detail === 0) addTablePart(button, hoveredTable)
  }
}
document.addEventListener('contextmenu', event => {
  const cell = event.target.closest?.('.tiptap td, .tiptap th')
  if (!cell || !editor) return
  event.preventDefault()
  editor.commands.setTextSelection(editor.view.posAtDOM(cell, 0) + 1)
  const popup = document.querySelector('#table-context')
  Object.assign(popup.style, { left: Math.min(event.clientX, innerWidth - 170) + 'px', top: Math.min(event.clientY, innerHeight - 105) + 'px' })
  popup.hidden = false
})
const popup = document.querySelector('#table-context')
popup.querySelectorAll('button').forEach(button => {
  button.onmousedown = event => {
    event.preventDefault()
    window.yabNote.run(button.dataset.action)
    popup.hidden = true
  }
})
document.addEventListener('mousedown', event => { if (!popup.contains(event.target)) popup.hidden = true })
document.addEventListener('keydown', event => { if (event.key === 'Escape') popup.hidden = true })
