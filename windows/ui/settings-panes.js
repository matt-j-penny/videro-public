// General, Appearance, Agent, Transcription and Storage panes, after Sources/Videro/Settings.
import {
  button, divider, el, errorText, formatBytes, group, icon, invoke, link, listen, note, row, section, select, toggleRow,
} from './settings-ui.js';

const NOTIFICATIONS_KEY = 'com.videro.app.notifications.enabled';

// MARK: General

/// Check for Updates, which the Mac has in the Videro menu; a found update opens in the main window's update sheet.
function softwareUpdateRow() {
  const subtitle = el('div', 'settings-row-subtitle');
  const action = button('Check for Updates', null);
  const text = el('div', 'settings-row-text');
  const title = el('div', 'settings-row-title', 'Videro');
  text.append(title, subtitle);
  const node = el('div', 'settings-row');
  node.append(text, action);
  let status = null, checked = false, failure = null;
  const inHand = () => status?.version && ['available', 'downloading', 'ready', 'installing'].includes(status.phase);
  const render = () => {
    if (!status) return;
    title.textContent = `Videro ${status.currentVersion}`;
    subtitle.classList.toggle('error-text', !!failure);
    subtitle.textContent = failure
      ?? (!status.supported ? 'Updates install only in a copy of Videro installed with its installer.'
        : status.checking ? 'Checking for updates…'
          : inHand() ? `Videro ${status.version} is available.`
            : checked ? 'Videro is up to date.' : 'Videro checks for updates every hour.');
    action.textContent = inHand() ? 'Show Update' : 'Check for Updates';
    action.disabled = !status.supported || status.checking;
  };
  action.onclick = async () => {
    failure = null;
    try {
      if (!inHand()) {
        status = await invoke('update_check');
        checked = true;
      }
      if (inHand()) await invoke('update_show');
    } catch (error) {
      failure = errorText(error);
    }
    render();
  };
  const stop = listen('update-status', ({ payload }) => { status = payload; render(); });
  invoke('update_status').then((current) => { status ??= current; render(); });
  return { node, stop: () => stop.then((unlisten) => unlisten()) };
}

export function generalPane(body) {
  const updates = softwareUpdateRow();
  body.append(
    section('General',
      row('Language', 'Language for the editor UI',
        select([{ value: 'en', label: 'English' }], 'en', () => {}, 'Language'))),
    section('Software Update', updates.node),
    section('Notifications',
      toggleRow('Show notifications', 'Get a notification when an export finishes.',
        Preferences.get(NOTIFICATIONS_KEY, true), (on) => Preferences.set(NOTIFICATIONS_KEY, on))),
    section('Privacy & Diagnostics',
      note('Videro for Windows doesn’t send usage data or crash reports, so there is nothing to turn off here.')),
  );
  body.querySelector('.settings-select').disabled = true;
  return updates.stop;
}

// MARK: Appearance

function previewCard(label, shortcut, selected, accessibilityLabel, preview, onSelect) {
  const card = el('button', 'preview-card');
  card.classList.toggle('selected', selected);
  card.setAttribute('aria-label', accessibilityLabel);
  card.setAttribute('aria-pressed', String(selected));
  const caption = el('div', 'preview-card-caption');
  caption.append(el('span', '', label));
  if (shortcut) caption.append(el('span', 'preview-card-shortcut', shortcut));
  card.append(preview, caption);
  card.onclick = onSelect;
  return card;
}

function appearancePreview(option) {
  const scene = (palette) => {
    const node = el('div', `appearance-scene ${palette}`);
    node.innerHTML = '<i class="strong"></i><i></i><div class="appearance-panel"><div><i class="strong"></i><i></i></div><div><i class="strong"></i><i></i></div><div><i class="strong"></i><i></i></div></div>';
    return node;
  };
  const preview = el('div', 'preview-art appearance-preview');
  if (option === 'system') preview.append(scene('light'), scene('dark split'));
  else preview.append(scene(option));
  return preview;
}

