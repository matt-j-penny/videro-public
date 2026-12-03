// Hands-on timeline editing, as on the Mac: the trim tool (slip with its two-up, and roll at a cut), marquee and gap
// selection, I/O ranges, track headers, timeline tabs and nesting, the clip clipboard, speed, context menus and shortcuts.
// Every edit is one engine command applying VideroCore's rules; drags preview through the same command with
// preview: true, so the preview is exactly what commits.

const editing = { drag: null, range: null, gap: null, clipboard: null, slip: null, menu: null, busy: false, pending: false, insertFrame: null };
const cssLength = (name) => parseFloat(css(name));

function resetTimelineEditing() {
  editing.drag = null;
  editing.range = null;
  editing.gap = null;
  editing.slip = null;
  closeMenu();
}

const allClips = (source = timeline) => source.tracks.flatMap((t) => t.clips);
const clipById = (id) => allClips().find((c) => c.id === id);
const linkGroupOf = (clip) => [clip.id, ...clip.linkedClipIds];

function frameAtX(clientX) {
  return Math.max(0, Math.round((clientX - $('clips').getBoundingClientRect().left + scrollX) / pxPerFrame));
}

/// The Mac's TimelineGeometry.dropTargetAt on the committed rows: above the first track, near a boundary between two
/// tracks, or below the last one is a new track; anywhere else is that track.
function dropTargetAt(clientY) {
  const y = clientY - $('clips').getBoundingClientRect().top;
  const rows = trackRows(timeline);
  if (!rows.length || y < rows[0].top) return { newTrackAt: 0 };
  const threshold = cssLength('--timeline-insert-threshold');
  for (let i = 0; i < rows.length - 1; i++) {
    const bottom = rows[i].top + rows[i].height;
    if (y >= bottom - threshold && y <= rows[i + 1].top + threshold) return { newTrackAt: i + 1 };
  }
  const last = rows[rows.length - 1];
  if (y >= last.top + last.height) return { newTrackAt: rows.length };
  return { trackIndex: Math.max(0, rows.findIndex((r) => y >= r.top && y < r.top + r.height)) };
}

function rowIndexAt(clientY, source = timeline) {
  const y = clientY - $('clips').getBoundingClientRect().top;
  return trackRows(source).findIndex((r) => y >= r.top && y < r.top + r.height);
}

// MARK: Edits

async function editAndSelect(request, select = true) {
  const response = await runEdit(request);
  if (select && response?.clipIds?.length) { selection = new Set(response.clipIds); drawTimeline(); }
  return response;
}

function selectedIds() {
  return [...selection].filter((id) => clipById(id));
}

async function copySelection(cut = false) {
  const clipIds = selectedIds();
  if (!clipIds.length) return;
  try {
    const response = cut ? await runEdit({ command: 'cutClips', clipIds }) : await engine({ command: 'copyClips', timelineId: timeline.id, clipIds });
    if (response?.clipboard) editing.clipboard = response.clipboard;
    if (cut && response?.changed) { selection = new Set(); drawTimeline(); }
  } catch (error) {
    toast(error.message, true);
  }
}

/// Keyboard paste lands at the playhead on the clipboard's own track; a menu paste lands under the pointer.
function paste(atFrame = frame, trackIndex) {
  if (!editing.clipboard) return;
  editAndSelect({ command: 'paste', clipboard: editing.clipboard, frame: atFrame, trackIndex });
}

async function selectForward(allTracks) {
  const clipIds = selectedIds();
  if (!clipIds.length) return;
  try {
    const response = await engine({ command: 'selectForward', timelineId: timeline.id, clipIds, allTracks });
    selection = new Set(response.clipIds);
    editing.gap = null;
    drawTimeline();
  } catch (error) {
    toast(error.message, true);
  }
}

function trimToPlayhead(edge) {
  const clipIds = selectedIds();
  if (!clipIds.length) { toast('Select a clip to trim it to the playhead'); return; }
  runEdit({ command: 'trimToPlayhead', clipIds, frame, edge });
}

async function rippleDeleteSelection() {
  if (editing.gap) {
    const gap = editing.gap;
    editing.gap = null;
    await runEdit({ command: 'rippleDeleteGap', trackIndex: gap.trackIndex, frame: gap.start });
    return;
  }
  const clipIds = selectedIds();
  if (!clipIds.length) return;
  const response = await runEdit({ command: 'rippleDelete', clipIds });
  if (response?.changed) { selection = new Set(); drawTimeline(); }
}

function deleteRange(ripple) {
  const range = editing.range;
  if (!range || range.end <= range.start) return;
  runEdit({ command: 'deleteRange', startFrame: range.start, endFrame: range.end, ripple });
}

function nestSelection() {
  const clipIds = selectedIds();
  if (!clipIds.length) return;
  editAndSelect({ command: 'nestClips', clipIds }).then(() => renderTimelineTabs());
}

function openNested(clip) {
  if (clip?.sourceClipType === 'sequence' && project.timelines.some((t) => t.id === clip.mediaRef)) selectTimeline(clip.mediaRef);
}

