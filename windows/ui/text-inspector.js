// Content inspector tab for text clips, as the Mac's TextTab: the text, its style, and the Outline, Shadow and
// Background groups. Style edits go through the engine's `text` command with VideroCore's text rules; size, position,
// tilt, rotation and opacity through `setClipProperty`. Values always come back from the engine.

const textUI = { layout: null, specs: {}, fonts: null, clipIds: [], texts: [], values: [], key: '', request: 0, updaters: [] };

function sendStyle(change, live = false) {
  const request = { command: 'text', clipIds: textUI.clipIds, textChange: change };
  if (live) inspectorLive(request); else inspectorCommit(request, textUI.clipIds);
}

const cancelText = () => inspectorCancel(textUI.clipIds);
const sameValue = (values) => values.length > 0 && values.every((v) => JSON.stringify(v) === JSON.stringify(values[0]));
const hex = ({ r, g, b }) => `#${[r, g, b].map((c) => Math.round(c * 255).toString(16).padStart(2, '0')).join('')}`;
const rgbOf = (value) => ({ r: parseInt(value.slice(1, 3), 16) / 255, g: parseInt(value.slice(3, 5), 16) / 255, b: parseInt(value.slice(5, 7), 16) / 255 });

/// Called from showInspector with the text clips the Content tab edits and their clipProperties values.
async function syncTextInspector(clipIds, values) {
  textUI.clipIds = clipIds;
  textUI.values = values;
  if (!clipIds.length) return;
  const request = ++textUI.request;
  try {
    await loadTextLayout();
    const key = `${timeline.id}|${clipIds.join(',')}|${editGeneration}`;
    if (key !== textUI.key) {
      const texts = (await engine({ command: 'clipTexts', timelineId: timeline.id, clipIds })).text.texts;
      if (request !== textUI.request) return;
      textUI.key = key;
      textUI.texts = texts;
    }
    for (const update of textUI.updaters) update(textUI.texts, textUI.values);
  } catch (error) {
    toast(error.message, true);
  }
}

async function loadTextLayout() {
  if (textUI.layout) return;
  const layout = (await engine({ command: 'textLayout' })).text;
  textUI.layout = layout;
  for (const spec of layout.fields) textUI.specs[spec.id] = spec;
  buildTextInspector();
}

// MARK: Building

function textGroup(root, title) {
  const group = element('div', 'group');
  const header = element('div', 'group-header', title);
  const body = element('div', 'group-body');
  group.append(header, body);
  root.append(group);
  return [group, body, header];
}

