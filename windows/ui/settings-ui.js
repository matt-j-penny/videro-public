// Building blocks shared by the Settings, Help and setup panes, after the Mac's SettingsSection, SettingsGroup and rows.
export const { invoke } = window.__TAURI__.core;
export const { listen } = window.__TAURI__.event;

export function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

export function icon(name, className = '') {
  const node = el('span', className);
  node.dataset.icon = name;
  node.innerHTML = iconSVG(name);
  return node;
}

/// A titled rounded panel of rows.
export function section(title, ...children) {
  const node = el('section', 'settings-section');
  node.append(el('div', 'settings-section-title', title));
  const body = el('div', 'settings-section-body');
  body.append(...children.filter(Boolean));
  node.append(body);
  return node;
}

/// A titled group without a panel.
export function group(title, ...children) {
  const node = el('section', 'settings-group');
  node.append(el('div', 'settings-section-title', title), ...children.filter(Boolean));
  return node;
}

export function divider() {
  return el('div', 'settings-divider');
}

export function note(text) {
  return el('p', 'settings-note', text);
}

/// Title and subtitle on the left, a control on the right.
export function row(title, subtitle, control) {
  const node = el('div', 'settings-row');
  const text = el('div', 'settings-row-text');
  text.append(el('div', 'settings-row-title', title));
  if (subtitle) text.append(el('div', 'settings-row-subtitle', subtitle));
  node.append(text);
  if (control) node.append(control);
  return node;
}

export function toggle(checked, onChange, label) {
  const input = el('input', 'switch');
  input.type = 'checkbox';
  input.checked = checked;
  input.setAttribute('aria-label', label);
  input.onchange = () => onChange(input.checked);
  return input;
}

export function toggleRow(title, subtitle, checked, onChange) {
  return row(title, subtitle, toggle(checked, onChange, title));
}

export function button(label, onClick, variant = 'secondary') {
  const node = el('button', `capsule settings-button ${variant}`, label);
  node.onclick = onClick;
  return node;
}

export function select(options, value, onChange, label) {
  const node = el('select', 'settings-select');
  node.setAttribute('aria-label', label);
  for (const option of options) {
    const item = el('option', '', option.label);
    item.value = option.value;
    node.append(item);
  }
  node.value = value;
  node.onchange = () => onChange(node.value);
  return node;
}

export function link(label, url) {
  const node = el('button', 'settings-link');
  node.append(el('span', '', label), icon('arrowUpRight'));
  node.onclick = () => invoke('open_external', { url }).catch((error) => console.error('open link', error));
  return node;
}

/// Monospaced text with a copy button, as the Mac's CodeBlockView.
export function codeBlock(text, prominent = false) {
  const node = el('div', `code-block${prominent ? ' prominent' : ''}`);
  const code = el('pre', '', text);
  const copy = el('button', 'icon-button code-copy');
  copy.title = 'Copy';
  copy.dataset.icon = 'copy';
  copy.onclick = async () => {
    await navigator.clipboard.writeText(text);
    copy.dataset.icon = 'checkmark';
    copy.title = 'Copied';
    renderIcons(node);
    setTimeout(() => { copy.dataset.icon = 'copy'; copy.title = 'Copy'; renderIcons(node); }, 1400);
  };
  node.append(code, copy);
  renderIcons(node);
  return node;
}

export function formatBytes(bytes) {
  if (bytes < 1000) return `${bytes} bytes`;
  const units = ['KB', 'MB', 'GB', 'TB'];
  let value = bytes, unit = -1;
  do { value /= 1000; unit++; } while (value >= 1000 && unit < units.length - 1);
  return `${value >= 100 ? Math.round(value) : value.toFixed(1)} ${units[unit]}`;
}

export function errorText(error) {
  return String(error?.message ?? error).replace(/^[a-z_]+: /, '');
}