async function tabCommand(request) {
  try {
    const response = await engine({ timelineId: timeline.id, ...request });
    project = response.project ?? project;
    const target = response.timelineId ?? timeline.id;
    if (target !== timeline.id) selectTimeline(target, false); else renderTimelineTabs();
  } catch (error) {
    toast(error.message, true);
  }
}

function switchOpenTimeline(delta) {
  const open = project.openTimelineIds ?? [];
  const index = open.indexOf(timeline.id);
  if (open.length < 2 || index < 0) return;
  selectTimeline(open[(index + delta + open.length) % open.length]);
}

// MARK: Clip gestures (called from editor.js)

/// Takes presses editor.js doesn't handle: empty space (marquee or gap), Ctrl/Cmd toggles, and the trim tool's slip and roll.
function beginEditingPointer(e, hit) {
  closeMenu();
  if (!hit) {
    stop();
    const point = { x: e.clientX, y: e.clientY };
    if (!e.shiftKey) selection = new Set();
    editing.range = e.shiftKey ? editing.range : null;
    editing.gap = gapAt(e.clientX, e.clientY);
    editing.drag = { kind: 'marquee', surface: 'clips', origin: point, current: point, base: new Set(selection), active: false };
    $('clips').setPointerCapture(e.pointerId);
    drawTimeline();
    return true;
  }
  editing.gap = null;
  if (e.ctrlKey || e.metaKey) {
    selection.has(hit.clip.id) ? selection.delete(hit.clip.id) : selection.add(hit.clip.id);
    drawTimeline();
    return true;
  }
  if (tool !== 'trim') return false;
  const edge = e.altKey ? null : trimEdgeAt(hit.localX, hit.width);
  const pair = edge && rollPair(hit.clip, edge, hit.trackIndex);
  if (edge && !pair) return false;
  if (!selection.has(hit.clip.id)) selection = new Set(e.altKey ? [hit.clip.id] : linkGroupOf(hit.clip));
  stop();
  if (pair) {
    editing.drag = { kind: 'roll', surface: 'clips', left: pair.left, right: pair.right, startX: e.clientX, delta: 0, linked: !e.altKey, active: false };
  } else if (['video', 'audio', 'sequence'].includes(hit.clip.mediaType)) {
    editing.drag = { kind: 'slip', surface: 'clips', clipId: hit.clip.id, startX: e.clientX, delta: 0, linked: !e.altKey, active: false };
    $('clips').classList.add('slipping');
  } else {
    drawTimeline();
    return true;
  }
  $('clips').setPointerCapture(e.pointerId);
  drawTimeline();
  return true;
}

/// The clip butted against `clip` at `edge`, which a roll at that cut trims with it.
function rollPair(clip, edge, trackIndex) {
  const clips = timeline.tracks[trackIndex].clips;
  const end = clip.startFrame + clip.durationFrames;
  if (edge === 'right') {
    const next = clips.find((c) => c.startFrame === end && c.id !== clip.id);
    return next ? { left: clip.id, right: next.id } : null;
  }
  const previous = clips.find((c) => c.startFrame + c.durationFrames === clip.startFrame && c.id !== clip.id);
  return previous ? { left: previous.id, right: clip.id } : null;
}

/// The empty span under the pointer between two clips on a track, as VideroCore's Timeline.gap finds it.
function gapAt(clientX, clientY) {
  const index = rowIndexAt(clientY);
  if (index < 0) return null;
  const f = frameAtX(clientX);
  const clips = timeline.tracks[index].clips;
  if (clips.some((c) => f >= c.startFrame && f < c.startFrame + c.durationFrames)) return null;
  const next = Math.min(...clips.map((c) => c.startFrame).filter((s) => s > f));
  if (!Number.isFinite(next)) return null;
  const previous = Math.max(0, ...clips.map((c) => c.startFrame + c.durationFrames).filter((end) => end <= f));
  return { trackIndex: index, start: previous, end: next };
}

function moveEditingPointer(e) {
  const d = editing.drag;
  if (!d || d.surface !== 'clips') {
    if (!drag && tool === 'trim') {
      const hit = clipHit(e.clientX, e.clientY);
      const edge = hit && trimEdgeAt(hit.localX, hit.width);
      $('clips').style.cursor = edge ? (rollPair(hit.clip, edge, hit.trackIndex) ? 'col-resize' : 'ew-resize') : '';
      return true;
    }
    return false;
  }
  if (d.kind === 'marquee') {
    d.current = { x: e.clientX, y: e.clientY };
    d.active ||= Math.hypot(d.current.x - d.origin.x, d.current.y - d.origin.y) >= DRAG_THRESHOLD;
    if (d.active) { editing.gap = null; selectInMarquee(d); }
    drawTimeline();
    return true;
  }
  const delta = Math.round((e.clientX - d.startX) / pxPerFrame);
  if (!d.active && Math.abs(e.clientX - d.startX) < DRAG_THRESHOLD) return true;
  d.active = true;
  if (delta === d.delta) return true;
  d.delta = delta;
  requestEditingPreview();
  return true;
}

