// The media panel's Media tab, as on the Mac: folders, timelines and media in Folders, Flat or Grouped views,
// name and spoken search, import, mattes and the media menus. Every change is one engine command and one undo step.

const VIEW_MODES = [['folder', 'Folders'], ['flat', 'Flat'], ['grouped', 'Grouped']];
const THUMBNAIL_PRESETS = [[80, 'Small'], [110, 'Medium'], [150, 'Large'], [200, 'Extra Large']];
const SORT_MODES = [['name', 'Name'], ['dateAdded', 'Date Added'], ['duration', 'Duration'], ['type', 'Type']];
const FILTER_TYPES = [['video', 'Video'], ['audio', 'Audio'], ['image', 'Image'], ['subtitle', 'Subtitle']];
const MATTE_ASPECTS = ['Project', '16:9', '9:16', '1:1', '4:3', '9:14', '2.4:1'];
const TYPE_ICONS = { video: 'film', audio: 'waveform', image: 'photo', subtitle: 'quote', lottie: 'sparkles' };
const IMPORT_EXTENSIONS = ['mov', 'mp4', 'm4v', 'mp3', 'wav', 'aac', 'm4a', 'aiff', 'aif', 'aifc', 'caf', 'flac',
  'png', 'jpg', 'jpeg', 'tiff', 'heic', 'webp', 'srt', 'vtt'];
const LIBRARY_PREFS_KEY = 'videro.mediaPanel';
const LIBRARY_TOAST_SECONDS = 4;
const SEARCH_DEBOUNCE_MS = 250;
const ORGANIZE_PROMPT = "Organize my media library. Review the assets, group related ones into clearly named folders, and give generically-named assets short descriptive names — inspect an asset when its name is unclear. Don't delete anything or change the timeline.";

const library = {
  folderId: null, viewMode: 'folder', thumbSize: 110, sort: 'dateAdded', filters: new Set(),
  query: '', searchOpen: false, hits: [], searchSeq: 0, searchTimer: null, transcriptDirectory: null,
  selection: new Set(), anchor: null, collapsed: new Set(), collapsedResults: new Set(), ordered: [], renaming: null,
  toastTimer: null,
};
Object.assign(library, JSON.parse(localStorage.getItem(LIBRARY_PREFS_KEY) ?? '{}'));

const saveLibraryPrefs = () => localStorage.setItem(LIBRARY_PREFS_KEY,
  JSON.stringify({ viewMode: library.viewMode, thumbSize: library.thumbSize, sort: library.sort }));

// Item keys: media by id, folders and timelines prefixed so ids never collide.
const folderKey = (id) => `f:${id}`, timelineKey = (id) => `t:${id}`;
const keyedId = (key, prefix) => (key.startsWith(prefix) ? key.slice(prefix.length) : null);

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

// MARK: Library queries

const folderById = (id) => project.folders.find((f) => f.id === id);
const childFolders = (parentId) => project.folders.filter((f) => (f.parentFolderId ?? null) === parentId);

function folderPath(id) {
  const path = [];
  for (let f = folderById(id); f && path.length <= project.folders.length; f = folderById(f.parentFolderId)) path.unshift(f);
  return path;
}

const trimmedQuery = () => library.query.trim();
const nameMatches = (name) => !trimmedQuery() || name.toLocaleLowerCase().includes(trimmedQuery().toLocaleLowerCase());

