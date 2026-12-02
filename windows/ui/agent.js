// Agent panel, as the Mac's AgentPanelView: chat tabs, history, model and effort pickers, and turns through
// Claude Code, Codex or an API key. Messages are the Mac's AgentMessage JSON, saved in the project.
const { listen } = window.__TAURI__.event;

const EFFORT_LABELS = { none: 'None', minimal: 'Minimal', low: 'Low', medium: 'Medium', high: 'High', xhigh: 'X High', max: 'Max' };
// The subscription models the Mac's panel offers when one is signed in, and its default with nothing set up.
const SUBSCRIPTION_MODELS = { claudeCode: 'claude-code-sonnet', codex: 'codex-gpt-6.2-sol' };
const DEFAULT_MODEL = 'gpt-5.6-terra';
const MODEL_KEY = 'agentModel';
const AGENT_PANEL_KEY = 'agentPanelOpen';

const PROVIDER_COPY = {
  anthropic: {
    byokHelp: 'Streaming through your Anthropic API key (BYOK)',
    unavailable: 'Add an Anthropic API key in Settings to use this model.',
    settingsTitle: 'Add your Anthropic key',
  },
  openAI: {
    byokHelp: 'Streaming through your OpenAI API key (BYOK)',
    unavailable: 'Add an OpenAI API key in Settings to use this model.',
    settingsTitle: 'Add your OpenAI key',
  },
  claudeCode: {
    unavailable: 'Connect your Claude subscription to use this model.',
    settingsTitle: 'Use an API key instead',
    signedOut: 'Claude Code isn’t signed in. Connect your Claude subscription in Settings, then try again.',
  },
  codex: {
    unavailable: 'Connect your ChatGPT subscription to use this model.',
    settingsTitle: 'Use an API key instead',
    signedOut: 'Codex isn’t signed in. Connect your ChatGPT subscription in Settings, then try again.',
  },
};

const STARTER_PROMPTS = [
  { icon: 'scissors', title: 'Keep the best takes', prompt: 'Tighten this edit. Keep the strongest takes, cut filler words and long silences, and leave a clean continuous cut.' },
  { icon: 'filmStack', title: 'Sync my multicam', prompt: 'Set up my multicam. Group the matching camera angles with their audio, verify sync, and leave it ready to switch.' },
  { icon: 'speaker', title: 'Cut to the beat', prompt: 'Assemble my clips to the beat of a song. Detect the beats and cut or place clips so the edit hits the rhythm.' },
  { icon: 'bubble', title: 'Add captions', prompt: 'Add captions to this timeline. Transcribe the dialogue, phrase it for readability, and place text clips locked to the speech.' },
  { icon: 'viewfinder', title: 'Make vertical shorts', prompt: 'Find the strongest moments in this video and turn each into a short-form vertical clip. Create multiple 9:16 timelines, reframe for vertical, and keep every clip tight and self-contained.' },
];

const agent = {
  catalog: [],
  status: null,
  model: null,
  /// Open chat tabs: `{id, messages}`; a saved chat's title comes from the project's chat list.
  tabs: [],
  currentId: null,
  chats: [],
  /// The running turn: its tab, the in-flight assistant message, and whether Stop was asked for.
  turn: null,
  error: null,
  mentions: [],
  open: new Set(),
  view: '',
  get busy() { return Boolean(this.turn); },
};

function newChatId() {
  return crypto.randomUUID().toUpperCase();
}

function currentTab() {
  return agent.tabs.find((t) => t.id === agent.currentId);
}

function modelInfo(id = agent.model) {
  return agent.catalog.find((m) => m.id === id);
}

// MARK: Routing, as the Mac's AgentRouting

function isSignedIn(provider) {
  return Boolean(agent.status?.signedIn?.[provider]);
}

function hasAPIKey(provider) {
  return typeof agent.status?.apiKeys?.[provider] === 'string';
}

function canRoute(model) {
  if (!model) return false;
  if (model.provider === 'claudeCode' || model.provider === 'codex') return isSignedIn(model.provider);
  return hasAPIKey(model.provider);
}

function canStream() {
  return canRoute(modelInfo());
}

