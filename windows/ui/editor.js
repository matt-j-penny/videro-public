const { invoke } = window.__TAURI__.core;
const $ = (id) => document.getElementById(id);
const css = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

const HEADER_WIDTH = 160;
const RULER_HEIGHT = 28;
const DROP_ZONE_HEIGHT = 32;
const CLIP_INSET = 2;
const LABEL_BAR_HEIGHT = 16;
const MAX_PX_PER_FRAME = 40;
const MAX_DECODE_WIDTH = 1920;
const TYPE_COLORS = {
  video: '--clip-video', sequence: '--clip-sequence', audio: '--clip-audio', image: '--clip-image',
  text: '--clip-text', subtitle: '--clip-text', lottie: '--clip-lottie',
};
const DARK_LABEL_TYPES = new Set(['lottie', 'sequence']);

let project = null, timeline = null, frame = 0, playing = false;
let decodeWidth = 0, decodeHeight = 0;
let pxPerFrame = 1, scrollX = 0, selection = new Set(), tool = 'select';
let editState = { edited: false, undoActionName: null, redoActionName: null };
let committedSpans = null;
let drag = null, previewTimeline = null, previewBusy = false, previewPending = false;
const TRIM_HANDLE_WIDTH = 6;
const DRAG_THRESHOLD = 3;
let renderBusy = false, pendingFrame = null;
const timecodeCache = new Map();
const sourceTimeCache = new Map();   // clipId -> Map(frame -> seconds | null)
const thumbnailCache = new Map();    // "path|seconds|WxH" -> ImageBitmap | 'pending' | 'failed'
const waveformCache = new Map();     // path -> Float32Array | 'pending' | 'failed'
const MAX_THUMBNAILS = 800;
const THUMBNAIL_CONCURRENCY = 3;
const PEAKS_PER_SECOND = 100;
const WAVEFORM_DB_RANGE = 50;
let thumbnailQueue = [], thumbnailsInFlight = 0, redrawTimer = null;
let wanted = null;

// MARK: Engine

async function engine(request) {
  const response = await invoke('engine_request', { request });
  if (!response.ok) throw new Error(`${response.error}: ${response.message ?? ''}`);
  return response;
}

function toast(message, isError = false) {
  const el = $('toast');
  el.hidden = !message;
  el.textContent = message ?? '';
  el.classList.toggle('error', isError);
}

// MARK: Home

function projectName(path) {
  return path.split(/[\\/]/).filter(Boolean).pop()?.replace(/\.videro$/i, '') ?? path;
}

async function browse() {
  const picked = await window.__TAURI__.dialog.open({ directory: true, title: 'Open Videro Project' });
  if (picked) openProject(picked);
}

async function openProject(path) {
  if (!path || !(await confirmDiscard())) return;
  await loadProject({ command: 'open', path });
}

async function newProject() {
  if (!(await confirmDiscard())) return;
  const folder = await invoke('home_default_folder').catch(() => null);
  const path = await window.__TAURI__.dialog.save({
    title: 'New Project', defaultPath: folder ? `${folder}/Untitled Project.videro` : 'Untitled Project.videro',
    filters: [{ name: 'Videro Project', extensions: ['videro'] }],
  });
  if (!path) return;
  await loadProject({ command: 'newProject', path: path.toLowerCase().endsWith('.videro') ? path : `${path}.videro` });
}

async function loadProject(request) {
  stop();
  resetMarkers(false);
  $('homeError').textContent = '';
  try {
    project = (await engine(request)).project;
  } catch (error) {
    $('homeError').textContent = error.message;
    return;
  }
  const path = project.path;
  sourceTimeCache.clear();
  thumbnailQueue = [];
  homeProjectOpened(path);
  document.title = `${projectName(path)} — Videro`;
  $('projectTitle').textContent = projectName(path);
  updateEditState(project.editState);
  $('home').hidden = true;
  $('workspace').hidden = false;
  $('toggleAgent').disabled = false;
  restoreAgentPanel();
  $('exportButton').disabled = false;
  renderMedia();
  markersProjectOpened();
  selectTimeline(project.activeTimelineId);
}

// MARK: Media panel

const MEDIA_DRAG_TYPE = 'application/x-videro-media';
let selectedMediaId = null;

function renderMedia() {
  const media = project.media;
  $('mediaCount').textContent = media.length ? `${media.length} item${media.length > 1 ? 's' : ''}` : '';
  $('mediaEmpty').hidden = media.length > 0;
  $('mediaGrid').hidden = media.length === 0;
  $('mediaGrid').replaceChildren(...media.map((item) => {
    const tile = document.createElement('div');
    tile.className = `media-tile${item.id === selectedMediaId ? ' selected' : ''}${item.path ? '' : ' missing'}`;
    tile.draggable = Boolean(item.path);
    tile.innerHTML = '<div class="media-thumb"></div><div class="media-name"></div>';
    tile.querySelector('.media-name').textContent = item.name;
    const thumb = tile.querySelector('.media-thumb');
    if (item.type !== 'image') {
      const badge = document.createElement('span');
      badge.className = 'media-duration';
      badge.textContent = clockLabel(item.durationSeconds);
      thumb.append(badge);
    }
    if (item.type === 'audio' || !item.path) {
      thumb.insertAdjacentHTML('afterbegin', iconSVG(item.type === 'audio' ? 'speaker' : 'eyeSlash', 18));
    } else {
      loadMediaThumbnail(item, thumb);
    }
    tile.onclick = () => { selectedMediaId = item.id; renderMedia(); };
    tile.ondblclick = () => addMedia([item.id], frame);
    tile.ondragstart = (e) => {
      e.dataTransfer.setData(MEDIA_DRAG_TYPE, item.id);
      e.dataTransfer.effectAllowed = 'copy';
    };
    return tile;
  }));
}

async function loadMediaThumbnail(item, thumb) {
  const width = 160, height = Math.max(2, Math.round(width / (item.sourceAspect ?? 16 / 9) / 2) * 2);
  try {
    const t = item.type === 'image' ? 0 : Math.min(1, item.durationSeconds / 2);
    const pixels = await invoke('thumbnail', { path: item.path, t, width, height });
    const canvas = document.createElement('canvas');
    canvas.width = width; canvas.height = height;
    canvas.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(pixels), width, height), 0, 0);
    const img = document.createElement('img');
    img.src = canvas.toDataURL('image/jpeg', 0.8);
    thumb.prepend(img);
  } catch {
    thumb.insertAdjacentHTML('afterbegin', iconSVG('eyeSlash', 18));
  }
}

const IMPORT_EXTENSIONS = ['mov', 'mp4', 'm4v', 'mp3', 'wav', 'aac', 'm4a', 'aiff', 'aif', 'aifc', 'caf', 'flac',
  'png', 'jpg', 'jpeg', 'tiff', 'heic', 'webp'];
const SKIP_REASONS = { unsupported_type: 'unsupported type', missing: 'not found', unreadable: 'unreadable' };

async function importMedia() {
  if (!project) return;
  const picked = await window.__TAURI__.dialog.open({
    multiple: true, title: 'Import Media', filters: [{ name: 'Media', extensions: IMPORT_EXTENSIONS }],
  });
  const paths = Array.isArray(picked) ? picked : picked ? [picked] : [];
  if (!paths.length) return;
  try {
    const items = await invoke('probe_media', { paths });
    const response = await engine({ command: 'importMedia', items });
    project = response.project;
    updateEditState(response.editState);
    renderMedia();
    if (response.skippedPaths?.length) {
      const first = response.skippedPaths[0];
      toast(`${response.skippedPaths.length} not imported: ${projectName(first.path)} (${SKIP_REASONS[first.reason] ?? first.reason})`, true);
    }
  } catch (error) {
    toast(error.message, true);
  }
}

