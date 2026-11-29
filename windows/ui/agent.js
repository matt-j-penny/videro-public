// Agent panel: chats run through the user's Claude Code, which edits through Videro's MCP server.
const { listen } = window.__TAURI__.event;

const agent = {
  conversationId: newChatId(),
  chats: [],
  messages: [],
  reply: null,
  busy: false,
  claudeInstalled: false,
  view: '',
  templateMentions: [],
};

// Puts a template's @token in the draft, as "Add to chat" does on the Mac; its context goes with the message.
// Chats are saved in the project in the Mac's format; ids are upper-case like the Mac's UUIDs.
function newChatId() {
  return crypto.randomUUID().toUpperCase();
}

async function loadAgentChats() {
  try {
    agent.chats = (await engine({ command: 'listChats' })).chats;
  } catch (error) {
    toast(`Couldn’t read this project’s chats: ${error.message}`, true);
  }
}

// Saves a finished turn; the engine appends it so a Mac chat keeps its tool calls.
async function saveAgentTurn(messages) {
  const saved = messages.filter((m) => m.text.trim());
  if (!saved.length) return;
  try {
    await engine({ command: 'appendChat', chatId: agent.conversationId, messages: saved });
    await loadAgentChats();
  } catch (error) {
    toast(`Couldn’t save the chat: ${error.message}`, true);
  }
}

function openAgentChat(chat) {
  if (agent.busy) return;
  agent.conversationId = chat.id;
  agent.messages = chat.messages.map((m) => ({ role: m.role, text: m.text }));
  $('agentHistory').hidden = true;
  renderAgent();
}

function relativeDate(ms) {
  const minutes = Math.round((Date.now() - ms) / 60000);
  if (minutes < 1) return 'Just now';
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} hr ago`;
  return new Date(ms).toLocaleDateString();
}

function renderAgentHistory() {
  const list = $('agentHistory');
  list.innerHTML = agent.chats.length
    ? agent.chats.map((chat, i) => `<div class="history-row" data-index="${i}">
        <span class="history-title">${escapeHTML(chat.title)}</span>
        <span class="history-date">${relativeDate(chat.updatedAt)}</span>
        <button class="history-delete" data-index="${i}" title="Delete Chat">×</button>
      </div>`).join('')
    : '<div class="history-empty">No conversations yet</div>';
}

$('agentHistoryButton').onclick = async () => {
  const list = $('agentHistory');
  if (!list.hidden) { list.hidden = true; return; }
  await loadAgentChats();
  renderAgentHistory();
  list.hidden = false;
};

$('agentHistory').onclick = async (e) => {
  const remove = e.target.closest('.history-delete');
  const row = e.target.closest('.history-row');
  if (remove) {
    const chat = agent.chats[Number(remove.dataset.index)];
    try {
      await engine({ command: 'deleteChat', chatId: chat.id });
    } catch (error) {
      toast(`Couldn’t delete the chat: ${error.message}`, true);
      return;
    }
    if (chat.id === agent.conversationId) $('agentNewChat').onclick();
    await loadAgentChats();
    renderAgentHistory();
  } else if (row) {
    openAgentChat(agent.chats[Number(row.dataset.index)]);
  }
};

async function attachTemplateMention(template) {
  if ($('agentPanel').hidden) await $('toggleAgent').onclick();
  const draft = $('agentDraft');
  agent.templateMentions = agent.templateMentions.filter((m) => draft.value.includes(`@${m.id}`));
  if (!agent.templateMentions.some((m) => m.id === template.id)) {
    const needsSpace = draft.value && !/[ \n]$/.test(draft.value);
    draft.value += `${needsSpace ? ' ' : ''}@${template.id} `;
    agent.templateMentions.push({ id: template.id, name: template.name, htmlPath: template.htmlPath });
  }
  draft.focus();
}

function syncAgentView(force = false) {
  if (!timeline || (playing && !force)) return;
  const key = `${timeline.id}:${frame}`;
  if (key === agent.view && !force) return;
  agent.view = key;
  invoke('agent_view', { timelineId: timeline.id, frame });
}

function escapeHTML(text) {
  return text.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

function inlineMarkdown(text) {
  return escapeHTML(text)
    .replace(/`([^`]+)`/g, '<code>$1</code>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>');
}