function selectInMarquee(d) {
  const rect = $('clips').getBoundingClientRect();
  const x0 = Math.min(d.origin.x, d.current.x) - rect.left, x1 = Math.max(d.origin.x, d.current.x) - rect.left;
  const y0 = Math.min(d.origin.y, d.current.y) - rect.top, y1 = Math.max(d.origin.y, d.current.y) - rect.top;
  const picked = new Set(d.base);
  for (const { track, top, height } of trackRows(timeline)) {
    if (top + height < y0 || top > y1) continue;
    for (const clip of track.clips) {
      const left = clip.startFrame * pxPerFrame - scrollX, right = left + clip.durationFrames * pxPerFrame;
      if (right >= x0 && left <= x1) linkGroupOf(clip).forEach((id) => picked.add(id));
    }
  }
  selection = picked;
}

function endEditingPointer() {
  const d = editing.drag;
  if (!d || d.surface !== 'clips') return false;
  editing.drag = null;
  $('clips').classList.remove('slipping');
  if (d.kind === 'marquee') {
    if (d.active) editing.gap = null;
    drawTimeline();
    return true;
  }
  previewTimeline = null;
  const wasSlip = d.kind === 'slip';
  editing.slip = null;
  const applied = d.applied ?? d.delta;
  if (d.active && applied !== 0) {
    runEdit(editingRequest(d, false));
  } else {
    drawTimeline();
    if (wasSlip) requestFrame(frame);
  }
  return true;
}

function cancelEditingDrag() {
  const d = editing.drag;
  if (!d) return false;
  editing.drag = null;
  editing.slip = null;
  previewTimeline = null;
  $('clips').classList.remove('slipping');
  $('trackHeaders').classList.remove('reordering', 'resizing');
  drawTimeline();
  if (d.kind === 'slip') requestFrame(frame);
  return true;
}

function snapRequest(d) {
  return { pixelsPerFrame: pxPerFrame, playheadFrame: frame, snappedTo: d.snap?.snappedTo ?? null, probeOffset: d.snap?.probeOffset ?? 0 };
}

function editingRequest(d, preview) {
  const deltaFrames = preview ? d.delta : (d.applied ?? d.delta);
  switch (d.kind) {
    case 'slip': return { command: 'slip', clipId: d.clipId, deltaFrames, linked: d.linked, preview };
    case 'roll': return { command: 'roll', clipId: d.left, rightClipId: d.right, deltaFrames, linked: d.linked, preview, snap: preview ? snapRequest(d) : undefined };
    case 'reorder': return { command: 'reorderTrack', trackId: d.trackId, toIndex: d.toIndex, preview };
    case 'resize': return { command: 'setTrackHeight', trackId: d.trackId, height: d.height, preview };
    default: return null;
  }
}

async function requestEditingPreview() {
  editing.pending = true;
  if (editing.busy) return;
  editing.busy = true;
  try {
    while (editing.pending && editing.drag) {
      editing.pending = false;
      const d = editing.drag;
      const response = await engine({ timelineId: timeline.id, ...editingRequest(d, true) });
      if (editing.drag !== d) continue;
      d.applied = response.deltaFrames ?? d.delta;
      d.snap = response.snap;
      previewTimeline = response.previewTimeline ?? previewTimeline;
      if (response.slipPreview) showSlipTwoUp(response.slipPreview);
      drawTimeline();
    }
  } catch (error) {
    toast(error.message, true);
  } finally {
    editing.busy = false;
  }
}

/// The Mac's slip two-up: the clip's new first and last frame side by side in the viewer, live during the drag.
async function showSlipTwoUp(slip) {
  editing.slip = slip;
  const W = decodeWidth, H = decodeHeight;
  const gap = cssLength('--spacing-xxs') * (window.devicePixelRatio || 1);
  const even = (n) => Math.max(2, Math.round(n / 2) * 2);
  const paneW = even((W - gap) / 2), paneH = even(paneW * H / W);
  const load = (t) => (slip.path && t != null
    ? invoke('media_frame', { path: slip.path, t, width: paneW, height: paneH })
      .then((pixels) => createImageBitmap(new ImageData(new Uint8ClampedArray(pixels), paneW, paneH)))
      .catch(() => null)
    : Promise.resolve(null));
  const [start, end] = await Promise.all([load(slip.inSeconds), load(slip.outSeconds)]);
  if (editing.slip !== slip) { start?.close(); end?.close(); return; }
  const ctx = $('preview').getContext('2d');
  ctx.fillStyle = '#000';
  ctx.fillRect(0, 0, W, H);
  ctx.fillStyle = css('--slip-two-up-background');
  ctx.fillRect(0, 0, W, H);
  const top = (H - paneH) / 2;
  const dpr = window.devicePixelRatio || 1;
  ctx.font = `600 ${Math.round(11 * dpr)}px ${css('--font-ui')}`;
  ctx.textBaseline = 'top';
  [[start, 0, 'Start'], [end, paneW + gap, 'End']].forEach(([image, x, label]) => {
    if (image) { ctx.drawImage(image, x, top, paneW, paneH); image.close(); }
    ctx.fillStyle = css('--text-primary');
    ctx.fillText(label, x + 8 * dpr, top + 8 * dpr);
  });
}