function addMedia(mediaIds, atFrame, trackIndex) {
  return runEdit({ command: 'addToTimeline', mediaIds, frame: Math.max(0, atFrame), trackIndex });
}

$('timelineScroll').addEventListener('dragover', (e) => {
  if (!timeline || !e.dataTransfer.types.includes(MEDIA_DRAG_TYPE)) return;
  e.preventDefault();
  e.dataTransfer.dropEffect = 'copy';
  $('timelineScroll').classList.add('drop-target');
});
$('timelineScroll').addEventListener('dragleave', () => $('timelineScroll').classList.remove('drop-target'));
$('timelineScroll').addEventListener('drop', (e) => {
  $('timelineScroll').classList.remove('drop-target');
  const id = e.dataTransfer.getData(MEDIA_DRAG_TYPE);
  if (!timeline || !id) return;
  e.preventDefault();
  const overTracks = e.clientY >= $('clips').getBoundingClientRect().top + DROP_ZONE_HEIGHT;
  const dropFrame = Math.max(0, Math.round((e.clientX - $('ruler').getBoundingClientRect().left + scrollX) / pxPerFrame));
  addMedia([id], dropFrame, overTracks ? rowAtClientY(e.clientY) : undefined);
});

// MARK: Inspector

// One field per inspector value: the engine value times `scale` is what the field shows.
const INSPECTOR_FIELDS = {
  propX: { property: 'position', key: 'x', param: 'x', range: 'position', scale: () => timeline.width, digits: 0 },
  propY: { property: 'position', key: 'y', param: 'y', range: 'position', scale: () => timeline.height, digits: 0 },
  propScale: { property: 'scale', key: 'scale', param: 'value', range: 'scale', scale: () => 100, digits: 0 },
  propRotation: { property: 'rotation', key: 'rotation', param: 'value', range: 'rotation', scale: () => 1, digits: 0 },
  propOpacity: { property: 'opacity', key: 'opacity', param: 'value', range: 'opacity', scale: () => 100, digits: 0 },
  propVolume: { property: 'volume', key: 'volumeDb', param: 'value', range: 'volumeDb', scale: () => 1, digits: 1 },
};
let inspectorKey = '', inspectorValues = [], propertyRanges = {}, editGeneration = 0;

function syncInspector() {
  if (!timeline || playing) return;
  const ids = [...selection];
  const key = `${timeline.id}|${ids.join(',')}|${frame}|${editGeneration}`;
  if (key === inspectorKey) return;
  inspectorKey = key;
  if (ids.length === 0) { showInspector([]); return; }
  engine({ command: 'clipProperties', timelineId: timeline.id, clipIds: ids, frame })
    .then((response) => {
      propertyRanges = response.propertyRanges;
      if (inspectorKey === key) showInspector(response.clipProperties);
    })
    .catch((error) => toast(error.message, true));
}

function showInspector(values) {
  inspectorValues = values;
  const clips = timeline.tracks.flatMap((t) => t.clips).filter((c) => selection.has(c.id));
  $('clipInspector').hidden = values.length === 0;
  $('canvasGroup').hidden = values.length > 0;
  $('inspectorTitle').textContent = values.length === 0 ? 'Project Settings'
    : clips.length === 1 ? clips[0].name : `${clips.length} Clips`;
  for (const [id, field] of Object.entries(INSPECTOR_FIELDS)) {
    const own = values.filter((v) => v[field.key] != null);
    const input = $(id);
    input.closest('.row').hidden = own.length === 0;
    const shown = own.map((v) => (v[field.key] * field.scale()).toFixed(field.digits));
    input.dataset.shown = shown.every((v) => v === shown[0]) ? (shown[0] ?? '') : '—';
    if (document.activeElement !== input) input.value = input.dataset.shown;
    input.closest('.number-field').classList.toggle('animated', own.some((v) => v.animated.includes(field.property)));
  }
  showSpeedField(clips);
  for (const group of $('clipInspector').querySelectorAll('.group')) {
    group.hidden = [...group.querySelectorAll('.row')].every((row) => row.hidden);
  }
  syncAdjust(clips);
}

async function commitInspectorField(id) {
  const field = INSPECTOR_FIELDS[id], input = $(id);
  const typed = Number(input.value.trim());
  if (input.value.trim() === '' || !Number.isFinite(typed)) { inspectorKey = ''; syncInspector(); return; }
  const [min, max] = propertyRanges[field.range].map((bound) => bound * field.scale());
  const number = Math.min(max, Math.max(min, typed));
  const clipIds = inspectorValues.filter((v) => v[field.key] != null).map((v) => v.clipId);
  await runEdit({ command: 'setClipProperty', clipIds, frame,
    property: field.property, [field.param]: number / field.scale() });
  inspectorKey = '';
  syncInspector();
}

for (const id of Object.keys(INSPECTOR_FIELDS)) {
  const input = $(id);
  input.addEventListener('change', () => commitInspectorField(id));
  // Select on focus, and keep the mouse-up that focused the field from collapsing the selection.
  input.addEventListener('focus', () => { input.select(); input.dataset.selecting = 'true'; });
  input.addEventListener('mouseup', (e) => { if (input.dataset.selecting) { e.preventDefault(); delete input.dataset.selecting; } });
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') input.blur();
    // Restoring the value first keeps the blur from committing it.
    if (e.key === 'Escape') { input.value = input.dataset.shown; input.blur(); }
  });
}

// MARK: Timeline selection

// Brings timeline `id` to the front. `tellEngine` is false when the engine already moved it there.
function selectTimeline(id, tellEngine = true) {
  if (tellEngine) engine({ command: 'activateTimeline', timelineId: id }).catch(() => {});
  stop();
  resetMarkers(true);
  resetTimelineEditing();
  timeline = project.timelines.find((t) => t.id === id);
  frame = 0; scrollX = 0; selection = new Set();
  $('previewTab').textContent = timeline.name;
  $('duration').textContent = timeline.durationTimecode;
  $('inspectorDuration').textContent = clockLabel(timeline.durationFrames / timeline.fps);
  $('settingResolution').textContent = `${timeline.width} × ${timeline.height}`;
  $('settingFps').textContent = `${timeline.fps} fps`;
  $('settingOutput').textContent = timeline.outputColorSpaceName;
  refreshCanvasSettings();
  renderTimelineTabs();
  $('zoom').value = 0;
  // Not requestAnimationFrame: it is paused while the window is in the background.
  setTimeout(() => {
    layoutPreview();
    layoutTimeline();
    requestFrame(0);
  }, 0);
}

function renderTimelineTabs() {
  const open = project.openTimelineIds?.length ? project.openTimelineIds : project.timelines.map((t) => t.id);
  $('timelineTabs').replaceChildren(...open.map((id) => project.timelines.find((t) => t.id === id)).filter(Boolean).map((t) => {
    const tab = document.createElement('button');
    tab.className = `tab${t.id === timeline.id ? ' active' : ''}`;
    tab.textContent = t.name;
    tab.onclick = () => { if (t.id !== timeline.id) selectTimeline(t.id); };
    decorateTimelineTab(tab, t);
    return tab;
  }));
}

// MARK: Preview