function sortAndFilter(media) {
  const filtered = media.filter((m) => (library.filters.size === 0 || library.filters.has(m.type)) && nameMatches(m.name));
  const byName = (a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base', numeric: true });
  switch (library.sort) {
    case 'name': return filtered.sort(byName);
    case 'duration': return filtered.sort((a, b) => b.durationSeconds - a.durationSeconds);
    case 'type': return filtered.sort((a, b) => (a.type < b.type ? -1 : a.type > b.type ? 1 : 0));
    default: return filtered;
  }
}

const mediaIn = (folderId) => sortAndFilter(project.media.filter((m) => (m.folderId ?? null) === folderId));
const timelinesIn = (folderId) => project.timelines.filter((t) => (t.folderId ?? null) === folderId && nameMatches(t.name));
const foldersIn = (folderId) => childFolders(folderId).filter((f) => nameMatches(f.name));

function mediaOnTimeline() {
  return new Set(timeline?.tracks.flatMap((t) => t.clips.map((c) => c.mediaRef)) ?? []);
}

/// The selection split by kind, keeping only items that still exist.
function selectedItems(keys = library.selection) {
  const media = new Set(project.media.map((m) => m.id)), timelines = new Set(project.timelines.map((t) => t.id));
  const folders = new Set(project.folders.map((f) => f.id));
  const out = { mediaIds: [], folderIds: [], timelineIds: [] };
  for (const key of keys) {
    const f = keyedId(key, 'f:'), t = keyedId(key, 't:');
    if (f && folders.has(f)) out.folderIds.push(f);
    else if (t && timelines.has(t)) out.timelineIds.push(t);
    else if (media.has(key)) out.mediaIds.push(key);
  }
  return out;
}

// MARK: Rendering

function libraryProjectOpened() {
  Object.assign(library, { folderId: null, selection: new Set(), anchor: null, query: '', hits: [], renaming: null });
  library.collapsed.clear();
  $('librarySearchInput').value = '';
  setSearchOpen(false);
  libraryToast(null);
}

/// What the panel draws from a project: when it changes after an edit, the panel redraws.
function librarySignature(p) {
  return p ? JSON.stringify([p.media, p.folders, p.timelines.map((t) => [t.id, t.name, t.folderId, t.durationFrames,
    t.tracks.map((track) => track.clips.map((c) => c.mediaRef).join()).join('|')]), timeline?.id]) : '';
}

function renderMedia() {
  if (!project) return;
  if (library.folderId && !folderById(library.folderId)) library.folderId = null;
  const items = selectedItems();
  library.selection = new Set([...items.mediaIds, ...items.folderIds.map(folderKey), ...items.timelineIds.map(timelineKey)]);
  library.ordered = [];
  renderLibraryContext();
  const body = $('libraryBody');
  body.style.setProperty('--library-tile', `${library.thumbSize}px`);
  const scroll = body.scrollTop;
  if (project.media.length === 0 && project.folders.length === 0 && !trimmedQuery()) {
    body.replaceChildren(emptyLibrary());
  } else if (trimmedQuery()) {
    body.replaceChildren(...searchResults());
  } else if (library.viewMode === 'flat') {
    body.replaceChildren(grid([...project.timelines.filter((t) => nameMatches(t.name)).map(timelineTile),
      ...sortAndFilter([...project.media]).map(assetTile)]));
  } else if (library.viewMode === 'grouped') {
    body.replaceChildren(...groupedSections());
  } else {
    body.replaceChildren(grid([...foldersIn(library.folderId).map(folderTile), ...timelinesIn(library.folderId).map(timelineTile),
      ...mediaIn(library.folderId).map(assetTile)]));
  }
  body.scrollTop = scroll;
}

function renderLibraryContext() {
  const path = $('libraryPath');
  if (library.viewMode === 'folder' && !trimmedQuery()) {
    const crumbs = [{ id: null, name: 'Library' }, ...folderPath(library.folderId)];
    path.replaceChildren(...crumbs.flatMap((crumb, i) => {
      const chip = el('button', `library-crumb${i === crumbs.length - 1 ? ' leaf' : ''}`, crumb.name);
      chip.dataset.folderId = crumb.id ?? '';
      chip.onclick = () => openFolder(crumb.id);
      return i ? [Object.assign(el('span', 'library-crumb-chevron'), { innerHTML: iconSVG('chevronRight', 8) }), chip] : [chip];
    }));
  } else {
    path.replaceChildren(el('span', 'library-mode-title', trimmedQuery() ? 'Search' : VIEW_MODES.find(([m]) => m === library.viewMode)[1]));
  }
  const count = library.viewMode === 'folder'
    ? foldersIn(library.folderId).length + timelinesIn(library.folderId).length + mediaIn(library.folderId).length
    : project.timelines.filter((t) => nameMatches(t.name)).length + sortAndFilter([...project.media]).length;
  $('mediaCount').textContent = `${count} item${count === 1 ? '' : 's'}`;
  $('libraryFilter').classList.toggle('active', library.filters.size > 0);
}

function emptyLibrary() {
  const empty = el('div', 'media-empty');
  empty.innerHTML = `<span class="empty-icon">${iconSVG('folder')}</span><strong>No media yet</strong><span>Drop files here or import from disk</span>`;
  return empty;
}

function grid(tiles) {
  const g = el('div', 'library-grid');
  g.append(...tiles);
  return g;
}

function tileFrame(key, className) {
  const tile = el('div', `media-tile ${className}${library.selection.has(key) ? ' selected' : ''}`);
  tile.dataset.key = key;
  library.ordered.push(key);
  tile.addEventListener('click', (e) => selectItem(key, e));
  tile.addEventListener('pointerdown', (e) => beginItemDrag(e, key));
  tile.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); showItemMenu(e, key); });
  return tile;
}

function tileName(tile, key, name, rename) {
  const label = el('div', 'media-name', name);
  label.title = name;
  label.addEventListener('dblclick', (e) => { e.stopPropagation(); beginRename(key); });
  tile.append(label);
  if (library.renaming === key) queueMicrotask(() => renameInPlace(label, name, rename));
}

