// Stand-ins for the SF Symbols the Mac editor uses; 16-unit grid, drawn in currentColor.
const ICON_PATHS = {
  chevronLeft: '<path d="M10 3.5 5.5 8l4.5 4.5" fill="none"/>',
  chevronRight: '<path d="M6 3.5 10.5 8 6 12.5" fill="none"/>',
  chevronDown: '<path d="M3.5 6 8 10.5 12.5 6" fill="none"/>',
  ellipsis: '<circle cx="3.5" cy="8" r="1.2" class="f"/><circle cx="8" cy="8" r="1.2" class="f"/><circle cx="12.5" cy="8" r="1.2" class="f"/>',
  plus: '<path d="M8 3v10M3 8h10" fill="none"/>',
  play: '<path d="M4.5 2.8v10.4L13 8z" class="f"/>',
  pause: '<rect x="4" y="3" width="2.8" height="10" rx=".6" class="f"/><rect x="9.2" y="3" width="2.8" height="10" rx=".6" class="f"/>',
  camera: '<rect x="1.8" y="4.5" width="12.4" height="8.7" rx="1.8" fill="none"/><path d="M5.6 4.5 6.6 2.9h2.8l1 1.6" fill="none"/><circle cx="8" cy="8.8" r="2.3" fill="none"/>',
  viewfinder: '<path d="M2.5 5.5v-3h3M10.5 2.5h3v3M13.5 10.5v3h-3M5.5 13.5h-3v-3" fill="none"/>',
  speedometer: '<path d="M2.6 11.5a5.6 5.6 0 1 1 10.8 0" fill="none"/><path d="M8 9.6 10.6 6" fill="none"/><circle cx="8" cy="9.8" r="1" class="f"/>',
  magnifier: '<circle cx="7" cy="7" r="4.3" fill="none"/><path d="m10.2 10.2 3.4 3.4" fill="none"/>',
  zoomOut: '<circle cx="7" cy="7" r="4.3" fill="none"/><path d="m10.2 10.2 3.4 3.4M5 7h4" fill="none"/>',
  zoomIn: '<circle cx="7" cy="7" r="4.3" fill="none"/><path d="m10.2 10.2 3.4 3.4M5 7h4M7 5v4" fill="none"/>',
  filmStack: '<rect x="2" y="5.5" width="12" height="8" rx="1.5" class="f"/><path d="M3.5 3.8h9M5 2h6" fill="none"/>',
  undo: '<path d="M5.5 3.5 2.5 6.5l3 3" fill="none"/><path d="M2.8 6.5h6.7a3.3 3.3 0 0 1 0 6.6H7" fill="none"/>',
  redo: '<path d="m10.5 3.5 3 3-3 3" fill="none"/><path d="M13.2 6.5H6.5a3.3 3.3 0 0 0 0 6.6H9" fill="none"/>',
  pointer: '<path d="M4 2.2 12.6 9.3l-3.9.4 2.1 4.2-1.6.8-2.1-4.2L4 13.2z" class="f"/>',
  scissors: '<circle cx="4.3" cy="11.6" r="2" fill="none"/><circle cx="11.7" cy="11.6" r="2" fill="none"/><path d="M5.8 10.2 12.5 2.5M10.2 10.2 3.5 2.5" fill="none"/>',
  arrowsLeftRight: '<path d="M2.5 8h11M5 5.5 2.5 8 5 10.5M11 5.5 13.5 8 11 10.5" fill="none"/>',
  split: '<rect x="2" y="3" width="12" height="10" rx="1.6" fill="none"/><path d="M8 3v10" fill="none"/>',
  flag: '<path d="M3.5 2.5h9v7.2L8 13.2 3.5 9.7z" class="f"/>',
  wand: '<path d="m2.5 13.5 7.3-7.3" fill="none"/><path d="M11.5 1.8v2.4M10.3 3h2.4M13.8 6.3v1.8M12.9 7.2h1.8M8.3 1.5v1.4M7.6 2.2H9" fill="none"/>',
  record: '<circle cx="8" cy="8" r="5.6" fill="none"/><circle cx="8" cy="8" r="2.6" class="f"/>',
  diamond: '<path d="M8 3.2 12.8 8 8 12.8 3.2 8z" fill="none"/>',
  link: '<path d="M7 9a2.6 2.6 0 0 0 3.7 0l2-2a2.6 2.6 0 0 0-3.7-3.7l-.8.8M9 7a2.6 2.6 0 0 0-3.7 0l-2 2a2.6 2.6 0 0 0 3.7 3.7l.8-.8" fill="none"/>',
  eye: '<path d="M1.5 8s2.4-4.5 6.5-4.5S14.5 8 14.5 8s-2.4 4.5-6.5 4.5S1.5 8 1.5 8z" fill="none"/><circle cx="8" cy="8" r="2" class="f"/>',
  eyeSlash: '<path d="M1.5 8s2.4-4.5 6.5-4.5S14.5 8 14.5 8s-2.4 4.5-6.5 4.5S1.5 8 1.5 8z" fill="none"/><path d="m2.5 2.5 11 11" fill="none"/>',
  speaker: '<path d="M2.5 6h2.3L8 3.3v9.4L4.8 10H2.5z" class="f"/><path d="M10.4 5.7a3.2 3.2 0 0 1 0 4.6M12.3 3.9a5.8 5.8 0 0 1 0 8.2" fill="none"/>',
  speakerSlash: '<path d="M2.5 6h2.3L8 3.3v9.4L4.8 10H2.5z" class="f"/><path d="m10.5 6 3.5 4M14 6l-3.5 4" fill="none"/>',
  grip: '<path d="M3 5h10M3 8h10M3 11h10" fill="none"/>',
  clapper: '<rect x="2" y="6" width="12" height="7.5" rx="1.2" fill="none"/><path d="m2.4 6-.6-2.6 11.5-2.2.5 2.6zM5.5 2.7l1.2 2.6M9 2l1.2 2.6" fill="none"/>',
  share: '<path d="M8 1.8v8.4M5.2 4.4 8 1.6l2.8 2.8" fill="none"/><path d="M5.5 6.5H4a1.2 1.2 0 0 0-1.2 1.2v5.1A1.2 1.2 0 0 0 4 14h8a1.2 1.2 0 0 0 1.2-1.2V7.7A1.2 1.2 0 0 0 12 6.5h-1.5" fill="none"/>',
  sidebarLeft: '<rect x="1.8" y="2.8" width="12.4" height="10.4" rx="1.8" fill="none"/><path d="M6 2.8v10.4" fill="none"/>',
  sidebarRight: '<rect x="1.8" y="2.8" width="12.4" height="10.4" rx="1.8" fill="none"/><path d="M10 2.8v10.4" fill="none"/>',
  bubble: '<path d="M3.5 2.8h9a1.7 1.7 0 0 1 1.7 1.7v5.2a1.7 1.7 0 0 1-1.7 1.7H7.2L4 14v-2.6h-.5a1.7 1.7 0 0 1-1.7-1.7V4.5a1.7 1.7 0 0 1 1.7-1.7z" fill="none"/>',
  star: '<path d="m8 2.2 1.75 3.6 3.95.55-2.86 2.77.68 3.93L8 11.2l-3.52 1.85.68-3.93L2.3 6.35l3.95-.55z" fill="none"/>',
  starFill: '<path d="m8 2.2 1.75 3.6 3.95.55-2.86 2.77.68 3.93L8 11.2l-3.52 1.85.68-3.93L2.3 6.35l3.95-.55z" class="f"/>',
  xmarkCircle: '<circle cx="8" cy="8" r="6" class="f"/><path d="m5.9 5.9 4.2 4.2M10.1 5.9l-4.2 4.2" fill="none" stroke="var(--background-surface)"/>',
  folder: '<path d="M1.8 4.2a1.2 1.2 0 0 1 1.2-1.2h3.2l1.5 1.6H13a1.2 1.2 0 0 1 1.2 1.2v6.6a1.2 1.2 0 0 1-1.2 1.2H3a1.2 1.2 0 0 1-1.2-1.2z" fill="none"/>',
  clockArrow: '<path d="M2.6 8a5.4 5.4 0 1 0 1.6-3.8" fill="none"/><path d="M2.2 2.6v2.3h2.3M8 5v3.2l2 1.3" fill="none"/>',
  gear: '<circle cx="8" cy="8" r="2.1" fill="none"/><path d="M8 1.8v1.6M8 12.6v1.6M1.8 8h1.6M12.6 8h1.6M3.6 3.6l1.1 1.1M11.3 11.3l1.1 1.1M3.6 12.4l1.1-1.1M11.3 4.7l1.1-1.1" fill="none"/>',
  key: '<circle cx="5" cy="8" r="2.6" fill="none"/><path d="M7.6 8h6M11.6 8v2.2M13.6 8v1.6" fill="none"/>',
  arrowUp: '<path d="M8 13V3.5M4 7.3 8 3.3l4 4" fill="none"/>',
  stop: '<rect x="4" y="4" width="8" height="8" rx="1.4" class="f"/>',
  brain: '<path d="M8 3.2v9.6M8 3.6a2.4 2.4 0 0 0-4.3 1 2.3 2.3 0 0 0-.9 3.6 2.3 2.3 0 0 0 1.6 3.6A2.3 2.3 0 0 0 8 12.4M8 3.6a2.4 2.4 0 0 1 4.3 1 2.3 2.3 0 0 1 .9 3.6 2.3 2.3 0 0 1-1.6 3.6A2.3 2.3 0 0 1 8 12.4" fill="none"/>',
  checkCircle: '<circle cx="8" cy="8" r="6" class="f"/><path d="m5.3 8.2 1.8 1.8 3.6-3.8" stroke="var(--background-base)" fill="none"/>',
  xCircle: '<circle cx="8" cy="8" r="6" class="f"/><path d="m5.8 5.8 4.4 4.4M10.2 5.8l-4.4 4.4" stroke="var(--background-base)" fill="none"/>',
  copy: '<rect x="5.2" y="5.2" width="8" height="8.6" rx="1.4" fill="none"/><path d="M3 10.6V3.6A1.4 1.4 0 0 1 4.4 2.2h5.8" fill="none"/>',
  check: '<path d="m3.5 8.4 2.9 2.9 6.1-6.4" fill="none"/>',
  trash: '<path d="M2.8 4.4h10.4M6.2 4.4V2.8h3.6v1.6M4.2 4.4l.6 9h6.4l.6-9" fill="none"/>',
  xmark: '<path d="m4.2 4.2 7.6 7.6M11.8 4.2l-7.6 7.6" fill="none"/>',
  arrowDown: '<path d="M8 3v9.5M4 8.7l4 4 4-4" fill="none"/>',
  diamondFill: '<path d="M8 3.2 12.8 8 8 12.8 3.2 8z" class="f"/>',
  textAlignLeft: '<path d="M2.5 4h11M2.5 7h7M2.5 10h11M2.5 13h7" fill="none"/>',
  textAlignCenter: '<path d="M2.5 4h11M4.5 7h7M2.5 10h11M4.5 13h7" fill="none"/>',
  textAlignRight: '<path d="M2.5 4h11M6.5 7h7M2.5 10h11M6.5 13h7" fill="none"/>',
  sparkles: '<path d="M6.5 2.2 7.6 5.4l3.2 1.1-3.2 1.1-1.1 3.2-1.1-3.2-3.2-1.1 3.2-1.1zM11.8 9.4l.6 1.7 1.7.6-1.7.6-.6 1.7-.6-1.7-1.7-.6 1.7-.6z" class="f"/>',
  squareGrid: '<rect x="2.5" y="2.5" width="4.5" height="4.5" rx="1" fill="none"/><rect x="9" y="2.5" width="4.5" height="4.5" rx="1" fill="none"/><rect x="2.5" y="9" width="4.5" height="4.5" rx="1" fill="none"/><rect x="9" y="9" width="4.5" height="4.5" rx="1" fill="none"/>',
  sortArrows: '<path d="M5 13V3M2.5 5.5 5 3l2.5 2.5M11 3v10M8.5 10.5 11 13l2.5-2.5" fill="none"/>',
  filter: '<path d="M2.5 4.5h11M4.5 8h7M6.5 11.5h3" fill="none"/>',
  photo: '<rect x="2" y="3" width="12" height="10" rx="1.5" fill="none"/><circle cx="5.8" cy="6.3" r="1.1" class="f"/><path d="m2.5 11.5 3.5-3 2.5 2 2-1.5 3 2.5" fill="none"/>',
  doc: '<path d="M4 1.8h5l3 3v9.4H4z" fill="none"/><path d="M9 1.8v3h3" fill="none"/>',
  playheadJump: '<path d="M2 10.5h12M8 4.5v9" fill="none"/><path d="M5.8 2h4.4L8 4.6z" class="f"/>',
};