function layoutPreview() {
  if (!timeline) return;
  const stage = $('stage');
  const aspect = timeline.width / timeline.height;
  let w = stage.clientWidth, h = w / aspect;
  if (h > stage.clientHeight) { h = stage.clientHeight; w = h * aspect; }
  const canvas = $('preview');
  canvas.style.width = `${Math.floor(w)}px`;
  canvas.style.height = `${Math.floor(h)}px`;
  const even = (n) => Math.max(2, Math.round(n / 2) * 2);
  const width = even(Math.min(MAX_DECODE_WIDTH, w * (window.devicePixelRatio || 1)));
  const height = even(width / aspect);
  if (width !== decodeWidth || height !== decodeHeight) {
    decodeWidth = width; decodeHeight = height;
    canvas.width = width; canvas.height = height;
    return true;
  }
  return false;
}

async function layerImage(layer, width, height, command = 'media_frame') {
  if (layer.status !== 'ready' || layer.text) return null;
  const pixels = await invoke(command, { path: layer.path, t: layer.sourceSeconds, width, height });
  return createImageBitmap(new ImageData(new Uint8ClampedArray(pixels), width, height));
}

async function renderFrame(target) {
  const result = (await engine({ command: 'frame', timelineId: timeline.id, frame: target })).frame;
  const failures = [];
  const [images] = await Promise.all([
    Promise.all(result.layers.map((layer) =>
      layerImage(layer, decodeWidth, decodeHeight).catch((error) => { failures.push(error); return null; }))),
    loadTextFonts(result.layers, decodeHeight),
    LookGL.get()?.prepare(result.layers),
  ]);
  if (!timeline || result.timelineId !== timeline.id) return;

  compositeLayers($('preview').getContext('2d'), decodeWidth, decodeHeight, result.layers, images);

  $('timecode').textContent = result.timecode;
  const progress = timeline.durationFrames > 1 ? target / (timeline.durationFrames - 1) : 0;
  $('scrubProgress').style.width = `${progress * 100}%`;
  $('scrubThumb').style.left = `${progress * 100}%`;
  const unsupported = result.layers.filter((l) => l.status === 'unsupported').length;
  const offline = result.layers.filter((l) => l.status === 'offline').length;
  if (failures.length) toast(failures[0].message ?? String(failures[0]), true);
  else if (offline) toast(`${offline} offline layer${offline > 1 ? 's' : ''}`, true);
  else if (unsupported) toast(`${unsupported} layer${unsupported > 1 ? 's' : ''} not shown in this preview yet`);
  else toast(null);
}

/// Canvas text never loads an @font-face itself, so a frame waits for its text layers' fonts before drawing.
function loadTextFonts(layers, canvasHeight) {
  return Promise.all(layers.filter((l) => l.text).map((l) => {
    const font = textLayerFont(l.text, canvasHeight);
    return document.fonts.check(font, l.text.content) ? null : document.fonts.load(font, l.text.content);
  }));
}

/// Draws a frame's layers bottom-up on a `W`×`H` canvas; preview and export share it. Closes the images.
/// Looks (grade, effects, masks, crop, blend) need WebGL2; without it layers draw plain.
function compositeLayers(ctx, W, H, layers, images) {
  const compositor = LookGL.get();
  if (compositor) {
    ctx.drawImage(compositor.render(W, H, layers, images, (text, layer) => {
      const p = layer.placement;
      placeLayer(text, p, W, H);
      drawTextLayer(text, layer.text, p.width * W, p.height * H, H);
      text.resetTransform();
    }), 0, 0);
    return;
  }
  ctx.fillStyle = '#000';
  ctx.fillRect(0, 0, W, H);
  for (let i = layers.length - 1; i >= 0; i--) {
    const layer = layers[i], p = layer.placement;
    const w = p.width * W, h = p.height * H;
    ctx.save();
    ctx.globalAlpha = p.opacity;
    placeLayer(ctx, p, W, H);
    if (layer.text) {
      drawTextLayer(ctx, layer.text, w, h, H);
    } else if (images[i]) {
      ctx.drawImage(images[i], -w / 2, -h / 2, w, h);
      images[i].close();
    } else if (layer.status === 'offline') {
      ctx.globalAlpha = 1;
      ctx.fillStyle = 'rgba(229, 79, 79, 0.25)';
      ctx.fillRect(-w / 2, -h / 2, w, h);
    }
    ctx.restore();
  }
}

/// Moves the origin to the placement's center, rotated and flipped like the layer.
function placeLayer(ctx, p, W, H) {
  ctx.translate((p.x + p.width / 2) * W, (p.y + p.height / 2) * H);
  ctx.rotate(p.rotationDegrees * Math.PI / 180);
  ctx.scale(p.flipHorizontal ? -1 : 1, p.flipVertical ? -1 : 1);
}

async function requestFrame(target) {
  frame = target;
  drawPlayhead();
  pendingFrame = target;
  if (renderBusy) return;
  renderBusy = true;
  try {
    while (pendingFrame !== null) {
      const next = pendingFrame; pendingFrame = null;
      await renderFrame(next);
    }
  } catch (error) {
    toast(error.message, true);
  } finally {
    renderBusy = false;
  }
}

// MARK: Playback

function setPlayIcon(name) {
  $('play').dataset.icon = name;
  $('play').innerHTML = iconSVG(name, 13);
}

function stop() {
  if (playing) invoke('audio_stop');
  playing = false;
  setPlayIcon('play');
  syncInspector();
  syncAgentView();
}

let audioPlanCache = null;

async function audioPlan() {
  if (audioPlanCache?.timelineId !== timeline.id) {
    audioPlanCache = (await engine({ command: 'audioPlan', timelineId: timeline.id })).audioPlan;
  }
  return audioPlanCache;
}

const SKIPPED_AUDIO = { speed: 'speed-changed', nested: 'nested', offline: 'offline' };

// Starts the mix at `startFrame`; returns a clock in timeline seconds, from the sound when there is any.
async function startAudio(startFrame) {
  const startTime = performance.now(), fps = timeline.fps;
  const wallClock = () => startFrame / fps + (performance.now() - startTime) / 1000;
  try {
    const plan = await audioPlan();
    await invoke('audio_play', { plan, fromSeconds: startFrame / fps });
    if (plan.skipped.length) {
      const reasons = [...new Set(plan.skipped.map((s) => SKIPPED_AUDIO[s.reason]))].join(', ');
      toast(`${plan.skipped.length} audio clip${plan.skipped.length > 1 ? 's' : ''} silent here (${reasons})`);
    }
    return async () => (await invoke('audio_position')) ?? wallClock();
  } catch (error) {
    toast(`Playing without sound: ${error.message ?? error}`, true);
    return wallClock;
  }
}

async function play() {
  if (!timeline || playing || timeline.durationFrames === 0) return;
  if (frame >= timeline.durationFrames - 1) frame = 0;
  playing = true;
  setPlayIcon('pause');
  const fps = timeline.fps, startFrame = frame;
  const clock = await startAudio(startFrame);
  if (!playing) { invoke('audio_stop'); return; }
  let last = -1;
  while (playing) {
    const target = Math.max(startFrame, Math.floor((await clock()) * fps));
    if (target >= timeline.durationFrames) { stop(); break; }
    if (target === last) { await new Promise((resolve) => setTimeout(resolve, 4)); continue; }
    frame = target;
    keepPlayheadVisible();
    drawPlayhead();
    try { await renderFrame(target); } catch (error) { toast(error.message, true); stop(); break; }
    last = target;
  }
}

// MARK: Timeline geometry

function tracksViewportWidth() {
  return Math.max(1, $('timelineScroll').clientWidth - HEADER_WIDTH - 1);
}

function fitPxPerFrame() {
  return tracksViewportWidth() * 0.97 / Math.max(1, timeline.durationFrames);
}

