// Draws agent messages the way the Mac's AgentMessageView does: text bubbles, reasoning summaries, and tool cards.

function escapeHTML(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

function inlineMarkdown(text) {
  return escapeHTML(text)
    .replace(/`([^`]+)`/g, '<code>$1</code>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>');
}

// Paragraphs, headings, lists, fenced code, inline styles, and the dimmed "_Using tool…_" lines CLI tool calls become.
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

function messageText(message) {
  return message.blocks.filter((b) => b.kind === 'text').map((b) => b.text).join('\n\n');
}

// Arguments as the Mac's card shows them: pretty JSON with numbers rounded to 3 places.
function prettyToolArgs(json) {
  try {
    const value = JSON.parse(json);
    const rounded = JSON.stringify(value, (_, v) => (typeof v === 'number' && !Number.isInteger(v) ? Math.round(v * 1000) / 1000 : v), 2);
    return rounded && rounded !== '{}' ? rounded : '(no args)';
  } catch {
    return '(no args)';
  }
}

function toolCardHTML(block, result, key, expanded) {
  const state = !result ? 'running' : result.isError ? 'failed' : 'done';
  const status = state === 'running'
    ? '<span class="agent-tool-spinner"></span>'
    : iconSVG(state === 'failed' ? 'xCircle' : 'checkCircle', 10);
  let detail = '';
  if (expanded) {
    const content = (result?.content ?? []).map((c) => c.kind === 'image'
      ? `<img alt="" src="data:${escapeHTML(c.mediaType)};base64,${c.base64}">`
      : `<span>${escapeHTML(c.text)}</span>`).join('');
    detail = `<div class="agent-tool-detail">
      <span class="agent-tool-label">args</span><span>${escapeHTML(prettyToolArgs(block.input))}</span>
      ${result ? `<span class="agent-tool-label result">${result.isError ? 'error' : 'result'}</span>${content}` : ''}
    </div>`;
  }
  return `<div class="agent-tool ${state}${expanded ? ' expanded' : ''}" data-tool-key="${escapeHTML(key)}">
    <button class="agent-tool-head"><span class="agent-tool-status">${status}</span>
      <span class="agent-tool-name">${escapeHTML(block.name)}</span>
      <span class="agent-tool-chevron">${iconSVG('chevronRight', 8)}</span></button>
    ${detail}
  </div>`;
}

function thinkingHTML(text, complete, key, expanded) {
  if (!text) return '';
  const toggle = complete
    ? `<button class="agent-thinking-toggle" data-thinking-key="${escapeHTML(key)}" title="${expanded ? 'Hide reasoning' : 'Show reasoning'}">${iconSVG('brain', 10)}</button>`
    : '';
  const body = !complete || expanded ? `<div class="agent-thinking-text">${escapeHTML(text)}</div>` : '';
  return `<div class="agent-thinking">${toggle}${body}</div>`;
}

/// One message row; `results` maps tool-use ids to their results, `open` holds expanded cards and reasoning.
function messageHTML(message, results, open) {
  if (message.role === 'system') {
    const text = messageText(message);
    return text ? `<div class="agent-message system">${escapeHTML(text)}</div>` : '';
  }
  if (message.role === 'user') {
    const text = message.blocks.filter((b) => b.kind === 'text').map((b) => b.text).join('\n');
    return text ? `<div class="agent-message user">${escapeHTML(text)}</div>` : '';
  }
  const parts = message.blocks.map((block, i) => {
    const key = `${message.id}:${i}`;
    switch (block.kind) {
      case 'thinking': return thinkingHTML(block.text, Boolean(block.signature), key, open.has(key));
      case 'openAIReasoning': return thinkingHTML(block.summary, Boolean(block.encryptedContent), key, open.has(key));
      case 'text': return `<div class="agent-text">${agentMarkdown(block.text)}</div>`;
      case 'toolUse': return toolCardHTML(block, results.get(block.id), block.id, open.has(block.id));
      default: return '';
    }
  }).join('');
  if (!parts) return '';
  const copy = messageText(message)
    ? `<button class="agent-copy" data-copy="${escapeHTML(message.id)}" title="Copy message">${iconSVG('copy', 10)}<span>Copy</span></button>`
    : '';
  return `<div class="agent-message assistant">${parts}${copy}</div>`;
}

function toolResults(messages) {
  const results = new Map();
  for (const message of messages) {
    if (message.role !== 'user') continue;
    for (const block of message.blocks) {
      if (block.kind === 'toolResult') results.set(block.toolUseId, { content: block.content, isError: block.isError });
    }
  }
  return results;
}

function relativeDate(ms) {
  const seconds = Math.round((Date.now() - ms) / 1000);
  const format = new Intl.RelativeTimeFormat(undefined, { style: 'short', numeric: 'always' });
  if (seconds < 60) return format.format(-seconds, 'second');
  if (seconds < 3600) return format.format(-Math.round(seconds / 60), 'minute');
  if (seconds < 86400) return format.format(-Math.round(seconds / 3600), 'hour');
  return format.format(-Math.round(seconds / 86400), 'day');
}
