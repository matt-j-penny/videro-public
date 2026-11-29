// Agent panel: chats run through the user's Claude Code, which edits through Videro's MCP server.
const { listen } = window.__TAURI__.event;

const agent = {
  conversationId: crypto.randomUUID(),
  messages: [],
  reply: null,
  busy: false,
  claudeInstalled: false,
  view: '',
  templateMentions: [],
};

// Puts a template's @token in the draft, as "Add to chat" does on the Mac; its context goes with the message.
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
  agent.conversationId = crypto.randomUUID();
  agent.messages = [];
  renderAgent();
};

const AGENT_PANEL_KEY = 'agentPanelOpen';

// The panel reopens with the workspace when it was open last time, as the Mac's sidebar does.
function restoreAgentPanel() {
  if (localStorage.getItem(AGENT_PANEL_KEY) === '1' && $('agentPanel').hidden) $('toggleAgent').onclick();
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
