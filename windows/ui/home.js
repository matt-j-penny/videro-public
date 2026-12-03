// Home screen: sample projects, the user's projects from the registry, and the way into Settings and Help.
const home = {
  projects: [],
  query: '',
  selecting: false,
  selected: new Set(),
  thumbnails: new Map(),   // path -> { key, url }
  samples: [],
  download: null,          // { slug, fraction, failed }
  samplePaths: new Set(),
};

const relativeTime = new Intl.RelativeTimeFormat(undefined, { numeric: 'always' });

function relativeDate(ms) {
  const seconds = (ms - Date.now()) / 1000;
  const units = [['year', 31536000], ['month', 2592000], ['week', 604800], ['day', 86400], ['hour', 3600], ['minute', 60]];
  for (const [unit, size] of units) {
    if (Math.abs(seconds) >= size) return relativeTime.format(Math.round(seconds / size), unit);
  }
  return relativeTime.format(Math.round(seconds), 'second');
}

function showHomeError(message) {
  $('homeError').textContent = message ?? '';
}

// MARK: Projects

async function loadHomeProjects() {
  try {
    home.projects = await invoke('home_projects');
  } catch (error) {
    showHomeError(String(error));
  }
  renderHomeProjects();
}

/// Called by the editor whenever a project opens; samples stay out of My Projects as on the Mac.
function homeProjectOpened(path) {
  if (home.samplePaths.has(path)) return;
  invoke('home_register_project', { path }).catch((error) => console.error('register project', error));
}

function filteredProjects() {
  const query = home.query.trim().toLocaleLowerCase();
  if (!query) return home.projects;
  const fold = (text) => text.normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase();
  return home.projects.filter((p) => fold(p.name).includes(fold(query)));
}

function renderHomeProjects() {
  const grid = $('projectGrid');
  const shown = filteredProjects();
  const ids = new Set(home.projects.map((p) => p.id));
  for (const id of home.selected) if (!ids.has(id)) home.selected.delete(id);
  if (home.projects.length === 0) home.selecting = false;
  $('projectsSelect').hidden = home.selecting || home.projects.length === 0;
  $('projectsDelete').hidden = !home.selecting;
  $('projectsDelete').textContent = `Delete ${home.selected.size}`;
  $('projectsDelete').disabled = home.selected.size === 0;
  $('projectsDone').hidden = !home.selecting;

  if (home.projects.length === 0) {
    grid.replaceChildren(newProjectCard());
  } else if (shown.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'projects-empty';
    empty.textContent = 'No projects found';
    grid.replaceChildren(empty);
  } else {
    grid.replaceChildren(...shown.map(projectCard));
  }
  const live = new Set(home.projects.map((p) => p.path));
  for (const [path, thumb] of home.thumbnails) {
    if (!live.has(path)) { URL.revokeObjectURL(thumb.url); home.thumbnails.delete(path); }
  }
}

function newProjectCard() {
  const card = document.createElement('button');
  card.className = 'project-card new';
  card.innerHTML = '<div class="card-art"><span data-icon="plus"></span></div><div class="card-label"><span class="card-name">Untitled</span></div>';
  renderIcons(card);
  card.onclick = () => newProject().catch((error) => showHomeError(error.message));
  return card;
}

