// The Mac's Export dialog and queue. VideroCore names every choice and prepares each job in the engine;
// the app's queue runs jobs one at a time, and this window renders video frames with the preview compositor.

const exportState = { options: null, codecs: null, choice: null, projectId: null, jobs: [], summaryRequest: 0 };
const EXPORT_STATUS = {
  queued: ['Queued', 'clockArrow'], preparing: ['Preparing', null], rendering: ['Rendering', 'arrowUp'], canceling: ['Canceling', null],
  completed: ['Completed', 'checkCircle'], failed: ['Failed', 'xCircle'], canceled: ['Canceled', 'xmarkCircle'],
};
const EXPORT_PENDING = new Set(['queued', 'preparing', 'rendering', 'canceling']);
const EXPORT_FINISHED = new Set(['completed', 'failed', 'canceled']);

function exportElement(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function exportSelect(select, options, value, onChange) {
  select.replaceChildren(...options.map((o) => {
    const option = exportElement('option', null, o.title);
    option.value = o.id;
    option.disabled = !!o.disabled;
    return option;
  }));
  select.value = value;
  select.onchange = () => onChange(select.value);
}

async function openExportSheet() {
  if (!project || !timeline) return;
  try {
    exportState.options ??= (await engine({ command: 'exportOptions' })).exportOptions;
    exportState.codecs ??= await invoke('export_capabilities');
  } catch (error) {
    toast(error.message ?? String(error), true);
    return;
  }
  const defaults = exportState.options.defaults;
  const codec = exportState.codecs[defaults.codec] ? defaults.codec
    : exportState.options.codecs.find((c) => exportState.codecs[c.id])?.id ?? defaults.codec;
  exportState.choice = { ...defaults, codec, timelineId: timeline.id };
  $('exportError').hidden = true;
  $('exportSheet').hidden = false;
  renderExportSettings();
  renderExportQueue(await invoke('export_jobs'));
}

function closeExportSheet() {
  $('exportSheet').hidden = true;
}

function setExportChoice(change) {
  Object.assign(exportState.choice, change);
  $('exportError').hidden = true;
  renderExportSettings();
}

function renderExportSettings() {
  const { options, codecs, choice } = exportState;
  const destination = choice.destination;
  $('exportDestinations').replaceChildren(...options.destinations.map((d) => {
    const button = exportElement('button', `export-destination${d.id === destination ? ' selected' : ''}`);
    button.append(exportElement('span', 'export-radio'), exportElement('span', null, d.title));
    button.title = d.title;
    button.onclick = () => setExportChoice({ destination: d.id });
    return button;
  }));

  const showTimeline = project.timelines.length > 1 && destination !== 'Videro Project';
  $('exportTimelineRow').hidden = !showTimeline;
  if (showTimeline) {
    exportSelect($('exportTimeline'), project.timelines.map((t) => ({ id: t.id, title: t.name })), choice.timelineId,
      (timelineId) => setExportChoice({ timelineId }));
  }

  $('exportVideo').hidden = destination !== 'Video';
  $('exportTimelineFormats').hidden = destination !== 'Timeline';
  $('exportProject').hidden = destination !== 'Videro Project';

  exportSelect($('exportCodec'), options.codecs.map((c) => ({
    id: c.id, title: codecs[c.id] ? c.title : `${c.title} (not available)`, disabled: !codecs[c.id],
  })), choice.codec, (codec) => setExportChoice({ codec }));
  const unavailable = options.codecs.filter((c) => !codecs[c.id]).map((c) => c.title);
  $('exportCodecNote').hidden = !unavailable.length;
  $('exportCodecNote').textContent = unavailable.length
    ? `${unavailable.join(', ')} ${unavailable.length > 1 ? 'aren’t' : 'isn’t'} available: this computer’s FFmpeg has no encoder for ${unavailable.length > 1 ? 'them' : 'it'}.`
    : '';
  $('exportFileType').textContent = options.codecs.find((c) => c.id === choice.codec)?.detail ?? '';
  exportSelect($('exportResolution'), options.resolutions, choice.resolution, (resolution) => setExportChoice({ resolution }));

  $('exportFormats').replaceChildren(...options.timelineFormats.map((format) => {
    const selected = format.id === choice.timelineFormat;
    const card = exportElement('div', `export-format${selected ? ' selected' : ''}`);
    const head = exportElement('div', 'export-format-head');
    const check = exportElement('span', 'export-format-check');
    check.innerHTML = selected ? iconSVG('checkCircle', 13) : '<span class="export-radio"></span>';
    const text = exportElement('div', 'export-format-text');
    const title = exportElement('div', 'export-format-title');
    title.append(exportElement('strong', null, format.title), exportElement('span', null, format.detail ?? ''));
    text.append(title, exportElement('div', 'export-format-summary', format.summary ?? ''),
      exportElement('div', 'export-format-compatibility', `Compatibility: ${format.compatibility ?? ''}`));
    head.append(check, text);
    head.onclick = () => setExportChoice({ timelineFormat: format.id });
    card.append(head);
    if (selected && format.id === 'FCPXML') card.append(fcpxmlOptionsRow());
    return card;
  }));

  $('exportStart').textContent = exportState.jobs.some((j) => EXPORT_PENDING.has(j.status)) ? 'Add to Queue' : 'Export';
  refreshExportSummary();
}

function fcpxmlOptionsRow() {
  const { options, choice } = exportState;
  const row = exportElement('div', 'export-fcpxml-row');
  const target = exportElement('select', 'export-select small');
  const version = exportElement('select', 'export-select small');
  exportSelect(target, options.fcpxmlTargets, choice.fcpxmlTarget, (fcpxmlTarget) => setExportChoice({ fcpxmlTarget }));
  exportSelect(version, options.fcpxmlVersions, choice.fcpxmlVersion, (fcpxmlVersion) => setExportChoice({ fcpxmlVersion }));
  const note = options.fcpxmlVersions.find((v) => v.id === choice.fcpxmlVersion)?.detail ?? '';
  row.append(exportElement('span', null, 'For'), target, exportElement('span', null, 'Version'), version,
    exportElement('span', 'export-fcpxml-note', note));
  return row;
}

/// The footer's duration, size estimate and output format, worked out by VideroCore in the engine.
async function refreshExportSummary() {
  const request = ++exportState.summaryRequest;
  try {
    const { exportSummary: s } = await engine({ command: 'exportSummary', exportSettings: exportState.choice });
    if (request !== exportState.summaryRequest) return;
    exportState.projectId = s.projectId;
    $('exportFrameRate').textContent = `${s.fps} fps`;
    const destination = exportState.choice.destination;
    const parts = [['clockArrow', s.duration]];
    if (destination === 'Video') parts.push(['copy', `~${s.estimatedSize}`], [null, `${s.renderWidth}×${s.renderHeight}`], [null, s.containerLabel]);
    else if (destination === 'Timeline') parts.push([null, `${s.width}×${s.height}`], [null, `.${s.fileExtension}`]);
    else parts.push(['folder', `~${s.videroSize}`], [null, '.videro']);
    $('exportSummary').replaceChildren(...parts.map(([icon, text]) => {
      const part = exportElement('span', 'export-summary-part');
      part.innerHTML = icon ? iconSVG(icon, 11) : '';
      part.append(text);
      return part;
    }));
    $('exportMissing').hidden = !s.videroMissing;
    $('exportMissing').textContent = s.videroMissing === 1 ? '1 media file is missing and will be skipped.'
      : `${s.videroMissing} media files are missing and will be skipped.`;
    renderExportQueue(exportState.jobs);
  } catch (error) {
    console.error('export summary', error);
  }
}

async function startExport() {
  const { choice } = exportState;
  let extension = 'videro';
  try {
    if (choice.destination !== 'Videro Project') extension = (await engine({ command: 'exportSummary', exportSettings: choice })).exportSummary.fileExtension;
  } catch (error) {
    toast(error.message ?? String(error), true);
    return;
  }
  const exported = project.timelines.find((t) => t.id === choice.timelineId) ?? timeline;
  const base = choice.destination === 'Videro Project' ? projectName(project.path) : exported.name;
  const path = await window.__TAURI__.dialog.save({
    title: 'Export', defaultPath: `${base}.${extension}`, filters: [{ name: extension.toUpperCase(), extensions: [extension] }],
  });
  if (!path) return;
  try {
    await invoke('export_enqueue', { settings: { ...choice, path } });
    $('exportError').hidden = true;
  } catch (error) {
    $('exportError').textContent = String(error.message ?? error);
    $('exportError').hidden = false;
  }
}

// MARK: Queue

function renderExportQueue(jobs) {
  exportState.jobs = jobs;
  $('exportButton').classList.toggle('exporting', jobs.some((j) => EXPORT_PENDING.has(j.status)));
  if ($('exportSheet').hidden) return;
  const mine = jobs.filter((j) => j.projectId === exportState.projectId).reverse();
  const pending = mine.filter((j) => EXPORT_PENDING.has(j.status)).length;
  $('exportCount').hidden = !pending;
  $('exportCount').textContent = String(pending);
  $('exportClearFinished').disabled = !mine.some((j) => EXPORT_FINISHED.has(j.status));
  $('exportStart').textContent = jobs.some((j) => EXPORT_PENDING.has(j.status)) ? 'Add to Queue' : 'Export';
  if (!mine.length) {
    $('exportQueueList').replaceChildren(exportElement('div', 'export-queue-empty', 'No exports yet'));
    return;
  }
  $('exportQueueList').replaceChildren(...mine.map(exportQueueRow));
}

function exportQueueRow(job) {
  const row = exportElement('div', 'export-job');
  row.title = job.error ?? job.path;
  const [label, icon] = EXPORT_STATUS[job.status];
  const time = new Date(job.createdAt).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  const status = exportElement('span', `export-job-status ${job.status}`);
  status.innerHTML = icon ? iconSVG(icon, 11) : '<i class="export-spinner"></i>';
  status.setAttribute('aria-label', label);
  const progress = exportElement('span', 'export-job-progress');
  const percent = exportElement('span', 'export-job-percent');
  if (job.status === 'rendering') {
    const bar = exportElement('span', 'export-job-bar');
    bar.style.width = `${Math.round(job.progress * 100)}%`;
    progress.append(bar);
    percent.textContent = `${Math.floor(job.progress * 100)}%`;
  }
  row.append(exportElement('span', 'export-job-time', time), status, exportElement('span', 'export-job-name', job.filename), progress, percent,
    exportJobAction(job));
  return row;
}

function exportJobAction(job) {
  const button = exportElement('button', 'icon-button small export-job-action');
  const set = (icon, title, action) => {
    button.innerHTML = iconSVG(icon, 11);
    button.title = title;
    button.setAttribute('aria-label', title);
    button.onclick = action;
  };
  switch (job.status) {
    case 'queued': set('xmark', 'Remove from Queue', () => invoke('export_cancel_job', { jobId: job.jobId })); break;
    case 'preparing': case 'rendering': set('stop', 'Cancel Export', () => invoke('export_cancel_job', { jobId: job.jobId })); break;
    case 'completed': set('folder', 'Show in Folder', () => invoke('home_reveal', { path: job.path }).catch((e) => toast(String(e), true))); break;
    case 'failed': case 'canceled': set('xmark', 'Dismiss', () => invoke('export_remove_job', { jobId: job.jobId })); break;
    default: button.hidden = true;
  }
  return button;
}

/// Agent exports post a notification, as on the Mac; the sheet's own exports report in its queue.
function exportFinished(job) {
  if (job.source === 'agent') {
    if (job.status === 'completed') notifyExportFinished(job.filename, null, null, job.warnings.length);
    else if (job.status === 'failed') notifyExportFailed(job.filename, job.error ?? 'Export failed');
  } else if ($('exportSheet').hidden && job.status !== 'canceled') {
    toast(job.status === 'completed' ? `Exported ${job.filename}` : `Export failed: ${job.error ?? job.filename}`, job.status === 'failed');
  }
}

// MARK: Rendering

let exportRender = null;

/// One frame's layers from the queued snapshot, with every source decoded at the export size.
async function exportFrameLayers(job, frame) {
  const result = (await engine({ command: 'frame', snapshotId: job.snapshotId, frame })).frame;
  const missing = result.layers.find((layer) => !layer.text && layer.status !== 'ready');
  if (missing) throw new Error(`The clip at ${result.timecode} is ${missing.status}, so it can't be exported`);
  const [images] = await Promise.all([
    Promise.all(result.layers.map((layer) => layerImage(layer, job.width, job.height, 'export_media_frame'))),
    loadTextFonts(result.layers, job.height),
    LookGL.get()?.prepare(result.layers),
  ]);
  return { layers: result.layers, images };
}

/// Renders a queued video with the preview's compositor. The next frame decodes while this one composites,
/// and the encoder works on the previous frame meanwhile.
async function renderExportJob(job) {
  if (exportRender) return;
  const run = exportRender = { jobId: job.jobId, cancelled: false };
  const { width: W, height: H, totalFrames } = job;
  const ctx = new OffscreenCanvas(W, H).getContext('2d', { willReadFrequently: true });
  const headers = { 'job-id': job.jobId };
  let next = exportFrameLayers(job, 0), sending = null;
  try {
    for (let f = 0; f < totalFrames && !run.cancelled; f++) {
      const { layers, images } = await next;
      next = f + 1 < totalFrames ? exportFrameLayers(job, f + 1) : null;
      next?.catch(() => {});
      compositeLayers(ctx, W, H, layers, images);
      const pixels = new Uint8Array(ctx.getImageData(0, 0, W, H).data.buffer);
      if (sending && !(await sending)) run.cancelled = true;
      else sending = invoke('export_frame', pixels, { headers });
    }
    if (!run.cancelled && sending && !(await sending)) run.cancelled = true;
    if (run.cancelled) {
      next?.then(({ images }) => images.forEach((image) => image?.close?.())).catch(() => {});
      await invoke('export_render_failed', { jobId: job.jobId, message: 'canceled' });
    } else {
      await invoke('export_render_done', { jobId: job.jobId });
    }
  } catch (error) {
    await invoke('export_render_failed', { jobId: job.jobId, message: String(error.message ?? error) });
  } finally {
    exportRender = null;
  }
}

/// While the sheet is open: Escape closes it and Return exports, as the Mac's cancel and default actions do.
function handleExportSheetKey(e) {
  if ($('exportSheet').hidden) return false;
  if (e.key === 'Escape') { e.preventDefault(); closeExportSheet(); }
  else if (e.key === 'Enter' && e.target.tagName !== 'SELECT' && e.target.tagName !== 'BUTTON') { e.preventDefault(); startExport(); }
  return true;
}

$('exportButton').onclick = openExportSheet;
$('exportClose').onclick = closeExportSheet;
$('exportStart').onclick = startExport;
$('exportClearFinished').onclick = () => invoke('export_clear_finished', { projectId: exportState.projectId ?? '' });
$('exportClearFinished').innerHTML = iconSVG('trash', 11);

window.__TAURI__.event.listen('export-jobs', ({ payload }) => renderExportQueue(payload));
window.__TAURI__.event.listen('export-render', ({ payload }) => renderExportJob(payload));
window.__TAURI__.event.listen('export-finished', ({ payload }) => exportFinished(payload));
window.__TAURI__.event.listen('export-cancel', ({ payload }) => {
  if (exportRender?.jobId === payload.jobId) exportRender.cancelled = true;
});
invoke('export_jobs').then(renderExportQueue).catch((error) => console.error('export jobs', error));