function buildTextInspector() {
  const root = $('textInspector'), groups = textUI.layout.groups;
  root.replaceChildren();

  const [, textBody] = textGroup(root, 'Text');
  buildContent(textBody);

  const [, style] = textGroup(root, 'Style');
  buildFontRow(style);
  buildTraitsRow(style, groups.traits);
  const size = inspectorRow(style, 'Size', () => setClipProperty(textUI.clipIds, 'textSize', { reset: true }, false));
  clipPropertyField(size, 'textSize', 'textSize', { range: 'textSize', unit: 'pt' });
  const sizeKeyframes = keyframeStrip(size, 'scale');
  textUI.updaters.push((texts, values) => sizeKeyframes(values));
  styleNumberRow(style, 'Width', 'widthScale', { scale: 100, unit: '%' });
  styleNumberRow(style, 'Height', 'heightScale', { scale: 100, unit: '%' });
  styleNumberRow(style, 'Tracking', 'tracking', { digits: 1, step: 0.5, unit: 'pt' });
  styleNumberRow(style, 'Line Spacing', 'lineSpacing', { digits: 1, step: 0.5, unit: 'pt' });
  buildMenuRow(style, 'Font Case', 'fontCase', textUI.layout.fontCases);
  buildAlignmentRow(style);
  const position = inspectorRow(style, 'Position', () => setClipProperty(textUI.clipIds, 'position', { reset: true }, false));
  clipPropertyField(position, 'position', 'x', { range: 'position', scale: () => timeline.width, unit: 'X' }, 'x');
  clipPropertyField(position, 'position', 'y', { range: 'position', scale: () => timeline.height, unit: 'Y' }, 'y');
  const tilt = inspectorRow(style, 'Tilt', () => setClipProperty(textUI.clipIds, 'tiltX', { reset: true }, false));
  clipPropertyField(tilt, 'tiltX', 'tiltX', { range: 'tilt', unit: 'X°' });
  clipPropertyField(tilt, 'tiltY', 'tiltY', { range: 'tilt', unit: 'Y°' });
  const rotation = inspectorRow(style, 'Rotation', () => setClipProperty(textUI.clipIds, 'rotation', { reset: true }, false));
  clipPropertyField(rotation, 'rotation', 'rotation', { range: 'rotation', unit: '°' });
  buildFillRow(style);
  const color = colorRow(style, 'Color', 'color', true);
  textUI.updaters.push((texts) => {
    color.hidden = !sameValue(texts.map((t) => t.fillMode)) || texts[0].fillMode === 'inverted';
  });
  const opacity = inspectorRow(style, 'Opacity', () => setClipProperty(textUI.clipIds, 'opacity', { reset: true }, false));
  clipPropertyField(opacity, 'opacity', 'opacity', { range: 'opacity', scale: 100, unit: '%' });
  styleNumberRow(style, 'Blur', 'blur', { unit: 'px' });

  const outline = toggleGroup(root, 'Outline', groups.outline, 'outlineEnabled');
  colorRow(outline, 'Color', 'outlineColor', true);
  styleNumberRow(outline, 'Width', 'outlineWidth', { digits: 1, step: 0.5, unit: 'pt' });

  const shadow = toggleGroup(root, 'Shadow', groups.shadow, 'shadowEnabled');
  colorRow(shadow, 'Color', 'shadowColor', false);
  styleNumberRow(shadow, 'Opacity', 'shadowOpacity', { scale: 100, unit: '%' });
  styleNumberRow(shadow, 'Offset X', 'shadowOffsetX', { digits: 1, unit: 'pt' });
  styleNumberRow(shadow, 'Offset Y', 'shadowOffsetY', { digits: 1, unit: 'pt' });
  styleNumberRow(shadow, 'Blur', 'shadowBlur', { unit: 'pt' });

  const background = toggleGroup(root, 'Background', groups.background, 'backgroundEnabled');
  colorRow(background, 'Color', 'backgroundColor', false);
  styleNumberRow(background, 'Opacity', 'backgroundOpacity', { scale: 100, unit: '%' });
  styleNumberRow(background, 'Padding X', 'backgroundPaddingX', { unit: 'pt' });
  styleNumberRow(background, 'Padding Y', 'backgroundPaddingY', { unit: 'pt' });
  styleNumberRow(background, 'Center X', 'backgroundOffsetX', { unit: 'pt' });
  styleNumberRow(background, 'Center Y', 'backgroundOffsetY', { unit: 'pt' });
  styleNumberRow(background, 'Corner Radius', 'backgroundCornerRadius', { unit: 'pt' });
  colorRow(background, 'Outline Color', 'backgroundOutlineColor', true);
  styleNumberRow(background, 'Outline Width', 'backgroundOutlineWidth', { digits: 1, step: 0.5, unit: 'pt' });
}

function buildContent(body) {
  const area = element('textarea', 'value-input text-content');
  area.spellcheck = false;
  body.append(area);
  // The clip being typed into, kept so a selection change before the blur can't retarget the commit.
  let shown = '', clipIds = [];
  const request = () => ({ command: 'text', clipIds, textChange: { kind: 'content', content: area.value } });
  area.addEventListener('focus', () => { clipIds = textUI.clipIds; });
  area.addEventListener('input', () => inspectorLive(request()));
  area.addEventListener('change', () => inspectorCommit(request(), clipIds));
  area.addEventListener('keydown', (e) => {
    if (e.key !== 'Escape') return;
    area.value = shown;
    inspectorCancel(clipIds);
    area.blur();
  });
  textUI.updaters.push((texts) => {
    area.disabled = texts.length !== 1;
    shown = texts.length === 1 ? texts[0].content : '';
    area.placeholder = texts.length === 1 ? '' : `${texts.length} text clips`;
    if (document.activeElement !== area) area.value = shown;
  });
}

