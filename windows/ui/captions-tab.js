// Captions tab, as the Mac's CaptionTab: the source, settings, style and animation of captions generated from the
// timeline's speech, with a draggable preview over the viewer. Generate is the engine's generateCaptions, the same
// rules as the agent's add_captions, as one undo step; transcripts come first through the Index tab's speech model flow.
// The tab's settings start over each time it opens, as the Mac's do.

const CAPTION_PREVIEW_TEXT = 'Captions will look like this';
const CAPTION_MAX_WORDS = 50;
const CAPTION_MAX_CHARACTERS = 200;
const CAPTION_GAP_STEP = 0.05;
const CAPTION_POSITION_RANGE = 10;
const CAPTION_AGENT_TASKS = [
  ['Remove filler words', "remove filler words (um, uh, er, like, you know) from the captions, keeping each caption's timing unchanged."],
  ['Fix names & jargon', 'fix any misspelled names, brand names, or technical jargon in the captions using the surrounding context, keeping timing unchanged.'],
  ['Add emoji', 'add relevant emoji to the captions, keeping the text and timing otherwise unchanged.'],
];
const CAPTION_TRANSLATE_LANGUAGES = ['Spanish', 'French', 'German', 'Italian', 'Portuguese', 'Japanese', 'Korean', 'Chinese', 'Hindi', 'Arabic'];

const captions = {
  setup: null, updaters: [], previewEnabled: true,
  shown: null, committed: null, styleSeq: 0,
  center: [0.5, 0.5], preset: 'none', highlight: null,
  trackId: null, selectedTargets: [], maxWords: 0, maxCharacters: 0, maximumGapSeconds: 0,
  sources: null, sourcesSeq: 0, selectionKey: null,
  generating: false, generateSeq: 0, note: null,
  preview: null, previewSeq: 0, drag: null,
};

const captionsVisible = () => !$('captionsSection').hidden;

function captionsProjectOpened() {
  Object.assign(captions, { previewEnabled: true, generating: false, note: null, preview: null, sources: null, selectionKey: null });
  captions.generateSeq++;
  captions.sourcesSeq++;
  layoutCaptionPreview();
}

async function showCaptionsTab() {
  try {
    captions.setup ??= (await engine({ command: 'captionsSetup' })).captions.setup;
    await loadTextLayout();
  } catch (error) {
    $('captionsBody').replaceChildren(el('div', 'index-message', engineMessage(error)));
    return;
  }
  if (!captionsVisible()) return;
  const setup = captions.setup, style = { style: setup.style, fields: setup.fields };
  Object.assign(captions, {
    shown: style, committed: style, center: [...setup.center], preset: 'none', highlight: setup.highlight,
    trackId: null, selectedTargets: [], maxWords: 0, maxCharacters: 0, maximumGapSeconds: setup.maximumGapSeconds,
    note: null, selectionKey: null,
  });
  captions.styleSeq++;
  buildCaptionsTab();
  syncCaptionSelection();
  refreshCaptionPreview();
}

function hideCaptionsTab() {
  captions.drag = null;
  layoutCaptionPreview();
}

/// After an edit or a timeline switch: the sources' clip counts and the preview's canvas may have changed.
function captionsTimelineChanged() {
  if (!captionsVisible() || !captions.shown) return;
  refreshCaptionSources(false);
  refreshCaptionPreview();
}

// MARK: Source

/// Called on every timeline redraw: remembers the selection's captionable clips once a marquee ends, as the Mac does.
function syncCaptionSelection() {
  if (!timeline || !captionsVisible() || !captions.shown || editing.drag?.kind === 'marquee') return;
  const key = `${timeline.id}|${[...selection].sort().join(',')}`;
  if (key === captions.selectionKey) return;
  captions.selectionKey = key;
  refreshCaptionSources(true);
}

async function refreshCaptionSources(remember) {
  const seq = ++captions.sourcesSeq;
  try {
    const { sources } = (await engine({ command: 'captionSources', timelineId: timeline.id, clipIds: [...selection] })).captions;
    if (seq !== captions.sourcesSeq) return;
    captions.sources = sources;
    // An empty selection keeps the remembered clips while the media panel has focus, so its controls don't drop them.
    if (remember && (sources.selectedTargetIds.length || !$('mediaCard').contains(document.activeElement))) {
      captions.selectedTargets = sources.selectedTargetIds;
    }
  } catch (error) {
    if (seq === captions.sourcesSeq) captions.note = engineMessage(error);
  }
  renderCaptions();
}

const selectedCaptionTrack = () => captions.sources?.tracks.find((t) => t.trackId === captions.trackId);

