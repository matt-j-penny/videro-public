// Audio tab, as the Mac's AudioPanelTab: Silence Detection. The engine owns the Minimum Pause and Speech Padding, which
// the agent's remove_silence also defaults to, and reads only speech already analyzed; files it lists as pending are
// analyzed here in the background, one at a time. Remove is the engine's removeDeadAir, remove_silence's rules as one undo step.

const MARK_DEAD_AIR_KEY = 'markDeadAir';
const MINIMUM_PAUSE_STEP = 0.05;
const SPEECH_PADDING_STEP = 0.025;

const silence = {
  reply: null, byClip: new Map(), seq: 0,
  change: null, again: false, busy: false, settled: Promise.resolve(),
  queue: [], analyzing: null, failed: new Set(), modelMissing: false,
  updaters: [],
};

const audioVisible = () => !$('audioSection').hidden;
const markingDeadAir = () => Preferences.get(MARK_DEAD_AIR_KEY, true);

// MARK: Lifecycle

function audioProjectOpened() {
  Object.assign(silence, { reply: null, byClip: new Map(), change: null, queue: [], modelMissing: false });
  silence.failed.clear();
  silence.seq++;
}

function showAudioTab() {
  if (!$('audioBody').childElementCount) buildAudioTab();
  renderAudio();
}

/// After an edit or a timeline switch: the dead air is measured again on the timeline as it now is.
function audioTimelineChanged() {
  refreshSilence();
}

// MARK: Engine

/// Asks the engine for the timeline's dead air, applying `change` to its settings first. Requests run one at a
/// time so settings arrive in order; calls made meanwhile coalesce into one more request.
function refreshSilence(change) {
  if (change) silence.change = { ...silence.change, ...change };
  silence.again = true;
  if (!silence.busy) silence.settled = runSilenceRequests();
  return silence.settled;
}

async function runSilenceRequests() {
  silence.busy = true;
  try {
    while (silence.again && timeline) {
      silence.again = false;
      const seq = silence.seq, timelineId = timeline.id, change = silence.change;
      silence.change = null;
      try {
        const reply = (await engine({ command: 'silenceDetection', timelineId, ...change })).silence;
        if (seq !== silence.seq || timeline?.id !== timelineId) continue;
        silence.reply = { timelineId, ...reply };
        silence.byClip = new Map(reply.clips.map((c) => [c.clipId, c]));
        queueSpeechAnalysis(reply.pendingPaths);
      } catch (error) {
        if (seq === silence.seq) toast(engineMessage(error), true);
      }
      drawTimeline();
      renderAudio();
    }
  } finally {
    silence.busy = false;
  }
}

// MARK: Background speech analysis

function queueSpeechAnalysis(paths) {
  for (const path of paths) {
    if (!silence.failed.has(path) && !silence.queue.includes(path) && silence.analyzing !== path) silence.queue.push(path);
  }
  pumpSpeechAnalysis();
}

async function pumpSpeechAnalysis() {
  if (silence.analyzing || silence.modelMissing || !silence.queue.length) return;
  const seq = silence.seq, path = silence.queue.shift();
  silence.analyzing = path;
  renderAudio();
  try {
    await invoke('analyze_speech', { path });
  } catch (error) {
    if (String(error).startsWith('model_not_installed')) {
      silence.modelMissing = true;
      silence.queue = [];
    } else if (seq === silence.seq) {
      silence.failed.add(path);
    }
  }
  // The engine takes the result before the next file can push it out of the app's analysis cache.
  if (seq === silence.seq && !silence.modelMissing) {
    await refreshSilence();
    if (seq === silence.seq && silence.reply?.pendingPaths.includes(path)) silence.failed.add(path);
  }
  silence.analyzing = null;
  renderAudio();
  pumpSpeechAnalysis();
}

speechModel.listeners.push(() => {
  if (silence.modelMissing && !speechModel.status) {
    silence.modelMissing = false;
    refreshSilence();
  }
  if (audioVisible()) renderAudio();
});

// MARK: Timeline marks

/// The clip's dead air in timeline frames while Mark Silence is on; none from a reply measured before the clip last moved.
function markedDeadAir(clip) {
  if (!markingDeadAir() || silence.reply?.timelineId !== timeline?.id) return null;
  const found = silence.byClip.get(clip.id);
  return found && found.startFrame === clip.startFrame && found.durationFrames === clip.durationFrames ? found.ranges : null;
}