function layoutPreview(id) {
  const preview = el('div', `preview-art layout-preview ${id}`);
  for (const part of ['media', 'preview', 'inspector', 'timeline']) {
    const panel = el('div', `layout-panel ${part}`);
    if (part === 'media') for (let i = 0; i < 6; i++) panel.append(el('i'));
    if (part === 'preview') panel.append(el('i'));
    if (part === 'inspector') for (let i = 0; i < 4; i++) panel.append(el('i'));
    if (part === 'timeline') for (const kind of ['text', 'video', 'audio']) panel.append(el('i', kind));
    preview.append(panel);
  }
  return preview;
}

function timelineColorRows(catalog) {
  const container = el('div', 'color-rows');
  const reset = button('Reset All', async () => {
    for (const kind of catalog.clipColors) await Preferences.set(kind.key, null);
  });
  const render = () => {
    container.replaceChildren(...catalog.clipColors.flatMap((kind, index) => {
      const hex = Preferences.clipColor(kind).toUpperCase();
      const swatch = el('input', 'color-swatch');
      swatch.type = 'color';
      swatch.value = hex.toLowerCase();
      swatch.setAttribute('aria-label', `Choose ${kind.label.toLowerCase()} clip color`);
      swatch.onchange = () => Preferences.set(kind.key, swatch.value.toUpperCase());
      const colorRow = el('div', 'settings-row color-row');
      colorRow.append(el('div', 'settings-row-title', kind.label), el('span', 'spacer'), el('span', 'color-hex', hex), swatch);
      return index < catalog.clipColors.length - 1 ? [colorRow, divider()] : [colorRow];
    }));
    reset.disabled = !catalog.clipColors.some((kind) => Preferences.get(kind.key, null) !== null);
  };
  render();
  const footer = el('div', 'settings-footer');
  footer.append(reset);
  const node = el('div', 'color-section');
  node.append(container, footer);
  return { node, render };
}

export function appearancePane(body) {
  const catalog = Preferences.catalog();
  const themes = el('div', 'preview-cards');
  const layouts = el('div', 'preview-cards');
  const colors = timelineColorRows(catalog);
  const render = () => {
    const chosen = Preferences.get(catalog.appearanceKey, catalog.defaultAppearance);
    themes.replaceChildren(...catalog.appearances.map((option) => previewCard(
      option.label, null, chosen === option.id, `${option.label} appearance`, appearancePreview(option.id),
      () => Preferences.set(catalog.appearanceKey, option.id),
    )));
    const layout = Preferences.layout();
    layouts.replaceChildren(...catalog.layouts.map((preset) => previewCard(
      preset.label, `Ctrl+${preset.shortcutKey}`, layout === preset.id, `${preset.label} workspace layout`, layoutPreview(preset.id),
      () => Preferences.set(catalog.layoutKey, preset.id),
    )));
    colors.render();
  };
  render();
  body.append(group('Theme', themes), group('Workspace layout', layouts), section('Timeline colors', colors.node));
  return Preferences.onChange(render);
}

// MARK: Agent

/// The Agent pane (subscriptions, API keys, MCP) is shared with the editor window's agent sheet: settings-agent.js.
export function agentPane(body) {
  return window.mountAgentSettings(body);
}

// MARK: Transcription

