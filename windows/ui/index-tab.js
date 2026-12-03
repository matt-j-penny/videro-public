// Visual search ("Moments") is not on Windows yet; it would join Transcript and Markers in INDEX_MODES.
const INDEX_MODES = [['transcript', 'Transcript'], ['markers', 'Markers']];
const MARKER_STATUSES = [['open', 'Open'], ['review', 'Review'], ['resolved', 'Resolved']];
const MAX_MARKER_THUMBNAILS = 120;

const indexTab = {
  mode: 'transcript',
  // 'automatic', 'transcript', or a caption group id, as the Mac's TranscriptIndexSource.
  source: 'automatic',
  reply: null, needed: [], stale: true, loadSeq: 0, jumpPending: false,
  transcribeSeq: 0, transcribing: false, note: null,
  query: '', searchOpen: false, statusFilter: null,
  transcriptRows: [], markerRows: new Map(),
  thumbnails: new Map(), thumbnailQueue: [], thumbnailBusy: false,
  colorPopover: null,
};

const indexQuery = () => indexTab.query.trim();
const indexMatches = (text) => !indexQuery() || text.toLocaleLowerCase().includes(indexQuery().toLocaleLowerCase());
const indexVisible = () => !$('indexSection').hidden;

// MARK: Lifecycle

function indexProjectOpened() {
  Object.assign(indexTab, { mode: 'transcript', source: 'automatic', reply: null, needed: [], stale: true, note: null, transcribing: false });
  indexTab.loadSeq++;
  indexTab.transcribeSeq++;
  resetIndexSearch();
}

/// Entering the tab starts with search closed, as the Mac's browsers do.
function showIndexTab() {
  resetIndexSearch();
  renderIndex();
  if (indexTab.stale) loadIndexTranscript();
}

/// After an edit or a timeline switch; a switch goes back to the automatic source, as on the Mac.
function indexTimelineChanged(switched) {
  if (switched) { indexTab.source = 'automatic'; indexTab.note = null; }
  indexTab.stale = true;
  if (!indexVisible()) return;
  renderIndex();
  loadIndexTranscript();
}

async function loadIndexTranscript() {
  if (!timeline) return;
  const seq = ++indexTab.loadSeq, timelineId = timeline.id;
  try {
    const response = await engine({ command: 'timelineTranscript', timelineId, transcriptDirectory: await transcriptDirectory(), frame });
    if (seq !== indexTab.loadSeq || timeline?.id !== timelineId) return;
    indexTab.reply = { timelineId, ...response.transcriptIndex };
    indexTab.needed = response.transcriptsNeeded ?? [];
    indexTab.stale = false;
  } catch (error) {
    if (seq !== indexTab.loadSeq) return;
    indexTab.note = engineMessage(error);
  }
  if (indexVisible()) renderIndex();
}

// MARK: Transcript source

function displayedTranscript() {
  const reply = indexTab.reply;
  if (!reply || reply.timelineId !== timeline?.id) return null;
  if (indexTab.source === 'automatic') return reply.transcript ?? reply.captions[0] ?? null;
  if (indexTab.source === 'transcript') return reply.transcript;
  return reply.captions.find((c) => c.captionGroupId === indexTab.source) ?? null;
}

const captionLabel = (doc) => (doc?.trackDesignation ? `Caption ${doc.trackDesignation}` : 'Transcript');

function showSourceMenu(e) {
  const doc = displayedTranscript(), rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, [
    { label: 'Transcript', checked: !doc?.captionGroupId, action: () => setIndexSource('transcript') },
    { separator: true },
    ...indexTab.reply.captions.map((c) => ({
      label: captionLabel(c), checked: doc?.captionGroupId === c.captionGroupId, action: () => setIndexSource(c.captionGroupId),
    })),
  ]);
}

function setIndexSource(source) {
  indexTab.source = source;
  indexTab.note = null;
  renderIndex();
}

// MARK: Rendering

