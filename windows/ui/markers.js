// Timeline markers: flags in the ruler, the marker editor, voice notes and marker requests for the agent.
// Every change goes through the engine, which applies VideroCore's marker rules and records undo.

const markerState = {
  selection: new Set(),
  drag: null,
  previewBusy: false,
  previewPending: false,
  editor: null,
  // The Index tab's time or duration field mid-scrub.
  panelPreview: null,
  run: null,
  press: null,
  voice: null,
};
const RIPPLE_MARKERS_KEY = 'rippleTimelineMarkers';
const VOICE_SAMPLE_RATE = 16000;
const MAX_VOICE_SAMPLES = VOICE_SAMPLE_RATE * 180;

const cssPx = (name) => parseFloat(css(name));

function ripplesMarkers() {
  return localStorage.getItem(RIPPLE_MARKERS_KEY) !== 'false';
}

function hexToRGBA(hex) {
  const value = parseInt(hex.slice(1), 16);
  return { r: (value >> 16 & 255) / 255, g: (value >> 8 & 255) / 255, b: (value & 255) / 255, a: 1 };
}

function rgbaToHex(color) {
  return `#${[color.r, color.g, color.b].map((v) => Math.round(v * 255).toString(16).padStart(2, '0')).join('').toUpperCase()}`;
}

function rgbaCSS(color, alpha = color.a) {
  return `rgba(${[color.r, color.g, color.b].map((v) => Math.round(v * 255)).join(',')},${alpha})`;
}