/// Models the user can chat with now, plus the Claude Code models, which connect when picked; everything when nothing is set up.
function availableModels() {
  const connected = agent.catalog.filter(canRoute);
  if (!connected.length) return agent.catalog;
  return agent.catalog.filter((m) => canRoute(m) || m.provider === 'claudeCode');
}

function effortFor(model) {
  const saved = localStorage.getItem(`agentReasoning.effort.${model.id}`);
  if (model.efforts.includes(saved)) return saved;
  return model.efforts.includes('medium') ? 'medium' : model.efforts[0];
}

function selectModel(id) {
  agent.model = id;
  localStorage.setItem(MODEL_KEY, id);
  if (canStream()) {
    if (agent.error?.unavailable) agent.error = null;
  } else {
    agent.error = unavailableError();
  }
  renderAgentFooter();
  renderAgent();
}

function unavailableError() {
  return { message: PROVIDER_COPY[modelInfo().provider].unavailable, unavailable: true };
}

async function refreshAgentStatus() {
  try {
    if (!agent.catalog.length) agent.catalog = (await engine({ command: 'agentModels' })).agentModels;
    agent.status = await invoke('agent_status');
  } catch (error) {
    toast(`Couldn’t read the agent setup: ${error.message ?? error}`, true);
    return;
  }
  if (!modelInfo()) {
    const saved = localStorage.getItem(MODEL_KEY);
    const installed = agent.status.installed;
    agent.model = modelInfo(saved) ? saved
      : installed.claudeCode ? SUBSCRIPTION_MODELS.claudeCode
      : installed.codex ? SUBSCRIPTION_MODELS.codex
      : DEFAULT_MODEL;
    // A saved model with no key can't chat; a signed-in subscription can.
    if (!canStream()) {
      if (isSignedIn('claudeCode')) agent.model = SUBSCRIPTION_MODELS.claudeCode;
      else if (isSignedIn('codex')) agent.model = SUBSCRIPTION_MODELS.codex;
    }
  }
  if (agent.error?.unavailable && canStream()) agent.error = null;
  renderAgentFooter();
  renderAgent();
  renderAgentSettings();
}

// MARK: Chats

async function loadAgentChats() {
  try {
    agent.chats = (await engine({ command: 'listChats' })).chats;
  } catch (error) {
    toast(`Couldn’t read this project’s chats: ${error.message}`, true);
  }
  renderAgentTabs();
}

async function saveAgentChat(tab) {
  const messages = tab.messages.filter((m) => m.blocks.length);
  if (!messages.some((m) => m.role === 'user')) return;
  try {
    await engine({ command: 'appendChat', chatId: tab.id, messages });
  } catch (error) {
    toast(`Couldn’t save the chat: ${error.message}`, true);
    return;
  }
  await loadAgentChats();
}

function chatTitle(id) {
  return agent.chats.find((c) => c.id === id)?.title ?? 'New chat';
}

function cancelAgentTurn() {
  if (agent.turn && !agent.turn.stopping) {
    agent.turn.stopping = true;
    invoke('agent_cancel');
    renderAgentSend();
  }
}

function newAgentChat() {
  cancelAgentTurn();
  const current = currentTab();
  if (current && !current.messages.length) agent.tabs.splice(agent.tabs.indexOf(current), 1);
  const tab = { id: newChatId(), messages: [] };
  agent.tabs.unshift(tab);
  agent.currentId = tab.id;
  agent.error = null;
  $('agentHistory').hidden = true;
  renderAgentTabs();
  renderAgent(true);
}

function selectAgentChat(id) {
  if (id === agent.currentId) return;
  cancelAgentTurn();
  if (!agent.tabs.some((t) => t.id === id)) {
    const chat = agent.chats.find((c) => c.id === id);
    if (!chat) return;
    agent.tabs.push({ id, messages: chat.messages });
  }
  agent.currentId = id;
  agent.error = null;
  renderAgentTabs();
  renderAgent(true);
}

function closeAgentTab(id) {
  const index = agent.tabs.findIndex((t) => t.id === id);
  if (index < 0) return;
  if (agent.turn?.tab.id === id) cancelAgentTurn();
  agent.tabs.splice(index, 1);
  if (agent.currentId !== id) { renderAgentTabs(); return; }
  if (!agent.tabs.length) { newAgentChat(); return; }
  agent.currentId = agent.tabs[0].id;
  agent.error = null;
  renderAgentTabs();
  renderAgent(true);
}

