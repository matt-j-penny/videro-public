// The Settings, Help and Set Up Videro windows: one sidebar of panes beside the selected pane, as on the Mac.
import { el, icon } from './settings-ui.js';
import { generalPane, appearancePane, transcriptionPane, storagePane, agentPane } from './settings-panes.js';
import { profilesPane } from './settings-profiles.js';
import { skillsPane } from './settings-skills.js';
import { shortcutsPane, mcpPane } from './help.js';
import { onboardingSteps } from './onboarding.js';

const [kind, initialTab] = location.hash.slice(1).split('/');

const WINDOWS = {
  settings: {
    title: 'Settings',
    tabs: [
      { id: 'general', label: 'General', icon: 'gear', mount: generalPane },
      { id: 'appearance', label: 'Appearance', icon: 'sun', mount: appearancePane },
      { id: 'profiles', label: 'Profiles', icon: 'sliders', mount: profilesPane },
      { id: 'agent', label: 'Agent', icon: 'paperplane', mount: agentPane },
      { id: 'skills', label: 'Skills', icon: 'book', mount: skillsPane, fills: true },
      { id: 'transcription', label: 'Transcription', icon: 'waveform', mount: transcriptionPane },
      { id: 'storage', label: 'Storage', icon: 'drive', mount: storagePane },
    ],
  },
  help: {
    title: 'Help',
    headerStyle: 'light',
    tabs: [
      { id: 'shortcuts', label: 'Shortcuts', icon: 'keyboard', mount: shortcutsPane },
      { id: 'mcp', label: 'MCP', icon: 'network', mount: mcpPane },
    ],
  },
  onboarding: { title: 'Set Up Videro', tabs: [] },
};

const windowSpec = WINDOWS[kind] ?? WINDOWS.settings;
let current = null;
let cleanup = null;

function renderSidebar() {
  $('sidebar').replaceChildren(...windowSpec.tabs.map((tab) => {
    const rowButton = el('button', 'sidebar-row');
    rowButton.classList.toggle('selected', tab === current);
    rowButton.append(icon(tab.icon), el('span', '', tab.label));
    rowButton.onclick = () => show(tab.id);
    return rowButton;
  }));
}

function $(id) {
  return document.getElementById(id);
}

async function show(id) {
  const tab = windowSpec.tabs.find((t) => t.id === id) ?? windowSpec.tabs[0];
  if (tab === current) return;
  cleanup?.();
  cleanup = null;
  current = tab;
  renderSidebar();
  $('detailTitle').textContent = tab.label;
  $('detailSummary').hidden = !tab.summary;
  $('detailSummary').textContent = tab.summary ?? '';
  document.body.classList.toggle('fills', !!tab.fills);
  const body = $('detailBody');
  body.replaceChildren();
  $('detailScroll').scrollTop = 0;
  cleanup = (await tab.mount(body)) ?? null;
  renderOnboardingFooter();
}

function renderOnboardingFooter() {
  if (kind !== 'onboarding') return;
  const index = windowSpec.tabs.indexOf(current);
  $('onboardingFooter').hidden = false;
  $('onboardingBack').hidden = index === 0;
  $('onboardingNext').textContent = index === windowSpec.tabs.length - 1 ? 'Done' : 'Continue';
}

function closeWindow() {
  window.__TAURI__.window.getCurrentWindow().close();
}

$('onboardingLater').onclick = closeWindow;
$('onboardingBack').onclick = () => show(windowSpec.tabs[windowSpec.tabs.indexOf(current) - 1].id);
$('onboardingNext').onclick = () => {
  const next = windowSpec.tabs[windowSpec.tabs.indexOf(current) + 1];
  next ? show(next.id) : closeWindow();
};

document.title = windowSpec.title;
document.body.dataset.window = kind;
document.body.classList.toggle('light-header', windowSpec.headerStyle === 'light');
window.__TAURI__.webviewWindow.getCurrentWebviewWindow().listen('show-tab', ({ payload }) => show(payload));

await Preferences.ready;
if (kind === 'onboarding') {
  windowSpec.tabs = onboardingSteps(Preferences.catalog());
  // Closing setup in any way counts as done, as on the Mac.
  Preferences.set(Preferences.catalog().onboardingCompletedKey, true);
}
show(initialTab);
