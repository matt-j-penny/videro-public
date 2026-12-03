// Controls the Content and Audio tabs share, as the Mac's InspectorRow, ScrubbableNumberField and KeyframeControlStrip.
// Drags preview through the engine's live edits and each release or typed value commits one undo step.

let inspectorQueue = Promise.resolve(), inspectorLiveSeq = 0;

/// Sends one live drag step; only the newest pending step runs.
function inspectorLive(request) {
  const seq = ++inspectorLiveSeq;
  inspectorQueue = inspectorQueue.then(async () => {
    if (seq !== inspectorLiveSeq) return;
    await engine({ timelineId: timeline.id, ...request, live: true });
    requestFrame(frame);
  }).catch((error) => toast(error.message, true));
}

/// Commits `request` as one undo step after any pending live step; a refused edit drops the live preview.
function inspectorCommit(request, clipIds) {
  inspectorLiveSeq++;
  inspectorQueue = inspectorQueue.then(async () => {
    if (!(await runEdit(request))) await engine({ command: 'inspectorCancel', clipIds }).catch(() => {});
    requestFrame(frame);
    inspectorKey = '';
    syncInspector();
  });
  return inspectorQueue;
}

/// Drops a live preview that ends without a commit, such as a closed font menu.
function inspectorCancel(clipIds) {
  inspectorLiveSeq++;
  inspectorQueue = inspectorQueue.then(() => engine({ command: 'inspectorCancel', clipIds })).catch(() => {}).then(() => {
    requestFrame(frame);
    inspectorKey = '';
    syncInspector();
  });
}

function setClipProperty(clipIds, property, params, live) {
  const request = { command: 'setClipProperty', clipIds, frame, property, ...params };
  if (live) inspectorLive(request); else inspectorCommit(request, clipIds);
}

/// A labelled row; `onReset` adds the trailing reset button.
function inspectorRow(parent, label, onReset) {
  const row = element('div', 'row');
  row.append(element('span', 'row-label', label));
  const controls = element('div', 'row-controls');
  row.append(controls);
  if (onReset) {
    const reset = element('button', 'icon-button small');
    reset.innerHTML = iconSVG('undo', 11);
    reset.title = `Reset ${label}`;
    reset.addEventListener('click', onReset);
    row.append(reset);
  }
  parent.append(row);
  return controls;
}

/// A number field whose label scrubs: dragging sends live values, release or a typed value commits.
/// `spec`: min and max in engine units, `scale` (a number or function) to display units, `digits`, `unit`,
/// `step` display units per pixel, `format` display text in place of the number when it returns one.
/// Returns its update, which takes each target clip's value; differing values show as mixed.
function scrubField(parent, spec, send, onCancel) {
  const digits = spec.digits ?? 0, step = spec.step ?? 1;
  const scaleOf = () => (typeof spec.scale === 'function' ? spec.scale() : spec.scale ?? 1);
  const text = (v) => spec.format?.(v) ?? (v * scaleOf()).toFixed(digits);
  const label = element('label', 'number-field scrub-field');
  const input = element('input');
  input.spellcheck = false;
  input.inputMode = 'decimal';
  label.append(input);
  if (spec.unit) label.append(element('span', null, spec.unit));
  parent.append(label);
  const clamp = (v) => Math.min(spec.max(), Math.max(spec.min(), v));
  const show = (v) => { input.value = text(v); };
  let drag = null;
  label.addEventListener('pointerdown', (e) => {
    if (document.activeElement === input || input.disabled || e.button !== 0) return;
    e.preventDefault();
    const start = Number(input.dataset.value);
    drag = { x: e.clientX, start: Number.isFinite(start) ? start : clamp(0), value: null };
    label.setPointerCapture(e.pointerId);
  });
  label.addEventListener('pointermove', (e) => {
    if (!drag) return;
    const dx = e.clientX - drag.x;
    if (drag.value === null && Math.abs(dx) < 3) return;
    drag.value = clamp(drag.start + dx * step / scaleOf());
    show(drag.value);
    send(drag.value, true);
  });
  label.addEventListener('pointerup', () => {
    if (!drag) return;
    const { value } = drag;
    drag = null;
    if (value === null) { input.focus(); input.select(); } else send(value, false);
  });
  label.addEventListener('pointercancel', () => {
    if (drag?.value != null) onCancel?.();
    drag = null;
  });
  input.addEventListener('focus', () => input.select());
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') input.blur();
    if (e.key === 'Escape') { input.value = input.dataset.shown; input.blur(); }
  });
  input.addEventListener('change', () => {
    const typed = Number(input.value.trim());
    if (input.value.trim() === '' || !Number.isFinite(typed)) { input.value = input.dataset.shown; return; }
    send(clamp(typed / scaleOf()), false);
  });
  return (values) => {
    const same = values.length > 0 && values.every((v) => v === values[0]);
    input.dataset.value = same ? values[0] : '';
    input.dataset.shown = same ? text(values[0]) : '—';
    if (document.activeElement !== input && !drag) input.value = input.dataset.shown;
  };
}

/// Previous keyframe, add or remove one at the playhead, and next keyframe, for one clip's `property`.
/// Returns its update, which takes the selection's clipProperties values.
function keyframeStrip(parent, property) {
  const strip = element('div', 'keyframe-strip');
  const [previous, toggle, next] = ['chevronLeft', 'diamond', 'chevronRight'].map((icon) => {
    const button = element('button', 'icon-button small');
    button.innerHTML = iconSVG(icon, 11);
    strip.append(button);
    return button;
  });
  previous.title = 'Previous Keyframe'; next.title = 'Next Keyframe';
  parent.append(strip);
  let target = null;
  previous.addEventListener('click', () => { if (target?.previous != null) requestFrame(target.previous); });
  next.addEventListener('click', () => { if (target?.next != null) requestFrame(target.next); });
  toggle.addEventListener('click', () => {
    if (target) runEdit({ command: 'toggleKeyframe', clipId: target.clipId, frame, keyframeProperty: property });
  });
  return (values) => {
    const v = values.length === 1 ? values[0] : null;
    strip.style.visibility = v ? 'visible' : 'hidden';
    if (!v) { target = null; return; }
    const frames = v.keyframes[property] ?? [];
    const on = frames.includes(frame);
    target = {
      clipId: v.clipId,
      previous: frames.filter((f) => f < frame).at(-1),
      next: frames.find((f) => f > frame),
    };
    previous.disabled = target.previous == null;
    next.disabled = target.next == null;
    toggle.disabled = frame < v.startFrame || frame >= v.endFrame;
    toggle.title = toggle.disabled ? 'Move playhead inside the clip' : on ? 'Remove Keyframe' : 'Add Keyframe';
    toggle.innerHTML = iconSVG(on ? 'diamondFill' : 'diamond', 11);
    toggle.classList.toggle('keyframed', frames.length > 0);
  };
}