function sameMarker(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

// MARK: Ruler geometry and drawing

/// The timeline's markers with the dragged marker or the editor's draft in place of the committed one.
function displayedMarkers() {
  const replacement = markerState.drag?.preview ?? markerState.editor?.draft ?? markerState.panelPreview;
  const list = timeline?.markers ?? [];
  return replacement ? list.map((m) => (m.id === replacement.id ? replacement : m)) : list;
}

function markerFlagRect(marker) {
  const width = cssPx('--marker-flag-width');
  return { x: marker.startFrame * pxPerFrame - scrollX - width / 2, y: 0, w: width, h: cssPx('--marker-flag-height') };
}

/// A range is grabbed by the outer halves of its two flags; the bar between them is not a target.
function markerHitRects(marker) {
  const flag = markerFlagRect(marker), slop = cssPx('--marker-hit-slop');
  const rects = marker.durationFrames > 0
    ? [{ ...flag, w: flag.w / 2 }, { ...flag, x: (marker.startFrame + marker.durationFrames) * pxPerFrame - scrollX, w: flag.w / 2 }]
    : [flag];
  return rects.map((r) => ({ x: r.x - slop, y: r.y - slop, w: r.w + slop * 2, h: r.h + slop * 2 }));
}

function markerAt(clientX, clientY) {
  const rect = $('ruler').getBoundingClientRect();
  const x = clientX - rect.left, y = clientY - rect.top;
  return [...displayedMarkers()].reverse()
    .find((m) => markerHitRects(m).some((r) => x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h));
}

function traceMarkerFlag(ctx, rect, half) {
  const { x, y, w, h } = rect, mid = x + w / 2, shoulder = y + h - w / 2, tip = [mid, y + h];
  const points = half === 'start' ? [[x, y], [mid, y], tip, [x, shoulder]]
    : half === 'end' ? [[mid, y], [x + w, y], [x + w, shoulder], tip]
      : [[x, y], [x + w, y], [x + w, shoulder], tip, [x, shoulder]];
  ctx.beginPath();
  points.forEach(([px, py], i) => (i ? ctx.lineTo(px, py) : ctx.moveTo(px, py)));
  ctx.closePath();
}

/// Point markers are flags; ranges are a bar between half flags, as TimelineMarkerRenderer draws them.
function drawMarkers(ctx) {
  for (const marker of displayedMarkers()) {
    const flag = markerFlagRect(marker);
    const selected = markerState.selection.has(marker.id);
    const shapes = [[flag, null]];
    if (marker.durationFrames > 0) {
      const startX = marker.startFrame * pxPerFrame - scrollX;
      const endX = (marker.startFrame + marker.durationFrames) * pxPerFrame - scrollX;
      ctx.fillStyle = rgbaCSS(marker.color, marker.color.a * Number(css('--opacity-strong')));
      ctx.fillRect(startX, 0, Math.max(0, endX - startX), cssPx('--marker-range-bar-height'));
      shapes.splice(0, 1, [flag, 'start'], [{ ...flag, x: flag.x + endX - startX }, 'end']);
    }
    for (const [rect, half] of shapes) {
      traceMarkerFlag(ctx, rect, half);
      ctx.fillStyle = rgbaCSS(marker.color);
      ctx.fill();
      ctx.strokeStyle = css(selected ? '--marker-border-selected' : '--marker-border');
      ctx.lineWidth = cssPx(selected ? '--border-width-medium' : '--border-width-thin');
      ctx.stroke();
    }
  }
}

function markerSnapFrame() {
  return markerState.drag?.snap?.frame;
}

// MARK: Editing

/// Sends a marker edit to the engine without stopping playback; returns the response, or null after a toast.
async function markerEdit(request, refusal) {
  try {
    const response = await engine({ timelineId: timeline.id, ...request });
    applyEdit(response);
    return response;
  } catch (error) {
    toast(refusal ?? error.message, true);
    return null;
  }
}

async function addMarkerAtPlayhead() {
  if (!timeline) return null;
  const response = await markerEdit({ command: 'addMarker', frame }, "Couldn't add marker.");
  if (!response?.markerId) return null;
  markerState.selection = new Set([response.markerId]);
  selection = new Set();
  drawTimeline();
  openMarkerEditor(response.markerId);
  return response.markerId;
}

function deleteSelectedMarkers() {
  const ids = [...markerState.selection];
  return markerEdit({ command: 'deleteMarkers', markerIds: ids }, "Couldn't delete marker.");
}

function clearMarkerSelection() {
  markerState.selection.clear();
}

/// Called after every applied edit: drops vanished markers from the selection and editor, and updates request progress.
function markersChanged() {
  const markers = new Map((timeline.markers ?? []).map((m) => [m.id, m]));
  markerState.selection = new Set([...markerState.selection].filter((id) => markers.has(id)));
  const editor = markerState.editor;
  if (editor) {
    const current = markers.get(editor.markerId);
    if (!current) closeMarkerEditor();
    else if (sameMarker(editor.draft, editor.original)) { editor.original = current; editor.draft = structuredClone(current); fillMarkerEditor(); }
  }
  updateMarkerRequestProgress();
}

/// Called before another timeline or project shows; `commit` keeps an open editor's draft.
function resetMarkers(commit) {
  cancelMarkerDrag();
  cancelVoiceMarker();
  if (commit) commitMarkerDraft();
  closeMarkerEditor();
  markerState.selection.clear();
}

function markersProjectOpened() {
  markerState.run = null;
  renderMarkerRequestButton();
  renderRippleMarkersToggle();
  engine({ command: 'setRipplesMarkers', ripplesMarkers: ripplesMarkers() }).catch((error) => toast(error.message, true));
}

// MARK: Ruler input

function rulerFrameAt(clientX) {
  return Math.max(0, Math.round((clientX - $('ruler').getBoundingClientRect().left + scrollX) / pxPerFrame));
}

/// Starts selecting or dragging the marker under the pointer; returns false when there is none so the ruler scrubs.
function beginMarkerPointer(e) {
  if (e.button !== 0) return false;
  const hit = markerAt(e.clientX, e.clientY);
  const original = hit && timeline.markers.find((m) => m.id === hit.id);
  if (!original) return false;
  stop();
  markerState.selection = new Set([original.id]);
  selection = new Set();
  markerState.drag = {
    original, movingEnd: e.altKey, grabFrame: rulerFrameAt(e.clientX), startX: e.clientX,
    target: null, active: false, preview: null, snap: null,
  };
  $('ruler').setPointerCapture(e.pointerId);
  $('ruler').style.cursor = e.altKey ? 'ew-resize' : 'grabbing';
  drawTimeline();
  return true;
}

$('ruler').addEventListener('pointermove', (e) => {
  if (!timeline) return;
  const drag = markerState.drag;
  if (!drag) {
    $('ruler').style.cursor = markerAt(e.clientX, e.clientY) ? (e.altKey ? 'ew-resize' : 'grab') : '';
    return;
  }
  if (!drag.active && Math.abs(e.clientX - drag.startX) < DRAG_THRESHOLD) return;
  drag.active = true;
  const pointerFrame = rulerFrameAt(e.clientX);
  const target = drag.movingEnd ? pointerFrame : drag.original.startFrame + pointerFrame - drag.grabFrame;
  if (target === drag.target) return;
  drag.target = target;
  requestMarkerPreview();
});

$('ruler').addEventListener('pointerup', () => {
  const drag = markerState.drag;
  if (!drag) return;
  markerState.drag = null;
  $('ruler').style.cursor = '';
  const moved = drag.active && drag.preview && !sameMarker(drag.preview, drag.original);
  if (!moved) { drawPlayhead(); return; }
  const value = drag.movingEnd ? drag.preview.startFrame + drag.preview.durationFrames : drag.preview.startFrame;
  markerEdit({ command: 'moveMarker', markerId: drag.original.id, frame: value, movingEnd: drag.movingEnd }, "Couldn't change marker.");
});

$('ruler').addEventListener('dblclick', (e) => {
  const hit = timeline && markerAt(e.clientX, e.clientY);
  if (hit) openMarkerEditor(hit.id);
});

/// The engine snaps the drag the way the Mac does; only the latest pointer position is previewed.
async function requestMarkerPreview() {
  markerState.previewPending = true;
  if (markerState.previewBusy) return;
  markerState.previewBusy = true;
  try {
    while (markerState.previewPending && markerState.drag) {
      markerState.previewPending = false;
      const drag = markerState.drag;
      const response = await engine({
        command: 'moveMarker', timelineId: timeline.id, markerId: drag.original.id, frame: drag.target,
        movingEnd: drag.movingEnd, preview: true,
        snap: { pixelsPerFrame: pxPerFrame, playheadFrame: frame, snappedTo: drag.snap?.snappedTo ?? null, probeOffset: drag.snap?.probeOffset ?? 0 },
      });
      if (markerState.drag === drag) {
        drag.preview = response.previewTimeline.markers.find((m) => m.id === drag.original.id);
        drag.snap = response.snap;
        drawPlayhead();
      }
    }
  } catch (error) {
    toast(error.message, true);
  } finally {
    markerState.previewBusy = false;
  }
}

function cancelMarkerDrag() {
  if (!markerState.drag) return false;
  markerState.drag = null;
  $('ruler').style.cursor = '';
  drawPlayhead();
  return true;
}

// MARK: Keyboard

/// M adds a marker at the playhead (holding it dictates a voice note); Delete removes selected markers; Escape backs out.
function handleMarkerKey(e) {
  const command = e.metaKey || e.ctrlKey;
  if (e.key.toLowerCase() === 'm' && !command && !e.altKey) {
    e.preventDefault();
    if (!e.repeat && !markerState.press) beginMarkerKeyPress();
    return true;
  }
  if (e.key === 'Escape') {
    if (cancelMarkerDrag()) return true;
    if (markerState.editor) { cancelMarkerEditor(); return true; }
    if (!markerState.selection.size) return false;
    markerState.selection.clear();
    drawPlayhead();
    return true;
  }
  if (!command && (e.key === 'Delete' || e.key === 'Backspace') && markerState.selection.size) {
    e.preventDefault();
    deleteSelectedMarkers();
    return true;
  }
  return false;
}

function beginMarkerKeyPress() {
  const press = { released: false, timer: null, recording: false };
  markerState.press = press;
  addMarkerAtPlayhead().then((id) => {
    if (!id || press.released) return;
    press.timer = setTimeout(() => {
      press.timer = null;
      press.recording = true;
      beginVoiceMarker(id, press);
    }, parseFloat(css('--marker-voice-hold-delay')));
  });
}

/// Releasing M before the hold delay leaves a plain marker; after it, the recording is transcribed.
function endMarkerKeyPress(cancelled = false) {
  const press = markerState.press;
  if (!press) return;
  markerState.press = null;
  press.released = true;
  if (press.timer) clearTimeout(press.timer);
  else if (cancelled) cancelVoiceMarker();
  else if (press.recording) finishVoiceMarker();
}

// While M is held its repeats must not type into the editor that just opened.
document.addEventListener('keydown', (e) => {
  if (!markerState.press) return;
  if (e.key.toLowerCase() === 'm') { e.preventDefault(); e.stopPropagation(); }
  if (e.key === 'Escape') endMarkerKeyPress(true);
}, true);
document.addEventListener('keyup', (e) => { if (e.key.toLowerCase() === 'm') endMarkerKeyPress(); }, true);
window.addEventListener('blur', () => endMarkerKeyPress());

// MARK: Marker editor

const markerEditorElement = $('markerEditor');

function returnFocusToTimeline() {
  if (markerEditorElement.contains(document.activeElement)) $('timelineScroll').focus({ preventScroll: true });
}

function openMarkerEditor(id) {
  const marker = timeline.markers.find((m) => m.id === id);
  if (!marker) return;
  commitMarkerDraft();
  closeMarkerEditor();
  markerState.selection = new Set([id]);
  markerState.editor = { markerId: id, original: marker, draft: structuredClone(marker) };
  $('markerSpeechModel').hidden = true;
  fillMarkerEditor();
  markerEditorElement.hidden = false;
  positionMarkerEditor();
  renderVoiceMarker();
  drawPlayhead();
  $('markerComment').focus();
}

function positionMarkerEditor() {
  const editor = markerState.editor;
  if (!editor) return;
  const ruler = $('ruler').getBoundingClientRect();
  const anchorX = ruler.left + editor.draft.startFrame * pxPerFrame - scrollX;
  const { width, height } = markerEditorElement.getBoundingClientRect();
  const gap = cssPx('--spacing-sm'), inset = cssPx('--spacing-sm-md');
  const above = ruler.top - gap - height;
  markerEditorElement.style.left = `${Math.min(Math.max(inset, anchorX - width / 2), innerWidth - width - inset)}px`;
  markerEditorElement.style.top = `${above >= inset ? above : ruler.top + cssPx('--marker-flag-height') + gap}px`;
}

async function fillMarkerEditor() {
  const editor = markerState.editor;
  const { draft } = editor;
  if (document.activeElement !== $('markerName')) $('markerName').value = draft.name;
  if (document.activeElement !== $('markerComment')) $('markerComment').value = draft.comment;
  const selectedHex = rgbaToHex(draft.color);
  $('markerColors').replaceChildren(...css('--marker-presets').split(/\s+/).map((hex) => {
    const swatch = document.createElement('button');
    swatch.className = `marker-swatch${hex.toUpperCase() === selectedHex ? ' selected' : ''}`;
    swatch.setAttribute('aria-label', hex);
    swatch.innerHTML = `<svg width="100%" height="100%" viewBox="0 0 10 12"><path d="M0 0H10V7L5 12L0 7Z" fill="${hex}"/></svg>`;
    swatch.onclick = () => { editor.draft.color = hexToRGBA(hex); fillMarkerEditor(); drawPlayhead(); };
    return swatch;
  }));
  for (const button of $('markerStatus').children) button.classList.toggle('active', button.dataset.status === draft.status);
  await showMarkerTimecodes();
}

async function showMarkerTimecodes() {
  const editor = markerState.editor;
  const fields = [['markerTime', 'startFrame'], ['markerDuration', 'durationFrames']]
    .filter(([id]) => document.activeElement !== $(id));
  if (!editor || !fields.length) return;
  try {
    const { timecodes } = await engine({ command: 'timecodes', fps: timeline.fps, frames: fields.map(([, key]) => editor.draft[key]) });
    if (markerState.editor !== editor) return;
    fields.forEach(([id], i) => { $(id).value = timecodes[i]; });
  } catch (error) {
    toast(error.message, true);
  }
}

function setMarkerDraftFrames(key, value) {
  markerState.editor.draft[key] = Math.max(0, value);
  showMarkerTimecodes();
  drawPlayhead();
}

async function commitTimecodeField(id, key) {
  const editor = markerState.editor;
  if (!editor) return;
  try {
    const { frames } = await engine({ command: 'parseTimecodes', fps: timeline.fps, texts: [$(id).value] });
    if (markerState.editor !== editor) return;
    if (frames[0] != null) setMarkerDraftFrames(key, frames[0]); else showMarkerTimecodes();
  } catch (error) {
    toast(error.message, true);
  }
}

/// A frame field scrubs a frame per pixel when dragged, never below 0, and takes typing when clicked.
/// `preview` gets each scrubbed value; `end(moved)` runs when the drag finishes or is cancelled.
function scrubFrameField(input, start, preview, end = () => {}) {
  let scrub = null;
  input.addEventListener('pointerdown', (e) => {
    if (document.activeElement === input || e.button !== 0) return;
    e.preventDefault();
    scrub = { x: e.clientX, value: start(), moved: false };
    input.setPointerCapture(e.pointerId);
  });
  input.addEventListener('pointermove', (e) => {
    if (!scrub) return;
    const delta = Math.round(e.clientX - scrub.x);
    if (!scrub.moved && Math.abs(delta) < DRAG_THRESHOLD) return;
    scrub.moved = true;
    preview(Math.max(0, scrub.value + delta));
  });
  input.addEventListener('pointerup', () => {
    if (!scrub) return;
    const { moved } = scrub;
    scrub = null;
    if (!moved) { input.focus(); input.select(); }
    end(moved);
  });
  input.addEventListener('pointercancel', () => {
    if (!scrub) return;
    scrub = null;
    end(false);
  });
}

/// Time fields scrub a frame per pixel when dragged and take a typed timecode when clicked.
for (const [id, key] of [['markerTime', 'startFrame'], ['markerDuration', 'durationFrames']]) {
  const input = $(id);
  scrubFrameField(input, () => markerState.editor.draft[key], (value) => setMarkerDraftFrames(key, value));
  input.addEventListener('change', () => commitTimecodeField(id, key));
  input.addEventListener('keydown', (e) => { if (e.key === 'Enter' && !(e.metaKey || e.ctrlKey)) input.blur(); });
}

$('markerName').addEventListener('input', () => { markerState.editor.draft.name = $('markerName').value; });
$('markerComment').addEventListener('input', () => { markerState.editor.draft.comment = $('markerComment').value; });
for (const button of $('markerStatus').children) {
  button.onclick = () => { markerState.editor.draft.status = button.dataset.status; fillMarkerEditor(); };
}

markerEditorElement.addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Escape') { e.preventDefault(); cancelMarkerEditor(); }
  else if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); applyMarkerEditor(); }
});

