// Adjust inspector tab, as the Mac's AdjustTab: Basic Correction, Curves, Color Wheels, Hue Curves, LUTs and
// Effects for the selected video and image clips. Drags preview through the engine's live `adjust` and each
// release commits one undo step; values, curve shapes and section state all come back from the engine.

const adjustUI = {
  layout: null, specs: {}, sections: [], updaters: [], looks: [], clipIds: [], tab: 'video',
  collapsed: new Set(), curveChannel: 'master', hueChannel: 'Hue', request: 0,
};
let adjustQueue = Promise.resolve(), liveSeq = 0;

// MARK: Engine

function liveAdjust(change) {
  const seq = ++liveSeq, clipIds = adjustUI.clipIds, at = frame;
  adjustQueue = adjustQueue.then(async () => {
    if (seq !== liveSeq) return;
    const response = await engine({ command: 'adjust', timelineId: timeline.id, clipIds, frame: at, change, live: true });
    if (seq === liveSeq) showAdjustLooks(response.adjust.looks);
    requestFrame(frame);
  }).catch((error) => toast(error.message, true));
}

/// Commits `change` as one undo step; resolves to the engine's response, or null when it failed.
function commitAdjust(change) {
  const seq = ++liveSeq, clipIds = adjustUI.clipIds;
  const done = adjustQueue.then(async () => {
    const response = await runEdit({ command: 'adjust', clipIds, frame, change });
    if (response) return response;
    await engine({ command: 'inspectorCancel', clipIds }).catch(() => {});
    if (seq === liveSeq) refreshAdjust();
    requestFrame(frame);
    return null;
  });
  adjustQueue = done;
  return done;
}

/// Drops a drag's live look when the pointer is taken away before it commits.
function cancelLiveAdjust() {
  liveSeq++;
  const clipIds = adjustUI.clipIds;
  adjustQueue = adjustQueue.then(() => engine({ command: 'inspectorCancel', clipIds })).catch(() => {}).then(() => {
    refreshAdjust();
    requestFrame(frame);
  });
}

async function loadAdjustLayout() {
  if (adjustUI.layout) return;
  const layout = (await engine({ command: 'adjustLayout' })).adjust;
  adjustUI.layout = layout;
  for (const spec of layout.effects) adjustUI.specs[spec.id] = spec;
  buildAdjustTab();
  buildVideoLook();
  showVideoLook();
}

// MARK: Tab

function syncAdjust(clips) {
  const visual = clips.filter((c) => c.mediaType === 'video' || c.mediaType === 'image');
  $('inspectorTabs').hidden = visual.length === 0;
  const showing = visual.length > 0 && adjustUI.tab === 'adjust';
  for (const tab of $('inspectorTabs').children) tab.classList.toggle('active', tab.dataset.tab === (showing ? 'adjust' : 'video'));
  $('clipInspector').classList.toggle('adjusting', showing);
  $('adjustInspector').hidden = !showing;
  adjustUI.clipIds = visual.map((c) => c.id);
  showVideoLook();
  if (visual.length) refreshAdjust();
}

for (const tab of $('inspectorTabs').children) {
  tab.addEventListener('click', () => {
    adjustUI.tab = tab.dataset.tab;
    const clips = timeline.tracks.flatMap((t) => t.clips).filter((c) => selection.has(c.id));
    syncAdjust(clips);
  });
}

async function refreshAdjust() {
  const request = ++adjustUI.request;
  try {
    await loadAdjustLayout();
    const reply = (await engine({ command: 'clipLooks', timelineId: timeline.id, clipIds: adjustUI.clipIds, frame,
      sections: adjustUI.sections.map((s) => s.effectIds) })).adjust;
    if (request !== adjustUI.request) return;
    for (const section of adjustUI.sections) section.update(reply.sections[section.effectIds.join(',')]);
    showAdjustLooks(reply.looks);
  } catch (error) {
    toast(error.message, true);
  }
}

function showAdjustLooks(looks) {
  adjustUI.looks = looks;
  for (const update of adjustUI.updaters) update(looks);
}

// MARK: Building

function element(tag, className, text) {
  const el = document.createElement(tag);
  if (className) el.className = className;
  if (text != null) el.textContent = text;
  return el;
}