// MARK: Drawing (called from editor.js)

/// Marks where a media drop will ripple-insert, or clears the mark with null.
function showMediaInsert(insertFrame) {
  if (editing.insertFrame === insertFrame) return;
  editing.insertFrame = insertFrame;
  drawTimeline();
}

function drawEditingOverlays(ctx, rows, width, height) {
  const x = (f) => f * pxPerFrame - scrollX;
  if (editing.range && editing.range.end > editing.range.start) {
    ctx.fillStyle = css('--timeline-range-fill');
    ctx.fillRect(x(editing.range.start), 0, (editing.range.end - editing.range.start) * pxPerFrame, height);
  }
  const gap = editing.gap, row = gap && rows[gap.trackIndex];
  if (row) {
    ctx.save();
    ctx.fillStyle = css('--timeline-gap-fill');
    ctx.strokeStyle = css('--timeline-gap-stroke');
    ctx.setLineDash([3, 3]);
    ctx.fillRect(x(gap.start), row.top + 2, (gap.end - gap.start) * pxPerFrame, row.height - 4);
    ctx.strokeRect(x(gap.start) + 0.5, row.top + 2.5, (gap.end - gap.start) * pxPerFrame - 1, row.height - 5);
    ctx.restore();
  }
  const d = editing.drag;
  if (d?.kind === 'marquee' && d.active) {
    const rect = $('clips').getBoundingClientRect();
    ctx.save();
    ctx.fillStyle = css('--timeline-marquee-fill');
    ctx.strokeStyle = css('--timeline-marquee-stroke');
    ctx.setLineDash([3, 3]);
    const left = Math.min(d.origin.x, d.current.x) - rect.left, top = Math.min(d.origin.y, d.current.y) - rect.top;
    const w = Math.abs(d.current.x - d.origin.x), h = Math.abs(d.current.y - d.origin.y);
    ctx.fillRect(left, top, w, h);
    ctx.strokeRect(left + 0.5, top + 0.5, w, h);
    ctx.restore();
  }
  if (editing.insertFrame != null) {
    ctx.strokeStyle = css('--timeline-insert-line');
    ctx.lineWidth = cssLength('--timeline-insert-line-width');
    ctx.beginPath(); ctx.moveTo(x(editing.insertFrame), 0); ctx.lineTo(x(editing.insertFrame), height); ctx.stroke();
  }
  if (drag?.active && drag.newTrackAt != null) {
    const committed = trackRows(timeline);
    const y = drag.newTrackAt < committed.length ? committed[drag.newTrackAt].top
      : (committed.length ? committed[committed.length - 1].top + committed[committed.length - 1].height : DROP_ZONE_HEIGHT);
    ctx.strokeStyle = css('--timeline-insert-line');
    ctx.lineWidth = cssLength('--timeline-insert-line-width');
    ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(width, y); ctx.stroke();
  }
}

function drawRangeOnRuler(ctx) {
  const range = editing.range;
  if (!range || range.end <= range.start) return;
  const x0 = range.start * pxPerFrame - scrollX, x1 = range.end * pxPerFrame - scrollX;
  ctx.fillStyle = css('--timeline-range-ruler-fill');
  ctx.fillRect(x0, 0, x1 - x0, RULER_HEIGHT);
  ctx.strokeStyle = css('--timeline-range-edge');
  ctx.lineWidth = cssLength('--border-width-medium');
  ctx.beginPath();
  for (const x of [x0, x1]) { ctx.moveTo(x, 0); ctx.lineTo(x, RULER_HEIGHT); }
  ctx.stroke();
}

// MARK: Ranges

function setRange(start, end) {
  editing.range = { start: Math.max(0, Math.min(start, end)), end: Math.max(0, Math.max(start, end)) };
  clearMarkerSelection();
  drawTimeline();
}

/// Shift-drag on the ruler selects a range; dragging an edge of the range adjusts it.
function beginRangePointer(e) {
  if (e.button !== 0) return false;
  const f = rulerFrameAt(e.clientX);
  const range = editing.range;
  const edgeHit = range && [range.start, range.end].find((edge) => Math.abs(edge * pxPerFrame - scrollX - (e.clientX - $('ruler').getBoundingClientRect().left)) <= 4);
  if (!e.shiftKey && edgeHit == null) return false;
  stop();
  const anchor = edgeHit == null ? f : (edgeHit === range.start ? range.end : range.start);
  editing.drag = { kind: 'range', surface: 'ruler', anchor };
  setRange(anchor, f);
  $('ruler').setPointerCapture(e.pointerId);
  return true;
}