$('markerDone').onclick = () => applyMarkerEditor();
$('markerRemove').onclick = () => {
  const editor = markerState.editor;
  cancelVoiceMarker();
  closeMarkerEditor();
  markerEdit({ command: 'deleteMarkers', markerIds: [editor.markerId] }, "Couldn't delete marker.");
};

/// Done: applies the draft as one "Edit Marker" step; a refused draft keeps the editor open.
async function applyMarkerEditor() {
  const editor = markerState.editor;
  if (!editor) return;
  if (!sameMarker(editor.draft, editor.original)) {
    const response = await markerEdit({ command: 'updateMarker', marker: editor.draft }, 'Check the marker name, position, and duration.');
    if (!response) return;
  }
  markerState.selection.clear();
  closeMarkerEditor();
}

/// Clicking away keeps what was typed, the same as Done.
function commitMarkerDraft() {
  const editor = markerState.editor;
  if (!editor || sameMarker(editor.draft, editor.original)) return;
  markerEdit({ command: 'updateMarker', marker: editor.draft }, 'Check the marker name, position, and duration.');
}

/// Escape: the marker keeps what it had before the editor opened.
function cancelMarkerEditor() {
  cancelVoiceMarker();
  closeMarkerEditor();
}

function closeMarkerEditor() {
  if (!markerState.editor) return;
  returnFocusToTimeline();
  markerState.editor = null;
  markerEditorElement.hidden = true;
  markerEditorElement.classList.remove('recording');
  if (timeline) drawPlayhead();
}