function renderIndex() {
  closeIndexColorPopover();
  for (const button of document.querySelectorAll('[data-index-mode]')) button.classList.toggle('active', button.dataset.indexMode === indexTab.mode);
  const transcriptMode = indexTab.mode === 'transcript', doc = transcriptMode ? displayedTranscript() : null;
  const captions = indexTab.reply?.timelineId === timeline?.id ? indexTab.reply.captions : [];
  $('indexSource').hidden = !transcriptMode || !captions.length;
  $('indexSource').textContent = captionLabel(doc);
  $('indexJump').hidden = !transcriptMode || !doc;
  $('indexStatusFilter').hidden = transcriptMode;
  $('indexStatusFilter').style.color = indexTab.statusFilter ? `var(--marker-status-${indexTab.statusFilter})` : '';
  const body = $('indexBody');
  if (!timeline) { body.replaceChildren(); return; }
  if (!transcriptMode) { renderMarkerRows(body); return; }
  indexTab.markerRows.clear();
  body.replaceChildren(...(doc ? transcriptRows(doc) : [transcribePanel()]));
  syncIndexPlayhead();
  if (indexTab.jumpPending && doc) {
    indexTab.jumpPending = false;
    const row = doc.currentRowId && body.querySelector(`[data-row-id="${CSS.escape(doc.currentRowId)}"]`);
    row?.scrollIntoView({ block: 'center', behavior: 'smooth' });
  }
}

function transcriptRows(doc) {
  const rows = doc.rows.filter((row) => indexMatches(row.text));
  indexTab.transcriptRows = rows;
  if (!rows.length) return [el('div', 'index-message', `No matches for “${indexQuery()}”`)];
  return rows.map((row) => {
    const item = el('div', 'index-row transcript-row');
    item.dataset.rowId = row.id;
    item.title = row.text;
    item.append(el('span', 'index-row-time', row.timecode), el('span', 'index-row-duration', row.durationLabel ?? ''),
      el('span', 'index-row-text', row.text));
    item.onclick = () => selectTranscriptRow(row);
    Object.assign(row, { element: item, playing: false, selected: false });
    return item;
  });
}

/// Selects the row's clip with its linked partners and moves the playhead to the phrase, as the Mac does.
function selectTranscriptRow(row) {
  const clip = timeline.tracks.flatMap((t) => t.clips).find((c) => c.id === row.clipId);
  selection = new Set(clip ? [clip.id, ...clip.linkedClipIds] : []);
  editing.gap = null;
  editing.range = null;
  clearMarkerSelection();
  stop();
  requestFrame(row.startFrame);
  keepPlayheadVisible();
  drawTimeline();
}

/// The Mac shows the transcript-only Captions panel when there is no transcript: the source, and Transcribe.
function transcribePanel() {
  const reply = indexTab.reply?.timelineId === timeline.id ? indexTab.reply : null;
  const panel = el('div', 'index-transcribe');
  const source = el('div', 'index-transcribe-row');
  source.append(el('span', 'row-label', 'Source'), el('span', 'value-field', reply && !reply.hasSpeechSource ? 'No audio' : 'Auto'));
  const footer = el('div', 'index-transcribe-footer');
  footer.append(el('span', 'index-transcribe-note', (speechModel.status ? speechModelNote() : indexTab.note) ?? ''));
  if (speechModel.status) {
    footer.append(speechModelButton());
  } else {
    const button = el('button', 'capsule small prominent', 'Transcribe');
    button.disabled = indexTab.transcribing || !reply?.hasSpeechSource;
    button.onclick = transcribeTimeline;
    footer.append(button);
  }
  panel.append(source, footer);
  if (indexTab.transcribing) {
    const overlay = el('div', 'index-transcribing');
    overlay.append(el('span', 'library-spinner'), el('span', '', 'Transcribing…'));
    panel.append(overlay);
  }
  return panel;
}

/// Transcribes the files the timeline's speech needs into the cache, then shows the transcript.
async function transcribeTimeline() {
  const seq = ++indexTab.transcribeSeq, timelineId = timeline.id;
  Object.assign(indexTab, { transcribing: true, note: null });
  renderIndex();
  try {
    if (await transcribeJobs(indexTab.needed) && seq === indexTab.transcribeSeq && timeline?.id === timelineId) {
      await loadIndexTranscript();
      if (indexTab.reply?.transcript?.rows.length) indexTab.source = 'transcript';
      else indexTab.note = 'No speech detected.';
    }
  } catch (error) {
    if (seq === indexTab.transcribeSeq) indexTab.note = String(error.message ?? error);
  } finally {
    if (seq === indexTab.transcribeSeq) indexTab.transcribing = false;
  }
  if (indexVisible()) renderIndex();
}

// MARK: Speech model, shared with the Captions tab

/// The on-device speech model's state while it is missing: notInstalled, downloading with a fraction, or failed.
const speechModel = { status: null, listeners: [] };