function applyZoom(value, anchorX = 0) {
  const fit = fitPxPerFrame();
  const max = Math.max(fit, MAX_PX_PER_FRAME);
  const anchorFrame = (anchorX + scrollX) / pxPerFrame;
  pxPerFrame = fit * Math.pow(max / fit, value / 1000);
  scrollX = anchorFrame * pxPerFrame - anchorX;
  clampScroll();
}

function clampScroll() {
  const content = timeline.durationFrames * pxPerFrame + 80;
  scrollX = Math.min(Math.max(0, scrollX), Math.max(0, content - tracksViewportWidth()));
}

function keepPlayheadVisible() {
  const x = frame * pxPerFrame - scrollX, width = tracksViewportWidth();
  if (x < 0 || x > width - 20) { scrollX = frame * pxPerFrame - 20; clampScroll(); drawTimeline(); }
}

function shownTimeline() {
  return previewTimeline ?? timeline;
}

function trackRows(source = shownTimeline()) {
  let y = DROP_ZONE_HEIGHT;
  return source.tracks.map((track) => {
    const row = { track, top: y, height: track.height };
    y += track.height;
    return row;
  });
}

function sizeCanvas(canvas, width, height) {
  const dpr = window.devicePixelRatio || 1;
  canvas.width = Math.max(1, Math.round(width * dpr));
  canvas.height = Math.max(1, Math.round(height * dpr));
  canvas.style.width = `${width}px`;
  canvas.style.height = `${height}px`;
  const ctx = canvas.getContext('2d');
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  return ctx;
}

function layoutTimeline() {
  if (!timeline) return;
  applyZoom(Number($('zoom').value));
  drawTimeline();
}

// MARK: Timeline drawing

function drawTimeline() {
  if (!timeline) return;
  syncInspector();
  committedSpans = previewTimeline
    ? new Map(timeline.tracks.flatMap((t) => t.clips.map((c) => [c.id, `${c.startFrame}:${c.durationFrames}`])))
    : null;
  wanted = { frames: new Map(), thumbnails: [], waveforms: new Set() };
  const rows = trackRows();
  const last = rows[rows.length - 1];
  const height = Math.max((last ? last.top + last.height : DROP_ZONE_HEIGHT) + 24, $('timelineScroll').clientHeight - RULER_HEIGHT);
  drawHeaders(rows, height);
  drawClips(rows, height);
  drawRuler();
  drawPlayhead();
  loadWanted(wanted);
}

function drawHeaders(rows, height) {
  const ctx = sizeCanvas($('trackHeaders'), HEADER_WIDTH, height);
  ctx.fillStyle = css('--background-surface');
  ctx.fillRect(0, 0, HEADER_WIDTH, height);
  const secondary = css('--text-secondary');
  const firstAudio = rows.findIndex((r) => r.track.type === 'audio');
  rows.forEach(({ track, top, height: h }, index) => {
    ctx.fillStyle = css(TYPE_COLORS[track.type] ?? '--clip-video');
    ctx.fillRect(0, top, 3, h);
    drawIcon(ctx, 'grip', 9.5, top + h / 2 - 5.5, 11, 'rgba(255,255,255,0.34)');

    ctx.font = `500 11px ${css('--font-ui')}`;
    ctx.textBaseline = 'middle';
    ctx.fillStyle = secondary;
    ctx.fillText(track.designation, 29, top + h / 2);
    if (track.name) {
      const x = 29 + ctx.measureText(track.designation).width + 4;
      ctx.font = `600 11px ${css('--font-ui')}`;
      const w = ctx.measureText(track.name).width + 8;
      ctx.globalAlpha = 0.8;
      ctx.fillStyle = css(TYPE_COLORS[track.type] ?? '--clip-video');
      ctx.beginPath(); ctx.roundRect(x, top + h / 2 - 8, w, 16, 3); ctx.fill();
      ctx.globalAlpha = 1;
      ctx.fillStyle = DARK_LABEL_TYPES.has(track.type) ? '#000' : '#fff';
      ctx.fillText(track.name, x + 4, top + h / 2);
    }

    const audio = track.type === 'audio';
    const visible = audio ? !track.muted : !track.hidden;
    const iconY = top + h / 2 - 5.5;
    const on = (yes) => (yes ? secondary : 'rgba(255,255,255,0.25)');
    drawIcon(ctx, audio ? (visible ? 'speaker' : 'speakerSlash') : (visible ? 'eye' : 'eyeSlash'), HEADER_WIDTH - 20 + 1.5, iconY, 11, on(visible));
    drawIcon(ctx, 'link', HEADER_WIDTH - 38 + 1.5, iconY, 11, on(track.syncLocked));
    drawIcon(ctx, 'diamond', HEADER_WIDTH - 56 + 1.5, iconY, 11, on(false));

    ctx.fillStyle = css('--border-primary');
    ctx.fillRect(0, top + h - 1, HEADER_WIDTH, 1);
    if (index === 0) ctx.fillRect(0, top, HEADER_WIDTH, 1);
    if (index === firstAudio && index > 0) {
      ctx.fillStyle = 'rgba(255,255,255,0.084)';
      ctx.fillRect(0, top - 1, HEADER_WIDTH, 2);
    }
  });
}

function drawClips(rows, height) {
  const width = tracksViewportWidth();
  const canvas = $('clips');
  const ctx = sizeCanvas(canvas, width, height);
  sizeCanvas($('overlay'), width, height);
  ctx.fillStyle = css('--background-surface');
  ctx.fillRect(0, 0, width, height);
  const firstAudio = rows.findIndex((r) => r.track.type === 'audio');
  const firstFrame = scrollX / pxPerFrame, lastFrame = (scrollX + width) / pxPerFrame;

  rows.forEach(({ track, top, height: h }, index) => {
    ctx.fillStyle = css('--border-primary');
    ctx.fillRect(0, top + h - 1, width, 1);
    if (index === 0) ctx.fillRect(0, top, width, 1);
    if (index === firstAudio && index > 0) {
      ctx.fillStyle = 'rgba(255,255,255,0.084)';
      ctx.fillRect(0, top - 1, width, 2);
    }
    for (const clip of track.clips) {
      if (clip.startFrame + clip.durationFrames < firstFrame || clip.startFrame > lastFrame) continue;
      drawClip(ctx, clip, clip.startFrame * pxPerFrame - scrollX, top + CLIP_INSET, clip.durationFrames * pxPerFrame, h - CLIP_INSET * 2, width);
    }
  });
  drawEditingOverlays(ctx, rows, width, height);
}

function drawClip(ctx, clip, x, y, w, h, viewportWidth) {
  const fill = css(TYPE_COLORS[clip.sourceClipType] ?? '--clip-video');
  const selected = selection.has(clip.id);
  if (w < 8) {
    ctx.fillStyle = selected ? '#fff' : fill;
    ctx.fillRect(x, y, Math.max(1, w), h);
    return;
  }
  const shape = new Path2D();
  shape.roundRect(x + 0.5, y + 0.5, w - 1, h - 1, 4);
  ctx.fillStyle = fill;
  ctx.fill(shape);

  const foreground = DARK_LABEL_TYPES.has(clip.sourceClipType) ? '#000' : '#fff';
  ctx.save();
  ctx.clip(shape);
  const body = { x, y: y + LABEL_BAR_HEIGHT, w, h: h - LABEL_BAR_HEIGHT };
  const ghost = committedSpans && committedSpans.get(clip.id) !== `${clip.startFrame}:${clip.durationFrames}`;
  if (clip.mediaPath && body.h > 4 && !ghost) {
    if (clip.mediaType === 'video' || clip.mediaType === 'image') drawFilmstrip(ctx, clip, body, viewportWidth);
    else if (clip.mediaType === 'audio') drawWaveform(ctx, clip, body, viewportWidth, foreground);
  }
  ctx.fillStyle = foreground;
  ctx.font = `500 10px ${css('--font-ui')}`;
  if (clip.mediaType === 'text') {
    ctx.textBaseline = 'top';
    wrapText(ctx, clip.name, x + 6, y + 3, w - 12, h - 4, 12);
  } else if (w >= 56 || (selected && w >= 32)) {
    ctx.textBaseline = 'middle';
    ctx.beginPath(); ctx.rect(x + 6, y, w - 12, LABEL_BAR_HEIGHT); ctx.clip();
    ctx.fillText(`${clip.name}  ${clip.durationLabel}`, x + 6, y + LABEL_BAR_HEIGHT / 2 + 0.5);
  }
  ctx.restore();

  ctx.lineWidth = 1;
  ctx.strokeStyle = '#000';
  ctx.stroke(shape);
  if (selected) {
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = '#fff';
    ctx.stroke(shape);
  }
}

