// The Video tab's look rows, as on the Mac: Crop and Blend in Transform, Image Adjustment (edge softness and
// rounding) and Masks. They edit through the engine's `adjust` command like the Adjust tab.

const videoLook = { rows: [], groups: [], masksGroup: null, maskId: null };

function showVideoLook() {
  const count = adjustUI.clipIds.length;
  for (const row of videoLook.rows) row.hidden = count === 0;
  for (const group of videoLook.groups) group.hidden = count === 0;
  if (videoLook.masksGroup) videoLook.masksGroup.hidden = count !== 1;
}

function lookGroup(title, after) {
  const group = element('div', 'group');
  group.dataset.tab = 'video';
  group.append(element('div', 'group-header', title));
  const body = element('div', 'group-body');
  group.append(body);
  after.after(group);
  return [group, body];
}

function buildVideoLook() {
  const layout = adjustUI.layout, transform = $('transformGroup').querySelector('.group-body');

  const cropRow = element('div', 'row adjust-row adjust-crop');
  cropRow.append(element('span', 'row-label', 'Crop'));
  const cropFields = [['left', 'L'], ['top', 'T'], ['right', 'R'], ['bottom', 'B']].map(([edge, unit]) =>
    [edge, buildNumberField(cropRow, { min: 0, max: 1, defaultValue: 0, unit, scale: 100 },
      (value) => commitAdjust({ kind: 'cropInset', actionName: 'Change Crop', edge, value }))]);
  const resetCrop = element('button', 'icon-button small');
  resetCrop.innerHTML = iconSVG('undo', 11);
  resetCrop.title = 'Reset Crop';
  resetCrop.addEventListener('click', () => commitAdjust({ kind: 'resetCrop', actionName: 'Reset Crop' }));
  cropRow.append(resetCrop);
  adjustUI.updaters.push((looks) => {
    for (const [edge, update] of cropFields) update(looks.map((l) => l.crop[edge]));
    // As on the Mac, crop applies to one clip at a time.
    for (const input of cropRow.querySelectorAll('input, button')) input.disabled = looks.length !== 1;
  });

  const blendRow = element('div', 'row adjust-row');
  const blend = element('select', 'value-field menu-value adjust-select');
  for (const mode of layout.blendModes) blend.append(new Option(mode.displayName, mode.id));
  const mixed = new Option('—', '');
  mixed.disabled = true;
  blend.append(mixed);
  blend.addEventListener('change', () => commitAdjust({ kind: 'blendMode', actionName: 'Blend Mode', blendMode: blend.value }));
  blendRow.append(element('span', 'row-label', 'Blend'), blend);
  adjustUI.updaters.push((looks) => {
    blend.value = looks.length && looks.every((l) => l.blendMode === looks[0].blendMode) ? looks[0].blendMode : '';
  });
  transform.append(cropRow, blendRow);
  videoLook.rows.push(cropRow, blendRow);

  const [imageGroup, imageBody] = lookGroup('Image Adjustment', $('compositingGroup'));
  for (const [key, label] of [['edgeSoftness', 'Edge Softness'], ['edgeRounding', 'Edge Rounding']]) {
    const row = element('div', 'row adjust-row');
    row.append(element('span', 'row-label', label));
    const update = buildNumberField(row, { min: 0, max: 1, defaultValue: 0, unit: '%', scale: 100 },
      (value) => commitAdjust({ kind: key, actionName: `Change ${label}`, value }));
    adjustUI.updaters.push((looks) => update(looks.map((l) => l[key])));
    imageBody.append(row);
  }
  videoLook.groups.push(imageGroup);

  const [masksGroup, masksBody] = lookGroup('Masks', imageGroup);
  videoLook.masksGroup = masksGroup;
  adjustUI.updaters.push((looks) => { if (looks.length === 1) showMasks(masksBody, looks[0]); });
}