function automaticSourceSummary() {
  if (captions.selectedTargets.length) return `Selected Clips · ${captions.selectedTargets.length}`;
  return captions.sources?.automaticCount ? 'Auto' : 'No audio';
}

function captionSourceSummary() {
  if (!captions.trackId) return automaticSourceSummary();
  const track = selectedCaptionTrack();
  return track ? `${track.designation} · ${track.clipCount}` : 'No track';
}

function captionSourceCount() {
  if (captions.trackId) return selectedCaptionTrack()?.clipCount ?? 0;
  return captions.selectedTargets.length || (captions.sources?.automaticCount ?? 0);
}

function showCaptionSourceMenu(e) {
  const rect = e.currentTarget.getBoundingClientRect(), tracks = captions.sources?.tracks ?? [];
  showMenu(rect.left, rect.bottom + 4, [
    { label: automaticSourceSummary(), checked: !captions.trackId, action: () => setCaptionTrack(null) },
    { separator: true },
    ...(tracks.length ? tracks.map((t) => ({
      label: `${t.designation} · ${t.clipCount === 1 ? '1 clip' : `${t.clipCount} clips`}`,
      checked: captions.trackId === t.trackId, action: () => setCaptionTrack(t.trackId),
    })) : [{ label: 'No Tracks', disabled: true, action: () => {} }]),
  ]);
}

function setCaptionTrack(trackId) {
  captions.trackId = trackId;
  renderCaptions();
}

// MARK: Style

/// Style edits run through the engine's text rules on the tab's own style; a live edit previews until it commits or cancels.
const captionStyleForm = {
  updaters: [],
  async send(change, live = false) {
    const seq = ++captions.styleSeq;
    try {
      const reply = (await engine({ command: 'captionStyle', style: captions.committed.style, textChange: change })).captions;
      if (seq !== captions.styleSeq) return;
      captions.shown = { style: reply.style, fields: reply.fields };
      if (!live) captions.committed = captions.shown;
    } catch (error) {
      if (seq !== captions.styleSeq) return;
      captions.note = engineMessage(error);
    }
    renderCaptions();
    refreshCaptionPreview();
  },
  cancel() {
    captions.styleSeq++;
    captions.shown = captions.committed;
    renderCaptions();
    refreshCaptionPreview();
  },
};

/// Snaps to the canvas centre within the threshold, as the Mac's CaptionPreviewPlacement.
function snappedCaptionCoordinate(value) {
  const center = Number(css('--caption-center-snap-value'));
  if (!Number.isFinite(value)) return center;
  return Math.abs(value - center) < Number(css('--caption-center-snap-threshold')) ? center : value;
}

function setCaptionCenter(center) {
  captions.center = center;
  renderCaptions();
  layoutCaptionPreview();
}

// MARK: Building

function buildCaptionsTab() {
  const root = $('captionsBody'), setup = captions.setup;
  root.replaceChildren();
  captions.updaters = [];
  captionStyleForm.updaters = [];

  const [, source, sourceHeader] = textGroup(root, 'Source', false);
  const previewLabel = element('span', 'captions-preview-label', 'Preview');
  const previewSwitch = element('input', 'switch');
  previewSwitch.type = 'checkbox';
  previewSwitch.title = 'Preview';
  previewSwitch.addEventListener('change', () => { captions.previewEnabled = previewSwitch.checked; layoutCaptionPreview(); });
  sourceHeader.append(previewLabel, previewSwitch);
  const sourceControls = inspectorRow(source, 'Source', () => { captions.trackId = null; captions.selectedTargets = []; renderCaptions(); });
  sourceControls.previousElementSibling.title = 'Uses selected clips when available, otherwise all captionable audio. Choose a track to limit captions.';
  const sourceButton = element('button', 'value-field menu-value');
  sourceButton.onclick = showCaptionSourceMenu;
  sourceControls.append(sourceButton);
  captions.updaters.push(() => {
    previewSwitch.checked = captions.previewEnabled;
    sourceButton.textContent = captionSourceSummary();
  });

  const [, settings] = textGroup(root, 'Settings', false);
  captionLimitRow(settings, 'Max words', 'maxWords', CAPTION_MAX_WORDS, 'Cap the words shown per caption. None fits each line to the box.');
  captionLimitRow(settings, 'Max characters', 'maxCharacters', CAPTION_MAX_CHARACTERS,
    'Cap characters per caption, including spaces and punctuation. A single word may exceed the limit.');
  const gap = inspectorRow(settings, 'Close gaps', () => { captions.maximumGapSeconds = setup.maximumGapSeconds; renderCaptions(); });
  gap.previousElementSibling.title = 'Extends captions across short gaps and holds the final caption.';
  const [minGap, maxGap] = setup.maximumGapRange;
  const updateGap = scrubField(gap, { min: () => minGap, max: () => maxGap, scale: 1000, step: 10, unit: 'ms' }, (value) => {
    captions.maximumGapSeconds = Math.min(maxGap, Math.max(minGap, Math.round(value / CAPTION_GAP_STEP) * CAPTION_GAP_STEP));
    renderCaptions();
  });
  captions.updaters.push(() => updateGap([captions.maximumGapSeconds]));

  buildCaptionStyle(root);
  buildCaptionAnimation(root);
  renderCaptions();
}

