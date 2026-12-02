// Agent settings, as the Mac's AgentPane: subscription sign-ins with Connect, API keys in the system's credential
// store, and the MCP server. `mountAgentSettings` draws them into any container, such as a Settings window's tab.

const CONNECT_COPY = {
  claudeCode: {
    connect: 'Connect Claude subscription',
    installing: 'Installing Claude Code…',
    installFailed: 'Couldn’t install Claude Code. Install it yourself, then connect again.',
    get: 'Get Claude Code',
    getURL: 'https://claude.com/claude-code',
    sheetTitle: 'Connect Your Claude Subscription',
    sheetDetail: 'These models run through Claude Code on your Claude subscription, with no API key. Connecting installs Claude Code if needed and signs in through your browser.',
    rowTitle: 'Claude Subscription',
    ready: 'Connected. Pick a Claude Code model in the chat to use your subscription, with no API key.',
    missing: 'Chat on your Claude subscription, with no API key. Connecting installs Claude Code if needed and signs in through your browser.',
  },
  codex: {
    connect: 'Connect ChatGPT subscription',
    installing: 'Installing Codex…',
    installFailed: 'Codex isn’t installed. Install Codex, then connect again.',
    get: 'Get Codex',
    getURL: 'https://chatgpt.com/codex',
    sheetTitle: 'Connect Your ChatGPT Subscription',
    sheetDetail: 'These models run through Codex on your ChatGPT subscription, with no API key. Connecting signs in through your browser.',
    rowTitle: 'ChatGPT Subscription',
    ready: 'Connected. Pick a Codex model in the chat to use your ChatGPT subscription, with no API key.',
    missing: 'Chat on your ChatGPT subscription, with no API key. Connecting signs in to Codex through your browser.',
  },
};

const API_KEY_COPY = {
  anthropic: { title: 'Anthropic API Key', getKey: 'Get Anthropic API key', placeholder: 'sk-ant-…', consoleURL: 'https://console.anthropic.com/settings/keys' },
  openAI: { title: 'OpenAI API Key', getKey: 'Get OpenAI API key', placeholder: 'sk-…', consoleURL: 'https://platform.openai.com/api-keys' },
};

// Runs in the editor window and in the Settings window, so it reads the agent setup itself.
const agentSetup = { status: null, failure: null };
const agentInvoke = window.__TAURI__.core.invoke;

/// Reads the subscriptions, keys and MCP state, redraws the settings, and tells every window it changed.
async function refreshAgentSetup() {
  try {
    agentSetup.status = await agentInvoke('agent_status');
    agentSetup.failure = null;
  } catch (error) {
    agentSetup.failure = `Couldn’t read the agent setup: ${error.message ?? error}`;
  }
  renderAgentSettings();
}

/// After a key or sign-in changes, the agent panel in the editor window refreshes its model list.
function announceAgentSetupChange() {
  window.__TAURI__.event.emit('agent-setup-changed');
}

function openAgentLink(url) {
  agentInvoke('agent_open_link', { url }).catch((error) => {
    agentSetup.failure = String(error);
    renderAgentSettings();
  });
}

// MARK: Subscription connector, shared by the panel, the settings and the connect sheet

/// The one Connect in progress: its provider and step, and the last failure to show.
const connector = { provider: null, step: null, failure: null };
const connectListeners = new Set();

function onSubscriptionConnectChange(listener) {
  connectListeners.add(listener);
}

function notifyConnectChange() {
  for (const listener of connectListeners) listener();
}

window.__TAURI__.event.listen('agent-connect', ({ payload }) => {
  if (payload.provider !== connector.provider) return;
  connector.step = payload.state;
  notifyConnectChange();
});

/// Installs the provider's tool if needed and signs in through the browser; runs `onConnected` once signed in.
async function connectSubscription(provider, onConnected) {
  if (connector.provider) return;
  Object.assign(connector, { provider, step: null, failure: null });
  notifyConnectChange();
  let failure = null, connected = false;
  try {
    connected = await agentInvoke('agent_connect', { provider });
    if (!connected) failure = 'signIn';
  } catch (error) {
    const text = String(error);
    if (text.startsWith('install_failed')) failure = 'install';
    else if (text !== 'cancelled') failure = 'signIn';
  }
  Object.assign(connector, { provider: null, step: null, failure: failure && { provider, kind: failure } });
  await refreshAgentSetup();
  announceAgentSetupChange();
  if (connected) onConnected?.();
  notifyConnectChange();
}