function assetTile(m) {
  const tile = tileFrame(m.id, `asset${m.path ? '' : ' missing'}`);
  const thumb = el('div', 'media-thumb');
  if (!m.path) {
    thumb.append(el('span', 'media-offline', 'Media Offline'));
  } else if (m.type === 'video' || m.type === 'image') {
    drawThumbnail(thumb, m.path, m.type === 'image' ? 0 : Math.min(1, m.durationSeconds / 2), m.sourceAspect);
  } else {
    thumb.innerHTML = iconSVG(TYPE_ICONS[m.type] ?? 'film', 18);
  }
  if ((m.type === 'video' || m.type === 'audio') && m.durationSeconds > 0) thumb.append(el('span', 'media-duration', tileDuration(m.durationSeconds)));
  const chat = el('button', 'tile-button media-chat');
  chat.title = 'Add to chat';
  chat.innerHTML = iconSVG('bubble', 11);
  chat.onclick = (e) => { e.stopPropagation(); attachMediaMention(selectionIncluding(m.id).mediaIds); };
  thumb.append(chat);
  thumb.addEventListener('dblclick', () => { if (timeline) addMedia([m.id], frame); });
  tile.append(thumb);
  if (mediaOnTimeline().has(m.id)) tile.append(Object.assign(el('div', 'media-on-timeline'), { style: `background: var(${TYPE_COLORS[m.type] ?? '--clip-video'})` }));
  tileName(tile, m.id, m.name, (name) => libraryEdit({ command: 'renameMedia', mediaId: m.id, name }));
  return tile;
}

function folderTile(f) {
  const tile = tileFrame(folderKey(f.id), 'folder');
  tile.dataset.folderId = f.id;
  const thumb = el('div', 'media-thumb folder-thumb');
  thumb.innerHTML = iconSVG('folder', 28);
  const count = childFolders(f.id).length + project.media.filter((m) => m.folderId === f.id).length
    + project.timelines.filter((t) => t.folderId === f.id).length;
  if (count) thumb.append(el('span', 'media-duration', String(count)));
  thumb.addEventListener('dblclick', () => openFolder(f.id));
  tile.append(thumb);
  tileName(tile, folderKey(f.id), f.name, (name) => libraryEdit({ command: 'renameFolder', folderId: f.id, name }));
  return tile;
}

function timelineTile(t) {
  const tile = tileFrame(timelineKey(t.id), 'timeline');
  const thumb = el('div', 'media-thumb');
  const poster = t.tracks.flatMap((track) => track.clips).find((c) => c.mediaPath && (c.mediaType === 'video' || c.mediaType === 'image'));
  if (poster) drawThumbnail(thumb, poster.mediaPath, 0, poster.sourceAspect);
  else thumb.innerHTML = iconSVG('filmStack', 18);
  thumb.append(Object.assign(el('span', 'timeline-badge'), { innerHTML: iconSVG('filmStack', 9) }));
  if (t.durationFrames > 0) thumb.append(el('span', 'media-duration', tileDuration(t.durationFrames / t.fps)));
  if (t.id === timeline?.id) thumb.append(el('span', 'timeline-active-dot'));
  thumb.addEventListener('dblclick', () => openTimeline(t.id));
  tile.append(thumb);
  tileName(tile, timelineKey(t.id), t.name, (name) => runEdit({ command: 'renameTimeline', targetId: t.id, name }).then(() => renderTimelineTabs()));
  return tile;
}

/// The Mac's formatMediaTileDuration: whole seconds under a minute, then m:ss and h:mm:ss.
function tileDuration(seconds) {
  if (!(seconds > 0)) return '0s';
  const total = Math.max(1, Math.round(seconds)), h = Math.floor(total / 3600), m = Math.floor(total % 3600 / 60), s = total % 60;
  const two = (n) => String(n).padStart(2, '0');
  return h ? `${h}:${two(m)}:${two(s)}` : m ? `${m}:${two(s)}` : `${s}s`;
}

function drawThumbnail(thumb, path, t, aspect) {
  const width = library.thumbSize > 110 ? 320 : 160;
  const height = Math.max(2, Math.round(width / (aspect ?? 16 / 9) / 2) * 2);
  const canvas = el('canvas');
  canvas.width = width;
  canvas.height = height;
  thumb.prepend(canvas);
  cachedThumbnail(path, t, width, height).then((bitmap) => {
    if (bitmap) canvas.getContext('2d').drawImage(bitmap, 0, 0);
    else canvas.replaceWith(Object.assign(el('span'), { innerHTML: iconSVG('eyeSlash', 18) }));
  });
}