/// Transcribes `jobs` into the app's transcript cache; false when the speech model has to be downloaded first.
async function transcribeJobs(jobs) {
  try {
    if (jobs.length) await invoke('transcribe_to_cache', { jobs });
    return true;
  } catch (error) {
    if (!String(error.message ?? error).startsWith('model_not_installed')) throw error;
    setSpeechModel({ state: 'notInstalled' });
    return false;
  }
}

function setSpeechModel(status) {
  speechModel.status = status;
  for (const listener of speechModel.listeners) listener();
}

function speechModelNote() {
  const model = speechModel.status;
  return model.state === 'downloading' ? `Downloading the speech model… ${Math.round(model.fraction * 100)}%`
    : model.state === 'failed' ? `The speech model didn’t download: ${model.message}` : 'Transcripts need the on-device speech model (490 MB).';
}

/// Download, or Cancel while downloading.
function speechModelButton() {
  const button = el('button', 'capsule small prominent', speechModel.status.state === 'downloading' ? 'Cancel' : 'Download');
  button.onclick = downloadSpeechModel;
  return button;
}

async function downloadSpeechModel() {
  if (speechModel.status?.state === 'downloading') { invoke('transcription_model_cancel'); return; }
  setSpeechModel({ state: 'downloading', fraction: 0 });
  try {
    const status = await invoke('transcription_model_install');
    setSpeechModel(status.state === 'installed' ? null : status);
  } catch (error) {
    setSpeechModel(String(error).startsWith('cancelled') ? { state: 'notInstalled' } : { state: 'failed', message: String(error) });
  }
}

window.__TAURI__.event.listen('transcription-model-progress', ({ payload }) => {
  if (speechModel.status?.state === 'downloading' && payload.state === 'downloading') setSpeechModel(payload);
});

speechModel.listeners.push(() => { if (indexVisible() && indexTab.mode === 'transcript') renderIndex(); });

/// Called on every playhead redraw: lights the phrase under the playhead and follows the timeline selection.
function syncIndexPlayhead() {
  if (!timeline || !indexVisible()) return;
  if (indexTab.mode === 'transcript') {
    for (const row of indexTab.transcriptRows) {
      const playing = row.startFrame <= frame && frame < row.endFrame, selected = selection.has(row.clipId);
      if (row.playing !== playing) { row.playing = playing; row.element.classList.toggle('current', playing); }
      if (row.selected !== selected) { row.selected = selected; row.element.classList.toggle('selected', selected); }
    }
    const doc = displayedTranscript();
    $('indexJump').disabled = !doc?.rows.some((row) => row.startFrame <= frame && frame < row.endFrame);
  } else {
    for (const [id, row] of indexTab.markerRows) row.element.classList.toggle('selected', markerState.selection.has(id));
  }
}

/// Jump to Playhead: clears the search and scrolls to the phrase the engine finds at the playhead.
$('indexJump').onclick = () => {
  resetIndexSearch();
  indexTab.jumpPending = true;
  loadIndexTranscript();
};

// MARK: Markers

function renderMarkerRows(body) {
  indexTab.transcriptRows = [];
  const all = timeline.markers ?? [];
  if (!all.length) {
    indexTab.markerRows.clear();
    const empty = el('div', 'index-empty');
    empty.innerHTML = '<svg width="10" height="12" viewBox="0 0 10 12"><path d="M0 0H10V7L5 12L0 7Z" fill="currentColor"/></svg>';
    empty.append(el('strong', '', 'No markers'), el('span', '', 'Press M in the timeline to add a marker.'));
    body.replaceChildren(empty);
    return;
  }
  const shown = all.filter((m) => (!indexTab.statusFilter || m.status === indexTab.statusFilter) && (indexMatches(m.name) || indexMatches(m.comment)));
  if (!shown.length) {
    indexTab.markerRows.clear();
    body.replaceChildren(el('div', 'index-message', indexQuery() ? `No matches for “${indexQuery()}”` : 'No markers match this filter.'));
    return;
  }
  const rows = new Map(shown.map((m) => [m.id, indexTab.markerRows.get(m.id) ?? markerRow(m.id)]));
  indexTab.markerRows = rows;
  for (const m of shown) rows.get(m.id).update(m);
  const elements = [...rows.values()].map((row) => row.element);
  // Re-adding a focused comment would blur it and commit it mid-edit, so the rows stay put unless the order changed.
  if (elements.length !== body.children.length || elements.some((element, i) => body.children[i] !== element)) body.replaceChildren(...elements);
  syncIndexPlayhead();
}