function controlIds(groups) {
  return [...new Set(groups.flatMap((g) => g.controls.map((c) => c.effectId)))];
}

function buildAdjustTab() {
  const layout = adjustUI.layout, root = $('adjustInspector');
  root.replaceChildren();
  adjustUI.sections = [
    { title: 'Basic Correction', effectIds: controlIds(layout.basicSubgroups),
      build: (body) => layout.basicSubgroups.forEach((g) => buildSubgroup(body, g)) },
    { title: 'Curves', effectIds: ['color.curves'], build: buildCurves },
    { title: 'Color Wheels', effectIds: ['color.wheels'], build: buildWheels },
    { title: 'Hue Curves', effectIds: ['color.hueCurves'], build: buildHueCurves },
    { title: 'LUTs', effectIds: ['color.lut'], build: buildLUT },
    { title: 'Effects', effectIds: [...controlIds(layout.effectsSubgroups), 'stylize.invert'],
      build: (body) => { layout.effectsSubgroups.forEach((g) => buildSubgroup(body, g)); buildInvert(body); } },
  ];
  for (const section of adjustUI.sections) buildSection(root, section);
}

function buildSection(root, section) {
  const group = element('div', 'group adjust-section');
  const header = element('div', 'group-header');
  const chevron = element('span', 'chevron');
  const title = element('span', 'adjust-section-title', section.title);
  const reset = element('button', 'icon-button small');
  reset.innerHTML = iconSVG('undo', 11);
  reset.title = `Reset ${section.title}`;
  const enabled = element('input', 'adjust-check');
  enabled.type = 'checkbox';
  header.append(chevron, title, reset, enabled);
  const body = element('div', 'group-body adjust-body');
  group.append(header, body);
  root.append(group);

  const applyCollapsed = () => {
    const collapsed = adjustUI.collapsed.has(section.title);
    body.hidden = collapsed;
    chevron.innerHTML = iconSVG(collapsed ? 'chevronRight' : 'chevronDown', 11);
    if (!collapsed) showAdjustLooks(adjustUI.looks);
  };
  applyCollapsed();
  for (const target of [chevron, title]) {
    target.addEventListener('click', () => {
      if (!adjustUI.collapsed.delete(section.title)) adjustUI.collapsed.add(section.title);
      applyCollapsed();
    });
  }
  reset.addEventListener('click', () => commitAdjust({ kind: 'reset', actionName: `Reset ${section.title}`, effectIds: section.effectIds }));
  enabled.addEventListener('change', () => commitAdjust({
    kind: 'sectionEnabled', actionName: enabled.checked ? 'Enable Section' : 'Disable Section',
    effectIds: section.effectIds, enabled: enabled.checked,
  }));
  section.update = (state) => {
    reset.disabled = !state?.hasEffects;
    enabled.disabled = !state?.hasEffects;
    enabled.checked = !!state?.isEnabled;
    enabled.title = state?.hasEffects ? `Enable: ${section.title}` : 'No adjustments yet';
  };
  section.build(body);
}

function buildSubgroup(body, group) {
  body.append(element('div', 'adjust-subgroup-title', group.title));
  for (const control of group.controls) {
    const spec = adjustUI.specs[control.effectId].params.find((p) => p.key === control.paramKey);
    const row = element('div', 'row adjust-row');
    row.append(element('span', 'row-label', control.label));
    const gradient = control.effectId === 'color.temperature' ? `adjust-gradient-${control.paramKey}` : '';
    if (control.effectId === 'blur.gaussian') {
      // As on the Mac, the clip's keyframeable blur property: 0 is none.
      buildSlider(row, { ...spec, defaultValue: 0 }, gradient, (looks) => looks.map((l) => l.blurRadius),
        (value, live) => (live ? liveAdjust : commitAdjust)({ kind: 'blur', actionName: 'Change Blur', value }));
      body.append(row);
      continue;
    }
    buildSlider(row, spec, gradient, (looks) => looks.map((l) => l.values[control.effectId]?.[control.paramKey] ?? spec.defaultValue),
      (value, live) => (live ? liveAdjust : commitAdjust)({
        kind: 'param', actionName: `Change ${control.label}`, effectId: control.effectId, key: control.paramKey, value,
      }));
    body.append(row);
  }
}