function groupedSections() {
  const sections = [];
  const section = (key, title, folderId, tiles) => {
    const s = el('div', `library-section${library.collapsed.has(key) ? ' collapsed' : ''}`);
    s.dataset.folderId = folderId ?? '';
    const header = el('div', 'library-section-header');
    const chevron = el('button', 'library-section-toggle');
    chevron.innerHTML = iconSVG(library.collapsed.has(key) ? 'chevronRight' : 'chevronDown', 9);
    chevron.title = library.collapsed.has(key) ? 'Expand' : 'Collapse';
    chevron.onclick = () => { library.collapsed.has(key) ? library.collapsed.delete(key) : library.collapsed.add(key); renderMedia(); };
    header.append(chevron, el('span', 'library-section-title', title), el('span', 'library-section-count', String(tiles.length)));
    header.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      e.stopPropagation();
      showMenu(e.clientX, e.clientY, folderId ? [
        { label: 'Open', action: () => openFolder(folderId) },
        { label: 'Delete', action: () => deleteItems({ mediaIds: [], folderIds: [folderId], timelineIds: [] }) },
      ] : [{ label: 'Open', action: () => openFolder(null) }]);
    });
    s.append(header);
    if (!library.collapsed.has(key)) s.append(tiles.length ? grid(tiles) : el('div', 'library-section-empty', 'Empty'));
    sections.push(s);
  };
  const rootTiles = [...timelinesIn(null).map(timelineTile), ...mediaIn(null).map(assetTile)];
  if (rootTiles.length) section('', 'Library', null, rootTiles);
  const folders = project.folders.map((f) => [f, folderPath(f.id).map((p) => p.name).join(' / ')])
    .sort((a, b) => a[1].localeCompare(b[1], undefined, { sensitivity: 'base' }));
  for (const [f, path] of folders) section(f.id, path, f.id, [...timelinesIn(f.id).map(timelineTile), ...mediaIn(f.id).map(assetTile)]);
  return sections;
}

// MARK: Search

function searchResults() {
  const out = [];
  const media = new Map(project.media.map((m) => [m.id, m]));
  const header = (title, icon, count) => {
    const collapsed = library.collapsedResults.has(title);
    const h = el('button', 'library-results-header');
    h.innerHTML = `${iconSVG(icon, 10)}<span></span><span class="library-section-count">${count}</span>`;
    h.querySelector('span').textContent = title;
    h.onclick = () => { collapsed ? library.collapsedResults.delete(title) : library.collapsedResults.add(title); renderMedia(); };
    return [h, collapsed];
  };
  if (library.hits.length) {
    const [h, collapsed] = header('Spoken', 'waveform', library.hits.length);
    out.push(h);
    if (!collapsed) out.push(...library.hits.filter((hit) => media.has(hit.mediaId)).map((hit) => spokenRow(hit, media.get(hit.mediaId))));
  }
  const timelines = project.timelines.filter((t) => nameMatches(t.name));
  if (timelines.length) out.push(header('Timelines', 'filmStack', timelines.length)[0], grid(timelines.map(timelineTile)));
  const files = sortAndFilter([...project.media]);
  if (files.length) out.push(header('Files', 'doc', files.length)[0], grid(files.map(assetTile)));
  if (!out.length) out.push(el('div', 'library-no-matches', `No matches for “${trimmedQuery()}”`));
  return out;
}

function spokenRow(hit, m) {
  const row = el('div', `library-spoken${library.selection.has(m.id) ? ' selected' : ''}`);
  const thumb = el('div', 'media-thumb');
  if (m.path && m.type === 'video') drawThumbnail(thumb, m.path, hit.start, m.sourceAspect);
  else thumb.innerHTML = iconSVG(TYPE_ICONS[m.type] ?? 'film', 14);
  const text = el('div', 'library-spoken-text');
  text.append(el('div', 'library-spoken-line', hit.text), el('div', 'library-spoken-source', `${m.name} · ${spokenTime(hit.start)}`));
  row.append(thumb, text);
  const end = Math.max(hit.end, hit.start + 0.1);
  row.addEventListener('click', (e) => { selectItem(m.id, e); if (m.path && timeline && !e.ctrlKey && !e.shiftKey) openSourceAt(m, hit.start); });
  row.addEventListener('pointerdown', (e) => appDrag.begin(e, () => ({ mediaIds: [m.id], segments: { [m.id]: [hit.start, end] } }), m.name));
  return row;
}

function spokenTime(seconds) {
  const s = Math.round(seconds), two = (n) => String(n).padStart(2, '0');
  return s >= 3600 ? `${Math.floor(s / 3600)}:${two(Math.floor(s % 3600 / 60))}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`;
}