async function deleteAgentChat(id) {
  try {
    await engine({ command: 'deleteChat', chatId: id });
  } catch (error) {
    toast(`Couldn’t delete the chat: ${error.message}`, true);
    return;
  }
  agent.tabs = agent.tabs.filter((t) => t.id !== id);
  await loadAgentChats();
  renderAgentHistory();
}

// MARK: Rendering

function renderAgentTabs() {
  $('agentTabs').innerHTML = agent.tabs.map((tab) => `<div class="agent-tab${tab.id === agent.currentId ? ' active' : ''}" data-tab="${tab.id}">
      <span class="agent-tab-title">${escapeHTML(chatTitle(tab.id))}</span>
      <button class="agent-tab-close" data-close="${tab.id}" title="Close chat">${iconSVG('xmark', 8)}</button>
    </div>`).join('');
  $('agentTabs').querySelector('.agent-tab.active')?.scrollIntoView({ inline: 'nearest', block: 'nearest' });
}

function renderAgentHistory() {
  $('agentHistory').innerHTML = agent.chats.length
    ? agent.chats.map((chat) => {
      const current = chat.id === agent.currentId;
      return `<div class="history-row${current ? ' current' : ''}" data-chat="${chat.id}">
        <div class="history-text"><span class="history-title">${escapeHTML(chat.title)}</span>
          <span class="history-date">${relativeDate(chat.updatedAt)}</span></div>
        ${current ? '' : `<button class="history-delete" data-delete="${chat.id}" title="Delete from history">${iconSVG('trash', 10)}</button>`}
      </div>`;
    }).join('')
    : '<div class="history-empty">No conversations yet</div>';
}

function renderAgentFooter() {
  const model = modelInfo();
  const picker = $('agentModel');
  picker.innerHTML = availableModels().map((m) => `<option value="${m.id}">${escapeHTML(m.name)}</option>`).join('');
  if (model && !availableModels().includes(model)) picker.insertAdjacentHTML('afterbegin', `<option value="${model.id}">${escapeHTML(model.name)}</option>`);
  picker.value = agent.model ?? '';
  picker.title = model ? `Model: ${model.name}` : 'Model';
  const efforts = $('agentEffort');
  efforts.innerHTML = (model?.efforts ?? []).map((e) => `<option value="${e}">${EFFORT_LABELS[e] ?? e}</option>`).join('');
  if (model) efforts.value = effortFor(model);
  const byok = model && canRoute(model) && (model.provider === 'anthropic' || model.provider === 'openAI');
  $('agentKeyIndicator').hidden = !byok;
  if (byok) $('agentKeyIndicator').title = PROVIDER_COPY[model.provider].byokHelp;
  renderAgentSend();
}

function renderAgentSend() {
  const button = $('agentSend');
  const running = agent.turn?.tab.id === agent.currentId;
  button.classList.toggle('stop', running);
  button.innerHTML = iconSVG(running ? 'stop' : 'arrowUp', running ? 10 : 12);
  button.title = running ? 'Stop' : 'Send';
  button.disabled = running ? agent.turn.stopping : (agent.busy || !canStream() || !$('agentDraft').value.trim());
}

function errorHTML() {
  if (!agent.error) return '';
  const settings = agent.error.unavailable ? '<button class="capsule small" data-action="settings">Open Settings</button>' : '';
  return `<div class="agent-error"><span>${escapeHTML(agent.error.message)}</span>${settings}</div>`;
}

