// Help: the keyboard shortcuts this Windows build has, under the Mac's names, and how to connect agents to its MCP server.
import { codeBlock, el, group, invoke } from './settings-ui.js';

const SHORTCUT_GROUPS = [
  ['Playback', [
    ['Space', 'Play / Pause'],
    ['←', 'Step Backward'],
    ['→', 'Step Forward'],
    ['Shift + ←', 'Skip Backward'],
    ['Shift + →', 'Skip Forward'],
    ['Home', 'Go to Start'],
    ['End', 'Go to End'],
  ]],
  ['Tools', [
    ['A', 'Selection Tool'],
    ['B', 'Razor Tool'],
  ]],
  ['Editing', [
    ['Ctrl + K', 'Split at Playhead'],
    ['Delete or Backspace', 'Delete'],
    ['Alt + Drag', 'Move Without Linked Clips'],
    ['Esc', 'Cancel Drag'],
  ]],
  ['Markers', [
    ['M', 'Add Marker'],
    ['Hold M', 'Dictate a Marker Comment'],
    ['Alt + Drag Flag', 'Change Marker Duration'],
    ['Ctrl + Enter', 'Apply Marker Edit'],
  ]],
  ['File', [
    ['Ctrl + N', 'New'],
    ['Ctrl + O', 'Open'],
    ['Ctrl + S', 'Save'],
    ['Ctrl + I', 'Import Media'],
    ['Ctrl + E', 'Export'],
  ]],
  ['Edit', [
    ['Ctrl + Z', 'Undo'],
    ['Ctrl + Shift + Z or Ctrl + Y', 'Redo'],
  ]],
  ['View', [
    ['Ctrl + 1', 'Default Layout'],
    ['Ctrl + 2', 'Media Layout'],
    ['Ctrl + 3', 'Vertical Layout'],
    ['Ctrl + ,', 'Settings'],
    ['F1', 'Keyboard Shortcuts'],
  ]],
];

function shortcutColumn(groups) {
  const grid = el('div', 'shortcut-column');
  for (const [title, shortcuts] of groups) {
    grid.append(el('div', 'shortcut-group-title', title));
    for (const [keys, description] of shortcuts) {
      grid.append(el('span', 'shortcut-keys', keys), el('span', 'shortcut-description', description));
    }
  }
  return grid;
}

export function shortcutsPane(body) {
  const columns = el('div', 'shortcut-columns');
  columns.append(shortcutColumn(SHORTCUT_GROUPS.slice(0, 4)), shortcutColumn(SHORTCUT_GROUPS.slice(4)));
  body.append(columns);
}

function agentLogo(initial) {
  return el('span', 'agent-logo', initial);
}

function agentSection(initial, name, description, action, ...details) {
  const node = el('div', 'agent-connect');
  const head = el('div', 'agent-connect-head');
  const text = el('div', 'settings-row-text');
  text.append(el('div', 'settings-row-title', name), el('div', 'settings-row-subtitle', description));
  head.append(agentLogo(initial), text);
  if (action) head.append(el('span', 'spacer'), action);
  node.append(head, ...details);
  return node;
}

function manualSetup(intro, code) {
  const node = el('div', 'manual-setup');
  const toggle = el('button', 'manual-toggle');
  toggle.innerHTML = `${iconSVG('chevronRight', 9)}<span>Manual setup</span>`;
  const content = el('div', 'manual-content');
  content.hidden = true;
  content.append(el('p', 'settings-note', intro), codeBlock(code));
  toggle.onclick = () => {
    content.hidden = !content.hidden;
    node.classList.toggle('expanded', !content.hidden);
  };
  node.append(toggle, content);
  return node;
}

function externalAction(label, url) {
  const action = el('button', 'settings-link');
  action.innerHTML = `<span></span>${iconSVG('arrowUpRight', 10)}`;
  action.firstChild.textContent = label;
  action.onclick = () => invoke('open_external', { url }).catch((error) => console.error('open link', error));
  return action;
}

export async function mcpPane(body) {
  const endpoint = await invoke('mcp_endpoint');
  const json = (servers) => JSON.stringify({ mcpServers: servers }, null, 2);
  const cursorConfig = btoa(JSON.stringify({ type: 'http', url: endpoint }));
  const list = el('div', 'agent-list');
  list.append(
    agentSection('C', 'Claude Desktop', 'Add Videro to Claude Desktop’s configuration, then restart Claude Desktop. Needs Node.js.', null,
      manualSetup('Add this to %APPDATA%\\Claude\\claude_desktop_config.json.',
        json({ videro: { command: 'npx', args: ['-y', 'mcp-remote', endpoint] } }))),
    el('div', 'settings-divider'),
    agentSection('C', 'Claude Code', 'Run this command once in a terminal.', null, codeBlock(`claude mcp add --transport http videro ${endpoint}`)),
    el('div', 'settings-divider'),
    agentSection('O', 'Codex', 'Run this command once in a terminal.', null, codeBlock(`codex mcp add videro --url ${endpoint}`)),
    el('div', 'settings-divider'),
    agentSection('◩', 'Cursor', 'Install the Videro MCP server in Cursor.',
      externalAction('Install in Cursor', `cursor://anysphere.cursor-deeplink/mcp/install?name=videro&config=${encodeURIComponent(cursorConfig)}`),
      manualSetup('Add this configuration to %USERPROFILE%\\.cursor\\mcp.json.', json({ videro: { type: 'http', url: endpoint } }))),
  );
  body.append(
    el('p', 'settings-intro', 'Connect an external agent to inspect and edit the open Videro project.'),
    group('Server URL', codeBlock(endpoint, true)),
    group('Connect an agent', list),
  );
}