/// Moves the playhead to where the timeline shows this moment of the media, if it does.
function openSourceAt(m, seconds) {
  const clip = timeline.tracks.flatMap((t) => t.clips).find((c) => c.mediaRef === m.id);
  if (!clip) return;
  engine({ command: 'sourceTimes', timelineId: timeline.id, clips: [{ clipId: clip.id, frames: [clip.startFrame] }] }).then((response) => {
    const sourceStart = response.sourceTimes[0][0];
    if (sourceStart == null) return;
    const target = clip.startFrame + Math.round((seconds - sourceStart) * timeline.fps);
    if (target >= clip.startFrame && target < clip.startFrame + clip.durationFrames) { stop(); requestFrame(target); keepPlayheadVisible(); }
  }).catch(() => {});
}

/// The app's transcript cache folder, which engine transcript commands read; asked for once.
async function transcriptDirectory() {
  return library.transcriptDirectory ??= await invoke('transcripts_directory');
}

function scheduleSearch() {
  clearTimeout(library.searchTimer);
  const query = trimmedQuery(), seq = ++library.searchSeq;
  if (!query) { library.hits = []; renderMedia(); return; }
  renderMedia();
  library.searchTimer = setTimeout(async () => {
    try {
      const response = await engine({ command: 'searchTranscripts', query, transcriptDirectory: await transcriptDirectory() });
      if (seq !== library.searchSeq) return;
      library.hits = response.library.hits;
      renderMedia();
    } catch (error) {
      if (seq === library.searchSeq) libraryToast(error.message, 'warning');
    }
  }, SEARCH_DEBOUNCE_MS);
}

function setSearchOpen(open) {
  library.searchOpen = open;
  $('mediaSection').classList.toggle('searching', open);
  if (open) $('librarySearchInput').focus();
  else if (library.query) { library.query = ''; $('librarySearchInput').value = ''; $('librarySearchClear').hidden = true; scheduleSearch(); }
}

$('librarySearchButton').onclick = () => setSearchOpen(true);
$('librarySearchInput').addEventListener('input', () => {
  library.query = $('librarySearchInput').value;
  $('librarySearchClear').hidden = !library.query;
  scheduleSearch();
});
$('librarySearchInput').addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Escape') { setSearchOpen(false); $('librarySearchInput').blur(); }
});
$('librarySearchInput').addEventListener('blur', () => { if (!library.query) setSearchOpen(false); });
$('librarySearchClear').onclick = (e) => { e.preventDefault(); setSearchOpen(false); };

// MARK: Selection and navigation

function selectItem(key, e) {
  if (e.ctrlKey || e.metaKey) {
    library.selection.has(key) ? library.selection.delete(key) : library.selection.add(key);
    library.anchor = key;
  } else if (e.shiftKey && library.anchor && library.ordered.includes(library.anchor)) {
    const [a, b] = [library.ordered.indexOf(library.anchor), library.ordered.indexOf(key)].sort((x, y) => x - y);
    library.selection = new Set(library.ordered.slice(a, b + 1));
  } else {
    library.selection = new Set([key]);
    library.anchor = key;
  }
  renderMedia();
}

/// The selection when it includes `id`, else just `id`, as Mac menus and drags act on.
function selectionIncluding(key) {
  return selectedItems(library.selection.has(key) ? library.selection : [key]);
}

function openFolder(id) {
  if (library.viewMode !== 'folder') { library.viewMode = 'folder'; saveLibraryPrefs(); }
  library.folderId = id;
  library.selection = new Set();
  renderMedia();
}

function openTimeline(id) {
  if (id !== timeline?.id) selectTimeline(id);
}

$('libraryBody').addEventListener('click', (e) => {
  if (e.target === e.currentTarget || e.target.classList.contains('library-grid')) { library.selection = new Set(); renderMedia(); }
});

$('libraryBody').addEventListener('keydown', (e) => {
  const command = e.ctrlKey || e.metaKey;
  const handled = () => { e.preventDefault(); e.stopPropagation(); };
  if (!command && (e.key === 'Delete' || e.key === 'Backspace') && library.selection.size) { handled(); deleteItems(selectedItems()); }
  else if (command && !e.shiftKey && e.key.toLowerCase() === 'a') { handled(); library.selection = new Set(library.ordered); renderMedia(); }
  else if (command && e.shiftKey && e.key.toLowerCase() === 'n') { handled(); createFolder(library.folderId); }
  else if (command && e.key === 'ArrowUp' && library.folderId) { handled(); openFolder(folderById(library.folderId)?.parentFolderId ?? null); }
});