/// What the Mac shows when the chosen model can't run: connect a subscription, switch to one, or add a key.
function missingKeyHTML() {
  const model = modelInfo();
  if (!model) return '';
  const subscriptions = [
    isSignedIn('claudeCode') && { title: 'Use my Claude subscription', model: SUBSCRIPTION_MODELS.claudeCode, provider: 'claudeCode' },
    isSignedIn('codex') && { title: 'Use my ChatGPT subscription', model: SUBSCRIPTION_MODELS.codex, provider: 'codex' },
  ].filter((s) => s && s.provider !== model.provider);
  const connectable = ['claudeCode', 'codex'].filter((p) => !isSignedIn(p) && (p === 'claudeCode' || model.provider === 'codex'));
  const prominent = !subscriptions.length && !connectable.length;
  return `<div class="agent-connect-actions">
    ${connectable.map((p) => subscriptionConnectHTML(p, 'prominent')).join('')}
    ${subscriptions.map((s) => `<button class="capsule large prominent" data-use-model="${s.model}">${iconSVG('sparkles', 12)}${s.title}</button>`).join('')}
    ${subscriptions.length ? '<span class="agent-connect-note">Runs through the app already signed in on this computer. No API key needed.</span>' : ''}
    <button class="capsule large${prominent ? ' prominent' : ''}" data-action="settings">${iconSVG('gear', 12)}${PROVIDER_COPY[model.provider].settingsTitle}</button>
  </div>`;
}

function emptyStateHTML() {
  if (!agent.status) return '';
  if (!canStream()) return `<div class="agent-empty">${missingKeyHTML()}${errorHTML()}</div>`;
  return `<div class="agent-empty">
    <span class="agent-empty-title">Ask anything, or start with:</span>
    <div class="agent-starters">${STARTER_PROMPTS.map((s, i) => `<button class="agent-starter" data-starter="${i}" title="Fill prompt">
      <span>${iconSVG(s.icon, 12)}</span>${s.title}</button>`).join('')}</div>
    ${errorHTML()}
  </div>`;
}

function liveHTML(tab) {
  const turn = agent.turn?.tab === tab ? agent.turn : null;
  const streaming = turn?.streaming;
  const live = streaming ? messageHTML(streaming, toolResults(tab.messages), agent.open) : '';
  const dots = turn ? '<div class="agent-dots"><span></span><span></span><span></span></div>' : '';
  return live + dots + errorHTML();
}

function isAwayFromBottom(list) {
  return list.scrollHeight - list.scrollTop - list.clientHeight > parseFloat(css('--agent-follow-latest-distance') || '40');
}

/// Redraws the conversation; `toBottom` scrolls to the latest message, otherwise it follows only a reader already there.
function renderAgent(toBottom = false) {
  const list = $('agentMessages');
  const tab = currentTab();
  if (!tab) { list.innerHTML = ''; return; }
  const follow = toBottom || !isAwayFromBottom(list);
  if (!tab.messages.length && agent.turn?.tab !== tab) {
    list.innerHTML = emptyStateHTML();
  } else {
    const results = toolResults(tab.messages);
    list.innerHTML = `${tab.messages.map((m) => messageHTML(m, results, agent.open)).join('')}
      <div id="agentLive">${liveHTML(tab)}</div>`;
  }
  $('agentConnect').hidden = canStream() || !tab.messages.length || !agent.status;
  $('agentConnect').innerHTML = $('agentConnect').hidden ? '' : missingKeyHTML();
  if (follow) list.scrollTop = list.scrollHeight;
  updateScrollLatest();
  renderAgentSend();
}

/// Streaming redraws touch only the in-flight message, so earlier messages and their images stay put.
function renderAgentLive() {
  const live = $('agentLive');
  const tab = currentTab();
  if (!live || agent.turn?.tab !== tab) { renderAgent(); return; }
  const list = $('agentMessages');
  const follow = !isAwayFromBottom(list);
  live.innerHTML = liveHTML(tab);
  if (follow) list.scrollTop = list.scrollHeight;
  updateScrollLatest();
}

function updateScrollLatest() {
  const list = $('agentMessages');
  $('agentScrollLatest').hidden = !list.querySelector('.agent-message') || !isAwayFromBottom(list);
}

// MARK: Turns

function failureMessage(error) {
  const text = String(error);
  if (/^(missing_api_key|claude_not_installed|codex_not_installed)/.test(text)) return unavailableError();
  if (text.startsWith('mcp_unavailable')) {
    return { message: `Videro’s MCP server isn’t running: port ${agent.status?.mcp?.port ?? ''} is in use by another app. Quit it, then reopen Videro.` };
  }
  return { message: text };
}