/// A slider and, unless `withField` is false, its number field. `read(looks)` gives each clip's value;
/// `send(value, live)` edits.
function buildSlider(row, spec, gradientClass, read, send, withField = true) {
  const slider = element('input', `adjust-slider ${gradientClass}`);
  slider.type = 'range';
  slider.min = spec.min; slider.max = spec.max; slider.step = (spec.max - spec.min) / 1000;
  slider.addEventListener('input', () => { slider.dataset.dragging = 'true'; send(Number(slider.value), true); });
  slider.addEventListener('change', () => { delete slider.dataset.dragging; send(Number(slider.value), false); });
  slider.addEventListener('dblclick', () => send(spec.defaultValue, false));
  row.append(slider);
  const field = withField ? buildNumberField(row, spec, send) : null;
  adjustUI.updaters.push((looks) => {
    const values = read(looks);
    if (!values.length) return;
    if (!slider.dataset.dragging) slider.value = values[0];
    field?.(values);
  });
}

/// A number field showing values times `spec.scale`; returns its update, which takes each clip's value.
function buildNumberField(row, spec, send) {
  const scale = spec.scale ?? 1, digits = (spec.max - spec.min) * scale <= 20 ? 2 : 0;
  const label = element('label', 'number-field adjust-field');
  const field = element('input');
  field.spellcheck = false;
  label.append(field);
  if (spec.unit) label.append(element('span', null, spec.unit));
  row.append(label);
  field.addEventListener('focus', () => field.select());
  field.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') field.blur();
    if (e.key === 'Escape') { field.value = field.dataset.shown; field.blur(); }
  });
  field.addEventListener('change', () => {
    const typed = Number(field.value.trim());
    if (field.value.trim() === '' || !Number.isFinite(typed)) { field.value = field.dataset.shown; return; }
    send(Math.min(spec.max, Math.max(spec.min, typed / scale)), false);
  });
  return (values) => {
    const shown = values.map((v) => (v * scale).toFixed(digits));
    field.dataset.shown = shown.every((v) => v === shown[0]) ? (shown[0] ?? '') : '—';
    if (document.activeElement !== field) field.value = field.dataset.shown;
  };
}

function buildInvert(body) {
  const row = element('label', 'row adjust-toggle');
  const box = element('input', 'adjust-check');
  box.type = 'checkbox';
  row.append(box, element('span', 'adjust-subgroup-title', 'Invert Colors'));
  box.addEventListener('change', () => commitAdjust({
    kind: 'invert', actionName: box.checked ? 'Apply Invert Colors' : 'Remove Invert Colors', enabled: box.checked,
  }));
  adjustUI.updaters.push((looks) => {
    box.checked = looks.length > 0 && looks.every((l) => l.effects.some((e) => e.type === 'stylize.invert' && e.enabled !== false));
  });
  body.append(row);
}

// MARK: LUT

function buildLUT(body) {
  const fileRow = element('div', 'row adjust-row');
  const choose = element('button', 'value-field menu-value adjust-lut-file', 'Choose…');
  fileRow.append(element('span', 'row-label', 'File'), choose);
  choose.addEventListener('click', async () => {
    const path = await window.__TAURI__.dialog.open({ title: 'Choose a .cube LUT file', filters: [{ name: 'LUT', extensions: ['cube'] }] });
    if (path) commitAdjust({ kind: 'lut', actionName: 'Apply LUT', path });
  });
  const intensityRow = element('div', 'row adjust-row');
  intensityRow.append(element('span', 'row-label', 'Intensity'));
  const spec = adjustUI.specs['color.lut'].params.find((p) => p.key === 'intensity');
  buildSlider(intensityRow, spec, '', (looks) => looks.map((l) => l.values['color.lut']?.intensity ?? spec.defaultValue),
    (value, live) => (live ? liveAdjust : commitAdjust)({ kind: 'lutIntensity', actionName: 'Change LUT Intensity', value }));
  body.append(fileRow, intensityRow);
  adjustUI.updaters.push((looks) => {
    const path = looks[0]?.lutPath;
    choose.textContent = path ? path.split(/[\\/]/).pop() : 'Choose…';
    choose.title = path ?? 'Choose a .cube LUT file';
    intensityRow.hidden = !path;
  });
}

