// The mockup's icons (Designs/rebuild/lore, `IC`): 24-unit strokes, drawn by CSS (`svg` in styles/base.css).
const paths = {
  plus: '<path d="M12 5v14M5 12h14"/>',
  grip:
    '<rect x="8" y="5" width="3" height="3" rx="1" class="f"/><rect x="13" y="5" width="3" height="3" rx="1" class="f"/>' +
    '<rect x="8" y="10.5" width="3" height="3" rx="1" class="f"/><rect x="13" y="10.5" width="3" height="3" rx="1" class="f"/>' +
    '<rect x="8" y="16" width="3" height="3" rx="1" class="f"/><rect x="13" y="16" width="3" height="3" rx="1" class="f"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  chev: '<path d="M6 9l6 6 6-6"/>',
  chevR: '<path d="M9 6l6 6-6 6"/>',
  toggle: '<path d="M8 6l6 6-6 6"/>',
  copy: '<rect x="8" y="8" width="12" height="12" rx="3"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/>',
  image: '<rect x="4" y="5" width="16" height="14" rx="3"/><path d="M4 16l5-5 4 4 2-2 5 5"/><path d="M15 9h.01"/>',
  link: '<path d="M10 14a4 4 0 0 0 6 0l3-3a4 4 0 0 0-6-6l-1 1M14 10a4 4 0 0 0-6 0l-3 3a4 4 0 0 0 6 6l1-1"/>',
  note: '<path d="M7 3h7l5 5v11a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z"/><path d="M14 3v5h5"/>',
  open: '<path d="M14 4h6v6M20 4l-9 9M18 14v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4"/>',
  retry: '<path d="M20 12a8 8 0 1 1-2.3-5.7M20 4v5h-5"/>',
  trash: '<path d="M5 7h14M10 7V5h4v2M7 7l1 13h8l1-13"/>',
  search: '<circle cx="11" cy="11" r="6"/><path d="M20 20l-4.5-4.5"/>',
  web: '<rect x="3" y="3" width="18" height="18" rx="5"/><path d="M3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18"/>',
  text: '<path d="M6 6h12M12 6v13"/>',
  heading: '<path d="M6 5v14M18 5v14M6 12h12"/>',
  checklist:
    '<rect x="4" y="5" width="5" height="5" rx="1.2"/><rect x="4" y="14" width="5" height="5" rx="1.2"/><path d="M12 7.5h8M12 16.5h8"/>',
  bullets: '<path d="M10 7h10M10 12h10M10 17h10M5 7h.01M5 12h.01M5 17h.01"/>',
  numbers: '<path d="M10 7h10M10 12h10M10 17h10M4 6l1.5-1v4M4 15h2.5L4 18h2.5"/>',
  quote: '<path d="M7 10h4v6H5v-4a6 6 0 0 1 3-5M17 10h4v6h-6v-4a6 6 0 0 1 3-5"/>',
  callout: '<rect x="4" y="5" width="16" height="14" rx="3"/><path d="M8 10h.01M11 10h5M8 14h8"/>',
  code: '<path d="M9 8l-4 4 4 4M15 8l4 4-4 4"/>',
  divider: '<path d="M6 12h.01M12 12h.01M18 12h.01"/>',
  table: '<rect x="4" y="5" width="16" height="14" rx="3"/><path d="M4 10h16M10 10v9"/>',
  bold: '<path d="M7 5h6a3.5 3.5 0 0 1 0 7H7zM7 12h7a3.5 3.5 0 0 1 0 7H7z"/>',
  italic: '<path d="M10 5h8M6 19h8M14 5l-4 14"/>',
  strike: '<path d="M5 12h14M16 7a4 3 0 0 0-8 0c0 4 8 3 8 7a4 3 0 0 1-8 0"/>',
  color: '<path d="M7 19l5-14 5 14M9 14h6"/>',
}

export type Icon = keyof typeof paths

export const icon = (name: Icon) => `<svg viewBox="0 0 24 24" aria-hidden="true">${paths[name]}</svg>`

/** An element from HTML the page writes itself (never note text: that goes in as text). */
export function el<K extends keyof HTMLElementTagNameMap>(tag: K, className = '', html = ''): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag)
  if (className) e.className = className
  if (html) e.innerHTML = html
  return e
}

export const escapeHTML = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!)