function captionLimitRow(body, label, key, max, help) {
  const controls = inspectorRow(body, label, () => { captions[key] = 0; renderCaptions(); });
  controls.previousElementSibling.title = help;
  const update = scrubField(controls, { min: () => 0, max: () => max, format: (v) => (Math.round(v) < 1 ? 'None' : null) },
    (value) => { captions[key] = Math.round(value); renderCaptions(); });
  captions.updaters.push(() => update([captions[key]]));
}

/// The Mac's TextStyleControls with the caption defaults, Position after Alignment, and the effect groups collapsed.
function buildCaptionStyle(root) {
  const form = captionStyleForm, [, style] = textGroup(root, 'Style', true);
  buildFontRow(form, style);
  buildTraitsRow(form, style, textUI.layout.groups.traits);
  styleNumberRow(form, style, 'Size', 'fontSize', { unit: 'pt' });
  styleNumberRow(form, style, 'Width', 'widthScale', { scale: 100, unit: '%' });
  styleNumberRow(form, style, 'Height', 'heightScale', { scale: 100, unit: '%' });
  styleNumberRow(form, style, 'Tracking', 'tracking', { digits: 1, step: 0.5, unit: 'pt' });
  styleNumberRow(form, style, 'Line Spacing', 'lineSpacing', { digits: 1, step: 0.5, unit: 'pt' });
  buildMenuRow(form, style, 'Font Case', 'fontCase', textUI.layout.fontCases);
  buildAlignmentRow(form, style);
  const position = inspectorRow(style, 'Position', () => setCaptionCenter([...captions.setup.center]));
  const positionUpdates = ['X', 'Y'].map((unit, axis) => scrubField(position,
    { min: () => -CAPTION_POSITION_RANGE, max: () => CAPTION_POSITION_RANGE, scale: () => (axis ? timeline.height : timeline.width), unit },
    (value) => setCaptionCenter(axis ? [captions.center[0], snappedCaptionCoordinate(value)] : [snappedCaptionCoordinate(value), captions.center[1]])));
  captions.updaters.push(() => positionUpdates.forEach((update, axis) => update([captions.center[axis]])));
  colorRow(form, style, 'Color', 'color', true);
  styleNumberRow(form, style, 'Blur', 'blur', { unit: 'px' });
  buildEffectGroups(form, root, true);
}

function buildCaptionAnimation(root) {
  const [, body] = textGroup(root, 'Animation', true), setup = captions.setup;
  const cells = [];
  for (const [title, presets] of [['Per line', setup.perLine], ['Per word', setup.perWord]]) {
    const grid = element('div', 'captions-gallery');
    body.append(element('div', 'captions-gallery-title', title), grid);
    for (const preset of presets) {
      const cell = element('button', 'captions-cell');
      const canvas = element('canvas', 'captions-cell-canvas');
      cell.append(canvas, element('span', 'captions-cell-name', preset.displayName));
      cell.onclick = () => { captions.preset = preset.id; renderCaptions(); };
      grid.append(cell);
      cells.push([cell, preset]);
      drawCaptionCell(canvas);
    }
  }
  const highlight = inspectorRow(body, 'Highlight', () => { captions.highlight = setup.highlight; renderCaptions(); });
  highlight.previousElementSibling.title = 'Color for the active word.';
  const well = element('input', 'text-swatch');
  well.type = 'color';
  well.addEventListener('input', () => { captions.highlight = { ...rgbOf(well.value), a: captions.highlight.a }; });
  highlight.append(well);
  captions.updaters.push(() => {
    for (const [cell, preset] of cells) cell.classList.toggle('selected', preset.id === captions.preset);
    highlight.closest('.row').hidden = !cells.some(([, preset]) => preset.id === captions.preset && preset.usesHighlight);
    if (document.activeElement !== well) well.value = hex(captions.highlight);
  });
}