const currentMarker = (id) => timeline?.markers.find((m) => m.id === id);
const statusColor = (status) => `var(--marker-status-${status})`;

/// One marker: its frame, flag colour, name, time, duration, status, delete and comment, each change one undo step.
function markerRow(id) {
  const element = el('div', 'index-row marker-row');
  const thumb = el('canvas', 'index-marker-thumb');
  const main = el('div', 'index-marker-main');
  const top = el('div', 'index-marker-top');
  const flag = el('button', 'index-marker-flag');
  flag.title = 'Color';
  const name = el('span', 'index-marker-name');
  const time = Object.assign(el('input', 'index-marker-field time'), { spellcheck: false, title: 'Time' });
  const duration = Object.assign(el('input', 'index-marker-field duration'), { spellcheck: false, title: 'Duration' });
  const status = el('button', 'index-marker-status');
  status.append(el('span', 'index-status-dot'));
  const remove = el('button', 'icon-button small index-marker-delete');
  remove.title = 'Delete Marker';
  remove.innerHTML = iconSVG('trash', 11);
  top.append(flag, name, time, duration, status, remove);
  const comment = Object.assign(el('textarea', 'index-marker-comment'), { rows: 2, placeholder: 'Add a comment', spellcheck: false });
  comment.setAttribute('aria-label', 'Comments');
  main.append(top, comment);
  element.append(thumb, main);

  const row = { element, marker: null, baseline: '', removing: false, timeKey: null };
  const fps = () => timeline.fps;
  const showDuration = (frames) => { duration.value = frames === 0 ? '-' : `${(frames / fps()).toFixed(1)}s`; };
  const showTime = (frames) => {
    row.timeKey = `${fps()}:${frames}`;
    const cached = timecodeCache.get(row.timeKey);
    if (cached) { time.value = cached; return; }
    const key = row.timeKey;
    engine({ command: 'timecodes', fps: fps(), frames: [frames] }).then(({ timecodes }) => {
      timecodeCache.set(key, timecodes[0]);
      if (row.timeKey === key && document.activeElement !== time) time.value = timecodes[0];
    }).catch((error) => toast(error.message, true));
  };

  row.update = (marker) => {
    const moved = row.marker?.startFrame !== marker.startFrame;
    row.marker = marker;
    flag.innerHTML = `<svg width="10" height="12" viewBox="0 0 10 12"><path d="M0 0H10V7L5 12L0 7Z" fill="${rgbaCSS(marker.color)}"/></svg>`;
    name.textContent = marker.name;
    name.title = marker.name;
    status.style.color = statusColor(marker.status);
    status.title = `Status: ${MARKER_STATUSES.find(([s]) => s === marker.status)[1]}`;
    if (document.activeElement !== time) showTime(marker.startFrame);
    if (document.activeElement !== duration) showDuration(marker.durationFrames);
    if (document.activeElement !== comment) { comment.value = marker.comment; row.baseline = marker.comment; }
    comment.title = marker.comment;
    if (moved || thumb.dataset.generation !== String(editGeneration)) drawMarkerThumbnail(thumb, marker.startFrame);
  };

  const select = (seek) => {
    const marker = currentMarker(id);
    if (!marker) return;
    markerState.selection = new Set([id]);
    selection = new Set();
    editing.gap = null;
    editing.range = null;
    if (seek) { stop(); requestFrame(marker.startFrame); keepPlayheadVisible(); }
    drawTimeline();
  };
  element.addEventListener('click', (e) => { if (!e.target.closest('button, input, textarea')) select(true); });

  flag.onclick = (e) => { e.stopPropagation(); select(false); openIndexColorPopover(flag, id); };
  status.onclick = () => {
    const rect = status.getBoundingClientRect(), marker = currentMarker(id);
    showMenu(rect.left, rect.bottom + 4, MARKER_STATUSES.map(([value, label]) => ({
      label, checked: marker?.status === value, action: () => changeIndexMarker(id, 'status', (m) => { m.status = value; }),
    })));
  };
  remove.onclick = () => {
    row.removing = true;
    markerEdit({ command: 'deleteMarkers', markerIds: [id] }, "Couldn't delete marker.").then((response) => { if (!response) row.removing = false; });
  };

  for (const [input, key, change, show, parse] of [
    [time, 'startFrame', 'time', showTime, async (text) => (await engine({ command: 'parseTimecodes', fps: fps(), texts: [text] })).frames[0]],
    [duration, 'durationFrames', 'duration', showDuration, (text) => {
      const seconds = parseFloat(text);
      return Number.isFinite(seconds) && seconds >= 0 ? Math.round(seconds * fps()) : null;
    }],
  ]) {
    let scrubbed = null;
    scrubFrameField(input, () => { select(false); return row.marker[key]; }, (value) => {
      scrubbed = value;
      markerState.panelPreview = { ...row.marker, [key]: value };
      show(value);
      drawPlayhead();
    }, (moved) => {
      markerState.panelPreview = null;
      drawPlayhead();
      if (moved && scrubbed !== row.marker[key]) changeIndexMarker(id, change, (m) => { m[key] = scrubbed; });
      else show(row.marker[key]);
      scrubbed = null;
    });
    input.addEventListener('change', async () => {
      let value = null;
      try { value = await parse(input.value.trim()); } catch (error) { toast(error.message, true); }
      if (value == null || value === row.marker[key]) { show(row.marker[key]); return; }
      changeIndexMarker(id, change, (m) => { m[key] = value; });
    });
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') input.blur();
      if (e.key === 'Escape') { show(row.marker[key]); input.blur(); }
    });
    input.addEventListener('blur', () => { if (input.value === '') show(row.marker[key]); });
  }

  const syncComment = () => {
    const marker = currentMarker(id) ?? row.marker;
    comment.value = marker.comment;
    row.baseline = marker.comment;
  };
  const commitComment = () => {
    const current = currentMarker(id);
    if (!current) return;
    if (current.comment !== row.baseline) {
      syncComment();
      toast('The marker comment changed while you were editing. Review it and try again.', true);
      return;
    }
    if (current.comment === comment.value) return;
    const text = comment.value;
    changeIndexMarker(id, 'comment', (m) => { m.comment = text; });
  };
  comment.addEventListener('focus', () => { syncComment(); select(true); });
  comment.addEventListener('blur', () => { if (!row.removing) commitComment(); });
  comment.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') { e.preventDefault(); syncComment(); comment.blur(); }
    else if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); comment.blur(); }
  });
  return row;
}