/// A style number row; `spec` as scrubField's without the range, which comes from the engine's field spec.
function styleNumberRow(body, label, field, spec) {
  const controls = inspectorRow(body, label, () => sendStyle({ kind: 'reset', fields: [field] }));
  const range = textUI.specs[field];
  const update = scrubField(controls, { ...spec, min: () => range.min, max: () => range.max },
    (value, live) => sendStyle({ kind: 'field', field, value }, live), cancelText);
  textUI.updaters.push((texts) => update(texts.map((t) => t.fields[field])));
}

/// A field for one setClipProperty property; `key` reads it from clipProperties, `param` names its value.
function clipPropertyField(controls, property, key, spec, param = 'value') {
  const update = scrubField(controls,
    { ...spec, min: () => propertyRanges[spec.range][0], max: () => propertyRanges[spec.range][1] },
    (value, live) => setClipProperty(textUI.clipIds, property, { [param]: value }, live), cancelText);
  textUI.updaters.push((texts, values) => update(values.map((v) => v[key])));
}

function buildFontRow(body) {
  const controls = inspectorRow(body, 'Font', () => sendStyle({ kind: 'reset', fields: ['fontName'] }));
  const picker = element('div', 'text-font');
  const button = element('button', 'value-field menu-value text-font-button');
  const menu = element('div', 'menu text-font-menu');
  menu.hidden = true;
  picker.append(button, menu);
  controls.append(picker);
  let current = '', previewing = false, picked = false;

  const outside = (e) => { if (!picker.contains(e.target)) close(); };
  const escape = (e) => { if (e.key === 'Escape') { e.stopPropagation(); close(); } };
  function close() {
    menu.hidden = true;
    document.removeEventListener('pointerdown', outside, true);
    document.removeEventListener('keydown', escape, true);
    if (previewing && !picked) cancelText();
  }
  async function fill() {
    textUI.fonts ??= await invoke('font_families');
    if (menu.childElementCount) return;
    for (const [title, names] of [['Featured', textUI.fonts.featured], ['All Fonts', textUI.fonts.all]]) {
      if (!names.length) continue;
      menu.append(element('div', 'text-font-section', title));
      for (const name of names) {
        const item = element('button', 'menu-item', name);
        item.dataset.font = name;
        item.style.font = cssFont({ fontName: name, isBold: false, isItalic: false }, 13);
        item.addEventListener('pointerenter', () => {
          previewing = true;
          sendStyle({ kind: 'field', field: 'fontName', value: name }, true);
        });
        item.addEventListener('click', () => {
          picked = true;
          sendStyle({ kind: 'field', field: 'fontName', value: name });
          close();
        });
        menu.append(item);
      }
    }
  }
  button.addEventListener('click', async () => {
    if (!menu.hidden) { close(); return; }
    try {
      await fill();
    } catch (error) {
      toast(error.message, true);
      return;
    }
    previewing = false;
    picked = false;
    for (const item of menu.querySelectorAll('.menu-item')) item.setAttribute('aria-checked', item.dataset.font === current);
    menu.hidden = false;
    menu.querySelector('[aria-checked="true"]')?.scrollIntoView({ block: 'center' });
    document.addEventListener('pointerdown', outside, true);
    document.addEventListener('keydown', escape, true);
  });
  textUI.updaters.push((texts) => {
    const names = texts.map((t) => t.fields.fontName);
    current = sameValue(names) ? names[0] : '';
    button.textContent = current || '—';
  });
}

function buildTraitsRow(body, traits) {
  const controls = inspectorRow(body, 'Style', () => sendStyle({ kind: 'reset', fields: traits }));
  const strip = element('div', 'segmented text-traits');
  controls.append(strip);
  const labels = { bold: ['B', 'Bold'], italic: ['I', 'Italic'], underline: ['U', 'Underline'],
    strikethrough: ['S', 'Strikethrough'], overline: ['O', 'Overline'] };
  for (const field of traits) {
    const [glyph, title] = labels[field];
    const button = element('button', `text-trait ${field}`, glyph);
    button.title = title;
    strip.append(button);
    let on = false;
    button.addEventListener('click', () => sendStyle({ kind: 'field', field, value: !on }));
    textUI.updaters.push((texts) => {
      on = texts.length > 0 && texts.every((t) => t.fields[field]);
      button.classList.toggle('active', on);
    });
  }
}