// Paragraphs, headings, lists, fenced code, inline styles, and the dimmed "_Using tool…_" lines tool calls become.
function agentMarkdown(text) {
  const out = [];
  const lines = text.split('\n');
  for (let i = 0; i < lines.length;) {
    const line = lines[i];
    if (line.startsWith('```')) {
      const code = [];
      for (i++; i < lines.length && !lines[i].startsWith('```'); i++) code.push(lines[i]);
      i++;
      out.push(`<pre><code>${escapeHTML(code.join('\n'))}</code></pre>`);
    } else if (/^\s*([-*]|\d+[.)])\s+/.test(line)) {
      const ordered = /^\s*\d/.test(line);
      const items = [];
      for (; i < lines.length && /^\s*([-*]|\d+[.)])\s+/.test(lines[i]); i++) {
        items.push(`<li>${inlineMarkdown(lines[i].replace(/^\s*([-*]|\d+[.)])\s+/, ''))}</li>`);
      }
      out.push(ordered ? `<ol>${items.join('')}</ol>` : `<ul>${items.join('')}</ul>`);
    } else if (/^#{1,4}\s/.test(line)) {
      out.push(`<p class="heading">${inlineMarkdown(line.replace(/^#+\s/, ''))}</p>`);
      i++;
    } else if (/^_Using .+…_$/.test(line.trim())) {
      out.push(`<p class="tool-line">${escapeHTML(line.trim().slice(1, -1))}</p>`);
      i++;
    } else if (!line.trim()) {
      i++;
    } else {
      const paragraph = [];
      for (; i < lines.length && lines[i].trim() && !/^(```|#{1,4}\s|\s*([-*]|\d+[.)])\s+|_Using .+…_$)/.test(lines[i]); i++) {
        paragraph.push(inlineMarkdown(lines[i]));
      }
      out.push(`<p>${paragraph.join('<br>')}</p>`);
    }
  }
  return out.join('');
}

function renderAgent() {
  const list = $('agentMessages');
  if (!agent.messages.length) {
    list.innerHTML = agent.claudeInstalled
      ? '<div class="agent-empty">Ask for an edit, like “cut the ums” or “remove the first ten seconds”.</div>'
      : '<div class="agent-empty">The agent runs on Claude Code. Install it from claude.com/claude-code and sign in, then reopen this panel.</div>';
    return;
  }
  list.innerHTML = agent.messages.map((m) => {
    if (m.role === 'user') return `<div class="agent-message user">${escapeHTML(m.text)}</div>`;
    if (m.role === 'error') return `<div class="agent-message error">${escapeHTML(m.text)}</div>`;
    const pending = m === agent.reply && agent.busy ? ' pending' : '';
    return `<div class="agent-message${pending}">${agentMarkdown(m.text)}</div>`;
  }).join('');
  list.scrollTop = list.scrollHeight;
}

function setAgentBusy(busy) {
  agent.busy = busy;
  $('agentSend').textContent = busy ? 'Stop' : 'Send';
  renderAgent();
}

function finishAgentTurn(error) {
  const turn = agent.messages.slice(agent.messages.lastIndexOf(agent.messages.findLast((m) => m.role === 'user')));
  saveAgentTurn(turn.filter((m) => m.role !== 'error'));
  if (agent.reply && !agent.reply.text) agent.messages.splice(agent.messages.indexOf(agent.reply), 1);
  if (error) agent.messages.push({ role: 'error', text: error });
  agent.reply = null;
  setAgentBusy(false);
}

async function sendAgent() {
  if (agent.busy) { invoke('agent_cancel'); return; }
  const text = $('agentDraft').value.trim();
  if (!text || !timeline) return;
  const history = agent.messages.filter((m) => m.role !== 'error').map((m) => ({ role: m.role, text: m.text }));
  stop();
  syncAgentView(true);
  $('agentDraft').value = '';
  const templateMentions = agent.templateMentions;
  agent.templateMentions = [];
  agent.messages.push({ role: 'user', text });
  agent.reply = { role: 'assistant', text: '' };
  agent.messages.push(agent.reply);
  setAgentBusy(true);
  try {
    await invoke('agent_send', { conversationId: agent.conversationId, text, history, model: $('agentModel').value, templateMentions });
  } catch (error) {
    const message = String(error).startsWith('claude_not_installed')
      ? 'Claude Code isn’t installed. Install it from claude.com/claude-code and sign in, then try again.'
      : String(error);
    finishAgentTurn(message);
  }
}

listen('agent-chat', ({ payload }) => {
  if (payload.conversationId !== agent.conversationId || !agent.reply) return;
  const event = payload.event;
  if (event.type === 'text') {
    agent.reply.text += event.text;
    renderAgent();
  } else if (event.type === 'done') {
    finishAgentTurn();
  } else if (event.type === 'failed') {
    finishAgentTurn(event.signedOut
      ? 'Claude Code isn’t signed in. Run claude in a terminal to sign in, then try again.'
      : event.message);
  } else if (event.type === 'stopped') {
    finishAgentTurn('Stopped.');
  }
});

listen('agent-edit', ({ payload }) => applyEdit(payload));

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

$('agentSend').onclick = sendAgent;
$('agentDraft').addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); sendAgent(); }
});

$('agentNewChat').onclick = () => {
  if (agent.busy) return;
  agent.conversationId = newChatId();
  agent.messages = [];
  $('agentHistory').hidden = true;
  renderAgent();
};

const AGENT_PANEL_KEY = 'agentPanelOpen';

// The panel reopens with the workspace when it was open last time, as the Mac's sidebar does.
function restoreAgentPanel() {
  agent.conversationId = newChatId();
  agent.messages = [];
  loadAgentChats();
  renderAgent();
  if (localStorage.getItem(AGENT_PANEL_KEY) === '1' && $('agentPanel').hidden) $('toggleAgent').onclick();
}

/// Opens the panel on a new chat and sends `text`; resolves to the chat's id, or null when nothing started.
async function startAgentChat(text) {
  if (agent.busy) return null;
  if ($('agentPanel').hidden) await $('toggleAgent').onclick();
  $('agentNewChat').onclick();
  $('agentDraft').value = text;
  await sendAgent();
  return agent.busy ? agent.conversationId : null;
}

$('toggleAgent').onclick = async () => {
  const panel = $('agentPanel');
  panel.hidden = !panel.hidden;
  $('toggleAgent').classList.toggle('dim', panel.hidden);
  localStorage.setItem(AGENT_PANEL_KEY, panel.hidden ? '0' : '1');
  if (panel.hidden) return;
  agent.claudeInstalled = (await invoke('agent_status')).claudeInstalled;
  renderAgent();
  $('agentDraft').focus();
};