function subscriptionConnectHTML(provider, variant) {
  const copy = CONNECT_COPY[provider];
  const step = connector.provider === provider ? connector.step : null;
  const control = step
    ? `<div class="connect-progress"><span class="agent-tool-spinner"></span>
        <span>${step === 'installing' ? copy.installing : 'Finish signing in in your browser.'}</span>
        <button class="capsule" data-connect-cancel>Cancel</button></div>`
    : `<button class="capsule large ${variant}" data-connect="${provider}"${connector.provider ? ' disabled' : ''}>${iconSVG('link', 12)}${copy.connect}</button>`;
  const failure = connector.failure?.provider !== provider ? ''
    : connector.failure.kind === 'install'
      ? `<span class="connect-failure">${copy.installFailed}</span><button class="capsule" data-link="${copy.getURL}">${copy.get}</button>`
      : '<span class="connect-failure">Sign-in didn’t finish. Try again.</span>';
  return `<div class="subscription-connect">${control}${failure}</div>`;
}

// MARK: Connect sheet, for a subscription model picked before it is signed in

let connectSheetDone = null;

function openSubscriptionConnectSheet(provider, onConnected) {
  const copy = CONNECT_COPY[provider];
  $('subscriptionConnectTitle').textContent = copy.sheetTitle;
  $('subscriptionConnectDetail').textContent = copy.sheetDetail;
  $('subscriptionConnectSheet').dataset.provider = provider;
  connectSheetDone = onConnected;
  renderConnectSheet();
  $('subscriptionConnectSheet').hidden = false;
}

function closeConnectSheet() {
  if (connector.provider) agentInvoke('agent_connect_cancel');
  connectSheetDone = null;
  $('subscriptionConnectSheet').hidden = true;
}

function renderConnectSheet() {
  const sheet = $('subscriptionConnectSheet');
  if (sheet.hidden && !connectSheetDone) return;
  $('subscriptionConnectBody').innerHTML = subscriptionConnectHTML(sheet.dataset.provider, 'prominent');
}

$('subscriptionConnectNotNow').onclick = closeConnectSheet;
$('subscriptionConnectSheet').addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Escape') closeConnectSheet();
});
$('subscriptionConnectBody').onclick = (e) => {
  const button = e.target.closest('button');
  if (!button) return;
  if (button.dataset.connect) {
    connectSubscription(button.dataset.connect, () => {
      const done = connectSheetDone;
      closeConnectSheet();
      done?.();
    });
  } else if (button.dataset.connectCancel !== undefined) {
    agentInvoke('agent_connect_cancel');
  } else if (button.dataset.link) {
    openAgentLink(button.dataset.link);
  }
};
onSubscriptionConnectChange(renderConnectSheet);

// MARK: Settings

/// Mounted settings views, each keeping its own unsaved key drafts.
const agentSettingsViews = new Set();

function maskedKey(hint) {
  return hint ? '•'.repeat(36) + hint : '•'.repeat(32);
}

function apiKeyRowHTML(provider, view) {
  const copy = API_KEY_COPY[provider];
  const hint = agentSetup.status?.apiKeys?.[provider];
  const hasKey = typeof hint === 'string';
  const draft = view.drafts[provider].trim();
  const trailing = view.saving.has(provider) ? '<span class="agent-tool-spinner"></span>'
    : draft ? `<button class="capsule large prominent" data-save="${provider}">Save</button>`
    : hasKey ? `<button class="capsule large" data-remove="${provider}" title="Remove API key">${iconSVG('trash', 12)}</button>`
    : '';
  const failure = view.failures[provider] ? `<span class="settings-failure">${escapeHTML(view.failures[provider])}</span>` : '';
  return `<div class="settings-row">
    <div class="settings-row-header"><span class="settings-row-title">${copy.title}</span>
      <button class="settings-link" data-link="${copy.consoleURL}">${copy.getKey} ↗</button></div>
    <div class="api-key-line">
      <input type="password" class="api-key-field" data-key-input="${provider}" spellcheck="false" autocomplete="off"
        placeholder="${hasKey ? maskedKey(hint) : copy.placeholder}"${view.saving.has(provider) ? ' disabled' : ''}>
      ${trailing}
    </div>
    ${failure}
  </div>`;
}

function subscriptionRowHTML(provider) {
  const copy = CONNECT_COPY[provider];
  const connected = Boolean(agentSetup.status?.signedIn?.[provider]);
  return `<div class="settings-row">
    <span class="settings-row-title">${copy.rowTitle}</span>
    <div class="settings-status"><i class="status-dot${connected ? ' on' : ''}"></i><span>${connected ? copy.ready : copy.missing}</span></div>
    ${connected ? '' : subscriptionConnectHTML(provider, '')}
  </div>`;
}

