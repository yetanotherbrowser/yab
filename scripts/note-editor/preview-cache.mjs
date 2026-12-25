export class PreviewCache {
  entries = new Map()

  subscribe(url, listener) {
    let entry = this.entries.get(url)
    const request = !entry
    if (!entry) {
      entry = { listeners: new Set(), data: null }
      this.entries.set(url, entry)
    }
    entry.listeners.add(listener)
    if (entry.data) {
      const data = entry.data
      queueMicrotask(() => { if (entry.listeners.has(listener)) listener(data) })
    }
    return {
      request,
      unsubscribe: () => {
        entry.listeners.delete(listener)
        if (!entry.listeners.size && this.entries.get(url) === entry) this.entries.delete(url)
      },
    }
  }

  receive(url, data) {
    const entry = this.entries.get(url)
    if (!entry) return
    entry.data = data
    for (const listener of [...entry.listeners]) listener(data)
  }
}
