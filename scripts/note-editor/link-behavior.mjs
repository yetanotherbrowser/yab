export function linkModeForClick(event, modifier) {
  if (modifier === 'shift' && event?.shiftKey === true && event?.altKey !== true) return 'peek'
  if (modifier === 'option' && event?.altKey === true && event?.shiftKey !== true) return 'peek'
  return 'tab'
}