function iconSVG(name, size = 13) {
  const body = ICON_PATHS[name];
  if (!body) return '';
  return `<svg width="${size}" height="${size}" viewBox="0 0 16 16" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">${body.replaceAll('class="f"', 'fill="currentColor" stroke="none"')}</svg>`;
}

function renderIcons(root = document) {
  for (const el of root.querySelectorAll('[data-icon]')) {
    const size = el.classList.contains('zoom-icon') ? 11 : el.closest('.badge') ? 10 : el.classList.contains('small') ? 11 : 13;
    el.innerHTML = iconSVG(el.dataset.icon, size) + (el.dataset.keepText ? el.textContent : '');
  }
}

// Path2D versions for canvas drawing (track header icons).
const ICON_PATH2D = {};
for (const [name, markup] of Object.entries(ICON_PATHS)) {
  const parts = [...markup.matchAll(/<(path|circle|rect)([^>]*)\/>/g)].map(([, tag, attrs]) => {
    const get = (key) => Number((attrs.match(new RegExp(`${key}="([^"]+)"`)) ?? [])[1] ?? 0);
    const fill = attrs.includes('class="f"');
    const path = new Path2D();
    if (tag === 'path') path.addPath(new Path2D(attrs.match(/d="([^"]+)"/)[1]));
    else if (tag === 'circle') path.arc(get('cx'), get('cy'), get('r'), 0, Math.PI * 2);
    else path.roundRect(get('x'), get('y'), get('width'), get('height'), get('rx'));
    return { path, fill };
  });
  ICON_PATH2D[name] = parts;
}

function drawIcon(ctx, name, x, y, size, color) {
  const parts = ICON_PATH2D[name];
  if (!parts) return;
  ctx.save();
  ctx.translate(x, y);
  ctx.scale(size / 16, size / 16);
  ctx.strokeStyle = color; ctx.fillStyle = color;
  ctx.lineWidth = 1.5; ctx.lineCap = 'round'; ctx.lineJoin = 'round';
  for (const { path, fill } of parts) fill ? ctx.fill(path) : ctx.stroke(path);
  ctx.restore();
}