// Marquee selection from empty space, as on the Mac.
$('libraryBody').addEventListener('pointerdown', (e) => {
  const body = $('libraryBody');
  if (e.button !== 0 || e.target.closest('.media-tile, .library-spoken, button')) return;
  body.focus();
  const origin = { x: e.clientX, y: e.clientY }, base = e.ctrlKey ? new Set(library.selection) : new Set();
  let box = null;
  const move = (m) => {
    if (!box && Math.hypot(m.clientX - origin.x, m.clientY - origin.y) < 4) return;
    box ??= document.body.appendChild(el('div', 'library-marquee'));
    const r = { left: Math.min(origin.x, m.clientX), top: Math.min(origin.y, m.clientY), right: Math.max(origin.x, m.clientX), bottom: Math.max(origin.y, m.clientY) };
    Object.assign(box.style, { left: `${r.left}px`, top: `${r.top}px`, width: `${r.right - r.left}px`, height: `${r.bottom - r.top}px` });
    const hits = new Set(base);
    for (const tile of body.querySelectorAll('.media-tile')) {
      const t = tile.getBoundingClientRect();
      if (t.left < r.right && t.right > r.left && t.top < r.bottom && t.bottom > r.top) hits.add(tile.dataset.key);
    }
    for (const tile of body.querySelectorAll('.media-tile')) tile.classList.toggle('selected', hits.has(tile.dataset.key));
    library.selection = hits;
  };
  const up = () => {
    removeEventListener('pointermove', move);
    removeEventListener('pointerup', up);
    if (box) { box.remove(); renderMedia(); }
  };
  addEventListener('pointermove', move);
  addEventListener('pointerup', up);
});

// MARK: Dragging

function beginItemDrag(e, key) {
  if (e.target.closest('button, input')) return;
  appDrag.begin(e, () => selectionIncluding(key), () => {
    const items = selectionIncluding(key), count = items.mediaIds.length + items.folderIds.length + items.timelineIds.length;
    return count > 1 ? `${count} items` : (e.currentTarget?.querySelector?.('.media-name')?.textContent ?? '');
  });
}

const movesIntoFolder = (p) => p.mediaIds?.length || p.folderIds?.length || p.timelineIds?.length;

/// Folder tiles, breadcrumbs and grouped sections take items to move and files to import.
appDrag.target('#libraryBody .media-tile.folder, #libraryPath .library-crumb, #libraryBody .library-section', {
  accepts: (p, target) => {
    const id = target.dataset.folderId || null;
    if (p.files) return true;
    return movesIntoFolder(p) && !p.segments && !(id && p.folderIds?.includes(id));
  },
  over: (e, p, target) => target.classList.add('drop-target'),
  leave: (target) => target.classList.remove('drop-target'),
  drop: (e, p, target) => {
    const folderId = target.dataset.folderId || null;
    if (p.files) importPaths(p.files, folderId);
    else libraryEdit({ command: 'moveToFolder', ...p, folderId });
  },
});

/// Anywhere else in the panel imports dropped files into the folder on screen.
appDrag.target('#mediaSection', {
  accepts: (p) => Boolean(p.files && project),
  over: () => $('libraryBody').classList.add('drop-target'),
  leave: () => $('libraryBody').classList.remove('drop-target'),
  drop: (e, p) => importPaths(p.files, library.viewMode === 'folder' ? library.folderId : null),
});

// MARK: Menus

function moveToFolderMenu(items) {
  const inFolder = items.mediaIds.some((id) => project.media.find((m) => m.id === id)?.folderId)
    || items.timelineIds.some((id) => project.timelines.find((t) => t.id === id)?.folderId)
    || items.folderIds.some((id) => folderById(id)?.parentFolderId);
  const moving = new Set(items.folderIds);
  return [
    { label: 'New Folder', action: () => createFolder(library.viewMode === 'folder' ? library.folderId : null, items) },
    ...(library.folderId || inFolder ? [{ label: 'Library', action: () => libraryEdit({ command: 'moveToFolder', ...items, folderId: null }) }] : []),
    { separator: true },
    ...project.folders.filter((f) => !moving.has(f.id)).map((f) => ({
      label: f.name, action: () => libraryEdit({ command: 'moveToFolder', ...items, folderId: f.id }),
    })),
  ];
}