function projectCard(entry) {
  const card = document.createElement('button');
  card.className = 'project-card';
  card.classList.toggle('missing', !entry.accessible);
  card.classList.toggle('selected', home.selecting && home.selected.has(entry.id));
  card.title = entry.path;
  card.innerHTML = `
    <div class="card-art"><span data-icon="film"></span></div>
    <div class="card-missing" hidden><span data-icon="questionFolder"></span><span>File missing</span></div>
    <div class="card-label"><span class="card-name"></span><span class="card-date"></span></div>
    <span class="card-check" hidden></span>
    <span class="card-trash" data-icon="trash" title="Delete Project"></span>`;
  card.querySelector('.card-name').textContent = entry.name;
  card.querySelector('.card-date').textContent = relativeDate(entry.createdMs);
  card.querySelector('.card-missing').hidden = entry.accessible;
  const check = card.querySelector('.card-check');
  check.hidden = !home.selecting;
  check.dataset.icon = home.selected.has(entry.id) ? 'checkmarkCircle' : 'circle';
  card.querySelector('.card-trash').hidden = home.selecting;
  renderIcons(card);
  if (entry.thumbnailPath) showProjectThumbnail(card, entry);

  card.onclick = (e) => {
    if (e.target.closest('.card-trash')) { deleteProjects([entry]); return; }
    if (home.selecting) {
      home.selected.has(entry.id) ? home.selected.delete(entry.id) : home.selected.add(entry.id);
      renderHomeProjects();
    } else if (entry.accessible) {
      openProject(entry.path);
    }
  };
  card.oncontextmenu = (e) => { e.preventDefault(); showProjectMenu(entry); };
  return card;
}

async function showProjectThumbnail(card, entry) {
  const key = `${entry.lastOpenedMs}`;
  let thumb = home.thumbnails.get(entry.path);
  if (thumb?.key !== key) {
    try {
      const bytes = await invoke('home_thumbnail', { path: entry.path });
      if (thumb) URL.revokeObjectURL(thumb.url);
      thumb = { key, url: URL.createObjectURL(new Blob([bytes], { type: 'image/jpeg' })) };
      home.thumbnails.set(entry.path, thumb);
    } catch {
      return;
    }
  }
  const art = card.querySelector('.card-art');
  art.replaceChildren();
  art.style.backgroundImage = `url("${thumb.url}")`;
}

async function showProjectMenu(entry) {
  const { Menu, PredefinedMenuItem } = window.__TAURI__.menu;
  const items = [];
  if (entry.accessible) {
    items.push({ text: 'Open', action: () => openProject(entry.path) });
    items.push({ text: 'Show in File Explorer', action: () => invoke('home_reveal', { path: entry.path }).catch((e) => showHomeError(String(e))) });
    items.push(await PredefinedMenuItem.new({ item: 'Separator' }));
  }
  items.push({ text: 'Remove from Recents', action: () => removeFromRecents(entry) });
  items.push({ text: 'Delete Project', action: () => deleteProjects([entry]) });
  (await Menu.new({ items })).popup();
}

async function removeFromRecents(entry) {
  try {
    home.projects = await invoke('home_remove_projects', { paths: [entry.path] });
    renderHomeProjects();
  } catch (error) {
    showHomeError(String(error));
  }
}

/// As on the Mac: open projects can't be deleted; the rest go to the Recycle Bin after a confirmation.
async function deleteProjects(entries) {
  if (!entries.length) return;
  const { ask, message } = window.__TAURI__.dialog;
  const open = entries.filter((e) => project && sameProjectPath(e.path, project.path));
  if (open.length) {
    await message(`Close ${open.map((e) => e.name).join(', ')} before deleting.`, { title: 'Projects Couldn’t Be Deleted', kind: 'warning' });
    return;
  }
  const single = entries.length === 1;
  const confirmed = await ask(single ? 'The project will be moved to the Recycle Bin.' : 'The selected projects will be moved to the Recycle Bin.', {
    title: single ? 'Delete Project?' : 'Delete Selected Projects?', kind: 'warning', okLabel: 'Delete', cancelLabel: 'Cancel',
  });
  if (!confirmed) return;
  try {
    const result = await invoke('home_delete_projects', { paths: entries.map((e) => e.path) });
    home.projects = result.projects;
    if (result.failedNames.length) {
      await message(`Couldn’t move ${result.failedNames.join(', ')} to the Recycle Bin.`, { title: 'Projects Couldn’t Be Deleted', kind: 'warning' });
    } else {
      endProjectSelection();
    }
    renderHomeProjects();
  } catch (error) {
    await message(String(error), { title: 'Projects Couldn’t Be Deleted', kind: 'warning' });
  }
}

function sameProjectPath(a, b) {
  const normalize = (p) => p.replace(/[\\/]+$/, '').replaceAll('\\', '/').toLowerCase();
  return normalize(a) === normalize(b);
}

