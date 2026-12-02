// Inspector project settings: the Mac's Resolution, Frame Rate and Aspect Ratio menus and the Custom Aspect Ratio sheet.
// The engine works out every size (VideroCore's quality and aspect rules) and applies it as one undo step.

let canvasRequest = 0;

/// Shows the active timeline's canvas, with its aspect ratio label from the engine.
async function refreshCanvasSettings() {
  if (!timeline) return;
  $('settingResolution').textContent = `${timeline.width} × ${timeline.height}`;
  $('settingFps').textContent = `${timeline.fps} fps`;
  const request = ++canvasRequest;
  try {
    const { canvas } = await engine({ command: 'applyTimelineSettings', timelineId: timeline.id, preview: true });
    if (request === canvasRequest) $('settingAspect').textContent = canvas.aspectRatioLabel;
  } catch (error) {
    console.error('canvas settings', error);
  }
}

function applyCanvasSettings(change) {
  return runEdit({ command: 'applyTimelineSettings', ...change });
}

async function showCanvasMenu(items) {
  const { Menu, PredefinedMenuItem } = window.__TAURI__.menu;
  const built = [];
  for (const item of items) built.push(item === '-' ? await PredefinedMenuItem.new({ item: 'Separator' }) : item);
  (await Menu.new({ items: built })).popup();
}

$('settingResolution').onclick = () => {
  if (!timeline) return;
  const short = Math.min(timeline.width, timeline.height);
  showCanvasMenu(Preferences.catalog().qualityPresets.map((preset) => ({
    text: preset.label, checked: preset.shortEdge === short,
    action: () => applyCanvasSettings({ quality: preset.label }),
  })));
};

$('settingFps').onclick = () => {
  if (!timeline) return;
  showCanvasMenu(Preferences.catalog().frameRates.map((fps) => ({
    text: `${fps} fps`, checked: fps === timeline.fps, action: () => applyCanvasSettings({ fps }),
  })));
};

$('settingAspect').onclick = () => {
  if (!timeline) return;
  showCanvasMenu([
    ...Preferences.catalog().aspectPresets.map((preset) => ({
      text: preset.label, checked: preset.width === timeline.width && preset.height === timeline.height,
      action: () => applyCanvasSettings({ width: preset.width, height: preset.height }),
    })),
    '-',
    { text: 'Custom…', action: openCustomAspectSheet },
  ]);
};

// MARK: Custom aspect ratio

let customAspect = null;

function openCustomAspectSheet() {
  if (!timeline) return;
  const [horizontal, vertical] = $('settingAspect').textContent.split(':');
  customAspect = { timelineId: timeline.id, width: timeline.width, height: timeline.height, horizontal: horizontal ?? '', vertical: vertical ?? '', resolution: null };
  $('aspectWidth').value = customAspect.horizontal;
  $('aspectHeight').value = customAspect.vertical;
  $('customAspectSheet').hidden = false;
  $('aspectWidth').focus();
  $('aspectWidth').select();
  validateCustomAspect();
}

function closeCustomAspectSheet() {
  customAspect = null;
  $('customAspectSheet').hidden = true;
}

function customAspectChanged() {
  return $('aspectWidth').value !== customAspect.horizontal || $('aspectHeight').value !== customAspect.vertical;
}

/// As on the Mac: the sheet refuses when the timeline changed under it, and shows the size or why the ratio is refused.
async function validateCustomAspect() {
  const sheet = customAspect;
  if (!sheet) return;
  const stale = !timeline || timeline.id !== sheet.timelineId || timeline.width !== sheet.width || timeline.height !== sheet.height;
  let resolution = null, message = '';
  if (stale) {
    message = 'The timeline settings changed. Close this sheet and try again.';
  } else if (!customAspectChanged()) {
    resolution = { width: sheet.width, height: sheet.height };
  } else {
    try {
      const { canvas } = await engine({
        command: 'applyTimelineSettings', timelineId: sheet.timelineId, preview: true,
        aspectRatio: `${$('aspectWidth').value}:${$('aspectHeight').value}`,
      });
      resolution = canvas;
    } catch (error) {
      message = error.message.replace(/^[a-z_]+: /, '');
    }
  }
  if (customAspect !== sheet) return;
  sheet.resolution = resolution;
  $('aspectResolution').hidden = !resolution;
  $('aspectResolutionValue').textContent = resolution ? `${resolution.width} × ${resolution.height}` : '';
  $('aspectMessage').textContent = message;
  $('aspectApply').disabled = !resolution || !customAspectChanged();
}

async function applyCustomAspect() {
  const sheet = customAspect;
  if (!sheet?.resolution || !customAspectChanged()) return;
  closeCustomAspectSheet();
  await applyCanvasSettings({ width: sheet.resolution.width, height: sheet.resolution.height });
}

$('aspectWidth').oninput = validateCustomAspect;
$('aspectHeight').oninput = validateCustomAspect;
$('aspectCancel').onclick = closeCustomAspectSheet;
$('aspectApply').onclick = applyCustomAspect;
$('customAspectSheet').onkeydown = (e) => {
  if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeCustomAspectSheet(); }
  if (e.key === 'Enter') { e.preventDefault(); e.stopPropagation(); applyCustomAspect(); }
};
