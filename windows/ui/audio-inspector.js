// Audio inspector tab's Levels group, as the Mac's AudioTab: volume with its keyframes, and fade in and out.
// Enhance (Denoise) runs an on-device Mac model and has no Windows counterpart.

const audioUI = { clipIds: [], updaters: [] };

(function buildLevels() {
  const body = $('levelsGroup').querySelector('.group-body');
  const cancel = () => inspectorCancel(audioUI.clipIds);
  const range = (key, index) => () => propertyRanges[key][index];
  const send = (property) => (value, live) => setClipProperty(audioUI.clipIds, property, { value }, live);
  const reset = (property) => () => setClipProperty(audioUI.clipIds, property, { reset: true }, false);

  const volume = inspectorRow(body, 'Volume', reset('volume'));
  const volumeField = scrubField(volume, { min: range('volumeDb', 0), max: range('volumeDb', 1), digits: 1, step: 0.3, unit: 'dB' },
    send('volume'), cancel);
  const volumeKeyframes = keyframeStrip(volume, 'volume');
  audioUI.updaters.push((values) => {
    volumeField(values.map((v) => v.volumeDb));
    volumeKeyframes(values);
    volume.closest('.row').querySelector('.number-field').classList.toggle('animated', values.some((v) => v.animated.includes('volume')));
  });

  for (const [label, property] of [['Fade In', 'fadeIn'], ['Fade Out', 'fadeOut']]) {
    const row = inspectorRow(body, label, reset(property));
    const field = scrubField(row, { min: () => 0, max: range('fade', 1), digits: 2, step: 0.02, unit: 's' }, send(property), cancel);
    audioUI.updaters.push((values) => field(values.map((v) => v[property])));
  }
})();

/// Called from showInspector with the audio clips' clipProperties values.
function syncAudioInspector(values) {
  audioUI.clipIds = values.map((v) => v.clipId);
  for (const row of $('levelsGroup').querySelectorAll('.row')) row.hidden = values.length === 0;
  if (values.length) for (const update of audioUI.updaters) update(values);
}