async function sendAgent() {
  if (agent.turn) {
    if (agent.turn.tab.id === agent.currentId) cancelAgentTurn();
    return;
  }
  const text = $('agentDraft').value.trim();
  const model = modelInfo();
  const tab = currentTab();
  if (!text || !timeline || !model || !tab) return;
  if (!canRoute(model)) {
    agent.error = unavailableError();
    renderAgent();
    return;
  }
  const effort = effortFor(model);
  let referenced = [], hint = null;
  if (agent.mentions.length) {
    try {
      const response = await engine({ command: 'mentionHint', mentions: agent.mentions, texts: [text], timelineId: timeline.id });
      referenced = response.mentions ?? [];
      hint = response.hint ?? null;
    } catch (error) {
      agent.error = { message: error.message };
      renderAgent();
      return;
    }
  }
  const history = tab.messages
    .map((m) => ({ role: m.role, text: messageText(m) }))
    .filter((m) => m.role !== 'system' && m.text.trim());
  const user = { id: newChatId(), role: 'user', blocks: [{ kind: 'text', text }], mentions: referenced };
  if (hint) user.contextHint = hint;
  stop();
  syncAgentView(true);
  $('agentDraft').value = '';
  agent.mentions = [];
  agent.error = null;
  tab.messages.push(user);
  const cli = model.provider === 'claudeCode' || model.provider === 'codex';
  agent.turn = { tab, cli, provider: model.provider, projectPath: project.path, streaming: null, stopping: false };
  renderAgent(true);
  renderMarkerRequestButton();
  try {
    await invoke('agent_send', {
      conversationId: tab.id, model: model.id, effort,
      text: cli ? text : '', contextHint: cli ? hint : null, history: cli ? history : [],
      messages: cli ? [] : tab.messages, profileInstructions: null,
    });
  } catch (error) {
    finishAgentTurn(failureMessage(error));
  }
}

/// Ends the turn: keeps what streamed, shows any error, and saves the chat in the project.
function finishAgentTurn(error) {
  const turn = agent.turn;
  if (!turn) return;
  const streaming = turn.streaming;
  if (streaming) {
    // A CLI reply is only text; an interrupted API reply keeps its text, since unsigned reasoning can't be sent back.
    const blocks = turn.cli ? streaming.blocks : streaming.blocks.filter((b) => b.kind === 'text');
    if (blocks.some((b) => b.kind !== 'text' || b.text.trim())) turn.tab.messages.push({ ...streaming, blocks });
  }
  agent.turn = null;
  if (error && turn.tab.id === agent.currentId) agent.error = error;
  // A turn stopped by opening another project can't be saved: the engine now holds the other project.
  if (project?.path === turn.projectPath) saveAgentChat(turn.tab);
  renderAgent();
  renderMarkerRequestButton();
}

listen('agent-chat', ({ payload }) => {
  const turn = agent.turn;
  if (!turn || payload.conversationId !== turn.tab.id) return;
  const event = payload.event;
  switch (event.type) {
    case 'text':
      turn.streaming ??= { id: newChatId(), role: 'assistant', blocks: [{ kind: 'text', text: '' }], mentions: [] };
      turn.streaming.blocks[0].text += event.text;
      if (turn.tab.id === agent.currentId) renderAgentLive();
      break;
    case 'blocks':
      turn.streaming = { id: String(event.messageId).toUpperCase(), role: 'assistant', blocks: event.blocks, mentions: [] };
      if (turn.tab.id === agent.currentId) renderAgentLive();
      break;
    case 'message':
      turn.tab.messages.push(event.message);
      if (turn.streaming?.id === String(event.message.id).toUpperCase()) turn.streaming = null;
      if (turn.tab.id === agent.currentId) renderAgent();
      break;
    case 'done':
      finishAgentTurn();
      break;
    case 'failed':
      finishAgentTurn({ message: event.signedOut ? PROVIDER_COPY[turn.provider].signedOut : event.message });
      break;
    case 'stopped':
      finishAgentTurn();
      break;
  }
});

listen('agent-edit', ({ payload }) => applyEdit(payload));

// A key or sign-in changed in the Settings window or the agent sheet.
listen('agent-setup-changed', () => refreshAgentStatus());