// MARK: Color wheels

function buildWheels(body) {
  const row = element('div', 'adjust-wheels');
  for (const [title, prefix] of [['Lift', 'lift'], ['Gamma', 'gamma'], ['Gain', 'gain']]) {
    const column = element('div', 'adjust-wheel');
    column.append(element('span', 'adjust-wheel-title', title));
    const pad = element('canvas', 'adjust-wheel-pad');
    column.append(pad);
    const send = (x, y, live) => (live ? liveAdjust : commitAdjust)({
      kind: 'params', actionName: `Adjust ${title}`, effectId: 'color.wheels', values: { [`${prefix}_x`]: x, [`${prefix}_y`]: y },
    });
    let puck = [0, 0], dragging = false;
    const draw = () => drawWheel(pad, puck);
    const at = (e) => {
      const r = pad.getBoundingClientRect();
      let x = (e.clientX - r.left - r.width / 2) / (r.width / 2), y = -(e.clientY - r.top - r.height / 2) / (r.height / 2);
      const m = Math.hypot(x, y);
      if (m > 1) { x /= m; y /= m; }
      return [x, y];
    };
    pad.addEventListener('pointerdown', (e) => { dragging = true; pad.setPointerCapture(e.pointerId); puck = at(e); draw(); send(...puck, true); });
    pad.addEventListener('pointermove', (e) => { if (!dragging) return; puck = at(e); draw(); send(...puck, true); });
    pad.addEventListener('pointerup', (e) => { if (!dragging) return; dragging = false; puck = at(e); send(...puck, false); });
    pad.addEventListener('pointercancel', () => { if (dragging) { dragging = false; cancelLiveAdjust(); } });
    pad.addEventListener('dblclick', () => { puck = [0, 0]; draw(); send(0, 0, false); });
    adjustUI.updaters.push((looks) => {
      const v = looks[0]?.values['color.wheels'] ?? {};
      if (!dragging) puck = [v[`${prefix}_x`] ?? 0, v[`${prefix}_y`] ?? 0];
      draw();
    });
    const spec = adjustUI.specs['color.wheels'].params.find((p) => p.key === `${prefix}_m`);
    const master = element('div', 'adjust-wheel-master');
    buildSlider(master, spec, 'adjust-gradient-luma', (looks) => looks.map((l) => l.values['color.wheels']?.[`${prefix}_m`] ?? spec.defaultValue),
      (value, live) => (live ? liveAdjust : commitAdjust)({
        kind: 'param', actionName: `Change ${title}`, effectId: 'color.wheels', key: `${prefix}_m`, value,
      }), false);
    column.append(master);
    row.append(column);
  }
  body.append(row);
}

let wheelFace = null;
function drawWheel(canvas, [x, y]) {
  const size = canvas.clientWidth, dpr = window.devicePixelRatio || 1;
  if (!size) return;
  if (canvas.width !== Math.round(size * dpr)) { canvas.width = canvas.height = Math.round(size * dpr); }
  const ctx = canvas.getContext('2d'), s = canvas.width, r = s / 2;
  if (!wheelFace) {
    const edge = adjustUI.layout.wheelImageEdge, bytes = Uint8ClampedArray.from(atob(adjustUI.layout.wheelImage), (c) => c.charCodeAt(0));
    wheelFace = new OffscreenCanvas(edge, edge);
    wheelFace.getContext('2d').putImageData(new ImageData(bytes, edge, edge), 0, 0);
  }
  ctx.clearRect(0, 0, s, s);
  ctx.drawImage(wheelFace, 0, 0, s, s);
  ctx.save();
  ctx.beginPath(); ctx.arc(r, r, r, 0, Math.PI * 2); ctx.clip();
  ctx.strokeStyle = css('--wheel-crosshair'); ctx.lineWidth = dpr * 0.5;
  ctx.beginPath(); ctx.moveTo(0, r); ctx.lineTo(s, r); ctx.moveTo(r, 0); ctx.lineTo(r, s); ctx.stroke();
  ctx.restore();
  ctx.strokeStyle = css('--border-subtle'); ctx.lineWidth = dpr;
  ctx.beginPath(); ctx.arc(r, r, r - dpr / 2, 0, Math.PI * 2); ctx.stroke();
  const puck = parseFloat(css('--wheel-puck-size')) * dpr / 2;
  ctx.fillStyle = css('--media-overlay-primary'); ctx.strokeStyle = css('--background-base');
  ctx.beginPath(); ctx.arc(r + x * r, r - y * r, puck, 0, Math.PI * 2); ctx.fill(); ctx.stroke();
}