/// The Deepgram key, with what connecting it changes; kept in Windows Credential Manager.
export function deepgramSection() {
  const node = el('div', 'deepgram-section');
  node.append(note('Connect Deepgram for verbatim transcripts with accurate word timing, used for rough cuts, captions and search. Audio is uploaded to Deepgram. Without a key, or when Deepgram can’t be reached, Videro transcribes on-device. Stored in Windows Credential Manager.'));

  const header = el('div', 'api-key-header');
  header.append(el('span', 'api-key-title', 'Deepgram API Key'), link('Get Deepgram API key', 'https://console.deepgram.com'));
  const field = el('input', 'api-key-field');
  field.type = 'password';
  field.spellcheck = false;
  field.placeholder = 'Paste a Deepgram API key';
  field.setAttribute('aria-label', 'Deepgram API Key');
  const trailing = el('span', 'api-key-trailing');
  const failure = el('div', 'api-key-failure');
  failure.hidden = true;
  const line = el('div', 'api-key-line');
  line.append(field, trailing);
  node.append(header, line, failure);

  let masked = null, saving = false;
  const render = () => {
    field.placeholder = masked ?? 'Paste a Deepgram API key';
    field.disabled = saving;
    trailing.replaceChildren();
    if (saving) trailing.append(el('span', 'spinner'));
    else if (field.value.trim()) trailing.append(button('Save', save, 'prominent regular'));
    else if (masked) {
      const remove = el('button', 'capsule settings-button secondary regular icon-only');
      remove.title = 'Remove API key';
      remove.append(icon('trash'));
      remove.onclick = removeKey;
      trailing.append(remove);
    }
  };
  const refresh = async () => { masked = await invoke('deepgram_key_status'); render(); };
  async function save() {
    const key = field.value.trim();
    if (!key || saving) return;
    saving = true; failure.hidden = true; render();
    try {
      await invoke('deepgram_key_save', { key });
      field.value = '';
      await refresh();
    } catch (error) {
      failure.textContent = errorText(error);
      failure.hidden = false;
    }
    saving = false;
    render();
  }
  async function removeKey() {
    field.value = ''; failure.hidden = true;
    try { await invoke('deepgram_key_remove'); } catch (error) { failure.textContent = errorText(error); failure.hidden = false; }
    refresh();
  }
  field.oninput = render;
  field.onkeydown = (e) => { if (e.key === 'Enter') save(); };
  refresh();
  return node;
}

/// The on-device Parakeet model: install state, download progress, and the action for that state.
export function parakeetRow() {
  const node = el('div', 'model-row');
  const text = el('div', 'settings-row-text');
  const status = el('div', 'model-status', ' ');
  text.append(
    el('div', 'settings-row-title', 'Parakeet TDT 0.6B v3'),
    el('div', 'settings-row-subtitle', 'On-device speech recognition for voice markers and agent transcripts. Hold M while watching to dictate a marker.'),
    status,
  );
  const action = el('span', 'model-action');
  const top = el('div', 'settings-row');
  top.append(text, action);
  const progress = el('div', 'model-progress');
  progress.append(el('div'));
  node.append(top, progress);

  const act = (label, command) => button(label, async () => {
    try { show(await invoke(command)); } catch (error) { if (String(error) !== 'cancelled') status.textContent = errorText(error); }
  }, 'secondary small');
  function show(state) {
    action.replaceChildren();
    progress.hidden = state.state !== 'downloading';
    if (state.state === 'notInstalled') { status.textContent = '490 MB download'; action.append(act('Download', 'transcription_model_install')); }
    else if (state.state === 'downloading') {
      status.textContent = `Downloading… ${Math.round(state.fraction * 100)}%`;
      progress.firstChild.style.width = `${state.fraction * 100}%`;
      action.append(act('Cancel', 'transcription_model_cancel'));
    } else if (state.state === 'installed') { status.textContent = 'Downloaded'; action.append(act('Remove', 'transcription_model_remove')); }
    else if (state.state === 'failed') { status.textContent = state.message; action.append(act('Try Again', 'transcription_model_install')); }
  }
  invoke('transcription_model_status').then(show).catch((error) => { status.textContent = errorText(error); });
  const stop = listen('transcription-model-progress', ({ payload }) => show(payload));
  return { node, stop: () => stop.then((unlisten) => unlisten()) };
}

async function microphones() {
  try {
    return (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'audioinput' && d.deviceId !== 'default' && d.deviceId !== 'communications');
  } catch {
    return [];
  }
}