listen('agent-transcribing', ({ payload }) => {
  $('agentStatus').hidden = !payload;
  $('agentStatus').textContent = payload ? `Transcribing ${payload}…` : '';
});

listen('agent-needs-speech-model', () => { $('agentSpeechModel').hidden = false; });

listen('transcription-model-progress', ({ payload }) => showSpeechModelStatus(payload));

function showSpeechModelStatus(status) {
  const button = $('agentSpeechModelDownload');
  if (status.state === 'downloading') {
    $('agentSpeechModelText').textContent = `Downloading the speech model… ${Math.round(status.fraction * 100)}%`;
    button.textContent = 'Cancel';
  } else if (status.state === 'installed') {
    $('agentSpeechModel').hidden = true;
  } else {
    $('agentSpeechModelText').textContent = status.state === 'failed'
      ? `The speech model didn’t download: ${status.message}`
      : 'Transcripts need the on-device speech model (490 MB).';
    button.textContent = 'Download';
  }
}

$('agentSpeechModelDownload').onclick = async () => {
  if ($('agentSpeechModelDownload').textContent === 'Cancel') { invoke('transcription_model_cancel'); return; }
  try {
    showSpeechModelStatus(await invoke('transcription_model_install'));
  } catch (error) {
    if (!String(error).startsWith('cancelled')) toast(String(error), true);
  }
};

// MARK: Mentions and view

/// Puts a template's @token in the draft, as "Add to chat" does on the Mac; its context goes with the message.
async function attachTemplateMention(template) {
  if ($('agentPanel').hidden) await $('toggleAgent').onclick();
  const draft = $('agentDraft');
  agent.mentions = agent.mentions.filter((m) => draft.value.includes(`@${m.displayName}`));
  if (!agent.mentions.some((m) => m.motionTemplate?.id === template.id)) {
    const needsSpace = draft.value && !/[ \n]$/.test(draft.value);
    draft.value += `${needsSpace ? ' ' : ''}@${template.id} `;
    agent.mentions.push({
      id: newChatId(), displayName: template.id,
      motionTemplate: { id: template.id, name: template.name, htmlPath: template.htmlPath },
    });
  }
  renderAgentSend();
  draft.focus();
}

function syncAgentView(force = false) {
  if (!timeline || (playing && !force)) return;
  const key = `${timeline.id}:${frame}`;
  if (key === agent.view && !force) return;
  agent.view = key;
  invoke('agent_view', { timelineId: timeline.id, frame });
}

// MARK: Controls

$('agentSend').onclick = sendAgent;
$('agentDraft').addEventListener('input', renderAgentSend);
$('agentDraft').addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Enter' && !e.shiftKey) {
    e.preventDefault();
    if (!agent.turn) sendAgent();
  } else if (e.key === 'Escape' && agent.turn?.tab.id === agent.currentId) {
    cancelAgentTurn();
  }
});

$('agentModel').onchange = (e) => {
  const picked = modelInfo(e.target.value);
  e.target.value = agent.model;
  if (!picked) return;
  if ((picked.provider === 'claudeCode' || picked.provider === 'codex') && !isSignedIn(picked.provider)) {
    openSubscriptionConnectSheet(picked.provider, async () => { await refreshAgentStatus(); selectModel(picked.id); });
  } else {
    selectModel(picked.id);
  }
};

$('agentEffort').onchange = (e) => {
  const model = modelInfo();
  if (!model?.efforts.includes(e.target.value)) return;
  localStorage.setItem(`agentReasoning.effort.${model.id}`, e.target.value);
};

$('agentNewChat').onclick = newAgentChat;

$('agentHistoryButton').onclick = async () => {
  const list = $('agentHistory');
  if (!list.hidden) { list.hidden = true; return; }
  await loadAgentChats();
  renderAgentHistory();
  list.hidden = false;
};

$('agentHistory').onclick = (e) => {
  const remove = e.target.closest('[data-delete]');
  if (remove) { deleteAgentChat(remove.dataset.delete); return; }
  const row = e.target.closest('[data-chat]');
  if (row) {
    $('agentHistory').hidden = true;
    selectAgentChat(row.dataset.chat);
  }
};

document.addEventListener('mousedown', (e) => {
  if (!$('agentHistory').hidden && !e.target.closest('#agentHistory, #agentHistoryButton')) $('agentHistory').hidden = true;
});