/// Applies `update` to the marker as it is now, as one undo step named for what changed.
function changeIndexMarker(id, change, update) {
  const current = currentMarker(id);
  if (!current) return null;
  const marker = structuredClone(current);
  update(marker);
  return markerEdit({ command: 'updateMarker', marker, markerChange: change }, "Couldn't change marker.").then((response) => {
    if (!response && indexVisible()) renderIndex();
    return response;
  });
}

function openIndexColorPopover(anchor, id) {
  closeIndexColorPopover();
  const marker = currentMarker(id);
  if (!marker) return;
  const popover = el('div', 'index-color-popover');
  const selectedHex = rgbaToHex(marker.color);
  popover.append(...css('--marker-presets').split(/\s+/).map((hex) => {
    const swatch = el('button', `marker-swatch${hex.toUpperCase() === selectedHex ? ' selected' : ''}`);
    swatch.setAttribute('aria-label', hex);
    swatch.innerHTML = `<svg width="100%" height="100%" viewBox="0 0 10 12"><path d="M0 0H10V7L5 12L0 7Z" fill="${hex}"/></svg>`;
    swatch.onclick = () => { closeIndexColorPopover(); changeIndexMarker(id, 'color', (m) => { m.color = hexToRGBA(hex); }); };
    return swatch;
  }));
  document.body.append(popover);
  const rect = anchor.getBoundingClientRect(), box = popover.getBoundingClientRect(), gap = cssPx('--spacing-xs');
  popover.style.left = `${Math.max(gap, Math.min(rect.left, innerWidth - box.width - gap))}px`;
  popover.style.top = `${Math.min(rect.bottom + gap, innerHeight - box.height - gap)}px`;
  indexTab.colorPopover = popover;
}

function closeIndexColorPopover() {
  indexTab.colorPopover?.remove();
  indexTab.colorPopover = null;
}

document.addEventListener('pointerdown', (e) => {
  if (indexTab.colorPopover && !indexTab.colorPopover.contains(e.target)) closeIndexColorPopover();
}, true);
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && indexTab.colorPopover) { e.stopPropagation(); closeIndexColorPopover(); }
}, true);

// MARK: Marker thumbnails