// MARK: Clip media (filmstrips and waveforms)

function sourceSeconds(clip, frame) {
  const known = sourceTimeCache.get(clip.id)?.get(frame);
  if (known === undefined) {
    if (!wanted.frames.has(clip.id)) wanted.frames.set(clip.id, new Set());
    wanted.frames.get(clip.id).add(frame);
  }
  return known;
}

function clipFrameAt(clip, offsetPx) {
  const f = clip.startFrame + Math.floor(offsetPx / pxPerFrame);
  return Math.min(Math.max(f, clip.startFrame), clip.startFrame + clip.durationFrames - 1);
}

function drawFilmstrip(ctx, clip, body, viewportWidth) {
  const dpr = window.devicePixelRatio || 1;
  const tileH = body.h, tileW = Math.max(8, Math.round(tileH * (clip.sourceAspect ?? 16 / 9)));
  const even = (n) => Math.max(2, Math.round(n * dpr / 2) * 2);
  const size = `${even(tileW)}x${even(tileH)}`;
  const firstTile = Math.max(0, Math.floor(-body.x / tileW));
  for (let k = firstTile; body.x + k * tileW < Math.min(viewportWidth, body.x + body.w); k++) {
    const seconds = clip.mediaType === 'image' ? 0 : sourceSeconds(clip, clipFrameAt(clip, k * tileW));
    if (seconds == null) continue;
    const t = Math.round(seconds * 4) / 4;
    const key = `${clip.mediaPath}|${t}|${size}`;
    const bitmap = thumbnailCache.get(key);
    if (bitmap instanceof ImageBitmap) ctx.drawImage(bitmap, body.x + k * tileW, body.y, tileW, tileH);
    else if (bitmap === undefined) wanted.thumbnails.push({ key, path: clip.mediaPath, t, width: even(tileW), height: even(tileH) });
  }
}

function drawWaveform(ctx, clip, body, viewportWidth, foreground) {
  const peaks = waveformCache.get(clip.mediaPath);
  if (peaks === undefined) wanted.waveforms.add(clip.mediaPath);
  if (!(peaks instanceof Float32Array)) return;
  ctx.fillStyle = foreground;
  ctx.globalAlpha = 0.7;
  const bottom = body.y + body.h - 1, maxHeight = body.h - 2;
  const start = Math.max(0, Math.floor(-body.x)), end = Math.min(body.w, viewportWidth - body.x);
  for (let px = start; px < end; px++) {
    const s0 = sourceSeconds(clip, clipFrameAt(clip, px));
    const s1 = sourceSeconds(clip, clipFrameAt(clip, px + 1));
    if (s0 == null || s1 == null) continue;
    let i = Math.floor(s0 * PEAKS_PER_SECOND), j = Math.max(i + 1, Math.ceil(s1 * PEAKS_PER_SECOND));
    let peak = 0;
    for (; i < j && i < peaks.length; i++) peak = Math.max(peak, peaks[i]);
    // Same dB axis as the Mac ClipRenderer: 50 dB tall, shifted by clip gain, 1 px minimum.
    const db = peak > 0 ? 20 * Math.log10(peak) : -Infinity;
    const amplitude = Math.min(1, Math.max(0, 1 + (db + clip.volumeDb) / WAVEFORM_DB_RANGE));
    const barHeight = Math.max(1, Math.round(amplitude * maxHeight));
    ctx.fillRect(body.x + px, bottom - barHeight, 1, barHeight);
  }
  ctx.globalAlpha = 1;
}

function scheduleRedraw() {
  if (redrawTimer) return;
  redrawTimer = setTimeout(() => { redrawTimer = null; drawTimeline(); }, 60);
}

async function loadWanted(want) {
  if (want.frames.size) {
    const clips = [...want.frames].map(([clipId, frames]) => ({ clipId, frames: [...frames] }));
    for (const { clipId, frames } of clips) {
      if (!sourceTimeCache.has(clipId)) sourceTimeCache.set(clipId, new Map());
      for (const f of frames) sourceTimeCache.get(clipId).set(f, null);
    }
    const timelineId = timeline.id;
    engine({ command: 'sourceTimes', timelineId, clips }).then(({ sourceTimes }) => {
      clips.forEach(({ clipId, frames }, i) => frames.forEach((f, j) => sourceTimeCache.get(clipId)?.set(f, sourceTimes[i][j])));
      if (timeline?.id === timelineId) scheduleRedraw();
    }).catch((error) => toast(error.message, true));
  }
  for (const path of want.waveforms) {
    waveformCache.set(path, 'pending');
    invoke('waveform', { path })
      .then((bytes) => { waveformCache.set(path, new Float32Array(bytes)); scheduleRedraw(); })
      .catch(() => waveformCache.set(path, 'failed'));
  }
  for (const item of want.thumbnails) {
    if (thumbnailCache.has(item.key)) continue;
    thumbnailCache.set(item.key, 'pending');
    thumbnailQueue.push(item);
  }
  pumpThumbnails();
}

function pumpThumbnails() {
  while (thumbnailsInFlight < THUMBNAIL_CONCURRENCY && thumbnailQueue.length) {
    const item = thumbnailQueue.shift();
    thumbnailsInFlight++;
    invoke('thumbnail', { path: item.path, t: item.t, width: item.width, height: item.height })
      .then((pixels) => createImageBitmap(new ImageData(new Uint8ClampedArray(pixels), item.width, item.height)))
      .then((bitmap) => { thumbnailCache.set(item.key, bitmap); evictThumbnails(); scheduleRedraw(); })
      .catch(() => thumbnailCache.set(item.key, 'failed'))
      .finally(() => { thumbnailsInFlight--; pumpThumbnails(); });
  }
}

function evictThumbnails() {
  for (const [key, value] of thumbnailCache) {
    if (thumbnailCache.size <= MAX_THUMBNAILS) break;
    if (value instanceof ImageBitmap) value.close();
    thumbnailCache.delete(key);
  }
}

function wrapText(ctx, text, x, y, maxWidth, maxHeight, lineHeight) {
  const words = (text ?? '').split(/\s+/).filter(Boolean);
  let line = '', cursorY = y;
  for (const word of words) {
    const candidate = line ? `${line} ${word}` : word;
    if (ctx.measureText(candidate).width > maxWidth && line) {
      ctx.fillText(line, x, cursorY);
      cursorY += lineHeight;
      if (cursorY + lineHeight > y + maxHeight) return;
      line = word;
    } else {
      line = candidate;
    }
  }
  if (line) ctx.fillText(line, x, cursorY);
}