document.addEventListener('pointerdown', (e) => {
  if (markerState.editor && !markerEditorElement.contains(e.target)) {
    commitMarkerDraft();
    closeMarkerEditor();
  }
  if (!$('markerMenu').hidden && !$('markerTool').contains(e.target)) $('markerMenu').hidden = true;
}, true);

// MARK: Voice markers

/// Holding M records from the microphone into the marker's comment, transcribed by the on-device speech model.
async function beginVoiceMarker(markerId, press) {
  if (markerState.voice) return;
  let status;
  try {
    status = await invoke('transcription_model_status');
  } catch (error) {
    toast(String(error), true);
    return;
  }
  if (status.state !== 'installed') {
    showMarkerSpeechModel(status);
    toast('Download the speech model to add voice markers.', true);
    return;
  }
  if (press.released) return;
  const voice = { markerId, phase: 'recording', resumes: playing && Preferences.voiceMarkers().resumesPlayback, samples: [], count: 0, level: 0, capture: null };
  stop();
  markerState.voice = voice;
  voice.start = startVoiceCapture(voice);
  voice.start.catch(() => {});
  renderVoiceMarker();
}

async function startVoiceCapture(voice) {
  const stream = await navigator.mediaDevices.getUserMedia({
    audio: {
      channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false,
      deviceId: Preferences.voiceMarkers().microphoneId ? { ideal: Preferences.voiceMarkers().microphoneId } : undefined,
    },
  });
  const context = new AudioContext({ sampleRate: VOICE_SAMPLE_RATE });
  voice.capture = { stream, context };
  await context.audioWorklet.addModule('voice-capture.js');
  const node = new AudioWorkletNode(context, 'voice-capture', { numberOfOutputs: 0 });
  node.port.onmessage = ({ data }) => {
    if (voice.count >= MAX_VOICE_SAMPLES) return;
    voice.samples.push(data);
    voice.count += data.length;
    showVoiceLevel(voice, data);
  };
  context.createMediaStreamSource(stream).connect(node);
  if (markerState.voice !== voice) stopVoiceCapture(voice);
}