/// The composed timeline at the marker, rendered one at a time and kept per edit generation in a bounded cache.
function drawMarkerThumbnail(canvas, markerFrame) {
  const even = (n) => Math.max(2, Math.round(n / 2) * 2);
  const height = even(cssPx('--index-marker-thumbnail-height') * (window.devicePixelRatio || 1));
  const width = even(height * timeline.width / timeline.height);
  const key = `${timeline.id}|${markerFrame}|${editGeneration}|${width}x${height}`;
  canvas.dataset.generation = String(editGeneration);
  canvas.dataset.key = key;
  canvas.style.aspectRatio = `${timeline.width} / ${timeline.height}`;
  const draw = (bitmap) => {
    if (!bitmap || canvas.dataset.key !== key) return;
    if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height; }
    canvas.getContext('2d').drawImage(bitmap, 0, 0);
  };
  let pending = indexTab.thumbnails.get(key);
  if (!pending) {
    pending = new Promise((resolve) => indexTab.thumbnailQueue.push({ key, canvas, timelineId: timeline.id, frame: markerFrame, width, height, resolve }));
    indexTab.thumbnails.set(key, pending);
    for (const [oldKey, old] of indexTab.thumbnails) {
      if (indexTab.thumbnails.size <= MAX_MARKER_THUMBNAILS) break;
      indexTab.thumbnails.delete(oldKey);
      old.then((bitmap) => bitmap?.close());
    }
    pumpMarkerThumbnails();
  }
  pending.then(draw);
}

async function pumpMarkerThumbnails() {
  if (indexTab.thumbnailBusy) return;
  indexTab.thumbnailBusy = true;
  while (indexTab.thumbnailQueue.length) {
    const item = indexTab.thumbnailQueue.shift();
    if (!item.canvas.isConnected || item.canvas.dataset.key !== item.key) {
      indexTab.thumbnails.delete(item.key);
      item.resolve(null);
      continue;
    }
    try {
      const result = (await engine({ command: 'frame', timelineId: item.timelineId, frame: item.frame })).frame;
      const images = await loadFrameLayers(result.layers, item.width, item.height);
      const canvas = new OffscreenCanvas(item.width, item.height);
      compositeLayers(canvas.getContext('2d'), item.width, item.height, result.layers, images);
      item.resolve(canvas.transferToImageBitmap());
    } catch {
      item.resolve(null);
    }
  }
  indexTab.thumbnailBusy = false;
}

// MARK: Toolbar

function resetIndexSearch() {
  indexTab.query = '';
  $('indexSearchInput').value = '';
  $('indexSearchClear').hidden = true;
  setIndexSearchOpen(false);
}

function setIndexSearchOpen(open) {
  indexTab.searchOpen = open;
  $('indexSection').classList.toggle('searching', open);
  if (open) $('indexSearchInput').focus();
  else if (indexTab.query) { indexTab.query = ''; $('indexSearchInput').value = ''; $('indexSearchClear').hidden = true; renderIndex(); }
}

for (const button of document.querySelectorAll('[data-index-mode]')) {
  button.textContent = INDEX_MODES.find(([mode]) => mode === button.dataset.indexMode)[1];
  button.onclick = () => {
    if (indexTab.mode === button.dataset.indexMode) return;
    indexTab.mode = button.dataset.indexMode;
    resetIndexSearch();
    renderIndex();
  };
}

$('indexSource').onclick = showSourceMenu;
$('indexStatusFilter').onclick = (e) => {
  const rect = e.currentTarget.getBoundingClientRect();
  const choose = (status) => { indexTab.statusFilter = status; renderIndex(); };
  showMenu(rect.left, rect.bottom + 4, [
    { label: 'All Statuses', checked: !indexTab.statusFilter, action: () => choose(null) },
    { separator: true },
    ...MARKER_STATUSES.map(([status, label]) => ({ label, checked: indexTab.statusFilter === status, action: () => choose(status) })),
  ]);
};
$('indexSearchButton').onclick = () => setIndexSearchOpen(true);
$('indexSearchInput').addEventListener('input', () => {
  indexTab.query = $('indexSearchInput').value;
  $('indexSearchClear').hidden = !indexTab.query;
  renderIndex();
});
$('indexSearchInput').addEventListener('keydown', (e) => {
  if (e.key === 'Escape') { setIndexSearchOpen(false); $('indexSearchInput').blur(); }
});
$('indexSearchInput').addEventListener('blur', () => { if (!indexTab.query) setIndexSearchOpen(false); });
$('indexSearchClear').onclick = (e) => { e.preventDefault(); setIndexSearchOpen(false); };