function rulerStep() {
  const seconds = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600];
  const minimum = 80 / (pxPerFrame * timeline.fps);
  const majorSeconds = seconds.find((s) => s >= minimum) ?? 3600;
  if (majorSeconds === 1 && pxPerFrame * timeline.fps / 10 >= 6) return { major: timeline.fps, minor: Math.max(1, Math.round(timeline.fps / 10)) };
  return { major: majorSeconds * timeline.fps, minor: majorSeconds * timeline.fps / 10 };
}

function drawRuler() {
  const width = tracksViewportWidth();
  const ctx = sizeCanvas($('ruler'), width, RULER_HEIGHT);
  ctx.fillStyle = css('--background-surface');
  ctx.fillRect(0, 0, width, RULER_HEIGHT);
  const { major, minor } = rulerStep();
  const first = Math.floor(scrollX / pxPerFrame / minor) * minor;
  const last = (scrollX + width) / pxPerFrame;
  const labels = [];
  for (let f = first; f <= last; f += minor) {
    const x = Math.round(f * pxPerFrame - scrollX) + 0.5;
    const isMajor = Math.round(f) % major === 0;
    const isMid = !isMajor && Math.round(f) % (major / 2) === 0;
    ctx.strokeStyle = isMajor ? 'rgba(255,255,255,0.46)' : 'rgba(255,255,255,0.18)';
    ctx.lineWidth = isMajor ? 1 : 0.5;
    ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, isMajor ? 8 : isMid ? 6 : 4); ctx.stroke();
    if (isMajor) labels.push([Math.round(f), x]);
  }
  ctx.font = `400 10px ${css('--font-ui')}`;
  ctx.textBaseline = 'bottom';
  ctx.fillStyle = css('--text-tertiary');
  const missing = [];
  for (const [f, x] of labels) {
    const label = timecodeCache.get(`${timeline.fps}:${f}`);
    if (label) ctx.fillText(label, x + 4, RULER_HEIGHT - 2);
    else missing.push(f);
  }
  if (missing.length) fetchTimecodes(missing);
  drawRangeOnRuler(ctx);
  drawMarkers(ctx);
  drawRulerPlayhead(ctx);
}

async function fetchTimecodes(frames) {
  const fps = timeline.fps;
  try {
    const { timecodes } = await engine({ command: 'timecodes', fps, frames });
    frames.forEach((f, i) => timecodeCache.set(`${fps}:${f}`, timecodes[i]));
    if (timeline?.fps === fps) drawRuler();
  } catch (error) {
    toast(error.message, true);
  }
}

function playheadX() {
  return Math.round(frame * pxPerFrame - scrollX) + 0.5;
}

function drawRulerPlayhead(ctx) {
  const x = playheadX();
  ctx.fillStyle = css('--accent-playhead');
  ctx.strokeStyle = css('--accent-playhead');
  ctx.lineWidth = 1;
  ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, RULER_HEIGHT); ctx.stroke();
  ctx.beginPath(); ctx.moveTo(x - 4, 0); ctx.lineTo(x + 4, 0); ctx.lineTo(x, 8); ctx.closePath(); ctx.fill();
}

function drawPlayhead() {
  if (!timeline) return;
  syncInspector();
  syncAgentView();
  const canvas = $('overlay');
  const ctx = canvas.getContext('2d');
  const dpr = window.devicePixelRatio || 1;
  ctx.clearRect(0, 0, canvas.width / dpr, canvas.height / dpr);
  const x = playheadX();
  ctx.strokeStyle = css('--accent-playhead');
  ctx.lineWidth = 1;
  ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, canvas.height / dpr); ctx.stroke();
  const snapFrame = drag?.snap?.frame ?? markerSnapFrame();
  if (snapFrame != null) {
    const sx = Math.round(snapFrame * pxPerFrame - scrollX) + 0.5;
    ctx.save();
    ctx.strokeStyle = css('--snap-line');
    ctx.setLineDash([4, 4]);
    ctx.beginPath(); ctx.moveTo(sx, 0); ctx.lineTo(sx, canvas.height / dpr); ctx.stroke();
    ctx.restore();
  }
  drawRuler();
}

// MARK: Input

function frameAtClientX(clientX) {
  const left = $('ruler').getBoundingClientRect().left;
  const f = Math.round((clientX - left + scrollX) / pxPerFrame);
  return Math.min(Math.max(0, f), Math.max(0, timeline.durationFrames - 1));
}

function clipHit(clientX, clientY) {
  const rect = $('clips').getBoundingClientRect();
  const x = clientX - rect.left + scrollX, y = clientY - rect.top;
  const rows = trackRows(timeline);
  for (let index = 0; index < rows.length; index++) {
    const { track, top, height } = rows[index];
    if (y < top || y >= top + height) continue;
    const clip = track.clips.find((c) => x >= c.startFrame * pxPerFrame && x < (c.startFrame + c.durationFrames) * pxPerFrame);
    if (!clip) return null;
    return { clip, trackIndex: index, localX: x - clip.startFrame * pxPerFrame, width: clip.durationFrames * pxPerFrame };
  }
  return null;
}

function rowAtClientY(clientY) {
  const y = clientY - $('clips').getBoundingClientRect().top;
  const rows = trackRows(timeline);
  const index = rows.findIndex((r) => y >= r.top && y < r.top + r.height);
  if (index >= 0) return index;
  return y < (rows[0]?.top ?? 0) ? 0 : rows.length - 1;
}

function trimEdgeAt(localX, width) {
  if (width < TRIM_HANDLE_WIDTH * 3) return null;
  if (localX <= TRIM_HANDLE_WIDTH) return 'left';
  if (localX >= width - TRIM_HANDLE_WIDTH) return 'right';
  return null;
}

/// `claims` takes a press for something else on the element, such as a marker, instead of scrubbing.
function scrubWith(element, onDown, claims = () => false) {
  let scrubbing = false;
  element.addEventListener('pointerdown', (e) => {
    if (!timeline || claims(e)) return;
    stop();
    scrubbing = true;
    element.setPointerCapture(e.pointerId);
    element.classList.add('dragging');
    onDown(e);
  });
  element.addEventListener('pointermove', (e) => { if (scrubbing) onDown(e); });
  element.addEventListener('lostpointercapture', () => { scrubbing = false; element.classList.remove('dragging'); });
}

scrubWith($('ruler'), (e) => requestFrame(frameAtClientX(e.clientX)), (e) => beginMarkerPointer(e) || beginRangePointer(e));
scrubWith($('scrubBar'), (e) => {
  const rect = $('scrubBar').getBoundingClientRect();
  const t = Math.min(1, Math.max(0, (e.clientX - rect.left) / rect.width));
  const target = Math.round(t * Math.max(0, timeline.durationFrames - 1));
  keepPlayheadVisible();
  requestFrame(target);
});

$('clips').addEventListener('pointerdown', (e) => {
  if (!timeline || e.button !== 0) return;
  clearMarkerSelection();
  const hit = clipHit(e.clientX, e.clientY);
  if (tool === 'razor') {
    if (hit) split([hit.clip.id], frameAtClientX(e.clientX));
    return;
  }
  if (beginEditingPointer(e, hit)) return;
  // Alt (Option on the Mac) acts on the clip alone and duplicates instead of trimming.
  const group = e.altKey ? [hit.clip.id] : [hit.clip.id, ...hit.clip.linkedClipIds];
  const edge = e.altKey ? null : trimEdgeAt(hit.localX, hit.width);
  if (e.shiftKey && !edge) {
    const adding = !selection.has(hit.clip.id);
    for (const id of group) adding ? selection.add(id) : selection.delete(id);
    drawTimeline();
    return;
  }
  if (!selection.has(hit.clip.id)) selection = new Set(group);
  stop();
  drag = {
    kind: edge ? 'trim' : 'move', edge, leadId: hit.clip.id, clipIds: [...selection],
    ripple: Boolean(edge) && e.shiftKey, duplicate: !edge && e.altKey, newTrackAt: null,
    startX: e.clientX, startRow: hit.trackIndex, deltaFrames: 0, trackDelta: 0, active: false,
  };
  $('clips').setPointerCapture(e.pointerId);
  drawTimeline();
});