function stopVoiceCapture(voice) {
  if (!voice.capture) return;
  voice.capture.stream.getTracks().forEach((track) => track.stop());
  voice.capture.context.close();
  voice.capture = null;
}

/// RMS mapped across the speech range the Mac recorder meters, from the floor in dB to full scale.
function showVoiceLevel(voice, samples) {
  let sum = 0;
  for (const s of samples) sum += s * s;
  const floor = Number(css('--marker-voice-level-floor-db'));
  const db = 20 * Math.log10(Math.max(Math.sqrt(sum / samples.length), Number.MIN_VALUE));
  const level = Math.min(1, Math.max(0, (db - floor) / -floor));
  if (Math.abs(level - voice.level) < 0.02) return;
  voice.level = level;
  markerEditorElement.style.setProperty('--voice-level', level.toFixed(2));
}

async function finishVoiceMarker() {
  const voice = markerState.voice;
  if (!voice || voice.phase !== 'recording') return;
  voice.phase = 'transcribing';
  renderVoiceMarker();
  let text = '', failure = null;
  try {
    await voice.start;
    stopVoiceCapture(voice);
    const samples = new Float32Array(voice.count);
    let offset = 0;
    for (const chunk of voice.samples) { samples.set(chunk, offset); offset += chunk.length; }
    if (samples.length) text = await invoke('transcribe_voice_note', new Uint8Array(samples.buffer));
  } catch (error) {
    stopVoiceCapture(voice);
    failure = error;
  }
  if (markerState.voice !== voice) return;
  markerState.voice = null;
  renderVoiceMarker();
  await deliverVoiceNote(text, failure, voice.markerId);
  if (voice.resumes) play();
}