$('ruler').addEventListener('pointermove', (e) => {
  if (editing.drag?.surface !== 'ruler') return;
  setRange(editing.drag.anchor, rulerFrameAt(e.clientX));
});
$('ruler').addEventListener('pointerup', () => {
  if (editing.drag?.surface !== 'ruler') return;
  editing.drag = null;
  if (editing.range && editing.range.end <= editing.range.start) editing.range = null;
  drawTimeline();
});

function markRange(edge) {
  const current = editing.range ?? { start: frame, end: frame };
  if (edge === 'start') setRange(frame, Math.max(frame, current.end)); else setRange(Math.min(current.start, frame), frame);
}

// MARK: Track headers

function headerHit(e) {
  const rect = $('trackHeaders').getBoundingClientRect();
  const x = e.clientX - rect.left, y = e.clientY - rect.top;
  const rows = trackRows();
  const zone = cssLength('--timeline-resize-zone');
  const resize = rows.findIndex((r) => Math.abs(y - (r.top + r.height)) <= zone);
  const index = rows.findIndex((r) => y >= r.top && y < r.top + r.height);
  return { x, y, rows, index, resize };
}

$('trackHeaders').addEventListener('pointerdown', (e) => {
  if (!timeline || e.button !== 0) return;
  closeMenu();
  const hit = headerHit(e);
  if (hit.resize >= 0) {
    const row = hit.rows[hit.resize];
    editing.drag = { kind: 'resize', surface: 'headers', trackId: row.track.id, startY: e.clientY, startHeight: row.height, height: row.height };
    $('trackHeaders').classList.add('resizing');
  } else if (hit.index < 0) {
    return;
  } else if (hit.x < 24) {
    editing.drag = { kind: 'reorder', surface: 'headers', trackId: hit.rows[hit.index].track.id, from: hit.index, toIndex: hit.index };
    $('trackHeaders').classList.add('reordering');
  } else {
    const track = hit.rows[hit.index].track;
    const iconAt = (offset) => hit.x >= HEADER_WIDTH - offset - 2 && hit.x <= HEADER_WIDTH - offset + 13;
    if (iconAt(20)) runEdit({ command: 'setTrackFlag', trackId: track.id, flag: track.type === 'audio' ? 'muted' : 'hidden' });
    else if (iconAt(38)) runEdit({ command: 'setTrackFlag', trackId: track.id, flag: 'syncLocked' });
    return;
  }
  stop();
  $('trackHeaders').setPointerCapture(e.pointerId);
});

$('trackHeaders').addEventListener('pointermove', (e) => {
  const d = editing.drag;
  if (!timeline || d?.surface !== 'headers') {
    if (timeline && !d) {
      const hit = headerHit(e);
      $('trackHeaders').style.cursor = hit.resize >= 0 ? 'ns-resize' : hit.index >= 0 && hit.x < 24 ? 'grab' : '';
    }
    return;
  }
  if (d.kind === 'resize') {
    const height = Math.round(d.startHeight + e.clientY - d.startY);
    if (height === d.height) return;
    d.height = height;
  } else {
    const rows = trackRows(timeline);
    const y = e.clientY - $('trackHeaders').getBoundingClientRect().top;
    const index = y < (rows[0]?.top ?? 0) ? 0 : rows.findIndex((r) => y >= r.top && y < r.top + r.height);
    const toIndex = index < 0 ? rows.length - 1 : index;
    if (toIndex === d.toIndex) return;
    d.toIndex = toIndex;
  }
  d.active = true;
  requestEditingPreview();
});

$('trackHeaders').addEventListener('pointerup', () => {
  const d = editing.drag;
  if (d?.surface !== 'headers') return;
  editing.drag = null;
  previewTimeline = null;
  $('trackHeaders').classList.remove('reordering', 'resizing');
  const changed = d.kind === 'resize' ? d.height !== d.startHeight : d.toIndex !== d.from;
  if (d.active && changed) runEdit(editingRequest(d, false)); else drawTimeline();
});

$('trackHeaders').addEventListener('dblclick', (e) => {
  const hit = timeline && headerHit(e);
  if (hit && hit.index >= 0 && hit.resize < 0 && hit.x >= 24 && hit.x < HEADER_WIDTH - 60) renameTrack(hit.rows[hit.index]);
});

$('trackHeaders').addEventListener('contextmenu', (e) => {
  e.preventDefault();
  const hit = timeline && headerHit(e);
  if (!hit || hit.index < 0) return;
  const row = hit.rows[hit.index], track = row.track;
  showMenu(e.clientX, e.clientY, [
    { label: 'Rename Track', action: () => renameTrack(row) },
    { separator: true },
    { label: 'Select All Clips on Track', disabled: !track.clips.length, action: () => { selection = new Set(track.clips.map((c) => c.id)); drawTimeline(); } },
    { separator: true },
    { label: 'Add Video Track', action: () => runEdit({ command: 'addTrack', type: 'video', trackIndex: track.type === 'audio' ? undefined : hit.index }) },
    { label: 'Add Audio Track', action: () => runEdit({ command: 'addTrack', type: 'audio', trackIndex: track.type === 'audio' ? hit.index + 1 : undefined }) },
    { label: 'Delete Track', action: () => runEdit({ command: 'removeTracks', trackIds: [track.id] }) },
  ]);
});

