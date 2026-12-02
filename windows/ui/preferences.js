// The app's preferences (Settings), shared by every window and applied live as they change.
const Preferences = (() => {
  const { invoke } = window.__TAURI__.core;
  const { listen } = window.__TAURI__.event;
  const CLIP_COLOR_VARIABLES = {
    video: '--clip-video', audio: '--clip-audio', image: '--clip-image', text: '--clip-text',
    animation: '--clip-lottie', sequence: '--clip-sequence',
  };
  const systemLight = matchMedia('(prefers-color-scheme: light)');
  const listeners = new Set();
  let values = {};
  let catalog = null;

  const ready = Promise.all([invoke('settings_get'), invoke('home_catalog')]).then(([stored, loaded]) => {
    values = stored;
    catalog = loaded;
    apply();
  });

  function get(key, fallback) {
    return Object.hasOwn(values, key) ? values[key] : fallback;
  }

  function set(key, value) {
    return invoke('settings_set', { key, value: value ?? null });
  }

  function onChange(listener) {
    listeners.add(listener);
    return () => listeners.delete(listener);
  }

  function appearance() {
    const chosen = get(catalog.appearanceKey, catalog.defaultAppearance);
    return chosen === 'system' ? (systemLight.matches ? 'light' : 'dark') : chosen;
  }

  function clipColor(kind) {
    return get(kind.key, null) ?? kind.defaultHex;
  }

  function voiceMarkers() {
    const v = catalog.voiceMarkers;
    const delay = Number(get(v.holdDelayKey, v.defaultHoldDelaySeconds));
    return {
      microphoneId: get(v.microphoneKey, '') || null,
      colorHex: get(v.colorKey, v.defaultColorHex),
      holdDelaySeconds: v.holdDelayOptions.includes(delay) ? delay : v.defaultHoldDelaySeconds,
      resumesPlayback: get(v.resumesPlaybackKey, v.defaultResumesPlayback),
      keepsEditorOpen: get(v.keepsEditorOpenKey, v.defaultKeepsEditorOpen),
    };
  }

  function layout() {
    const chosen = get(catalog.layoutKey, 'default');
    return catalog.layouts.some((l) => l.id === chosen) ? chosen : 'default';
  }

  function apply() {
    if (!catalog) return;
    const root = document.documentElement;
    root.dataset.appearance = appearance();
    for (const kind of catalog.clipColors) {
      const variable = CLIP_COLOR_VARIABLES[kind.id];
      if (Object.hasOwn(values, kind.key)) root.style.setProperty(variable, values[kind.key]);
      else root.style.removeProperty(variable);
    }
    const voice = voiceMarkers();
    root.style.setProperty('--marker-voice-color', voice.colorHex);
    root.style.setProperty('--marker-voice-hold-delay', `${Math.round(voice.holdDelaySeconds * 1000)}ms`);
    const workspace = document.getElementById('workspace');
    if (workspace) workspace.dataset.layout = layout();
    if (typeof drawTimeline === 'function' && typeof timeline !== 'undefined' && timeline) drawTimeline();
  }

  listen('settings-changed', ({ payload }) => {
    if (payload.value === null) delete values[payload.key];
    else values[payload.key] = payload.value;
    apply();
    for (const listener of listeners) listener(payload.key);
  });
  systemLight.addEventListener('change', apply);

  return { ready, get, set, onChange, appearance, clipColor, voiceMarkers, layout, catalog: () => catalog };
})();