function cancelVoiceMarker() {
  const voice = markerState.voice;
  if (!voice) return;
  markerState.voice = null;
  stopVoiceCapture(voice);
  renderVoiceMarker();
}

/// The open editor owns the draft, so it gets the text and stays open; otherwise the marker is edited directly.
async function deliverVoiceNote(text, failure, markerId) {
  if (failure) {
    const message = String(failure.message ?? failure);
    if (failure.name === 'NotAllowedError') toast('Allow microphone access to dictate markers.', true);
    else if (message.startsWith('model_not_installed')) { showMarkerSpeechModel({ state: 'notInstalled' }); toast('Download the speech model to add voice markers.', true); }
    else toast("Couldn't transcribe the voice note.", true);
  } else if (!text.trim()) {
    toast('No speech detected.');
  }
  const editor = markerState.editor?.markerId === markerId ? markerState.editor : null;
  const marker = editor?.draft ?? timeline.markers.find((m) => m.id === markerId);
  if (!marker) return;
  let noted;
  try {
    noted = (await engine({ command: 'applyVoiceNote', marker, voiceNote: text, colorHex: css('--marker-voice-color') })).marker;
  } catch (error) {
    toast(error.message, true);
    return;
  }
  if (!editor) {
    markerEdit({ command: 'updateMarker', marker: noted }, "Couldn't add the voice note to the marker.");
    return;
  }
  if (markerState.editor !== editor) return;
  editor.draft = noted;
  $('markerComment').value = noted.comment;
  fillMarkerEditor();
  drawPlayhead();
  returnFocusToTimeline();
  if (!failure && !Preferences.voiceMarkers().keepsEditorOpen) await applyMarkerEditor();
}