/// A gallery cell's settled sample; Windows doesn't render text animation, so cells don't play their preset.
async function drawCaptionCell(canvas) {
  const dpr = window.devicePixelRatio || 1, sample = captions.setup.sample;
  const W = Math.round(cssPx('--caption-cell-width') * dpr), H = Math.round(cssPx('--caption-cell-height') * dpr);
  canvas.width = W;
  canvas.height = H;
  await loadTextFonts([sample], H);
  const ctx = canvas.getContext('2d'), p = sample.placement;
  ctx.fillStyle = css('--caption-preview-canvas');
  ctx.fillRect(0, 0, W, H);
  placeLayer(ctx, p, W, H);
  drawTextLayer(ctx, sample.text, p.width * W, p.height * H, H);
}

// MARK: Rendering

function renderCaptions() {
  if (!captions.shown || !$('captionsBody').childElementCount) return;
  for (const update of captions.updaters) update();
  const targets = [{ fields: captions.shown.fields, fillMode: 'color' }];
  for (const update of captionStyleForm.updaters) update(targets);

  const model = speechModel.status;
  $('captionsNote').textContent = (model ? speechModelNote() : captions.note) ?? '';
  $('captionsNote').classList.toggle('error', !model && Boolean(captions.note));
  $('captionsNote').hidden = !model && !captions.note;
  $('captionsModel').replaceChildren(...(model ? [speechModelButton()] : []));
  $('captionsGenerate').hidden = Boolean(model);
  $('captionsGenerate').disabled = captions.generating || !timeline || captionSourceCount() === 0;
  $('captionsGenerating').hidden = !captions.generating;
}

speechModel.listeners.push(() => { if (captionsVisible()) renderCaptions(); });

// MARK: Generate

async function generateTabCaptions() {
  captions.note = null;
  if (captions.trackId && !captionSourceCount()) {
    captions.note = 'No audio selected.';
    renderCaptions();
    return;
  }
  const seq = ++captions.generateSeq, timelineId = timeline.id;
  const request = {
    command: 'generateCaptions', timelineId, transcriptDirectory: await transcriptDirectory(),
    style: captions.committed.style, centerX: captions.center[0], centerY: captions.center[1],
    preset: captions.preset, highlight: captions.highlight, maximumGapSeconds: captions.maximumGapSeconds,
    maxWords: captions.maxWords || undefined, maxCharacters: captions.maxCharacters || undefined,
    ...(captions.trackId ? { trackId: captions.trackId } : { clipIds: captions.selectedTargets }),
  };
  captions.generating = true;
  renderCaptions();
  stop();
  const current = () => seq === captions.generateSeq && timeline?.id === timelineId;
  try {
    // Engine errors are read here, not through engine(), to see which transcripts are missing.
    let response = await invoke('engine_request', { request });
    if (!response.ok && response.error === 'transcripts_required') {
      if (!(await transcribeJobs(response.transcriptsNeeded)) || !current()) return;
      response = await invoke('engine_request', { request });
    }
    if (!current()) return;
    if (!response.ok) throw new Error(response.message ?? response.error);
    applyEdit(response);
    captions.previewEnabled = false;
    Object.assign(indexTab, { mode: 'transcript', source: 'automatic' });
    selectMediaSection('indexSection');
  } catch (error) {
    if (seq === captions.generateSeq) captions.note = String(error.message ?? error);
  } finally {
    if (seq === captions.generateSeq) captions.generating = false;
    if (captionsVisible()) renderCaptions();
  }
}

/// Opens a new agent chat with the task as an unsent draft, as the Mac's Agent Mode menu does.
async function handOffCaptionTask(task) {
  if ($('agentPanel').hidden) await $('toggleAgent').onclick();
  if (!agent.busy) newAgentChat();
  $('agentDraft').value = `If the timeline has no captions yet, transcribe the spoken audio and add captions on word boundaries first. Then ${task}`;
  renderAgentSend();
  $('agentDraft').focus();
}

$('captionsGenerate').onclick = generateTabCaptions;
$('captionsAgent').innerHTML = `Agent Mode ${iconSVG('chevronDown', 9)}`;
$('captionsAgent').onclick = (e) => {
  const rect = e.currentTarget.getBoundingClientRect();
  showMenu(rect.left, rect.bottom + 4, [
    ...CAPTION_AGENT_TASKS.map(([label, task]) => ({ label, action: () => handOffCaptionTask(task) })),
    { label: 'Translate', submenu: CAPTION_TRANSLATE_LANGUAGES.map((language) => ({
      label: language, action: () => handOffCaptionTask(`translate the captions to ${language}, keeping each caption's timing unchanged.`),
    })) },
  ]);
};