function endProjectSelection() {
  home.selecting = false;
  home.selected.clear();
  renderHomeProjects();
}

function expandProjectSearch() {
  $('projectSearch').hidden = false;
  $('projectSearchButton').hidden = true;
  $('projectSearchInput').focus();
}

function collapseProjectSearch() {
  home.query = '';
  $('projectSearchInput').value = '';
  $('projectSearchClear').hidden = true;
  $('projectSearch').hidden = true;
  $('projectSearchButton').hidden = false;
  renderHomeProjects();
}

$('projectSearchButton').onclick = expandProjectSearch;
$('projectSearchClear').onclick = collapseProjectSearch;
$('projectSearchInput').oninput = (e) => {
  home.query = e.target.value;
  $('projectSearchClear').hidden = !home.query;
  renderHomeProjects();
};
$('projectSearchInput').onkeydown = (e) => { if (e.key === 'Escape') collapseProjectSearch(); };
$('projectSearchInput').onblur = () => { if (!home.query) collapseProjectSearch(); };
$('projectsSelect').onclick = () => { home.selecting = true; renderHomeProjects(); };
$('projectsDone').onclick = endProjectSelection;
$('projectsDelete').onclick = () => deleteProjects(home.projects.filter((p) => home.selected.has(p.id)));
window.__TAURI__.event.listen('projects-changed', ({ payload }) => { home.projects = payload; renderHomeProjects(); });

// MARK: Sample projects

const SAMPLES_EXPANDED_KEY = 'samplesSectionExpanded';

async function loadSamples() {
  try {
    home.samples = await invoke('samples_list');
  } catch {
    home.samples = [];
  }
  renderSamples();
}

function renderSamples() {
  $('samples').hidden = home.samples.length === 0;
  const expanded = Preferences.get(SAMPLES_EXPANDED_KEY, true);
  $('samples').classList.toggle('expanded', expanded);
  $('samplesStrip').hidden = !expanded;
  $('samplesStrip').replaceChildren(...home.samples.map(sampleCard));
}

function sampleCard(sample) {
  const download = home.download?.slug === sample.slug ? home.download : null;
  const card = document.createElement('button');
  card.className = 'sample-card';
  card.classList.toggle('downloading', !!download);
  card.title = sample.title;
  card.innerHTML = `
    <div class="card-art"><span data-icon="film"></span></div>
    <div class="card-label"><span class="card-name"></span></div>
    <div class="sample-overlay" hidden></div>`;
  card.querySelector('.card-name').textContent = sample.title;
  if (sample.posterUrl) {
    const art = card.querySelector('.card-art');
    art.replaceChildren();
    art.style.backgroundImage = `url("${encodeURI(sample.posterUrl)}")`;
  }
  const overlay = card.querySelector('.sample-overlay');
  if (download) {
    overlay.hidden = false;
    overlay.innerHTML = download.failed
      ? '<span data-icon="arrowClockwise"></span><span>Retry</span>'
      : '<div class="sample-progress"><div></div></div>';
    if (!download.failed) overlay.querySelector('.sample-progress div').style.width = `${download.fraction * 100}%`;
  }
  renderIcons(card);
  card.onclick = () => { if (!download || download.failed) openSample(sample); };
  return card;
}

async function openSample(sample) {
  if (!(await confirmDiscard())) return;
  home.download = { slug: sample.slug, fraction: 0, failed: false };
  renderSamples();
  try {
    const path = await invoke('sample_open', { slug: sample.slug });
    home.samplePaths.add(path);
    home.download = null;
    renderSamples();
    await loadProject({ command: 'open', path });
  } catch (error) {
    console.error('sample download failed', error);
    if (home.download?.slug === sample.slug) home.download.failed = true;
    renderSamples();
  }
}

window.__TAURI__.event.listen('sample-progress', ({ payload }) => {
  if (home.download?.slug !== payload.slug || home.download.failed) return;
  home.download.fraction = payload.fraction;
  const bar = [...$('samplesStrip').querySelectorAll('.sample-card.downloading .sample-progress div')][0];
  if (bar) bar.style.width = `${payload.fraction * 100}%`;
});