function renderVoiceMarker() {
  const voice = markerState.voice;
  const active = voice && voice.markerId === markerState.editor?.markerId;
  markerEditorElement.classList.toggle('recording', Boolean(active && voice.phase === 'recording'));
  if (!active) markerEditorElement.style.setProperty('--voice-level', '0');
  const status = $('markerVoiceStatus');
  status.hidden = !active;
  status.classList.toggle('transcribing', Boolean(active && voice.phase === 'transcribing'));
  status.querySelector('span').textContent = active ? (voice.phase === 'recording' ? 'Listening…' : 'Transcribing…') : '';
}

function showMarkerSpeechModel(status) {
  if (!markerState.editor) return;
  const button = $('markerSpeechModelDownload');
  $('markerSpeechModel').hidden = status.state === 'installed';
  if (status.state === 'downloading') {
    $('markerSpeechModelText').textContent = `Downloading the speech model… ${Math.round(status.fraction * 100)}%`;
    button.textContent = 'Cancel';
  } else {
    $('markerSpeechModelText').textContent = status.state === 'failed'
      ? `The speech model didn’t download: ${status.message}`
      : 'Voice markers need the on-device speech model (490 MB).';
    button.textContent = 'Download';
  }
  positionMarkerEditor();
}

$('markerSpeechModelDownload').onclick = async () => {
  if ($('markerSpeechModelDownload').textContent === 'Cancel') { invoke('transcription_model_cancel'); return; }
  try {
    showMarkerSpeechModel(await invoke('transcription_model_install'));
  } catch (error) {
    if (!String(error).startsWith('cancelled')) toast(String(error), true);
  }
};