// MARK: Curves

const CURVE_CHANNELS = [['master', 'Y', '--text-secondary'], ['red', 'R', '--curve-red'], ['green', 'G', '--curve-green'], ['blue', 'B', '--curve-blue']];
const HUE_CHANNELS = [['Hue', 'Hue'], ['Sat', 'Sat'], ['Luma', 'Luma']];
const IDENTITY_POINTS = [{ x: 0, y: 0 }, { x: 1, y: 1 }];
const HUE_DEFAULT_POINTS = [0, 1, 2, 3, 4, 5].map((i) => ({ x: i / 6, y: 0.5 }));

function buildCurves(body) {
  buildCurveEditor(body, {
    channels: CURVE_CHANNELS, channelKey: 'curveChannel', kind: 'curve', actionName: 'Edit Curves', hue: false,
    points: (look, channel) => look?.curve[channel] ?? [],
    defaults: IDENTITY_POINTS,
    neutral: (pts) => pts.length === 2 && pts.every((p, i) => p.x === IDENTITY_POINTS[i].x && p.y === IDENTITY_POINTS[i].y),
  });
}

function buildHueCurves(body) {
  buildCurveEditor(body, {
    channels: HUE_CHANNELS.map(([k, t]) => [k, t, '--media-overlay-primary']), channelKey: 'hueChannel', kind: 'hueCurve',
    actionName: 'Edit Hue Curves', hue: true,
    points: (look, channel) => ({ Hue: look?.hueCurves.hueVsHue, Sat: look?.hueCurves.hueVsSat, Luma: look?.hueCurves.hueVsLum })[channel] ?? [],
    defaults: HUE_DEFAULT_POINTS,
    neutral: (pts) => pts.every((p) => Math.abs(p.y - 0.5) < 1e-4),
  });
}