function renameTrack(row) {
  const rect = $('trackHeaders').getBoundingClientRect();
  inlineRename({ left: rect.left + 26, top: rect.top + row.top + row.height / 2 - cssLength('--field-min-height') / 2, width: HEADER_WIDTH - 90 },
    row.track.name ?? '', (name) => runEdit({ command: 'renameTrack', trackId: row.track.id, name }));
}

/// A text field over the thing being renamed: Enter or clicking away commits, Escape cancels.
function inlineRename(place, value, commit, host = document.body) {
  const input = document.createElement('input');
  input.className = 'value-input inline-rename';
  input.value = value;
  input.spellcheck = false;
  if (place) Object.assign(input.style, { left: `${place.left}px`, top: `${place.top}px`, width: `${place.width}px` });
  let done = false;
  const finish = (save) => {
    if (done) return;
    done = true;
    input.remove();
    if (save && input.value !== value) commit(input.value);
    else renderTimelineTabs();
  };
  input.addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Enter') finish(true);
    if (e.key === 'Escape') finish(false);
  });
  input.addEventListener('blur', () => finish(true));
  input.addEventListener('pointerdown', (e) => e.stopPropagation());
  host.appendChild(input);
  input.focus();
  input.select();
}

// MARK: Timeline tabs (decorated from editor.js)

function decorateTimelineTab(tab, t) {
  tab.onpointerdown = (e) => appDrag.begin(e, () => ({ timelineIds: [t.id] }), t.name);
  tab.ondblclick = () => renameTimeline(tab, t);
  tab.oncontextmenu = (e) => {
    e.preventDefault();
    const open = project.openTimelineIds ?? [];
    const front = timeline;
    showMenu(e.clientX, e.clientY, [
      { label: 'Rename', action: () => renameTimeline(tab, t) },
      { label: 'Duplicate', action: () => runEdit({ command: 'duplicateTimeline', targetId: t.id }) },
      { separator: true },
      { label: 'Close Tab', disabled: open.length < 2, action: () => tabCommand({ command: 'closeTimelineTab', targetId: t.id }) },
      { label: 'Close Other Tabs', disabled: open.length < 2, action: () => tabCommand({ command: 'closeOtherTimelineTabs', targetId: t.id }) },
      { separator: true },
      { label: `Nest in “${front.name}” at Playhead`, disabled: t.id === front.id,
        action: () => editAndSelect({ command: 'nestTimeline', targetId: t.id, frame }) },
      { separator: true },
      { label: 'Delete Timeline', disabled: project.timelines.length < 2, action: () => runEdit({ command: 'deleteTimeline', targetId: t.id }) },
    ]);
  };
}

function renameTimeline(tab, t) {
  const rect = tab.getBoundingClientRect();
  inlineRename({ left: rect.left, top: rect.top + (rect.height - cssLength('--field-min-height')) / 2, width: Math.max(rect.width, 120) },
    t.name, (name) => runEdit({ command: 'renameTimeline', targetId: t.id, name }).then(() => renderTimelineTabs()));
}

$('newTimelineButton').onclick = () => runEdit({ command: 'newTimeline' });
$('timelineTabsMenu').onclick = (e) => {
  if (!timeline) return;
  const rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, [
    { label: 'Show All Tabs', action: () => tabCommand({ command: 'openAllTimelineTabs' }) },
    { label: 'Close All Tabs', disabled: (project.openTimelineIds ?? []).length < 2,
      action: () => tabCommand({ command: 'closeOtherTimelineTabs', targetId: timeline.id }) },
  ]);
};

// Dropping a timeline tab or tile on the tracks nests that timeline there, as on the Mac.
appDrag.target('#clips', {
  accepts: (p) => Boolean(timeline && p.timelineIds?.length && !p.mediaIds?.length && !p.files),
  drop: (e, p) => {
    const index = rowIndexAt(e.clientY);
    editAndSelect({ command: 'nestTimeline', targetId: p.timelineIds[0], frame: frameAtX(e.clientX), trackIndex: index >= 0 ? index : undefined });
  },
});

$('clips').addEventListener('dblclick', (e) => {
  const hit = timeline && clipHit(e.clientX, e.clientY);
  if (hit) openNested(hit.clip);
});

// MARK: Context menus

function closeMenu() {
  editing.menu?.remove();
  editing.menu = null;
}

/// A menu at the pointer; items are { label, action, disabled, checked, submenu: [items] } or { separator: true }.
function showMenu(clientX, clientY, items) {
  closeMenu();
  editing.menu = document.createElement('div');
  editing.menu.className = 'menu-layer';
  document.body.appendChild(editing.menu);
  menuPanel(clientX, clientY, items, 0);
}

