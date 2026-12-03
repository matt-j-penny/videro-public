// Software update, after the Mac's Updater: the home sidebar card and editor badge appear when the hourly check finds a
// version, and the sheet stands in for Sparkle's window: release notes, download progress, then install and relaunch.
(() => {
  const { invoke } = window.__TAURI__.core;
  const { listen } = window.__TAURI__.event;
  const SKIPPED_VERSION_KEY = 'SUSkippedVersion';
  let status = null;
  let sheetOpen = false;
  let busy = false;

  const updateInHand = () => status?.version && ['available', 'downloading', 'ready', 'installing'].includes(status.phase);
  const skipped = () => status?.phase === 'available' && Preferences.get(SKIPPED_VERSION_KEY, null) === status.version;

  function megabytes(bytes) {
    return `${(bytes / 1_000_000).toFixed(1)} MB`;
  }

  function errorMessage(error) {
    return String(error?.message ?? error).replace(/^[a-z_]+: /, '');
  }

  function renderBadges() {
    const visible = updateInHand() && !skipped();
    $('updateCard').hidden = !visible;
    $('updateCardVersion').textContent = status?.version ? `Version ${status.version}` : 'New version available';
    $('updateBadge').hidden = !visible || !$('home').hidden;
    $('updateBadge').title = status?.version ? `Download Videro ${status.version}` : 'Download the new version';
  }

  function renderSheet() {
    $('updateSheet').hidden = !sheetOpen;
    if (!sheetOpen || !status) return;
    const { phase, version, currentVersion, notes, downloaded, total } = status;
    const title = {
      available: `Videro ${version} is available`,
      downloading: 'Downloading Update',
      ready: 'Ready to Install',
      installing: 'Installing Update',
    }[phase] ?? 'Videro is up to date';
    const detail = {
      available: `You have Videro ${currentVersion}.`,
      downloading: total ? `${megabytes(downloaded)} of ${megabytes(total)}` : megabytes(downloaded),
      ready: 'Videro quits, installs the update and opens again.',
      installing: 'Videro quits, installs the update and opens again.',
    }[phase] ?? `You have the newest version, ${currentVersion}.`;
    $('updateTitle').textContent = title;
    $('updateDetail').textContent = detail;
    $('updateNotes').hidden = phase !== 'available' || !notes;
    $('updateNotes').textContent = notes ?? '';
    $('updateProgress').hidden = !['downloading', 'installing'].includes(phase);
    $('updateProgress').classList.toggle('indeterminate', phase === 'installing' || !total);
    $('updateProgressBar').style.width = total ? `${Math.min(100, (downloaded / total) * 100)}%` : '';
    $('updateSkip').hidden = phase !== 'available';
    $('updateLater').hidden = phase === 'installing';
    $('updateLater').textContent = { available: 'Remind Me Later', downloading: 'Cancel' }[phase] ?? 'Later';
    $('updatePrimary').hidden = !['available', 'ready'].includes(phase);
    $('updatePrimary').textContent = phase === 'ready' ? 'Install and Relaunch' : 'Install Update';
    $('updatePrimary').disabled = busy;
  }

  function render() {
    renderBadges();
    renderSheet();
  }

  function showError(message) {
    $('updateError').textContent = message;
  }

  function openSheet() {
    if (!updateInHand()) return;
    sheetOpen = true;
    showError('');
    render();
  }

  function closeSheet() {
    sheetOpen = false;
    render();
  }

  async function download() {
    showError('');
    try {
      await invoke('update_download');
    } catch (error) {
      if (String(error) !== 'cancelled') showError(errorMessage(error));
    }
  }

  // The Mac saves open projects before it relaunches; here the user confirms that first, as closing asks first.
  async function installAndRelaunch() {
    showError('');
    busy = true;
    render();
    try {
      if (editState.edited) {
        const confirmed = await window.__TAURI__.dialog.ask('Videro saves your changes to this project, then installs the update and opens again.', {
          title: 'Save changes before updating?', kind: 'warning', okLabel: 'Save and Install', cancelLabel: 'Cancel',
        });
        if (!confirmed) return;
        if (!(await save())) {
          showError("The project couldn't be saved, so the update wasn't installed.");
          return;
        }
      }
      await invoke('export_cancel_all');
      await invoke('update_install');
    } catch (error) {
      showError(errorMessage(error));
    } finally {
      busy = false;
      render();
    }
  }

  $('updateCard').onclick = openSheet;
  $('updateBadge').onclick = openSheet;
  $('updatePrimary').onclick = () => (status?.phase === 'ready' ? installAndRelaunch() : download());
  $('updateLater').onclick = () => {
    if (status?.phase === 'downloading') invoke('update_cancel_download');
    closeSheet();
  };
  $('updateSkip').onclick = () => {
    Preferences.set(SKIPPED_VERSION_KEY, status.version).catch((error) => showError(errorMessage(error)));
    closeSheet();
  };
  document.addEventListener('keydown', (e) => {
    if (!sheetOpen || e.key !== 'Escape' || status?.phase === 'installing') return;
    e.preventDefault();
    e.stopImmediatePropagation();
    $('updateLater').click();
  }, true);

  new MutationObserver(renderBadges).observe($('home'), { attributes: true, attributeFilter: ['hidden'] });
  Preferences.onChange(renderBadges);
  listen('update-status', ({ payload }) => { status = payload; render(); });
  listen('update-show', openSheet);
  Preferences.ready.then(() => invoke('update_status')).then((current) => { status ??= current; render(); });
})();
