// Set Up Videro: the Mac's first-launch steps, in VideroCore's order and words, with this build's controls.
import { button, el, invoke, note, row, section } from './settings-ui.js';
import { agentPane, deepgramSection, parakeetRow } from './settings-panes.js';

const STEPS = [
  { icon: 'paperplane', mount: (body) => agentPane(body) },
  { icon: 'wrench', mount: toolsStep },
  { icon: 'quote', mount: (body) => { body.append(section('Cloud Transcription', deepgramSection())); } },
  { icon: 'waveform', mount: (body) => { const model = parakeetRow(); body.append(section('Models', model.node)); return model.stop; } },
  { icon: 'speakerWave', mount: soundEffectsStep },
];

/// What the agent reaches here: Videro's own MCP server, through the user's Claude Code.
async function toolsStep(body) {
  const status = await invoke('agent_status').catch(() => ({ claudeInstalled: false }));
  const endpoint = await invoke('mcp_endpoint');
  const statusRow = (text, ok) => {
    const node = el('div', 'tool-status');
    node.append(el('span', `tool-dot${ok ? ' ok' : ''}`), el('span', '', text));
    return node;
  };
  body.append(
    section('Claude Code',
      statusRow(status.claudeInstalled ? 'Installed' : 'Not installed', status.claudeInstalled),
      note(status.claudeInstalled
        ? `When you chat in Videro, Claude Code edits through Videro’s tools at ${endpoint}.`
        : 'Install Claude Code and sign in, then chat in the Agent panel. Videro’s tools reach it through its MCP server.')),
    section('Codex', note('Codex chats are on the Mac only for now. You can still connect Codex to Videro’s MCP server from Help.')),
  );
  body.append(button('Check Again', () => { body.replaceChildren(); toolsStep(body); }));
}

function soundEffectsStep(body) {
  const badge = el('span', 'coming-soon', 'Coming Soon');
  body.append(section('Sound Effects', row('Sound Effects Pack', 'About 6,000 sound effects in one 2 GB download.', badge)));
}

export function onboardingSteps(catalog) {
  return catalog.onboardingSteps.map((step, index) => ({
    id: String(index), label: step.label, summary: step.summary, icon: STEPS[index].icon, mount: STEPS[index].mount,
  }));
}