// MARK: Preview over the viewer

async function refreshCaptionPreview() {
  if (!timeline || !captionsVisible() || !captions.shown) { layoutCaptionPreview(); return; }
  const style = captions.shown.style;
  const key = JSON.stringify([timeline.id, timeline.width, timeline.height, style]);
  if (captions.preview?.key !== key) {
    const seq = ++captions.previewSeq;
    try {
      const { preview } = (await engine({
        command: 'captionPreview', timelineId: timeline.id, text: CAPTION_PREVIEW_TEXT, style,
        centerX: captions.center[0], centerY: captions.center[1],
      })).captions;
      await loadTextFonts([preview], timeline.height);
      if (seq !== captions.previewSeq) return;
      captions.preview = { key, layer: preview };
    } catch (error) {
      if (seq !== captions.previewSeq) return;
      captions.preview = null;
      toast(engineMessage(error), true);
    }
  }
  layoutCaptionPreview();
}

/// Lays the overlay over the viewer's picture; called whenever the viewer lays out.
function layoutCaptionPreview() {
  const overlay = $('captionPreview');
  overlay.hidden = !(timeline && captionsVisible() && captions.previewEnabled && captions.preview);
  if (overlay.hidden) return;
  const viewer = $('preview');
  Object.assign(overlay.style, {
    left: `${viewer.offsetLeft}px`, top: `${viewer.offsetTop}px`, width: viewer.style.width, height: viewer.style.height,
  });
  drawCaptionPreview();
}

function drawCaptionPreview() {
  const overlay = $('captionPreview'), canvas = overlay.querySelector('canvas'), handle = overlay.querySelector('.caption-preview-handle');
  const dpr = window.devicePixelRatio || 1, width = overlay.clientWidth, height = overlay.clientHeight;
  const W = Math.max(1, Math.round(width * dpr)), H = Math.max(1, Math.round(height * dpr));
  if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H; }
  const ctx = canvas.getContext('2d');
  ctx.clearRect(0, 0, W, H);

  const [x, y] = captions.center, snap = Number(css('--caption-center-snap-value'));
  const line = Math.max(1, cssPx('--border-width-hairline') * dpr);
  ctx.globalAlpha = Number(css('--opacity-prominent'));
  ctx.fillStyle = css('--accent-timecode');
  if (x === snap) ctx.fillRect(W * snap - line / 2, 0, line, H);
  if (y === snap) ctx.fillRect(0, H * snap - line / 2, W, line);
  ctx.globalAlpha = 1;

  const { layer } = captions.preview, p = { ...layer.placement, x: x - layer.placement.width / 2, y: y - layer.placement.height / 2 };
  ctx.save();
  placeLayer(ctx, p, W, H);
  drawTextLayer(ctx, layer.text, p.width * W, p.height * H, H);
  ctx.restore();

  const min = cssPx('--caption-drag-min-size');
  const boxWidth = Math.max(min, p.width * width), boxHeight = Math.max(min, p.height * height);
  Object.assign(handle.style, {
    width: `${boxWidth}px`, height: `${boxHeight}px`, left: `${x * width - boxWidth / 2}px`, top: `${y * height - boxHeight / 2}px`,
  });
}

{
  const overlay = $('captionPreview'), handle = overlay.querySelector('.caption-preview-handle');
  overlay.querySelector('.caption-preview-tag').insertAdjacentHTML('afterbegin', iconSVG('bubble', 11));
  const moved = (e) => {
    const { start, x, y } = captions.drag, width = overlay.clientWidth, height = overlay.clientHeight;
    if (!(width > 0 && height > 0)) return start;
    return [snappedCaptionCoordinate(start[0] + (e.clientX - x) / width), snappedCaptionCoordinate(start[1] + (e.clientY - y) / height)];
  };
  handle.addEventListener('pointerdown', (e) => {
    if (e.button !== 0) return;
    e.preventDefault();
    handle.setPointerCapture(e.pointerId);
    handle.classList.add('dragging');
    captions.drag = { start: [...captions.center], x: e.clientX, y: e.clientY };
  });
  handle.addEventListener('pointermove', (e) => { if (captions.drag) setCaptionCenter(moved(e)); });
  const end = (e) => {
    if (!captions.drag) return;
    setCaptionCenter(moved(e));
    captions.drag = null;
    handle.classList.remove('dragging');
  };
  handle.addEventListener('pointerup', end);
  handle.addEventListener('pointercancel', end);
}