function markerColorPicker(selected, onPick) {
  const node = el('div', 'marker-color-picker');
  const presets = getComputedStyle(document.documentElement).getPropertyValue('--marker-presets').trim().split(/\s+/);
  for (const hex of presets) {
    const swatch = el('button', 'marker-color-swatch');
    swatch.style.background = hex;
    swatch.classList.toggle('selected', hex.toUpperCase() === selected.toUpperCase());
    swatch.setAttribute('aria-label', hex);
    swatch.onclick = () => onPick(hex.toUpperCase());
    node.append(swatch);
  }
  return node;
}

export async function transcriptionPane(body) {
  const catalog = Preferences.catalog();
  const keys = catalog.voiceMarkers;
  const model = parakeetRow();
  const voice = el('div', 'voice-settings');
  const devices = await microphones();
  const render = () => {
    const settings = Preferences.voiceMarkers();
    const chosen = Preferences.get(keys.microphoneKey, '');
    const options = [{ value: '', label: 'System Default' }, ...devices.map((d, i) => ({ value: d.deviceId, label: d.label || `Microphone ${i + 1}` }))];
    if (chosen && !devices.some((d) => d.deviceId === chosen)) options.push({ value: chosen, label: 'Not Connected' });
    voice.replaceChildren(
      row('Microphone', 'Uses the system default when the chosen microphone is not connected.',
        select(options, chosen, (value) => Preferences.set(keys.microphoneKey, value), 'Microphone')),
      row('Hold delay', 'How long to hold M before recording starts. A shorter tap adds a marker without recording.',
        select(keys.holdDelayOptions.map((s) => ({ value: String(s), label: `${s.toFixed(1)} s` })), String(settings.holdDelaySeconds),
          (value) => Preferences.set(keys.holdDelayKey, Number(value)), 'Hold delay')),
      row('Marker color', 'Applied to markers when a dictation finishes.'),
      markerColorPicker(settings.colorHex, (hex) => Preferences.set(keys.colorKey, hex)),
      toggleRow('Resume playback', 'Continue playing after dictation if the video was playing when you pressed M.',
        settings.resumesPlayback, (on) => Preferences.set(keys.resumesPlaybackKey, on)),
      toggleRow('Keep marker editor open', 'Leave the marker editor open after dictation so you can review the comment.',
        settings.keepsEditorOpen, (on) => Preferences.set(keys.keepsEditorOpenKey, on)),
    );
  };
  render();
  body.append(section('Cloud Transcription', deepgramSection()), section('Models', model.node), section('Voice Markers', voice));
  const stopPreferences = Preferences.onChange(render);
  return () => { stopPreferences(); model.stop(); };
}

// MARK: Storage

export function storagePane(body) {
  const path = el('span', 'storage-path');
  const size = el('span', 'storage-size');
  const failure = el('div', 'api-key-failure');
  failure.hidden = true;
  let bytes = 0, clearing = false;
  const clear = button('Clear cache', async () => {
    clearing = true; failure.hidden = true; render();
    try { show(await invoke('storage_clear_cache')); } catch (error) { failure.textContent = errorText(error); failure.hidden = false; refresh(); }
    clearing = false; render();
  }, 'secondary small');
  const render = () => {
    size.textContent = clearing ? 'Clearing…' : formatBytes(bytes);
    clear.disabled = clearing || bytes === 0;
  };
  const show = (usage) => { bytes = usage.cacheBytes; path.textContent = usage.cachePath; path.title = usage.cachePath; render(); };
  const refresh = () => invoke('storage_usage').then(show).catch((error) => { failure.textContent = errorText(error); failure.hidden = false; });

  const text = el('div', 'settings-row-text');
  const detail = el('div', 'storage-detail');
  detail.append(path, size);
  text.append(
    el('div', 'settings-row-title', 'Temporary files'),
    el('div', 'settings-row-subtitle', 'Transcripts the agent made. Safe to clear; files rebuild as needed.'),
    detail,
  );
  const cacheRow = el('div', 'settings-row top');
  cacheRow.append(text, clear);
  body.append(section('Cache', cacheRow, failure));
  refresh();
}