window.__TAURI__.event.listen('transcription-model-progress', ({ payload }) => {
  if (!$('markerSpeechModel').hidden) showMarkerSpeechModel(payload);
});

// MARK: Toolbar

function renderRippleMarkersToggle() {
  $('rippleMarkersToggle').setAttribute('aria-checked', String(ripplesMarkers()));
}

$('addMarker').onclick = () => addMarkerAtPlayhead();
$('markerMenuButton').onclick = () => { $('markerMenu').hidden = !$('markerMenu').hidden; };
$('rippleMarkersToggle').onclick = async () => {
  const ripples = !ripplesMarkers();
  $('markerMenu').hidden = true;
  try {
    await engine({ command: 'setRipplesMarkers', ripplesMarkers: ripples });
    localStorage.setItem(RIPPLE_MARKERS_KEY, String(ripples));
    renderRippleMarkersToggle();
  } catch (error) {
    toast(error.message, true);
  }
};

// MARK: Marker requests

/// Sends the open markers with comments to the agent in a new chat; progress follows them as the agent sets each to review.
async function applyMarkerRequests() {
  if (!timeline || agent.busy) return;
  let requests;
  try {
    requests = (await engine({ command: 'markerRequests', timelineId: timeline.id })).markerRequests;
  } catch (error) {
    const none = error.message.startsWith('no_marker_requests');
    toast(none ? 'No open markers with a comment to apply.' : error.message, !none);
    return;
  }
  const timelineId = timeline.id;
  const conversationId = await startAgentChat(requests.prompt);
  if (!conversationId) return;
  markerState.run = { conversationId, timelineId, markerIds: requests.markerIds, progress: 0 };
  renderMarkerRequestButton();
}

async function updateMarkerRequestProgress() {
  const run = markerState.run;
  if (!run || run.timelineId !== timeline.id) return;
  try {
    const { progress } = await engine({ command: 'markerRequestProgress', timelineId: run.timelineId, markerIds: run.markerIds });
    if (markerState.run !== run) return;
    run.progress = progress;
    renderMarkerRequestButton();
  } catch (error) {
    toast(error.message, true);
  }
}

function renderMarkerRequestButton() {
  const button = $('applyMarkerRequests');
  const run = markerState.run;
  button.disabled = Boolean(agent?.busy);
  button.title = run ? 'Applying marker comments…' : 'Apply Marker Comments with AI';
  if (!run) { button.innerHTML = iconSVG('wand', 13); return; }
  const circumference = 2 * Math.PI * 3.5;
  button.innerHTML = `<svg class="progress-pie" viewBox="0 0 14 14" aria-label="${Math.round(run.progress * 100)}%">
    <circle cx="7" cy="7" r="3.5" fill="none" stroke="currentColor" stroke-width="7" transform="rotate(-90 7 7)"
      stroke-dasharray="${Math.min(1, Math.max(0, run.progress)) * circumference} ${circumference}"/>
    <circle cx="7" cy="7" r="6.5" fill="none" stroke="currentColor" stroke-width="1"/></svg>`;
}

$('applyMarkerRequests').onclick = applyMarkerRequests;

window.__TAURI__.event.listen('agent-chat', ({ payload }) => {
  const run = markerState.run;
  if (run && payload.conversationId === run.conversationId && ['done', 'failed', 'stopped'].includes(payload.event.type)) {
    markerState.run = null;
  }
  // The agent panel updates its busy state in its own listener for this event.
  setTimeout(renderMarkerRequestButton, 0);
});