$('samplesToggle').onclick = () => Preferences.set(SAMPLES_EXPANDED_KEY, !Preferences.get(SAMPLES_EXPANDED_KEY, true));
Preferences.onChange((key) => { if (key === SAMPLES_EXPANDED_KEY) renderSamples(); });

// MARK: Thumbnails and notifications

/// The project's cover for the home screen: the preview frame on screen when it was saved, at most 640 pixels wide.
async function writeProjectThumbnail(path, canvas) {
  if (!canvas.width || !canvas.height) return;
  const scale = Math.min(1, 640 / canvas.width);
  const thumb = new OffscreenCanvas(Math.round(canvas.width * scale), Math.round(canvas.height * scale));
  thumb.getContext('2d').drawImage(canvas, 0, 0, thumb.width, thumb.height);
  try {
    const blob = await thumb.convertToBlob({ type: 'image/jpeg', quality: 0.85 });
    await invoke('home_write_thumbnail', new Uint8Array(await blob.arrayBuffer()), {
      headers: { 'x-project-path': encodeURIComponent(path) },
    });
  } catch (error) {
    console.error('thumbnail write failed', error);
  }
}

const NOTIFICATIONS_KEY = 'com.videro.app.notifications.enabled';

async function notify(title, body) {
  if (!Preferences.get(NOTIFICATIONS_KEY, true)) return;
  const notification = window.__TAURI__.notification;
  let granted = await notification.isPermissionGranted();
  if (!granted) granted = (await notification.requestPermission()) === 'granted';
  if (granted) notification.sendNotification({ title, body });
}

function notifyExportFinished(name, width, height, warnings) {
  const detail = `${name.trim() || 'Export'}${width && height ? ` (${width}×${height})` : ''}`;
  const body = warnings === 1 ? `${detail} exported with 1 warning.`
    : warnings > 1 ? `${detail} exported with ${warnings} warnings.` : `${detail} is ready.`;
  notify('Export complete', body).catch((error) => console.error('notification failed', error));
}

function notifyExportFailed(name, reason) {
  const body = reason.trim() || `${name.trim() || 'The export'} could not be exported.`;
  notify('Export failed', body).catch((error) => console.error('notification failed', error));
}

// MARK: Windows and shortcuts

function openAppWindow(kind, tab) {
  invoke('open_window', { kind, tab: tab ?? null }).catch((error) => showHomeError(String(error)));
}

$('homeSettings').onclick = () => openAppWindow('settings');
$('homeHelp').onclick = () => openAppWindow('help', 'shortcuts');

document.addEventListener('keydown', (e) => {
  const command = e.ctrlKey || e.metaKey;
  if (command && e.key === ',') { e.preventDefault(); openAppWindow('settings'); return; }
  if (e.key === 'F1' || (command && e.key === '/')) { e.preventDefault(); openAppWindow('help', 'shortcuts'); return; }
  const typing = ['INPUT', 'TEXTAREA', 'SELECT'].includes(e.target.tagName);
  if (command && !e.shiftKey && !typing) {
    const key = e.key.toLowerCase();
    if (key === 'n') { e.preventDefault(); newProject().catch((error) => showHomeError(error.message)); return; }
    if (key === 'o') { e.preventDefault(); browse().catch((error) => showHomeError(error.message)); return; }
    if (key === 'i' && project) { e.preventDefault(); importMedia(); return; }
    if (key === 'e' && timeline) { e.preventDefault(); openExportSheet(); return; }
  }
  const layout = command && !e.shiftKey && !e.altKey && Preferences.catalog()?.layouts.find((l) => l.shortcutKey === e.key);
  if (layout) { e.preventDefault(); Preferences.set(Preferences.catalog().layoutKey, layout.id); }
});

Preferences.ready.then(async () => {
  renderSamples();
  loadSamples();
  await loadHomeProjects();
  if (await invoke('onboarding_needed').catch(() => false)) openAppWindow('onboarding');
});
