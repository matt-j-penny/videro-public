// Templates tab: the bundled HyperFrames motion templates, as on the Mac (Sources/Videro/MediaPanel/TemplatesTab).
const STARRED_TEMPLATES_KEY = 'starredMotionTemplateIDs';
// The webview's address for the templates scheme the app serves; pages are paths under it.
const TEMPLATES_BASE = window.__TAURI__.core.convertFileSrc('', 'templates');

const templates = { phase: 'idle', list: [], query: '', previewedId: null };

function templateURL(path, query = '') {
  return TEMPLATES_BASE + path.split('/').map(encodeURIComponent).join('/') + query;
}

function starredTemplateIds() {
  try { return new Set((localStorage.getItem(STARRED_TEMPLATES_KEY) ?? '').split('\n').filter(Boolean)); } catch { return new Set(); }
}

function toggleTemplateStar(id) {
  const ids = starredTemplateIds();
  if (!ids.delete(id)) ids.add(id);
  try { localStorage.setItem(STARRED_TEMPLATES_KEY, [...ids].sort().join('\n')); } catch {}
  renderTemplates();
}

// Case- and accent-insensitive, like localizedStandardContains.
function foldForSearch(text) {
  return text.normalize('NFD').replace(/\p{Diacritic}/gu, '').toLowerCase();
}

function templateMatches(template, query) {
  if (!query) return true;
  const q = foldForSearch(query);
  return foldForSearch(template.name).includes(q) || foldForSearch(template.description).includes(q);
}

async function loadTemplates() {
  if (templates.phase !== 'idle') return;
  templates.phase = 'loading';
  try {
    templates.list = await invoke('templates_catalog');
    templates.phase = 'loaded';
  } catch (error) {
    console.error('template catalog failed to load', error);
    templates.phase = 'failed';
  }
  renderTemplates();
}

function templateMessage(text) {
  $('templatesGrid').hidden = !!text;
  $('templatesMessage').hidden = !text;
  $('templatesMessage').textContent = text ?? '';
}

function renderTemplates() {
  if (templates.phase === 'loading') return templateMessage('');
  if (templates.phase === 'failed') return templateMessage('Templates unavailable.');
  const starred = starredTemplateIds();
  const matches = templates.list.filter((t) => templateMatches(t, templates.query));
  const ordered = [...matches.filter((t) => starred.has(t.id)), ...matches.filter((t) => !starred.has(t.id))];
  templateMessage(ordered.length ? null : 'No templates found.');
  $('templatesGrid').replaceChildren(...ordered.map((template) => templateTile(template, starred.has(template.id))));
}

function templateTile(template, isStarred) {
  const tile = document.createElement('div');
  tile.className = `template-tile${template.id === templates.previewedId ? ' previewed' : ''}`;
  tile.title = template.description;
  tile.innerHTML = '<div class="template-thumb"><img loading="lazy" alt=""><button class="tile-button star"></button>'
    + '<button class="tile-button chat" title="Add to chat"></button></div><div class="template-name"></div>';
  tile.querySelector('img').src = templateURL(`thumbnails/${template.id}.jpg`);
  tile.querySelector('.template-name').textContent = template.name;
  const star = tile.querySelector('.star');
  star.classList.toggle('starred', isStarred);
  star.title = isStarred ? 'Unstar' : 'Star';
  star.innerHTML = iconSVG(isStarred ? 'starFill' : 'star', 11);
  star.onclick = (e) => { e.stopPropagation(); toggleTemplateStar(template.id); };
  const chat = tile.querySelector('.chat');
  chat.innerHTML = iconSVG('bubble', 11);
  chat.onclick = (e) => { e.stopPropagation(); attachTemplateMention(template); };
  tile.onclick = () => previewTemplate(template, tile);
  return tile;
}

function previewTemplate(template, tile) {
  templates.previewedId = template.id;
  for (const other of $('templatesGrid').children) other.classList.toggle('previewed', other === tile);
  const longSide = Number(css('--templates-preview-long-side'));
  const zoom = longSide / Math.max(template.width, template.height);
  const width = Math.round(template.width * zoom), height = Math.round(template.height * zoom);
  const frame = $('templatePreviewFrame');
  frame.style.width = `${template.width}px`;
  frame.style.height = `${template.height}px`;
  frame.style.transform = `scale(${zoom})`;
  frame.style.marginRight = `${width - template.width}px`;
  frame.style.marginBottom = `${height - template.height}px`;
  frame.src = templateURL(template.path, '?autoplay');
  $('templatePreviewName').textContent = template.name;
  $('templatePreviewDescription').textContent = template.description;
  const popover = $('templatePreview');
  popover.style.width = `${width + 2 * parseFloat(css('--spacing-md-lg'))}px`;
  popover.hidden = false;
  const anchor = tile.getBoundingClientRect(), box = popover.getBoundingClientRect();
  const gap = parseFloat(css('--spacing-sm'));
  const left = anchor.right + gap + box.width <= innerWidth ? anchor.right + gap : Math.max(gap, anchor.left - gap - box.width);
  popover.style.left = `${left}px`;
  popover.style.top = `${Math.min(Math.max(gap, anchor.top), innerHeight - box.height - gap)}px`;
}

function closeTemplatePreview() {
  if ($('templatePreview').hidden) return;
  $('templatePreview').hidden = true;
  $('templatePreviewFrame').src = 'about:blank';
  templates.previewedId = null;
  for (const tile of $('templatesGrid').children) tile.classList.remove('previewed');
}

function selectMediaSection(sectionId) {
  closeTemplatePreview();
  for (const tab of document.querySelectorAll('#mediaCard .title-tab')) {
    tab.classList.toggle('active', tab.dataset.section === sectionId);
    $(tab.dataset.section).hidden = tab.dataset.section !== sectionId;
  }
  if (sectionId === 'templatesSection') loadTemplates();
  if (sectionId === 'indexSection') showIndexTab();
  if (sectionId === 'captionsSection') showCaptionsTab(); else hideCaptionsTab();
  if (sectionId === 'audioSection') showAudioTab();
}

for (const tab of document.querySelectorAll('#mediaCard .title-tab')) tab.onclick = () => selectMediaSection(tab.dataset.section);

$('templateSearch').addEventListener('input', () => {
  templates.query = $('templateSearch').value;
  $('templateSearchClear').hidden = !templates.query;
  renderTemplates();
});
$('templateSearch').addEventListener('keydown', (e) => {
  e.stopPropagation();
  if (e.key === 'Escape') $('templateSearch').blur();
});
$('templateSearchClear').onclick = (e) => {
  e.preventDefault();
  $('templateSearch').value = '';
  $('templateSearch').dispatchEvent(new Event('input'));
};
$('templatesGrid').addEventListener('scroll', closeTemplatePreview);
document.addEventListener('mousedown', (e) => {
  if (!$('templatePreview').contains(e.target) && !e.target.closest('.template-tile')) closeTemplatePreview();
}, true);
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeTemplatePreview(); }, true);