function showItemMenu(e, key) {
  if (!library.selection.has(key)) { library.selection = new Set([key]); library.anchor = key; renderMedia(); }
  const items = selectedItems(), count = items.mediaIds.length + items.folderIds.length + items.timelineIds.length;
  const folderId = keyedId(key, 'f:'), timelineId = keyedId(key, 't:');
  if (folderId) {
    showMenu(e.clientX, e.clientY, [
      { label: 'Open', action: () => openFolder(folderId) },
      { label: 'Rename', disabled: count > 1, action: () => beginRename(key) },
      { label: 'Move to Folder', submenu: moveToFolderMenu(items) },
      { separator: true },
      { label: 'Delete', action: () => deleteItems(items) },
    ]);
  } else if (timelineId) {
    showMenu(e.clientX, e.clientY, [
      { label: 'Open', action: () => openTimeline(timelineId) },
      { label: 'Rename', disabled: count > 1, action: () => beginRename(key) },
      { label: 'Duplicate', action: () => runEdit({ command: 'duplicateTimeline', targetId: timelineId }) },
      { label: 'Move to Folder', submenu: moveToFolderMenu(items) },
      { separator: true },
      { label: 'Delete', disabled: project.timelines.length < 2, action: () => deleteItems(items) },
    ]);
  } else {
    const m = project.media.find((x) => x.id === key);
    const paths = items.mediaIds.map((id) => project.media.find((x) => x.id === id)?.path).filter(Boolean);
    showMenu(e.clientX, e.clientY, [
      { label: 'Move to Folder', submenu: moveToFolderMenu(items) },
      { separator: true },
      ...(count === 1 && !m.path ? [{ label: 'Relink…', action: () => relinkMedia(m) }, { separator: true }] : []),
      ...(count === 1 ? [{ label: 'Rename', action: () => beginRename(key) }, { separator: true }] : []),
      { label: 'Reveal in Explorer', disabled: !paths.length, action: () => invoke('home_reveal', { path: paths[0] }).catch((error) => libraryToast(error, 'warning')) },
      { label: 'Copy Path', disabled: !paths.length, action: () => navigator.clipboard.writeText(paths.join('\n')) },
      { separator: true },
      { label: 'Delete', action: () => deleteItems(items) },
    ]);
  }
}

$('libraryBody').addEventListener('contextmenu', (e) => {
  e.preventDefault();
  showMenu(e.clientX, e.clientY, [
    { label: 'New Folder', action: () => createFolder(library.viewMode === 'folder' ? library.folderId : null) },
    { label: 'Import Media…', action: importMedia },
  ]);
});

$('libraryMore').onclick = (e) => {
  const rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, [
    { label: 'New Folder', action: () => createFolder(library.viewMode === 'folder' ? library.folderId : null) },
    { label: 'Create Matte', action: openMatteSheet },
    ...(project.media.length ? [{ label: 'Organize with Agent', action: organizeWithAgent }] : []),
  ]);
};

$('libraryView').onclick = (e) => {
  const rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, [
    ...VIEW_MODES.map(([mode, label]) => ({ label, checked: library.viewMode === mode, action: () => { library.viewMode = mode; saveLibraryPrefs(); renderMedia(); } })),
    { separator: true },
    ...THUMBNAIL_PRESETS.map(([size, label]) => ({ label, checked: library.thumbSize === size, action: () => { library.thumbSize = size; saveLibraryPrefs(); renderMedia(); } })),
  ]);
};

$('librarySort').onclick = (e) => {
  const rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, SORT_MODES.map(([mode, label]) => ({
    label, checked: library.sort === mode, action: () => { library.sort = mode; saveLibraryPrefs(); renderMedia(); },
  })));
};

$('libraryFilter').onclick = (e) => {
  const rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, [
    ...FILTER_TYPES.map(([type, label]) => ({
      label, checked: library.filters.has(type),
      action: () => { library.filters.has(type) ? library.filters.delete(type) : library.filters.add(type); renderMedia(); },
    })),
    { separator: true },
    { label: 'Clear Filters', disabled: library.filters.size === 0, action: () => { library.filters.clear(); renderMedia(); } },
  ]);
};

function organizeWithAgent() {
  startAgentChat(library.viewMode === 'folder' && library.folderId ? `${ORGANIZE_PROMPT} Work within the current folder.` : ORGANIZE_PROMPT);
}

// MARK: Library edits

async function libraryEdit(request) {
  if (!project) return null;
  try {
    const response = await engine(request);
    applyEdit(response);
    renderMedia();
    if (response.message) libraryToast(response.message, 'warning');
    return response;
  } catch (error) {
    libraryToast(engineMessage(error), 'warning');
    return null;
  }
}

/// The message part of an engine error, without its machine-readable code.
const engineMessage = (error) => String(error.message ?? error).replace(/^[a-z_]+: /, '');

async function createFolder(parentId, items = {}) {
  const response = await libraryEdit({ command: 'createFolder', folderId: parentId, ...items });
  const id = response?.library?.folderId;
  if (!id) return;
  library.selection = new Set([folderKey(id)]);
  if (library.viewMode === 'folder' && library.folderId === parentId) beginRename(folderKey(id));
  else renderMedia();
}

function deleteItems(items) {
  libraryEdit({ command: 'deleteMediaItems', ...items }).then((response) => {
    if (response?.timelineId && response.timelineId !== timeline?.id) selectTimeline(response.timelineId, false);
  });
}

function beginRename(key) {
  library.renaming = key;
  renderMedia();
}

function renameInPlace(label, name, commit) {
  const rect = label.getBoundingClientRect();
  library.renaming = null;
  inlineRename({ left: rect.left, top: rect.top, width: Math.max(rect.width, 80) }, name, (value) => {
    if (value.trim()) commit(value.trim());
  });
}