function menuPanel(clientX, clientY, items, depth) {
  for (const open of [...editing.menu.children].slice(depth)) open.remove();
  const menu = document.createElement('div');
  menu.className = 'menu context-menu';
  menu.setAttribute('role', 'menu');
  for (const item of items) {
    if (item.separator) {
      if (menu.lastChild && !menu.lastChild.classList.contains('menu-separator')) menu.appendChild(Object.assign(document.createElement('div'), { className: 'menu-separator' }));
      continue;
    }
    const button = document.createElement('button');
    button.className = `menu-item${item.submenu ? ' has-submenu' : ''}`;
    button.setAttribute('role', item.checked === undefined ? 'menuitem' : 'menuitemcheckbox');
    if (item.checked !== undefined) button.setAttribute('aria-checked', String(item.checked));
    button.textContent = item.label;
    button.disabled = Boolean(item.disabled) || (item.submenu && !item.submenu.some((i) => !i.separator));
    const openSubmenu = () => {
      const rect = button.getBoundingClientRect();
      menuPanel(rect.right, rect.top, item.submenu, depth + 1);
    };
    button.onpointerenter = () => (item.submenu ? openSubmenu() : menuPanel(0, 0, [], depth + 1));
    button.onclick = () => {
      if (item.submenu) { openSubmenu(); return; }
      closeMenu();
      item.action();
    };
    menu.appendChild(button);
  }
  if (menu.lastChild?.classList.contains('menu-separator')) menu.lastChild.remove();
  if (!items.length) return;
  editing.menu.appendChild(menu);
  const box = menu.getBoundingClientRect();
  menu.style.left = `${Math.min(clientX, innerWidth - box.width - 4)}px`;
  menu.style.top = `${Math.min(clientY, innerHeight - box.height - 4)}px`;
}

document.addEventListener('pointerdown', (e) => { if (editing.menu && !editing.menu.contains(e.target)) closeMenu(); }, true);
window.addEventListener('blur', closeMenu);

$('clips').addEventListener('contextmenu', async (e) => {
  e.preventDefault();
  if (!timeline) return;
  stop();
  const hit = clipHit(e.clientX, e.clientY);
  const atFrame = frameAtX(e.clientX), row = rowIndexAt(e.clientY);
  const range = editing.range;
  if (range && range.end > range.start && atFrame >= range.start && atFrame < range.end && !hit) {
    showMenu(e.clientX, e.clientY, [
      { label: 'Lift Range', action: () => deleteRange(false) },
      { label: 'Ripple Delete Range', action: () => deleteRange(true) },
      { separator: true },
      { label: 'Clear Range', action: () => { editing.range = null; drawTimeline(); } },
    ]);
    return;
  }
  if (!hit) {
    editing.gap = gapAt(e.clientX, e.clientY);
    drawTimeline();
    showMenu(e.clientX, e.clientY, [
      { label: 'Paste', disabled: !editing.clipboard, action: () => paste(atFrame, row >= 0 ? row : undefined) },
      { label: 'Ripple Delete Gap', disabled: !editing.gap, action: rippleDeleteSelection },
    ]);
    return;
  }
  if (!selection.has(hit.clip.id)) selection = new Set(linkGroupOf(hit.clip));
  editing.gap = null;
  drawTimeline();
  const picked = selectedIds().map(clipById);
  const kinds = new Set(picked.map((c) => c.mediaType));
  const linkedTogether = picked.every((c) => c.linkedClipIds.length && picked.every((o) => o === c || c.linkedClipIds.includes(o.id)));
  const group = linkGroupOf(hit.clip);
  const singleLinkGroup = picked.length === group.length && group.every((id) => selection.has(id));
  const settingsTargets = await clipSettingsTargets(hit.clip);
  const nestItems = hit.clip.sourceClipType === 'sequence' ? [
    { label: 'Open Timeline', action: () => openNested(hit.clip) },
    ...(singleLinkGroup ? [{ label: 'Decompose Nested Timeline', action: () => decomposeNest(hit.clip) }] : []),
  ] : [];
  showMenu(e.clientX, e.clientY, [
    { label: 'Select Forward on Track', action: () => selectForward(false) },
    { label: 'Select Forward on All Tracks', action: () => selectForward(true) },
    { separator: true },
    { label: 'Cut', action: () => copySelection(true) },
    { label: 'Copy', action: () => copySelection(false) },
    { label: 'Paste', disabled: !editing.clipboard, action: () => paste(atFrame, row) },
    ...(settingsTargets.length ? [{ label: 'Paste Settings', action: () => pasteClipSettings(settingsTargets) }] : []),
    { separator: true },
    { label: 'Link', disabled: kinds.size < 2 || linkedTogether, action: () => runEdit({ command: 'linkClips', clipIds: selectedIds() }) },
    { label: 'Unlink', disabled: !picked.some((c) => c.linkedClipIds.length), action: () => runEdit({ command: 'unlinkClips', clipIds: selectedIds() }) },
    { separator: true },
    { label: 'Create Nested Timeline', action: nestSelection },
    ...nestItems,
    { separator: true },
    { label: 'Ripple Delete', action: rippleDeleteSelection },
    { label: 'Delete', action: deleteSelection },
  ]);
});

