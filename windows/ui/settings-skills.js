// Skills pane: the user's skills in ~/.videro/skills (shared with the Mac) and the ones Videro ships, after SkillsPane.
import { button, el, errorText, icon, invoke, link, note } from './settings-ui.js';

export async function skillsPane(body) {
  let skills = [];
  let query = '';
  const intro = el('div', 'skills-intro');
  intro.append(el('p', 'settings-note', 'Install skills to give the in-app agent specialized workflows.'),
    link('Browse Community Skills', 'https://github.com/palmier-io/palmier-skills'));

  const controls = el('div', 'skills-controls');
  const count = el('button', 'collection-button selected');
  const search = el('label', 'project-search skills-search');
  const input = el('input');
  input.placeholder = 'Search skills';
  input.spellcheck = false;
  input.setAttribute('aria-label', 'Search skills');
  search.append(icon('magnifier'), input);
  const add = el('button', 'icon-button');
  add.title = 'New skill';
  add.append(icon('plus'));
  add.onclick = () => openSkillSheet(null);
  const folder = el('button', 'icon-button');
  folder.title = 'Open Skills Folder';
  folder.append(icon('folder'));
  folder.onclick = () => invoke('skills_open_folder').catch((error) => showFailure(errorText(error)));
  controls.append(count, el('span', 'spacer'), search, add, folder);

  const failure = el('div', 'api-key-failure');
  failure.hidden = true;
  const list = el('div', 'skill-list');
  const scroll = el('div', 'skills-scroll');
  scroll.append(list);
  body.append(intro, controls, failure, scroll);

  function showFailure(message) {
    failure.textContent = message;
    failure.hidden = !message;
  }

  function render() {
    count.textContent = `Installed ${skills.length}`;
    const needle = query.trim().toLowerCase();
    const shown = skills.filter((s) => !needle || `${s.name}\n${s.description}`.toLowerCase().includes(needle));
    if (!shown.length) {
      const empty = el('div', 'skills-empty');
      empty.append(el('div', 'skills-empty-title', skills.length ? 'No Matching Skills' : 'No Installed Skills'));
      list.replaceChildren(empty);
      return;
    }
    list.replaceChildren(...shown.map((skill) => {
      const skillRow = el('button', 'skill-row');
      const badge = el('span', 'skill-icon');
      badge.append(icon('book'));
      const text = el('div', 'skill-text');
      const title = el('div', 'skill-name', skill.name);
      if (skill.builtIn) title.append(el('span', 'skill-tag', 'Built-in'));
      text.append(title, el('div', 'skill-description', skill.description));
      skillRow.append(badge, text);
      skillRow.onclick = () => openSkillSheet(skill);
      return skillRow;
    }));
  }

  async function reload(result) {
    try {
      skills = (result ?? await invoke('skills_list')).skills ?? [];
      showFailure('');
    } catch (error) {
      showFailure(errorText(error));
    }
    render();
  }

  // MARK: Detail sheet

  const sheet = el('div', 'settings-sheet');
  sheet.hidden = true;
  document.body.append(sheet);

  function openSkillSheet(skill) {
    const readOnly = !!skill?.builtIn;
    const panel = el('div', 'sheet skill-sheet');
    const heading = el('div', 'aspect-title', skill ? skill.name : 'New Skill');
    const field = (label, value, multiline) => {
      const wrapper = el('label', 'sheet-field');
      const control = el(multiline ? 'textarea' : 'input');
      control.value = value ?? '';
      control.spellcheck = multiline;
      control.readOnly = readOnly;
      wrapper.append(el('span', '', label), control);
      return { wrapper, control };
    };
    const name = field('Name', skill?.name, false);
    const description = field('Description', skill?.description, false);
    const instructions = field('Instructions', skill?.instructions, true);
    const message = el('div', 'aspect-message');
    const footer = el('div', 'aspect-footer');
    const close = () => { sheet.hidden = true; sheet.replaceChildren(); };
    if (skill && !readOnly) {
      footer.append(button('Delete', async () => {
        const confirmed = await window.__TAURI__.dialog.ask(`This permanently removes ${skill.path.replace(/[\\/]SKILL\.md$/, '')}.`, {
          title: `Delete “${skill.name}”?`, kind: 'warning', okLabel: `Delete “${skill.name}”`, cancelLabel: 'Keep Skill',
        });
        if (!confirmed) return;
        try { await reload(await invoke('skill_delete', { id: skill.id })); close(); } catch (error) { message.textContent = errorText(error); }
      }, 'secondary regular'), el('span', 'spacer'));
    }
    if (readOnly) {
      footer.append(note('Videro ships this skill. Create your own to change how the agent works.'), el('span', 'spacer'), button('Close', close, 'prominent regular'));
    } else {
      footer.append(button('Cancel', close, 'secondary regular'), button(skill ? 'Save' : 'Create', async () => {
        try {
          const result = await invoke('skill_save', { skill: {
            id: skill?.id ?? null, name: name.control.value, description: description.control.value, instructions: instructions.control.value,
          } });
          await reload(result);
          close();
        } catch (error) {
          message.textContent = errorText(error);
        }
      }, 'prominent regular'));
    }
    panel.append(heading, name.wrapper, description.wrapper, instructions.wrapper, message, footer);
    sheet.replaceChildren(panel);
    sheet.hidden = false;
    sheet.onkeydown = (e) => { if (e.key === 'Escape') { e.preventDefault(); close(); } };
    (readOnly ? panel.querySelector('button') : name.control).focus();
  }

  input.oninput = () => { query = input.value; render(); };
  await reload();
  return () => sheet.remove();
}