$('agentTabs').onclick = (e) => {
  const close = e.target.closest('[data-close]');
  if (close) { closeAgentTab(close.dataset.close); return; }
  const tab = e.target.closest('[data-tab]');
  if (tab) selectAgentChat(tab.dataset.tab);
};

$('agentSettingsButton').onclick = () => openAgentSettingsSheet();

$('agentScrollLatest').onclick = () => {
  const list = $('agentMessages');
  list.scrollTo({ top: list.scrollHeight, behavior: 'smooth' });
};
$('agentMessages').addEventListener('scroll', updateScrollLatest);

/// Buttons inside the conversation and the connect area: starters, tool cards, reasoning, copy, settings and subscriptions.
function handleAgentClick(e) {
  const target = e.target.closest('button');
  if (!target) return;
  const tab = currentTab();
  if (target.dataset.starter) {
    $('agentDraft').value = STARTER_PROMPTS[Number(target.dataset.starter)].prompt;
    agent.mentions = [];
    renderAgentSend();
    $('agentDraft').focus();
  } else if (target.dataset.action === 'settings') {
    openAgentSettingsSheet();
  } else if (target.dataset.useModel) {
    selectModel(target.dataset.useModel);
  } else if (target.dataset.connect) {
    const provider = target.dataset.connect;
    connectSubscription(provider, async () => { await refreshAgentStatus(); selectModel(SUBSCRIPTION_MODELS[provider]); });
  } else if (target.dataset.connectCancel !== undefined) {
    invoke('agent_connect_cancel');
  } else if (target.dataset.link) {
    openAgentLink(target.dataset.link);
  } else if (target.dataset.thinkingKey || target.closest('[data-tool-key]')) {
    const key = target.dataset.thinkingKey ?? target.closest('[data-tool-key]').dataset.toolKey;
    if (agent.open.has(key)) agent.open.delete(key); else agent.open.add(key);
    renderAgent();
  } else if (target.dataset.copy && tab) {
    const message = [...tab.messages, agent.turn?.streaming].find((m) => m?.id === target.dataset.copy);
    if (!message) return;
    navigator.clipboard.writeText(messageText(message)).then(() => {
      target.querySelector('span').textContent = 'Copied';
      setTimeout(() => { if (target.isConnected) target.querySelector('span').textContent = 'Copy'; }, 1500);
    });
  }
}
$('agentMessages').addEventListener('click', handleAgentClick);
$('agentConnect').addEventListener('click', handleAgentClick);

// The Mac re-reads sign-ins when the app comes forward, catching a sign-in made in a terminal meanwhile.
window.addEventListener('focus', () => { if (!$('agentPanel').hidden) refreshAgentStatus(); });

onSubscriptionConnectChange(() => {
  if ($('agentPanel').hidden) return;
  renderAgent();
});

/// A new project opens on a fresh chat; the panel reopens if it was open last time, as the Mac's sidebar does.
function restoreAgentPanel() {
  cancelAgentTurn();
  agent.tabs = [];
  agent.currentId = null;
  agent.chats = [];
  agent.mentions = [];
  newAgentChat();
  loadAgentChats();
  if (localStorage.getItem(AGENT_PANEL_KEY) === '1' && $('agentPanel').hidden) $('toggleAgent').onclick();
}

/// Opens the panel on a new chat and sends `text`; resolves to the chat's id, or null when nothing started.
async function startAgentChat(text) {
  if (agent.busy) return null;
  if ($('agentPanel').hidden) await $('toggleAgent').onclick();
  else if (!agent.status) await refreshAgentStatus();
  newAgentChat();
  $('agentDraft').value = text;
  await sendAgent();
  return agent.busy ? agent.turn.tab.id : null;
}

$('toggleAgent').onclick = async () => {
  const panel = $('agentPanel');
  panel.hidden = !panel.hidden;
  $('toggleAgent').classList.toggle('dim', panel.hidden);
  localStorage.setItem(AGENT_PANEL_KEY, panel.hidden ? '0' : '1');
  if (panel.hidden) return;
  renderAgent(true);
  $('agentDraft').focus();
  await refreshAgentStatus();
};
