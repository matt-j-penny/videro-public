// Profiles pane: editing profiles in the app data folder's Profiles folder, after ProfilesPane.
import { button, el, errorText, icon, invoke, note, row, section, select, toggleRow } from './settings-ui.js';

export async function profilesPane(body) {
  const catalog = Preferences.catalog();
  let profiles = [];
  let selectedId = null;
  let templates = [];
  const failure = el('div', 'api-key-failure');
  failure.hidden = true;
  const toolbar = el('div', 'profiles-toolbar');
  const editor = el('div', 'profile-editor');
  body.append(note('A profile describes how you like your videos edited. The AI agent follows the active profile, or any profile you name, when it edits for you.'), toolbar, failure, editor);

  const activeId = () => {
    const stored = Preferences.get(catalog.activeProfileKey, null);
    return profiles.some((p) => p.id === stored) ? stored : profiles[0]?.id ?? null;
  };
  const selected = () => profiles.find((p) => p.id === selectedId) ?? profiles.find((p) => p.id === activeId()) ?? profiles[0];

  async function attempt(work) {
    try {
      failure.hidden = true;
      return await work();
    } catch (error) {
      failure.textContent = errorText(error);
      failure.hidden = false;
      return null;
    }
  }

  async function apply(result) {
    if (!result) return;
    profiles = result.profiles ?? profiles;
    if (result.profile) selectedId = result.profile.id;
    if (!Preferences.get(catalog.activeProfileKey, null) && profiles[0]) await Preferences.set(catalog.activeProfileKey, profiles[0].id);
    render();
  }

  /// Saves a changed copy of the profile as one write; the engine keeps the name unique and never empty.
  function update(profile, change) {
    const copy = structuredClone(profile);
    change(copy);
    return attempt(async () => apply(await invoke('profile_save', { profile: copy })));
  }

  function render() {
    const profile = selected();
    toolbar.replaceChildren();
    if (profiles.length) {
      toolbar.append(select(profiles.map((p) => ({ value: p.id, label: p.id === activeId() ? `${p.name} (Active)` : p.name })),
        profile?.id, (id) => { selectedId = id; render(); }, 'Profile'));
    }
    toolbar.append(button('New', () => attempt(async () => {
      const blank = await newProfile();
      apply(await invoke('profile_save', { profile: blank }));
    })));
    if (profile) {
      toolbar.append(
        button('Duplicate', () => attempt(async () => apply(await invoke('profile_duplicate', { id: profile.id })))),
        button('Delete', async () => {
          const confirmed = await window.__TAURI__.dialog.ask(profile.name, { title: 'Delete this profile?', kind: 'warning', okLabel: 'Delete', cancelLabel: 'Cancel' });
          if (!confirmed) return;
          selectedId = null;
          await attempt(async () => apply(await invoke('profile_delete', { id: profile.id })));
          if (Preferences.get(catalog.activeProfileKey, null) === profile.id) await Preferences.set(catalog.activeProfileKey, profiles[0]?.id ?? null);
        }, 'secondary destructive-text'),
      );
    }
    editor.replaceChildren(...(profile ? profileSections(profile) : [el('p', 'settings-row-title', 'No profiles yet. Create one to get started.')]));
  }

  /// Only the id and name: VideroCore fills in the default cutting rules and empty lists when it reads the profile.
  async function newProfile() {
    return { id: crypto.randomUUID().toUpperCase(), name: 'New Profile' };
  }

  function committedField(value, placeholder, onCommit, multiline = false) {
    const input = el(multiline ? 'textarea' : 'input', 'profile-field');
    input.value = value ?? '';
    input.placeholder = placeholder ?? '';
    input.spellcheck = multiline;
    const commit = () => { if (input.value !== (value ?? '')) onCommit(input.value); };
    input.onblur = commit;
    input.onkeydown = (e) => {
      if (e.key === 'Enter' && (!multiline || e.ctrlKey)) { e.preventDefault(); input.blur(); }
      if (e.key === 'Escape') { input.value = value ?? ''; input.blur(); }
    };
    return input;
  }

  function stringList(items, placeholder, onChange) {
    const node = el('div', 'string-list');
    items.forEach((item, index) => {
      const line = el('div', 'string-list-item');
      const remove = el('button', 'icon-button small');
      remove.title = 'Remove';
      remove.append(icon('xmarkCircle'));
      remove.onclick = () => onChange(items.filter((_, i) => i !== index));
      line.append(committedField(item, '', (text) => {
        const trimmed = text.trim();
        onChange(trimmed ? items.map((v, i) => (i === index ? trimmed : v)) : items.filter((_, i) => i !== index));
      }), remove);
      node.append(line);
    });
    const add = el('input', 'profile-field');
    add.placeholder = placeholder;
    add.onkeydown = (e) => {
      if (e.key !== 'Enter') return;
      const text = add.value.trim();
      if (text) onChange([...items, text]);
    };
    node.append(add);
    return node;
  }

  function valueRow(label, ...controls) {
    const node = el('div', 'settings-row profile-value-row');
    node.append(el('div', 'settings-row-title', label), el('span', 'spacer'), ...controls);
    return node;
  }

  function stepper(text, value, [min, max], step, onChange) {
    const node = el('div', 'stepper');
    const less = el('button', 'stepper-button', '−');
    const more = el('button', 'stepper-button', '+');
    less.disabled = value - step < min - 1e-9;
    more.disabled = value + step > max + 1e-9;
    less.onclick = () => onChange(Math.round((value - step) * 100) / 100);
    more.onclick = () => onChange(Math.round((value + step) * 100) / 100);
    node.append(el('span', 'stepper-value', text), less, more);
    return node;
  }

  function clearButton(isSet, action) {
    const node = el('button', 'icon-button small');
    node.title = 'Use the default';
    node.append(icon('xmarkCircle'));
    node.disabled = !isSet;
    node.onclick = action;
    return node;
  }

  function colorRow(label, key, profile) {
    const hex = profile.brand[key] ?? null;
    const swatch = el('input', `color-swatch small${hex ? '' : ' unset'}`);
    swatch.type = 'color';
    swatch.value = (hex ?? '#000000').slice(0, 7).toLowerCase();
    swatch.setAttribute('aria-label', label);
    swatch.onchange = () => update(profile, (p) => { p.brand[key] = swatch.value.toUpperCase(); });
    return valueRow(label, ...(hex ? [el('span', 'color-hex', hex)] : []), swatch,
      clearButton(hex !== null, () => update(profile, (p) => { delete p.brand[key]; })));
  }

  function fontRow(label, key, profile) {
    const current = profile.brand[key] ?? '';
    const families = [...new Set([...document.fonts].map((face) => face.family.replace(/^["']|["']$/g, '')))].sort();
    const options = [{ value: '', label: 'Default' }, ...families.map((f) => ({ value: f, label: f }))];
    if (current && !families.includes(current)) options.push({ value: current, label: current });
    return valueRow(label,
      select(options, current, (value) => update(profile, (p) => { if (value) p.brand[key] = value; else delete p.brand[key]; }), label),
      clearButton(!!current, () => update(profile, (p) => { delete p.brand[key]; })));
  }

  function templateList(profile, path) {
    const notes = path === 'templates' ? profile.templates : profile.transitions.templates;
    const setNotes = (p, value) => { if (path === 'templates') p.templates = value; else p.transitions.templates = value; };
    const nodes = notes.map((templateNote) => {
      const known = templates.find((t) => t.id === templateNote.templateID);
      const entry = el('div', 'profile-item');
      const head = el('div', 'profile-item-head');
      const name = el('div', 'settings-row-title', known?.name ?? templateNote.name);
      if (!known) name.append(el('span', 'skill-tag', 'Missing from the library'));
      const remove = el('button', 'icon-button small');
      remove.title = 'Remove';
      remove.append(icon('xmarkCircle'));
      remove.onclick = () => update(profile, (p) => setNotes(p, notes.filter((n) => n.templateID !== templateNote.templateID)));
      head.append(name, el('span', 'spacer'), remove);
      entry.append(head, committedField(templateNote.whenToUse, 'When to use it', (text) => update(profile, (p) => {
        setNotes(p, notes.map((n) => (n.templateID === templateNote.templateID ? { ...n, whenToUse: text.trim() } : n)));
      })));
      return entry;
    });
    const available = templates.filter((t) => !notes.some((n) => n.templateID === t.id));
    const picker = select([{ value: '', label: 'Add Template…' }, ...available.map((t) => ({ value: t.id, label: t.name }))], '', (id) => {
      const template = templates.find((t) => t.id === id);
      if (template) update(profile, (p) => setNotes(p, [...notes, { templateID: template.id, name: template.name, whenToUse: '' }]));
    }, 'Add Template');
    return [...nodes, picker];
  }

  function soundEffects(profile) {
    const nodes = profile.soundEffects.map((effect) => {
      const entry = el('div', 'profile-item');
      const head = el('div', 'profile-item-head');
      const remove = el('button', 'icon-button small');
      remove.title = 'Remove';
      remove.append(icon('xmarkCircle'));
      remove.onclick = () => update(profile, (p) => { p.soundEffects = p.soundEffects.filter((e) => e.id !== effect.id); });
      head.append(el('div', 'settings-row-title', effect.name), el('span', 'spacer'), remove);
      entry.append(head, committedField(effect.whenToUse, 'When to use it', (text) => update(profile, (p) => {
        p.soundEffects = p.soundEffects.map((e) => (e.id === effect.id ? { ...e, whenToUse: text.trim() } : e));
      })));
      return entry;
    });
    const add = button('Add Sound Effects…', async () => {
      const paths = await window.__TAURI__.dialog.open({
        multiple: true, title: 'Add Sound Effects',
        filters: [{ name: 'Audio', extensions: ['wav', 'aif', 'aiff', 'mp3', 'm4a', 'aac', 'flac', 'ogg', 'caf'] }],
      });
      if (paths?.length) attempt(async () => apply(await invoke('profile_import_sound_effects', { id: profile.id, paths })));
    });
    return [...nodes, add];
  }

  function profileSections(profile) {
    const cutting = profile.cutting;
    return [
      section('Profile',
        valueRow('Name', committedField(profile.name, '', (text) => update(profile, (p) => { p.name = text; }))),
        toggleRow('Active', 'The AI agent follows this profile unless you name another one.', activeId() === profile.id,
          (on) => { if (on) Preferences.set(catalog.activeProfileKey, profile.id); else render(); })),
      section('Rules',
        note('Rules the AI agent always follows when it edits with this profile.'),
        stringList(profile.rules, 'Add a rule and press Enter', (rules) => update(profile, (p) => { p.rules = rules; }))),
      section('Brand',
        colorRow('Primary color', 'primaryColor', profile),
        colorRow('Accent color', 'accentColor', profile),
        colorRow('Text color', 'textColor', profile),
        colorRow('Background color', 'backgroundColor', profile),
        fontRow('Heading font', 'headingFont', profile),
        fontRow('Caption and body font', 'bodyFont', profile)),
      section('Cutting',
        valueRow('Quiet kept before speech', stepper(`${cutting.handleBeforeFrames} frames`, cutting.handleBeforeFrames, catalog.cutHandleRange, 1,
          (v) => update(profile, (p) => { p.cutting.handleBeforeFrames = v; }))),
        valueRow('Quiet kept after speech', stepper(`${cutting.handleAfterFrames} frames`, cutting.handleAfterFrames, catalog.cutHandleRange, 1,
          (v) => update(profile, (p) => { p.cutting.handleAfterFrames = v; }))),
        valueRow('Minimum pause to cut', stepper(`${cutting.minimumPauseSeconds.toFixed(2)} seconds`, cutting.minimumPauseSeconds, catalog.minimumPauseRange, 0.05,
          (v) => update(profile, (p) => { p.cutting.minimumPauseSeconds = v; }))),
        row('Filler words', null),
        stringList(cutting.fillerWords, 'Add a filler word and press Enter', (words) => update(profile, (p) => { p.cutting.fillerWords = words; }))),
      section('Templates',
        note('Motion templates the AI agent should use, and when. It follows these in edits and storyboards.'),
        ...templateList(profile, 'templates')),
      section('Sound Effects',
        note('Sound effects the AI agent should use, and when. Add WAV, AIFF, MP3, M4A or any other audio file.'),
        ...soundEffects(profile)),
      section('Transitions',
        note('How you like to move between shots and sections. The AI agent follows these notes and uses these templates for transitions.'),
        committedField(profile.transitions.notes, 'For example: hard cuts within a section, a whip pan into each new section',
          (text) => update(profile, (p) => { p.transitions.notes = text.trim(); }), true),
        ...templateList(profile, 'transitions')),
    ];
  }

  const stop = Preferences.onChange((key) => { if (key === catalog.activeProfileKey) render(); });
  [profiles, templates] = await Promise.all([
    invoke('profiles_list').catch((error) => { failure.textContent = errorText(error); failure.hidden = false; return []; }),
    invoke('templates_catalog').catch(() => []),
  ]);
  render();
  return stop;
}