/// The selected clips Paste Settings would change from a right-click on `clip`; none when the clipboard has no source for it.
async function clipSettingsTargets(clip) {
  if (!editing.clipboard) return [];
  try {
    const response = await engine({ command: 'clipSettingsTargets', timelineId: timeline.id, clipboard: editing.clipboard, clipId: clip.id, clipIds: selectedIds() });
    return response.clipIds ?? [];
  } catch (error) {
    toast(error.message, true);
    return [];
  }
}

function pasteClipSettings(clipIds) {
  if (editing.clipboard) runEdit({ command: 'pasteClipSettings', clipboard: editing.clipboard, clipIds });
}

async function decomposeNest(clip) {
  const response = await runEdit({ command: 'decomposeNest', clipId: clip.id });
  if (response?.message) toast(response.message);
}

// MARK: Speed (inspector Playback group, as on the Mac)

const SPEED_RANGE = [0.25, 4];

function retimableClips(clips) {
  return clips.filter((c) => ['video', 'audio'].includes(c.mediaType) && c.sourceClipType !== 'sequence');
}

/// Called from showInspector with the selected clips; hides the row when none can change speed.
function showSpeedField(clips) {
  const input = $('propSpeed');
  const retimable = retimableClips(clips);
  input.closest('.row').hidden = retimable.length === 0;
  const shown = retimable.map((c) => c.speed.toFixed(2));
  input.dataset.shown = shown.every((v) => v === shown[0]) ? (shown[0] ?? '') : '—';
  if (document.activeElement !== input) input.value = input.dataset.shown;
}

async function commitSpeed() {
  const input = $('propSpeed');
  const typed = Number(input.value.trim().replace(/x$/i, ''));
  const clips = retimableClips(selectedIds().map(clipById));
  if (!clips.length || input.value.trim() === '' || !Number.isFinite(typed)) { input.value = input.dataset.shown; return; }
  const speed = Math.min(SPEED_RANGE[1], Math.max(SPEED_RANGE[0], typed));
  await runEdit({ command: 'setSpeed', clipIds: clips.map((c) => c.id), speed });
  inspectorKey = '';
  syncInspector();
}

$('propSpeed').addEventListener('change', commitSpeed);
$('propSpeed').addEventListener('focus', () => $('propSpeed').select());
$('propSpeed').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') $('propSpeed').blur();
  if (e.key === 'Escape') { $('propSpeed').value = $('propSpeed').dataset.shown; $('propSpeed').blur(); }
});

// MARK: Toolbar and shortcuts

$('toolTrim').onclick = () => setTool('trim');
$('splitButton').onclick = () => splitAtPlayhead();
$('trimStartButton').onclick = () => trimToPlayhead('left');
$('trimEndButton').onclick = () => trimToPlayhead('right');

/// The Mac's timeline shortcuts (Help > Keyboard Shortcuts), with Ctrl for Cmd. Returns true when it handled the key.
function handleEditingKey(e) {
  const command = e.metaKey || e.ctrlKey, key = e.key.toLowerCase();
  if (e.key === 'Escape') {
    closeMenu();
    if (cancelEditingDrag()) return true;
    selection = new Set();
    editing.range = null;
    editing.gap = null;
    clearMarkerSelection();
    setTool('select');
    drawTimeline();
    return true;
  }
  if (e.altKey) return false;
  if (command && !e.shiftKey) {
    const actions = {
      c: () => copySelection(false),
      x: () => copySelection(true),
      v: () => paste(),
      a: () => { selection = new Set(allClips().map((c) => c.id)); drawTimeline(); },
    };
    if (!actions[key]) return false;
    e.preventDefault();
    actions[key]();
    return true;
  }
  if (command) return false;
  if (e.key === 'Backspace' || e.key === 'Delete') {
    if (editing.range && editing.range.end > editing.range.start) { e.preventDefault(); deleteRange(e.shiftKey); return true; }
    if (e.shiftKey) { e.preventDefault(); rippleDeleteSelection(); return true; }
    return false;
  }
  if (e.key === 'Tab') { e.preventDefault(); switchOpenTimeline(e.shiftKey ? -1 : 1); return true; }
  const actions = {
    v: () => setTool('select'),
    c: () => setTool('razor'),
    t: () => setTool('trim'),
    a: () => selectForward(e.shiftKey),
    q: () => trimToPlayhead('left'),
    '[': () => trimToPlayhead('left'),
    w: () => trimToPlayhead('right'),
    ']': () => trimToPlayhead('right'),
    i: () => markRange('start'),
    o: () => markRange('end'),
  };
  if (!actions[key] || (e.shiftKey && key !== 'a')) return false;
  e.preventDefault();
  actions[key]();
  return true;
}