/// Rebuilds the Masks group for one clip: a button per mask, then the selected mask's controls.
function showMasks(body, look) {
  const layout = adjustUI.layout, masks = look.masks;
  body.replaceChildren();
  const selected = masks.find((m) => m.id === videoLook.maskId) ?? masks[0];
  const strip = element('div', 'row adjust-mask-strip');
  for (const mask of masks) {
    const shape = layout.maskShapes.find((s) => s.id === mask.seed.type);
    const button = element('button', `adjust-capsule${mask === selected ? ' active' : ''}${mask.enabled ? '' : ' disabled'}`,
      mask.name || shape?.displayName);
    button.addEventListener('click', () => { videoLook.maskId = mask.id; showMasks(body, look); });
    strip.append(button);
  }
  const add = element('select', 'adjust-capsule');
  add.title = 'Add Mask';
  add.append(new Option('+', ''), ...layout.maskShapes.map((s) => new Option(s.displayName, s.id)));
  add.addEventListener('change', async () => {
    const shape = add.value;
    add.value = '';
    const response = await commitAdjust({ kind: 'addMask', actionName: 'Add Mask', shape });
    if (response?.adjust?.maskId) videoLook.maskId = response.adjust.maskId;
  });
  strip.append(add);
  body.append(strip);
  if (!selected) return;

  const update = (values, actionName = 'Change Mask') =>
    commitAdjust({ kind: 'updateMask', actionName, maskId: selected.id, values });
  for (const [key, label, on] of [['enabled', 'Enabled', selected.enabled], ['inverted', 'Invert', selected.inverted],
    ['cutOut', 'Cut Out', selected.removesBackground]]) {
    const row = element('label', 'row adjust-row');
    const box = element('input', 'adjust-check');
    box.type = 'checkbox';
    box.checked = on;
    box.addEventListener('change', () => update({ [key]: box.checked ? 1 : 0 }));
    row.append(element('span', 'row-label', label), box);
    body.append(row);
  }
  const current = { ...selected.seed.geometry, feather: selected.feather, expansion: selected.expansion };
  for (const field of layout.maskFields) {
    const row = element('div', 'row adjust-row');
    row.append(element('span', 'row-label', field.label));
    buildNumberField(row, field, (value) => update({ [field.key]: value }))([current[field.key]]);
    body.append(row);
  }

  for (const effect of selected.effects) {
    const spec = adjustUI.specs[effect.type];
    if (!spec) continue;
    const head = element('div', 'row adjust-row');
    const box = element('input', 'adjust-check');
    box.type = 'checkbox';
    box.checked = effect.enabled !== false;
    box.addEventListener('change', () => commitAdjust({
      kind: 'maskEffectEnabled', actionName: 'Change Mask', maskId: selected.id, maskEffectId: effect.id, enabled: box.checked,
    }));
    const remove = element('button', 'icon-button small');
    remove.innerHTML = iconSVG('xmark', 11);
    remove.title = `Remove ${spec.displayName}`;
    remove.addEventListener('click', () => commitAdjust({
      kind: 'removeMaskEffect', actionName: 'Change Mask', maskId: selected.id, maskEffectId: effect.id,
    }));
    head.append(element('span', 'adjust-subgroup-title adjust-grow', spec.displayName), box, remove);
    body.append(head);
    for (const param of spec.params) {
      const row = element('div', 'row adjust-row');
      row.append(element('span', 'row-label', param.label));
      buildNumberField(row, param, (value) => commitAdjust({
        kind: 'maskEffectParam', actionName: 'Change Mask', maskId: selected.id, maskEffectId: effect.id, key: param.key, value,
      }))([effect.params[param.key]?.value ?? param.defaultValue]);
      body.append(row);
    }
  }

  const actions = element('div', 'row adjust-mask-strip');
  const addEffect = element('select', 'adjust-capsule');
  addEffect.append(new Option('Add Effect', ''), ...layout.maskEffectIds.map((id) => new Option(adjustUI.specs[id].displayName, id)));
  addEffect.addEventListener('change', () => {
    const effectId = addEffect.value;
    addEffect.value = '';
    commitAdjust({ kind: 'addMaskEffect', actionName: 'Change Mask', maskId: selected.id, effectId });
  });
  const remove = element('button', 'adjust-capsule', 'Delete Mask');
  remove.addEventListener('click', () => {
    videoLook.maskId = null;
    commitAdjust({ kind: 'removeMask', actionName: 'Delete Mask', maskId: selected.id });
  });
  actions.append(addEffect, remove);
  body.append(actions);
}