// MARK: Building

function buildAudioTab() {
  const root = $('audioBody');
  silence.updaters = [];
  const [, body] = textGroup(root, 'Silence Detection', false);

  const mark = inspectorRow(body, 'Mark Silence', () => Preferences.set(MARK_DEAD_AIR_KEY, false));
  mark.previousElementSibling.title = 'Speech is detected on-device in the background. Dims quiet, speech-free spans on timeline waveforms.';
  const markSwitch = element('input', 'switch');
  markSwitch.type = 'checkbox';
  markSwitch.title = 'Mark Silence';
  markSwitch.addEventListener('change', () => Preferences.set(MARK_DEAD_AIR_KEY, markSwitch.checked));
  mark.append(markSwitch);
  silence.updaters.push(() => { markSwitch.checked = markingDeadAir(); });

  const progress = element('div', 'audio-progress');
  const progressText = element('span');
  progress.append(element('span', 'library-spinner'), progressText);
  body.append(progress);
  silence.updaters.push(() => {
    const count = silence.queue.length + (silence.analyzing ? 1 : 0);
    progress.hidden = count === 0;
    progressText.textContent = count === 1 ? 'Detecting speech…' : `Detecting speech in ${count} files…`;
  });

  const model = element('div', 'audio-model');
  body.append(model);
  silence.updaters.push(() => {
    model.hidden = !silence.modelMissing;
    if (model.hidden) return;
    const state = speechModel.status?.state;
    const note = state === 'downloading' || state === 'failed' ? speechModelNote() : 'Silence detection needs the on-device speech model (490 MB).';
    const button = speechModel.status ? speechModelButton() : element('button', 'capsule small prominent', 'Download');
    if (!speechModel.status) button.onclick = downloadSpeechModel;
    model.replaceChildren(element('span', 'audio-note', note), button);
  });

  silenceDurationRow(body, 'Minimum Pause', 'minimumPauseSeconds', 'minimumPauseRange', 'defaultMinimumPauseSeconds', MINIMUM_PAUSE_STEP,
    'Ignores speech-free pauses shorter than this.');
  silenceDurationRow(body, 'Speech Padding', 'speechPaddingSeconds', 'speechPaddingRange', 'defaultSpeechPaddingSeconds', SPEECH_PADDING_STEP,
    'Keeps this much audio before and after detected speech.');

  const actions = element('div', 'audio-actions');
  const count = element('span', 'audio-count');
  const remove = element('button', 'capsule small', 'Remove');
  remove.title = 'Ripple-deletes every silent section; downstream clips close the gaps.';
  remove.onclick = removeDeadAir;
  actions.append(count, remove);
  body.append(actions);
  silence.updaters.push(() => {
    const sections = silence.reply?.timelineId === timeline?.id ? silence.reply.sectionCount : 0;
    count.textContent = sections > 0 ? String(sections) : '';
    remove.disabled = sections === 0;
  });
}

/// A millisecond field whose drags snap to `step` seconds, as the Mac's ScrubbableNumberField.
function silenceDurationRow(body, label, key, rangeKey, defaultKey, step, help) {
  const controls = inspectorRow(body, label, () => refreshSilence({ [key]: silence.reply?.[defaultKey] }));
  controls.previousElementSibling.title = help;
  const range = () => silence.reply?.[rangeKey] ?? [0, 0];
  const update = scrubField(controls, { min: () => range()[0], max: () => range()[1], scale: 1000, step: 10, unit: 'ms' },
    (value, live) => refreshSilence({ [key]: live ? Math.round(value / step) * step : value }));
  silence.updaters.push(() => update(silence.reply ? [silence.reply[key]] : []));
}

function renderAudio() {
  if (!audioVisible() || !$('audioBody').childElementCount) return;
  for (const update of silence.updaters) update();
}

Preferences.onChange((key) => { if (key === MARK_DEAD_AIR_KEY) renderAudio(); });

// MARK: Remove

async function removeDeadAir() {
  await silence.settled;
  const response = await runEdit({ command: 'removeDeadAir' });
  if (response?.message) toast(response.message, true);
}