function renderAgentSettingsView(view) {
  const focused = view.container.querySelector('.api-key-field:focus')?.dataset.keyInput;
  const mcp = agentSetup.status?.mcp;
  view.container.innerHTML = `${agentSetup.failure ? `<div class="settings-failure">${escapeHTML(agentSetup.failure)}</div>` : ''}<div class="settings-section">
      <div class="settings-section-title">AI Chat</div>
      ${subscriptionRowHTML('claudeCode')}
      ${subscriptionRowHTML('codex')}
      <span class="settings-note">Or use your own API key for AI chat. Stored in Windows Credential Manager.</span>
      ${apiKeyRowHTML('anthropic', view)}
      ${apiKeyRowHTML('openAI', view)}
    </div>
    <div class="settings-section">
      <div class="settings-section-title">Integrations</div>
      <div class="settings-row">
        <span class="settings-row-title">MCP Server</span>
        <span class="settings-note">Lets external clients like Cursor, Claude Desktop, Claude Code, and Codex edit your timeline.</span>
        <div class="settings-status"><i class="status-dot${mcp?.listening ? ' on' : ''}"></i>
          ${mcp?.listening ? `<span>Running on <code>127.0.0.1:${mcp.port}</code></span>` : '<span>Stopped</span>'}</div>
      </div>
    </div>`;
  for (const input of view.container.querySelectorAll('.api-key-field')) input.value = view.drafts[input.dataset.keyInput];
  if (focused) view.container.querySelector(`[data-key-input="${focused}"]`)?.focus();
}

function renderAgentSettings() {
  for (const view of agentSettingsViews) renderAgentSettingsView(view);
}

async function storeAPIKey(view, provider, key) {
  view.saving.add(provider);
  view.failures[provider] = null;
  renderAgentSettingsView(view);
  try {
    await agentInvoke('agent_set_api_key', { provider, key });
    view.drafts[provider] = '';
  } catch (error) {
    view.failures[provider] = String(error).replace(/^keystore_unavailable: /, 'Couldn’t reach the credential store: ');
  }
  view.saving.delete(provider);
  await refreshAgentSetup();
  announceAgentSetupChange();
}

/// Draws the agent settings into `container` and keeps them current; returns a function that unmounts them.
function mountAgentSettings(container) {
  const view = { container, drafts: { anthropic: '', openAI: '' }, saving: new Set(), failures: {} };
  agentSettingsViews.add(view);
  container.addEventListener('input', (e) => {
    const provider = e.target.dataset?.keyInput;
    if (!provider) return;
    const had = Boolean(view.drafts[provider].trim());
    view.drafts[provider] = e.target.value;
    if (had !== Boolean(e.target.value.trim())) renderAgentSettingsView(view);
  });
  container.addEventListener('keydown', (e) => {
    const provider = e.target.dataset?.keyInput;
    if (provider && e.key === 'Enter' && view.drafts[provider].trim()) storeAPIKey(view, provider, view.drafts[provider].trim());
  });
  container.addEventListener('click', (e) => {
    const button = e.target.closest('button');
    if (!button) return;
    if (button.dataset.save) storeAPIKey(view, button.dataset.save, view.drafts[button.dataset.save].trim());
    else if (button.dataset.remove) storeAPIKey(view, button.dataset.remove, null);
    else if (button.dataset.link) openAgentLink(button.dataset.link);
    else if (button.dataset.connect) connectSubscription(button.dataset.connect);
    else if (button.dataset.connectCancel !== undefined) agentInvoke('agent_connect_cancel');
  });
  const render = () => renderAgentSettingsView(view);
  connectListeners.add(render);
  render();
  refreshAgentSetup();
  return () => {
    agentSettingsViews.delete(view);
    connectListeners.delete(render);
    container.innerHTML = '';
  };
}

// MARK: Fallback sheet, until a Settings window hosts the agent settings

let unmountSheetSettings = null;

function openAgentSettingsSheet() {
  if (unmountSheetSettings) return;
  $('agentSettingsSheet').hidden = false;
  unmountSheetSettings = mountAgentSettings($('agentSettingsBody'));
}

function closeAgentSettingsSheet() {
  unmountSheetSettings?.();
  unmountSheetSettings = null;
  $('agentSettingsSheet').hidden = true;
}

$('agentSettingsDone').onclick = closeAgentSettingsSheet;
$('agentSettingsSheet').addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Escape') closeAgentSettingsSheet();
});
$('agentSettingsSheet').addEventListener('mousedown', (e) => {
  if (e.target === $('agentSettingsSheet')) closeAgentSettingsSheet();
});