$('clips').addEventListener('pointermove', (e) => {
  if (!timeline) return;
  if (moveEditingPointer(e)) return;
  if (!drag) {
    const hit = tool === 'select' ? clipHit(e.clientX, e.clientY) : null;
    $('clips').style.cursor = hit && !e.altKey && trimEdgeAt(hit.localX, hit.width) ? 'ew-resize' : '';
    return;
  }
  const dx = e.clientX - drag.startX;
  const target = drag.kind === 'move' ? dropTargetAt(e.clientY) : null;
  const newTrackAt = target?.newTrackAt ?? null;
  const trackDelta = target && newTrackAt == null ? target.trackIndex - drag.startRow : 0;
  if (!drag.active && Math.abs(dx) < DRAG_THRESHOLD && trackDelta === 0 && newTrackAt == null) return;
  drag.active = true;
  const deltaFrames = Math.round(dx / pxPerFrame);
  if (deltaFrames === drag.deltaFrames && trackDelta === drag.trackDelta && newTrackAt === drag.newTrackAt) return;
  drag.deltaFrames = deltaFrames;
  drag.trackDelta = trackDelta;
  drag.newTrackAt = newTrackAt;
  requestPreview();
});

$('clips').addEventListener('pointerup', (e) => {
  if (endEditingPointer(e)) return;
  const finished = drag;
  drag = null;
  previewTimeline = null;
  if (finished?.active && ((finished.appliedDelta ?? finished.deltaFrames) !== 0 || finished.trackDelta !== 0 || finished.newTrackAt != null)) {
    runEdit(dragRequest(finished, false)).then((response) => {
      if (finished.duplicate && response?.clipIds?.length) { selection = new Set(response.clipIds); drawTimeline(); }
    });
  } else {
    drawTimeline();
  }
});

function cancelDrag() {
  if (!drag) return false;
  drag = null;
  previewTimeline = null;
  drawTimeline();
  return true;
}

// Previews snap and report the delta they used; the commit replays exactly that delta.
function dragRequest(d, preview) {
  const deltaFrames = preview ? d.deltaFrames : (d.appliedDelta ?? d.deltaFrames);
  const snap = preview
    ? { pixelsPerFrame: pxPerFrame, playheadFrame: frame, snappedTo: d.snap?.snappedTo ?? null, probeOffset: d.snap?.probeOffset ?? 0 }
    : undefined;
  if (d.kind === 'trim') return { command: d.ripple ? 'rippleTrim' : 'trim', clipId: d.leadId, edge: d.edge, deltaFrames, preview, snap };
  if (d.duplicate || d.newTrackAt != null) {
    return { command: 'moveClips', clipIds: d.clipIds, leadClipId: d.leadId, deltaFrames, trackDelta: d.trackDelta,
             newTrackAt: d.newTrackAt ?? undefined, duplicate: d.duplicate, preview, snap };
  }
  return { command: 'move', clipIds: d.clipIds, leadClipId: d.leadId, deltaFrames, trackDelta: d.trackDelta, preview, snap };
}

async function requestPreview() {
  previewPending = true;
  if (previewBusy) return;
  previewBusy = true;
  try {
    while (previewPending && drag) {
      previewPending = false;
      const current = drag;
      const response = await engine({ timelineId: timeline.id, ...dragRequest(current, true) });
      if (drag === current) {
        previewTimeline = response.previewTimeline;
        drag.appliedDelta = response.deltaFrames;
        drag.snap = response.snap;
        drawTimeline();
      }
    }
  } catch (error) {
    toast(error.message, true);
  } finally {
    previewBusy = false;
  }
}

$('timelineScroll').addEventListener('wheel', (e) => {
  if (!timeline) return;
  if (e.ctrlKey || e.metaKey) {
    e.preventDefault();
    const anchor = e.clientX - $('ruler').getBoundingClientRect().left;
    const value = Math.min(1000, Math.max(0, Number($('zoom').value) - e.deltaY * 2));
    $('zoom').value = value;
    applyZoom(value, anchor);
    drawTimeline();
  } else if (e.shiftKey || Math.abs(e.deltaX) > Math.abs(e.deltaY)) {
    e.preventDefault();
    scrollX += e.shiftKey ? e.deltaY : e.deltaX;
    clampScroll();
    drawTimeline();
  }
}, { passive: false });

$('zoom').addEventListener('input', () => {
  const playheadOnScreen = frame * pxPerFrame - scrollX;
  applyZoom(Number($('zoom').value), Math.min(Math.max(0, playheadOnScreen), tracksViewportWidth()));
  drawTimeline();
});

$('play').onclick = () => (playing ? stop() : play());
$('homeOpen').onclick = () => browse().catch((error) => { $('homeError').textContent = error.message; });
$('importMedia').onclick = importMedia;
$('homeNew').onclick = () => newProject().catch((error) => { $('homeError').textContent = error.message; });
$('toggleMedia').onclick = () => {
  $('workspace').classList.toggle('no-media');
  $('toggleMedia').classList.toggle('dim');
};
$('toggleInspector').onclick = () => {
  $('workspace').classList.toggle('no-inspector');
  $('toggleInspector').classList.toggle('dim');
};

document.addEventListener('keydown', (e) => {
  if (exporting) {
    e.preventDefault();
    if (e.key === 'Escape') exporting.cancelled = true;
    return;
  }
  if (!timeline || ['INPUT', 'TEXTAREA', 'SELECT'].includes(e.target.tagName)) return;
  if (e.key === 'Escape' && cancelDrag()) { e.preventDefault(); return; }
  if (handleMarkerKey(e)) return;
  if (handleEditingKey(e)) return;
  const command = e.metaKey || e.ctrlKey;
  const key = e.key.toLowerCase();
  if (command && key === 'z') { e.preventDefault(); e.shiftKey ? redo() : undo(); return; }
  if (command && key === 'y') { e.preventDefault(); redo(); return; }
  if (command && key === 's') { e.preventDefault(); save(); return; }
  if (command && key === 'k') { e.preventDefault(); splitAtPlayhead(); return; }
  if (!command && (e.key === 'Delete' || e.key === 'Backspace')) { e.preventDefault(); deleteSelection(); return; }
  const last = Math.max(0, timeline.durationFrames - 1);
  const step = e.shiftKey ? 10 : 1;
  const move = (f) => { e.preventDefault(); stop(); requestFrame(f); keepPlayheadVisible(); };
  if (e.key === ' ') { e.preventDefault(); playing ? stop() : play(); }
  else if (e.key === 'ArrowLeft') move(Math.max(0, frame - step));
  else if (e.key === 'ArrowRight') move(Math.min(last, frame + step));
  else if (e.key === 'Home') move(0);
  else if (e.key === 'End') move(last);
});

let resizeTimer = null;
new ResizeObserver(() => {
  if (!timeline) return;
  layoutTimeline();
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => { if (layoutPreview()) requestFrame(frame); }, 150);
}).observe($('workspace'));

// MARK: Editing

