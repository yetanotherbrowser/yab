import { Editor, Extension, InputRule, Node } from '@tiptap/core'
import StarterKit from '@tiptap/starter-kit'
import TaskList from '@tiptap/extension-task-list'
import TaskItem from '@tiptap/extension-task-item'
import { Table, TableRow, TableCell, TableHeader } from '@tiptap/extension-table'
import { Markdown } from '@tiptap/markdown'
import { Fragment, Slice } from '@tiptap/pm/model'
import { __parseFromClipboard } from '@tiptap/pm/view'
import { replaceFirstRemoteNoteImage } from './clipboard-image.mjs'
import { linkModeForClick } from './link-behavior.mjs'
import { PreviewCache } from './preview-cache.mjs'
import { restoreMarkdown } from './initial-content.mjs'

const send = value => window.webkit.messageHandlers.note.postMessage(value)
const MAX_NOTE_SYNC_BYTES = 64 * 1024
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
const previews = new PreviewCache()
const linkHover = document.querySelector('#link-hover')
const hoverFavicon = linkHover.querySelector('.link-hover-favicon')
const hoverFallback = linkHover.querySelector('.link-hover-fallback')
const hoverURL = linkHover.querySelector('.link-hover-url')
const linkEditor = document.querySelector('#link-editor')
const linkURLInput = linkEditor.querySelector('[data-link-field="url"]')
const linkTitleInput = linkEditor.querySelector('[data-link-field="title"]')
let hoveredLink = null
let editingLink = null
let hoverTimer = null
let hoverSubscription = null
function openNoteLink(url, event) {
  const mode = linkModeForClick(event, peekModifier)
  send({ type: 'openLink', url, ...(mode === 'peek' ? { mode } : {}) })
}
function placeLinkPopup(popup, anchor) {
  popup.hidden = false
  const rect = anchor.getBoundingClientRect()
  const box = popup.getBoundingClientRect()
  const left = Math.max(8, Math.min(rect.left, innerWidth - box.width - 8))
  let top = rect.bottom + 8
  if (top + box.height > innerHeight - 8) top = rect.top - box.height - 8
  Object.assign(popup.style, { left: `${left}px`, top: `${Math.max(8, top)}px` })
}
function hideLinkHover() {
  clearTimeout(hoverTimer)
  hoverTimer = null
  hoverSubscription?.unsubscribe()
  hoverSubscription = null
  hoveredLink = null
  linkHover.hidden = true
}
function scheduleHideLinkHover() {
  clearTimeout(hoverTimer)
  hoverTimer = setTimeout(hideLinkHover, 140)
}
function showLinkHover(anchor) {
  const url = webURL(anchor.getAttribute('href') || '')
  if (!url || anchor.closest('.link-preview')) return
  clearTimeout(hoverTimer)
  if (hoveredLink?.anchor === anchor && !linkHover.hidden) return
  hideLinkHover()
  hoveredLink = { anchor, url, title: anchor.textContent.trim() }
  hoverURL.textContent = url
  hoverFavicon.hidden = true
  hoverFallback.hidden = false
  hoverFavicon.removeAttribute('src')
  placeLinkPopup(linkHover, anchor)
  hoverSubscription = previews.subscribe(url, data => {
    if (hoveredLink?.url !== url || !data?.favicon) return
    hoverFavicon.src = data.favicon
    hoverFavicon.hidden = false
    hoverFallback.hidden = true
  })
  if (hoverSubscription.request) send({ type: 'preview', url })
}
function updateTextLink(anchor, url, title) {
  if (!editor || !anchor.isConnected) return
  const pos = editor.view.posAtDOM(anchor, 0)
  editor.commands.setTextSelection(pos)
  editor.commands.extendMarkRange('link')
  const { from, to } = editor.state.selection
  const oldText = editor.state.doc.textBetween(from, to, '\n')
  const label = title || url || oldText
  const link = editor.schema.marks.link
  const transaction = editor.state.tr
  if (label !== oldText) {
    transaction.removeMark(from, to, link)
    transaction.insertText(label, from, to)
    if (url) transaction.addMark(from, from + label.length, link.create({ href: url }))
  } else if (url) transaction.addMark(from, to, link.create({ href: url }))
  else transaction.removeMark(from, to, link)
  editor.view.dispatch(transaction)
}
function beginLinkEdit(binding) {
  editingLink = binding
  hideLinkHover()
  linkURLInput.value = binding.url
  linkTitleInput.value = binding.title
  linkURLInput.setCustomValidity('')
  placeLinkPopup(linkEditor, binding.anchor)
  linkURLInput.focus()
  linkURLInput.select()
}
function finishLinkEdit() {
  if (!editingLink) return true
  const url = webURL(linkURLInput.value)
  if (!url) {
    linkURLInput.setCustomValidity('Enter a valid web address')
    linkURLInput.reportValidity()
    return false
  }
  editingLink.update(url, linkTitleInput.value.trim() || url)
  linkEditor.hidden = true
  editingLink = null
  return true
}
function closeLinkEdit() {
  linkEditor.hidden = true
  editingLink = null
}
linkHover.addEventListener('pointerenter', () => clearTimeout(hoverTimer))
linkHover.addEventListener('pointerleave', scheduleHideLinkHover)
linkHover.querySelector('[data-link-action="copy"]').onclick = () => {
  if (!hoveredLink) return
  send({ type: 'copyLink', url: hoveredLink.url })
  hideLinkHover()
}
linkHover.querySelector('[data-link-action="edit"]').onclick = () => {
  if (!hoveredLink) return
  const { anchor, url, title } = hoveredLink
  const sourceUpdate = anchor.__yabNoteUpdateLink
  beginLinkEdit({
    anchor, url, title,
    update: sourceUpdate ? sourceUpdate : (nextURL, nextTitle) => updateTextLink(anchor, nextURL, nextTitle),
  })
}
linkEditor.onsubmit = event => { event.preventDefault(); finishLinkEdit() }
linkURLInput.oninput = () => linkURLInput.setCustomValidity('')
linkEditor.querySelector('[data-link-action="remove"]').onclick = () => {
  if (!editingLink) return
  editingLink.update(null, linkTitleInput.value.trim() || editingLink.title)
  closeLinkEdit()
}
document.addEventListener('pointerover', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  if (anchor) showLinkHover(anchor)
})
document.addEventListener('pointerout', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  if (!anchor || anchor.closest('.link-preview')) return
  const next = event.relatedTarget
  if (next && (anchor.contains(next) || linkHover.contains(next))) return
  scheduleHideLinkHover()
})
document.addEventListener('mousedown', event => {
  if (!linkEditor.hidden && !linkEditor.contains(event.target)) finishLinkEdit()
  if (!linkHover.hidden && !linkHover.contains(event.target) && !hoveredLink?.anchor.contains(event.target)) hideLinkHover()
})
document.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return
  if (!linkEditor.hidden) closeLinkEdit()
  hideLinkHover()
})
document.addEventListener('click', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  if (!anchor || anchor.closest('.link-preview')) return
  const url = webURL(anchor.getAttribute('href') || '')
  if (!url) return
  event.preventDefault()
  event.stopPropagation()
  hideLinkHover()
  openNoteLink(url, event)
}, true)
document.addEventListener('auxclick', event => {
  const anchor = event.target.closest?.('.tiptap a[href]')
  if (!anchor || event.button !== 1 || anchor.closest('.link-preview')) return
  const url = webURL(anchor.getAttribute('href') || '')
  if (!url) return
  event.preventDefault()
  event.stopPropagation()
  hideLinkHover()
  openNoteLink(url, event)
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
function webURL(text) {
  try {
    if (/\s/.test(text.trim())) return null
    const url = new URL(text.trim())
    return ['http:', 'https:'].includes(url.protocol) && url.hostname.includes('.') ? url.href : null
  } catch { return null }
}
function pastedImage(data) {
  for (const item of Array.from(data?.items || [])) {
    if (!item.type?.startsWith('image/')) continue
    const file = item.getAsFile()
    if (file) return file
  }
  return Array.from(data?.files || []).find(file => file.type?.startsWith('image/')) || null
}
function insertPastedImage(source, bookmark, clipboardSlice = null) {
  if (!editor || !source) return false
  let selection
  try { selection = bookmark.resolve(editor.state.doc) } catch { selection = editor.state.selection }
  const tr = editor.state.tr.setSelection(selection)
  if (clipboardSlice) {
    const content = clipboardSlice.content.toJSON()
    if (!replaceFirstRemoteNoteImage(content, source)) return false
    tr.replaceSelection(new Slice(Fragment.fromJSON(editor.schema, content), clipboardSlice.openStart, clipboardSlice.openEnd))
  } else {
    const image = editor.schema.nodes.noteImage.create({ src: source, alt: 'Pasted image', width: 72, align: 'left' })
    tr.replaceSelectionWith(image)
  }
  if (!fitsSyncedNote(tr.doc)) {
    send({ type: 'imageTooLarge' })
    return false
  }
  editor.view.dispatch(tr.scrollIntoView())
  editor.view.focus()
  return true
}
function fitsSyncedNote(doc) {
  const bytes = new TextEncoder().encode(JSON.stringify(doc.toJSON())).length
  return 'yab-doc-v1:'.length + Math.ceil(bytes / 3) * 4 <= MAX_NOTE_SYNC_BYTES
}
function readPastedImage(file, bookmark, clipboardSlice = null) {
  if (file.size > MAX_NOTE_SYNC_BYTES) {
    send({ type: 'imageTooLarge' })
    return
  }
  const reader = new FileReader()
  reader.onload = () => {
    if (typeof reader.result === 'string' && reader.result.startsWith('data:image/')) {
      insertPastedImage(reader.result, bookmark, clipboardSlice)
    }
  }
  reader.readAsDataURL(file)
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
      const edit = document.createElement('button')
      edit.textContent = 'Edit'
      edit.onclick = () => {
        const attrs = current.attrs
        const title = card.querySelector('.preview-title') || edit
        beginLinkEdit({
          anchor: title,
          url: attrs.url,
          title: attrs.title || attrs.url,
          update(nextURL, nextTitle) {
            const pos = getPos()
            if (typeof pos !== 'number') return
            if (!nextURL) {
              editor.chain().focus().deleteRange({ from: pos, to: pos + current.nodeSize }).run()
              return
            }
            const changedURL = nextURL !== current.attrs.url
            const updated = changedURL
              ? { ...current.attrs, url: nextURL, title: nextTitle, description: '', site: '', image: '', video: '' }
              : { ...current.attrs, title: nextTitle }
            editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, updated))
            if (changedURL) send({ type: 'preview', url: nextURL })
            else draw()
          },
        })
      }
      actions.append(back, edit, remove)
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
        const activate = event => {
          event.preventDefault()
          event.stopPropagation()
          openNoteLink(attrs.url, event)
        }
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
const NoteImage = Node.create({
  name: 'noteImage',
  inline: true,
  group: 'inline',
  atom: true,
  draggable: false,
  addAttributes() {
    return {
      src: { default: '' },
      alt: { default: 'Screenshot' },
      title: { default: '' },
      sourceURL: { default: '' },
      sourceLabel: { default: '' },
      width: { default: null },
      align: { default: 'left' },
    }
  },
  parseHTML() {
    const readImage = element => {
      const image = element.matches('img') ? element : element.querySelector('img')
      const width = Number(element.getAttribute('data-note-width'))
      return {
        src: image?.getAttribute('src') || '',
        alt: image?.getAttribute('alt') || 'Screenshot',
        title: image?.getAttribute('title') || '',
        sourceURL: element.getAttribute('data-source-url') || '',
        sourceLabel: element.getAttribute('data-source-label') || '',
        width: Number.isFinite(width) && width > 0 ? width : null,
        align: element.getAttribute('data-note-align') === 'right' ? 'right' : 'left',
      }
    }
    return [
      { tag: 'span[data-yab-note-image-wrapper]', getAttrs: readImage },
      { tag: 'img[data-yab-note-image]', getAttrs: readImage },
      { tag: 'img[src]', getAttrs: readImage },
    ]
  },
  renderHTML({ node }) {
    const width = Number(node.attrs.width)
    const attrs = {
      class: `note-image${node.attrs.align === 'right' ? ' align-right' : ''}`,
      'data-yab-note-image-wrapper': '',
      'data-note-align': node.attrs.align === 'right' ? 'right' : 'left',
      'data-note-width': Number.isFinite(width) && width > 0 ? String(width) : '',
    }
    if (Number.isFinite(width) && width > 0) attrs.style = `width: ${Math.max(15, Math.min(100, width))}%`
    if (node.attrs.sourceURL) attrs['data-source-url'] = node.attrs.sourceURL
    if (node.attrs.sourceLabel) attrs['data-source-label'] = node.attrs.sourceLabel
    const imageAttrs = {
      'data-yab-note-image': '',
      src: node.attrs.src,
      alt: node.attrs.alt || 'Screenshot',
      draggable: 'false',
    }
    if (node.attrs.title) imageAttrs.title = node.attrs.title
    const children = [['span', { class: 'note-image-frame' }, ['img', imageAttrs]]]
    if (node.attrs.sourceURL || node.attrs.sourceLabel) {
      const label = node.attrs.sourceLabel || node.attrs.sourceURL
      const source = node.attrs.sourceURL ? ['a', { href: node.attrs.sourceURL }, label] : label
      children.push(['span', { class: 'note-image-source' }, 'Source: ', source])
    }
    return ['span', attrs, ...children]
  },
  addNodeView() {
    return ({ node, editor, getPos }) => {
      let current = node
      let stopResize = null
      const dom = document.createElement('span')
      dom.className = 'note-image'
      dom.dataset.yabNoteImageWrapper = ''
      dom.contentEditable = 'false'
      const frame = document.createElement('span')
      frame.className = 'note-image-frame'

      const image = document.createElement('img')
      image.dataset.yabNoteImage = ''
      image.draggable = false
      image.alt = 'Screenshot'

      const caption = document.createElement('span')
      caption.className = 'note-image-source'
      caption.hidden = true

      const handles = document.createElement('span')
      handles.className = 'note-image-handles'
      const edgeHandles = document.createElement('span')
      edgeHandles.className = 'note-image-edges'
      const beginResize = direction => event => {
        event.preventDefault()
        event.stopPropagation()
        const rect = image.getBoundingClientRect()
        const parentWidth = dom.parentElement?.getBoundingClientRect().width || editor.view.dom.clientWidth || rect.width
        if (!parentWidth || !rect.width || !rect.height) return
        const aspect = rect.width / rect.height
        const initialWidth = rect.width
        const startX = event.clientX
        const startY = event.clientY
        const horizontalSign = direction.includes('w') ? -1 : 1
        const verticalSign = direction.includes('n') ? -1 : 1
        const hasHorizontal = direction.includes('e') || direction.includes('w')
        const hasVertical = direction.includes('n') || direction.includes('s')
        let finalWidth = initialWidth
        let hasMoved = false
        const updateWidth = move => {
          const dx = move.clientX - startX
          const dy = move.clientY - startY
          if (Math.abs(dx) + Math.abs(dy) < 2) return
          let delta = 0
          if (hasHorizontal && hasVertical) delta = (horizontalSign * dx + verticalSign * dy * aspect) / 2
          else if (hasHorizontal) delta = horizontalSign * dx
          else delta = verticalSign * dy * aspect
          const minWidth = Math.min(120, parentWidth)
          finalWidth = Math.max(minWidth, Math.min(parentWidth, initialWidth + delta))
          hasMoved = true
          dom.style.width = `${Math.round(finalWidth / parentWidth * 1000) / 10}%`
          dom.classList.remove('align-right')
        }
        const finish = () => {
          window.removeEventListener('pointermove', updateWidth)
          window.removeEventListener('pointerup', finish)
          window.removeEventListener('pointercancel', finish)
          stopResize = null
          const pos = getPos()
          if (hasMoved && typeof pos === 'number') {
            editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, {
              ...current.attrs,
              width: Math.round(finalWidth / parentWidth * 1000) / 10,
              align: 'left',
            }))
          }
        }
        stopResize = finish
        window.addEventListener('pointermove', updateWidth)
        window.addEventListener('pointerup', finish, { once: true })
        window.addEventListener('pointercancel', finish, { once: true })
      }
      for (const direction of ['n', 'e', 's', 'w']) {
        const edge = document.createElement('button')
        edge.type = 'button'
        edge.className = `note-image-edge-resize note-image-edge-resize-${direction}`
        edge.setAttribute('aria-label', `Resize image from ${direction} edge`)
        edge.title = 'Resize image'
        edge.addEventListener('pointerdown', beginResize(direction))
        edgeHandles.append(edge)
      }
      for (const direction of ['nw', 'n', 'ne', 'e', 'se', 's', 'sw', 'w']) {
        const button = document.createElement('button')
        button.type = 'button'
        button.className = `note-image-resize note-image-resize-${direction}`
        button.setAttribute('aria-label', `Resize image from ${direction}`)
        button.title = 'Resize image'
        button.addEventListener('pointerdown', beginResize(direction))
        handles.append(button)
      }
      frame.append(image, edgeHandles, handles)
      dom.append(frame, caption)

      const sync = value => {
        current = value
        image.src = value.attrs.src || ''
        image.alt = value.attrs.alt || 'Screenshot'
        image.title = value.attrs.title || ''
        const width = Number(value.attrs.width)
        dom.style.width = Number.isFinite(width) && width > 0 ? `${Math.max(15, Math.min(100, width))}%` : '100%'
        dom.dataset.noteWidth = Number.isFinite(width) && width > 0 ? String(width) : ''
        dom.dataset.noteAlign = 'left'
        dom.dataset.sourceUrl = value.attrs.sourceURL || ''
        dom.dataset.sourceLabel = value.attrs.sourceLabel || ''
        dom.classList.remove('align-right')
        caption.replaceChildren()
        caption.hidden = !value.attrs.sourceURL && !value.attrs.sourceLabel
        if (value.attrs.sourceURL) {
          const link = document.createElement('a')
          link.href = value.attrs.sourceURL
          link.textContent = value.attrs.sourceLabel || value.attrs.sourceURL
          link.__yabNoteUpdateLink = (url, label) => {
            const pos = getPos()
            if (typeof pos !== 'number') return
            editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, {
              ...current.attrs,
              sourceURL: url || '',
              sourceLabel: label || '',
            }))
          }
          caption.append(document.createTextNode('Source: '), link)
        } else if (value.attrs.sourceLabel) {
          caption.append(document.createTextNode('Source: '), document.createTextNode(value.attrs.sourceLabel))
        }
      }
      sync(node)

      return {
        dom,
        stopEvent(event) {
          return !!event.target.closest?.('.note-image-resize, .note-image-source')
        },
        ignoreMutation: () => true,
        update(next) {
          if (next.type !== current.type) return false
          sync(next)
          return true
        },
        selectNode() { dom.classList.add('is-selected') },
        deselectNode() { dom.classList.remove('is-selected') },
        destroy() {
          stopResize?.()
        },
      }
    }
  },
  markdownTokenName: 'image',
  parseMarkdown(token, helpers) {
    if (!token.href) return null
    return helpers.createNode('noteImage', {
      src: token.href,
      alt: token.text || 'Screenshot',
      title: token.title || '',
      width: null,
      align: 'left',
    })
  },
  renderMarkdown(node) {
    const alt = (node.attrs?.alt || 'Screenshot').replace(/([\\[\]])/g, '\\$1')
    const src = node.attrs?.src || ''
    const title = node.attrs?.title ? ` "${node.attrs.title.replace(/"/g, '\\"')}"` : ''
    const image = `![${alt}](${src}${title})`
    const url = node.attrs?.sourceURL
    if (!url) return image
    const label = (node.attrs?.sourceLabel || url).replace(/([\\[\\]])/g, '\\$1')
    return url ? `${image}\n\nSource: [${label}](${url})` : node.attrs?.sourceLabel ? `${image}\n\nSource: ${label}` : image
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
        StarterKit.configure({ heading: { levels: [1, 2, 3, 4, 5, 6] }, link: { openOnClick: false, markdownLinks: true } }),
        TaskList, TaskItem.configure({ nested: true }),
        Table.configure({ resizable: true, lastColumnResizable: true, allowTableNodeSelection: true }), TableRow, TableCell, TableHeader,
        Markdown, NoteImage, Shortcuts, LinkPreview,
      ],
      content: initial.doc ? JSON.parse(initial.doc) : initial.html || initial.text ||
        { type: 'doc', content: [{ type: 'heading', attrs: { level: 1 } }] },
      ...(initial.doc || initial.html || !initial.text ? {} : { contentType: 'markdown' }),
      onBeforeCreate: restoreMarkdown,
      editorProps: {
        attributes: { 'aria-label': 'Note content', spellcheck: 'true' },
        handlePaste(view, event) {
          const data = event.clipboardData
          const html = data?.getData('text/html') || ''
          const clipboardImage = pastedImage(data)
          const file = html ? null : clipboardImage
          if (file) {
            event.preventDefault()
            readPastedImage(file, view.state.selection.getBookmark())
            return true
          }
          const plain = data?.getData('text/plain') || ''
          if (html) {
            const slice = __parseFromClipboard(view, plain, html, false, view.state.selection.$from)
            let containsImage = false
            let containsRemoteImage = false
            slice.content.descendants(node => {
              if (node.type.name === 'noteImage') {
                containsImage = true
                if (typeof node.attrs.src === 'string' && !node.attrs.src.startsWith('data:')) containsRemoteImage = true
              }
            })
            if (clipboardImage && containsRemoteImage) {
              event.preventDefault()
              readPastedImage(clipboardImage, view.state.selection.getBookmark(), slice)
              return true
            }
            if (containsImage && !fitsSyncedNote(view.state.tr.replaceSelection(slice).doc)) {
              event.preventDefault()
              send({ type: 'imageTooLarge' })
              return true
            }
          }
          const url = plain && webURL(plain)
          if (url && view.state.selection.empty && !view.state.selection.$from.parent.textContent) {
            event.preventDefault()
            insertPreview(url)
            return true
          }
          if (!plain || html || !/^(?:#{1,6} |[-*+] |\d+\. |> )|\*\*|~~|\[[^\]]+\]\(https?:\/\/[^)\s]+\)/m.test(plain)) return false
          event.preventDefault()
          editor.commands.insertContent(plain, { contentType: 'markdown' })
          return true
        },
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
          const anchor = event.target.closest?.('a[href]')
          if (!anchor || anchor.closest('.link-preview')) return false
          const url = webURL(anchor.getAttribute('href') || '')
          if (!url) { event.preventDefault(); return true }
          event.preventDefault()
          hideLinkHover()
          openNoteLink(url, event)
          return true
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
  appendImage(source, alt, sourceURL, sourceLabel) {
    if (!editor || !source) return 'unavailable'
    const attrs = { src: source, alt: alt || 'Screenshot', width: 72, align: 'left' }
    if (sourceURL) attrs.sourceURL = sourceURL
    if (sourceLabel) attrs.sourceLabel = sourceLabel
    const image = editor.schema.nodes.noteImage.create(attrs)
    const blocks = [
      editor.schema.nodes.paragraph.create(null, image),
      editor.schema.nodes.paragraph.create(),
    ]
    const tr = editor.state.tr.insert(editor.state.doc.content.size, blocks)
    if (!fitsSyncedNote(tr.doc)) return 'tooLarge'
    editor.view.dispatch(tr.scrollIntoView())
    editor.view.focus()
    requestAnimationFrame(() => requestAnimationFrame(() => {
      window.scrollTo({ top: document.documentElement.scrollHeight, behavior: 'smooth' })
    }))
    return 'sent'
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
