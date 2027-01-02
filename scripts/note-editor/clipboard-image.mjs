export function replaceFirstRemoteNoteImage(nodes, source) {
  if (!Array.isArray(nodes)) return false
  for (const node of nodes) {
    if (node.type === 'noteImage' && typeof node.attrs?.src === 'string' && !node.attrs.src.startsWith('data:')) {
      node.attrs.src = source
      return true
    }
    if (replaceFirstRemoteNoteImage(node.content, source)) return true
  }
  return false
}