/// The Mac's CurveEditorView and HueCurveEditorView: drag to add or shape a point, double-click to remove.
function buildCurveEditor(body, o) {
  const picker = element('div', 'segmented adjust-channels');
  for (const [key, title] of o.channels) {
    const button = element('button', null, title);
    button.dataset.channel = key;
    button.addEventListener('click', () => { adjustUI[o.channelKey] = key; draw(); });
    picker.append(button);
  }
  const canvas = element('canvas', `adjust-curve${o.hue ? ' hue' : ''}`);
  body.append(picker, canvas, element('span', 'adjust-hint', 'Drag to add or shape a point · double-click to remove'));
  let drag = null;
  const channel = () => adjustUI[o.channelKey];
  const committed = () => {
    const pts = o.points(adjustUI.looks[0], channel());
    return (pts.length ? pts : o.defaults).slice().sort((a, b) => a.x - b.x);
  };
  const toPoint = (e) => {
    const r = canvas.getBoundingClientRect();
    return { x: Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)), y: Math.min(1, Math.max(0, 1 - (e.clientY - r.top) / r.height)) };
  };
  const nearest = (pts, e) => {
    const r = canvas.getBoundingClientRect(), hit = parseFloat(css('--curve-point-hit')) / 2;
    let best = null;
    pts.forEach((p, i) => {
      const d = Math.hypot(p.x * r.width - (e.clientX - r.left), (1 - p.y) * r.height - (e.clientY - r.top));
      if (d <= hit && (!best || d < best.d)) best = { i, d };
    });
    return best?.i;
  };
  const moved = (pts, i, v) => {
    const out = pts.map((p) => ({ ...p }));
    out[i].y = v.y;
    if (i !== 0 && i !== out.length - 1) out[i].x = Math.min(out[i + 1].x - 0.001, Math.max(out[i - 1].x + 0.001, v.x));
    return out;
  };
  const send = (pts, live) => (live ? liveAdjust : commitAdjust)({
    kind: o.kind, actionName: o.actionName, channel: channel(), points: o.neutral(pts) ? [] : pts,
  });
  canvas.addEventListener('pointerdown', (e) => { canvas.setPointerCapture(e.pointerId); drag = { start: e, grabbed: null }; });
  canvas.addEventListener('pointermove', (e) => {
    if (!drag) return;
    if (!drag.grabbed) {
      if (Math.hypot(e.clientX - drag.start.clientX, e.clientY - drag.start.clientY) < 3) return;
      const pts = committed(), i = nearest(pts, drag.start);
      if (i != null) drag.grabbed = { pts, i };
      else {
        const p = toPoint(drag.start);
        pts.push(p);
        pts.sort((a, b) => a.x - b.x);
        drag.grabbed = { pts, i: pts.indexOf(p) };
      }
    }
    drag.grabbed.pts = moved(drag.grabbed.pts, drag.grabbed.i, toPoint(e));
    draw();
    send(drag.grabbed.pts, true);
  });
  canvas.addEventListener('pointerup', (e) => {
    const grabbed = drag?.grabbed;
    drag = null;
    if (grabbed) send(moved(grabbed.pts, grabbed.i, toPoint(e)), false);
  });
  canvas.addEventListener('pointercancel', () => { if (drag?.grabbed) cancelLiveAdjust(); drag = null; });
  canvas.addEventListener('dblclick', (e) => {
    const pts = committed(), i = nearest(pts, e);
    if (i == null || pts.length <= 2 || i === 0 || i === pts.length - 1) return;
    pts.splice(i, 1);
    send(pts, false);
  });

  const draw = () => {
    for (const button of picker.children) button.classList.toggle('active', button.dataset.channel === channel());
    const w = canvas.clientWidth, h = canvas.clientHeight, dpr = window.devicePixelRatio || 1;
    if (!w) return;
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) { canvas.width = Math.round(w * dpr); canvas.height = Math.round(h * dpr); }
    const ctx = canvas.getContext('2d');
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);
    const hair = parseFloat(css('--border-width-hairline'));
    ctx.lineWidth = hair;
    ctx.strokeStyle = css('--border-subtle');
    ctx.globalAlpha = parseFloat(css('--opacity-medium'));
    ctx.beginPath();
    const stops = o.hue ? 6 : 4;
    for (let k = 0; k <= stops; k++) {
      ctx.moveTo(k / stops * w, 0); ctx.lineTo(k / stops * w, h);
      if (!o.hue) { ctx.moveTo(0, k / stops * h); ctx.lineTo(w, k / stops * h); }
    }
    ctx.stroke();
    ctx.globalAlpha = 1;
    ctx.setLineDash([3, 3]);
    ctx.beginPath();
    if (o.hue) { ctx.moveTo(0, h / 2); ctx.lineTo(w, h / 2); } else { ctx.moveTo(0, h); ctx.lineTo(w, 0); }
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.strokeRect(0, 0, w, h);
    const tint = css(o.channels.find(([k]) => k === channel())[2]);
    const samples = adjustUI.looks[0]?.curveSamples[channel()];
    if (samples) {
      ctx.strokeStyle = tint;
      ctx.lineWidth = parseFloat(css('--border-width-medium'));
      ctx.beginPath();
      samples.forEach((y, k) => { const px = k / (samples.length - 1) * w, py = (1 - y) * h; if (k) ctx.lineTo(px, py); else ctx.moveTo(px, py); });
      ctx.stroke();
    }
    ctx.fillStyle = tint;
    const radius = parseFloat(css('--curve-point-diameter')) / 2;
    for (const p of drag?.grabbed?.pts ?? committed()) {
      ctx.beginPath(); ctx.arc(p.x * w, (1 - p.y) * h, radius, 0, Math.PI * 2); ctx.fill();
    }
  };
  adjustUI.updaters.push(draw);
}