function setTool(name) {
  tool = name;
  $('toolSelect').classList.toggle('active', name === 'select');
  $('toolRazor').classList.toggle('active', name === 'razor');
  $('toolTrim').classList.toggle('active', name === 'trim');
  $('clips').classList.toggle('razor', name === 'razor');
  $('clips').classList.toggle('trim-tool', name === 'trim');
}

function updateEditState(state) {
  editState = state;
  $('editedBadge').hidden = !state.edited;
  const name = projectName(project.path);
  document.title = `${name}${state.edited ? ' — Edited' : ''} — Videro`;
  $('undoButton').disabled = !state.undoActionName;
  $('redoButton').disabled = !state.redoActionName;
  $('undoButton').title = state.undoActionName ? `Undo ${state.undoActionName}` : 'Undo';
  $('redoButton').title = state.redoActionName ? `Redo ${state.redoActionName}` : 'Redo';
}

function applyEdit(response) {
  const mediaIds = (p) => p?.media.map((m) => m.id).join('\n');
  const mediaChanged = mediaIds(project) !== mediaIds(response.project);
  project = response.project;
  if (mediaChanged) renderMedia();
  if (!timeline) return;
  updateEditState(response.editState);
  if (response.changed) editGeneration++;
  const targetId = response.timelineId ?? timeline.id;
  if (targetId !== timeline.id) { selectTimeline(targetId, false); return; }
  if (!response.changed) return;
  const wasEmpty = timeline.durationFrames === 0;
  const previousFps = timeline.fps;
  timeline = project.timelines.find((t) => t.id === targetId);
  renderTimelineTabs();
  // A frame-rate change rescales every frame; keep the playhead on the same moment.
  if (timeline.fps !== previousFps) frame = Math.round(frame * timeline.fps / previousFps);
  const ids = new Set(timeline.tracks.flatMap((t) => t.clips.map((c) => c.id)));
  selection = new Set([...selection].filter((id) => ids.has(id)));
  markersChanged();
  sourceTimeCache.clear();
  audioPlanCache = null;
  $('duration').textContent = timeline.durationTimecode;
  $('inspectorDuration').textContent = clockLabel(timeline.durationFrames / timeline.fps);
  frame = Math.min(frame, Math.max(0, timeline.durationFrames - 1));
  if (wasEmpty || timeline.fps !== previousFps) layoutTimeline(); else { clampScroll(); drawTimeline(); }
  refreshCanvasSettings();
  layoutPreview();
  requestFrame(frame);
}

async function runEdit(request) {
  if (!timeline) return null;
  stop();
  try {
    const response = await engine({ timelineId: timeline.id, ...request });
    applyEdit(response);
    return response;
  } catch (error) {
    toast(error.message, true);
    return null;
  }
}

function split(clipIds, atFrame) {
  return runEdit({ command: 'split', clipIds, frame: atFrame });
}

function splitAtPlayhead() {
  if (selection.size === 0) { toast('Select a clip to split it at the playhead'); return; }
  split([...selection], frame);
}

async function deleteSelection() {
  if (selection.size === 0) return;
  const response = await runEdit({ command: 'delete', clipIds: [...selection] });
  if (response?.changed) { selection = new Set(); drawTimeline(); }
}

const undo = () => runEdit({ command: 'undo' });
const redo = () => runEdit({ command: 'redo' });

async function save() {
  if (!project) return;
  try {
    const response = await engine({ command: 'save' });
    updateEditState(response.editState);
    writeProjectThumbnail(project.path, $('preview'));
    toast('Saved');
    setTimeout(() => { if ($('toast').textContent === 'Saved') toast(null); }, 1500);
  } catch (error) {
    toast(error.message, true);
  }
}

// MARK: Export

let exporting = null;

/// Renders every frame with the preview compositor at full size and encodes it with the timeline mix.
async function exportTimeline() {
  if (!timeline || exporting) return;
  if (timeline.durationFrames === 0) { toast('Add clips to the timeline to export it'); return; }
  if (timeline.outputColorSpace !== 'rec709') { toast('HDR timelines can only be exported on the Mac for now', true); return; }
  const path = await window.__TAURI__.dialog.save({
    title: 'Export', defaultPath: `${timeline.name}.mp4`, filters: [{ name: 'MPEG-4 Movie', extensions: ['mp4'] }],
  });
  if (!path) return;
  stop();
  const source = timeline, W = source.width, H = source.height, total = source.durationFrames;
  const job = exporting = { cancelled: false };
  $('exportTitle').textContent = `Exporting ${source.name}`;
  $('exportProgress').style.width = '0';
  $('exportStatus').textContent = '';
  $('exportSheet').hidden = false;
  let started = false;
  try {
    const plan = await audioPlan();
    await invoke('export_start', { path, width: W, height: H, fps: source.fps, totalFrames: total, plan });
    started = true;
    const ctx = new OffscreenCanvas(W, H).getContext('2d', { willReadFrequently: true });
    for (let f = 0; f < total; f++) {
      if (job.cancelled) break;
      const result = (await engine({ command: 'frame', timelineId: source.id, frame: f })).frame;
      const missing = result.layers.find((layer) => !layer.text && layer.status !== 'ready');
      if (missing) throw new Error(`The clip at ${result.timecode} is ${missing.status}, so it can't be exported`);
      await Promise.all([loadTextFonts(result.layers, H), LookGL.get()?.prepare(result.layers)]);
      const images = await Promise.all(result.layers.map((layer) => layerImage(layer, W, H, 'export_media_frame')));
      compositeLayers(ctx, W, H, result.layers, images);
      await invoke('export_frame', new Uint8Array(ctx.getImageData(0, 0, W, H).data.buffer));
      $('exportProgress').style.width = `${(f + 1) / total * 100}%`;
      $('exportStatus').textContent = `${f + 1} of ${total} frames`;
    }
    if (job.cancelled) { await invoke('export_cancel'); toast('Export cancelled'); return; }
    const unreadable = await invoke('export_finish');
    const silent = plan.skipped.length + unreadable.length;
    toast(silent ? `Exported. Audio from ${silent} clip${silent > 1 ? 's' : ''} isn't in it yet` : `Exported ${projectName(path)}`, silent > 0);
    notifyExportFinished(source.name, W, H, silent);
  } catch (error) {
    if (started) await invoke('export_cancel');
    toast(`Export failed: ${error.message ?? error}`, true);
    notifyExportFailed(source.name, String(error.message ?? error));
  } finally {
    exporting = null;
    $('exportSheet').hidden = true;
  }
}

$('exportButton').onclick = exportTimeline;
$('exportCancel').onclick = () => { if (exporting) exporting.cancelled = true; };

async function confirmDiscard() {
  if (!editState.edited) return true;
  return window.__TAURI__.dialog.ask("Your changes to this project will be lost if you don't save them.", {
    title: 'Discard unsaved changes?', kind: 'warning', okLabel: 'Discard', cancelLabel: 'Cancel',
  });
}

$('undoButton').onclick = undo;
$('redoButton').onclick = redo;
$('toolSelect').onclick = () => setTool('select');
$('toolRazor').onclick = () => setTool('razor');

window.__TAURI__.window.getCurrentWindow().onCloseRequested(async (event) => {
  if (!(await confirmDiscard())) { event.preventDefault(); return; }
  if (exporting) { exporting.cancelled = true; await invoke('export_cancel'); }
});

function clockLabel(seconds) {
  const s = Math.floor(seconds), h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60;
  const ss = String(s % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${ss}` : `${m}:${ss}`;
}

renderIcons();
setPlayIcon('play');
invoke('launch_project').then((path) => { if (path) openProject(path); });