async function relinkMedia(m) {
  const picked = await window.__TAURI__.dialog.open({ title: `Relink “${m.name}”`, multiple: false });
  if (picked) libraryEdit({ command: 'relinkMedia', mediaId: m.id, path: picked });
}

async function importMedia() {
  if (!project) return;
  const picked = await window.__TAURI__.dialog.open({
    multiple: true, title: 'Import Media', filters: [{ name: 'Media', extensions: IMPORT_EXTENSIONS }],
  });
  const paths = Array.isArray(picked) ? picked : picked ? [picked] : [];
  if (paths.length) importPaths(paths, library.viewMode === 'folder' ? library.folderId : null);
}

/// Imports files and folders as one undo step; resolves to the new media ids.
async function importPaths(paths, folderId) {
  libraryToast(`Importing ${paths.length === 1 ? projectName(paths[0]) : `${paths.length} items`}…`, 'progress');
  const response = await libraryEdit({ command: 'importMedia', paths, folderId });
  if (!response) return [];
  const skipped = response.skippedPaths ?? [];
  if (skipped.length) {
    const last = skipped[skipped.length - 1], name = last.path.split(/[\\/]/).pop();
    libraryToast(last.reason === 'unsupported_type' ? `Can't import "${name}" — unsupported file type.`
      : `Can't import "${name}" — ${last.reason === 'missing' ? 'file not found' : "the file can't be read"}.`, 'warning');
  } else {
    libraryToast(null);
  }
  return response.library.mediaIds;
}

async function attachMediaMention(mediaIds) {
  if (!mediaIds.length) return;
  if ($('agentPanel').hidden) await $('toggleAgent').onclick();
  const draft = $('agentDraft');
  agent.mentions = agent.mentions.filter((m) => draft.value.includes(`@${m.displayName}`));
  try {
    const { mentions } = await engine({ command: 'mediaMentions', mediaIds, mentions: agent.mentions });
    for (const mention of mentions) {
      draft.value += `${draft.value && !/[ \n]$/.test(draft.value) ? ' ' : ''}@${mention.displayName} `;
      agent.mentions.push(mention);
    }
    renderAgentSend();
    draft.focus();
  } catch (error) {
    libraryToast(engineMessage(error), 'warning');
  }
}

// MARK: Toast

/// The panel's toast: `progress` stays until replaced; the others dismiss after four seconds or on click.
function libraryToast(message, kind = 'success') {
  const toastEl = $('libraryToast');
  clearTimeout(library.toastTimer);
  toastEl.hidden = !message;
  if (!message) return;
  toastEl.className = `library-toast ${kind}`;
  toastEl.innerHTML = kind === 'progress' ? '<span class="library-spinner"></span>' : iconSVG(kind === 'warning' ? 'xCircle' : 'checkCircle', 12);
  toastEl.append(el('span', '', message));
  if (kind !== 'progress') library.toastTimer = setTimeout(() => libraryToast(null), LIBRARY_TOAST_SECONDS * 1000);
}

$('libraryToast').onclick = () => { if (!$('libraryToast').classList.contains('progress')) libraryToast(null); };

// MARK: Matte sheet

function openMatteSheet() {
  if (!timeline) return;
  $('matteError').hidden = true;
  $('matteCreate').disabled = false;
  $('matteCreate').textContent = 'Create Matte';
  $('matteSheet').hidden = false;
  updateMatteSize();
}

async function updateMatteSize() {
  try {
    const { library: size } = await engine({ command: 'matteSize', timelineId: timeline.id, aspect: $('matteAspect').value });
    $('matteSize').textContent = `${size.width} × ${size.height}`;
  } catch (error) {
    $('matteSize').textContent = '';
  }
}

$('matteAspect').replaceChildren(...MATTE_ASPECTS.map((a) => Object.assign(el('option', '', a), { value: a })));
$('matteAspect').onchange = updateMatteSize;
$('matteCancel').onclick = () => { $('matteSheet').hidden = true; };
$('matteSheet').addEventListener('keydown', (e) => { e.stopPropagation(); if (e.key === 'Escape') $('matteSheet').hidden = true; });
$('matteCreate').onclick = async () => {
  $('matteCreate').disabled = true;
  $('matteCreate').textContent = 'Creating…';
  try {
    const response = await engine({
      command: 'createMatte', timelineId: timeline.id, aspect: $('matteAspect').value, hex: $('matteColor').value,
      folderId: library.viewMode === 'folder' ? library.folderId : null,
    });
    applyEdit(response);
    renderMedia();
    $('matteSheet').hidden = true;
  } catch (error) {
    $('matteError').textContent = engineMessage(error);
    $('matteError').hidden = false;
  } finally {
    $('matteCreate').disabled = false;
    $('matteCreate').textContent = 'Create Matte';
  }
};

$('importMedia').onclick = importMedia;