/// A menu of NamedValues for a text field such as fontCase.
function buildMenuRow(body, label, field, options) {
  const controls = inspectorRow(body, label, () => sendStyle({ kind: 'reset', fields: [field] }));
  const select = menuSelect(controls, options);
  select.addEventListener('change', () => sendStyle({ kind: 'field', field, value: select.value }));
  textUI.updaters.push((texts) => {
    const values = texts.map((t) => t.fields[field]);
    select.value = sameValue(values) ? values[0] : '';
  });
}

function menuSelect(controls, options) {
  const select = element('select', 'value-field menu-value adjust-select');
  for (const option of options) select.append(new Option(option.displayName, option.id));
  const mixed = new Option('—', '');
  mixed.disabled = true;
  select.append(mixed);
  controls.append(select);
  return select;
}

function buildAlignmentRow(body) {
  const controls = inspectorRow(body, 'Alignment', () => sendStyle({ kind: 'reset', fields: ['alignment'] }));
  const strip = element('div', 'segmented text-alignment');
  controls.append(strip);
  for (const [value, icon, title] of [['left', 'textAlignLeft', 'Left'], ['center', 'textAlignCenter', 'Center'], ['right', 'textAlignRight', 'Right']]) {
    const button = element('button');
    button.innerHTML = iconSVG(icon, 12);
    button.title = title;
    button.addEventListener('click', () => sendStyle({ kind: 'field', field: 'alignment', value }));
    strip.append(button);
    textUI.updaters.push((texts) => {
      button.classList.toggle('active', texts.length > 0 && texts.every((t) => t.fields.alignment === value));
    });
  }
}

function buildFillRow(body) {
  const controls = inspectorRow(body, 'Fill', () => sendStyle({ kind: 'fillMode', fillMode: 'color' }));
  const select = menuSelect(controls, textUI.layout.fillModes);
  select.addEventListener('change', () => sendStyle({ kind: 'fillMode', fillMode: select.value }));
  textUI.updaters.push((texts) => {
    const modes = texts.map((t) => t.fillMode);
    select.value = sameValue(modes) ? modes[0] : '';
  });
}

/// A color well, plus an opacity field when the color keeps its own alpha. Returns the row.
function colorRow(body, label, field, withAlpha) {
  const controls = inspectorRow(body, label, () => sendStyle({ kind: 'reset', fields: [field] }));
  const well = element('input', 'text-swatch');
  well.type = 'color';
  controls.append(well);
  let colors = [];
  const first = () => colors[0] ?? { r: 1, g: 1, b: 1, a: 1 };
  const send = (live) => sendStyle({ kind: 'field', field, value: { ...rgbOf(well.value), a: first().a } }, live);
  well.addEventListener('input', () => send(true));
  well.addEventListener('change', () => send(false));
  const updateAlpha = withAlpha && scrubField(controls, { min: () => 0, max: () => 1, scale: 100, unit: '%' },
    (a, live) => sendStyle({ kind: 'field', field, value: { ...first(), a } }, live), cancelText);
  textUI.updaters.push((texts) => {
    colors = texts.map((t) => t.fields[field]);
    well.value = hex(first());
    well.classList.toggle('mixed', !sameValue(colors.map(hex)));
    if (updateAlpha) updateAlpha(colors.map((c) => c.a));
  });
  return controls.closest('.row');
}

/// Outline, Shadow or Background: a header switch for `enabledField`, a group reset, and rows shown for color fills only.
function toggleGroup(root, title, fields, enabledField) {
  const [group, body, header] = textGroup(root, title);
  header.textContent = '';
  const toggle = element('input', 'adjust-check');
  toggle.type = 'checkbox';
  toggle.title = `Enable ${title}`;
  const reset = element('button', 'icon-button small');
  reset.innerHTML = iconSVG('undo', 11);
  reset.title = `Reset ${title}`;
  header.append(element('span', 'text-group-title', title), reset, toggle);
  toggle.addEventListener('change', () => sendStyle({ kind: 'field', field: enabledField, value: toggle.checked }));
  reset.addEventListener('click', () => sendStyle({ kind: 'reset', fields }));
  textUI.updaters.push((texts) => {
    group.hidden = !texts.every((t) => t.fillMode === 'color');
    const enabled = texts.map((t) => t.fields[enabledField]);
    toggle.checked = enabled.length > 0 && enabled.every(Boolean);
    toggle.indeterminate = !sameValue(enabled);
    body.classList.toggle('disabled', !toggle.checked);
  });
  return body;
}
