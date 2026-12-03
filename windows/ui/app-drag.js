// Drags inside the window and file drops from Explorer. Tauri's native file drop turns off HTML5 drag and drop
// on Windows, so every drag goes through here. The innermost registered target under the pointer that accepts
// the payload gets it, so nested targets never shadow each other.

const appDrag = (() => {
  const DRAG_THRESHOLD = 4;
  const targets = [];
  let session = null;

  /// `accepts(payload, el)` says whether `el` takes the payload; `over(e, payload, el)` and `drop(e, payload, el)`
  /// get pointer-like events with clientX, clientY and ctrlKey; `leave(el)` clears any highlight.
  function target(selector, handlers) {
    targets.push({ selector, ...handlers });
  }

  function resolve(x, y, payload) {
    for (let el = document.elementFromPoint(x, y); el; el = el.parentElement) {
      for (const t of targets) {
        if (el.matches(t.selector) && (t.accepts?.(payload, el) ?? true)) return { t, el };
      }
    }
    return null;
  }

  function update(e, payload, state) {
    const hit = resolve(e.clientX, e.clientY, payload);
    if (state.hit && (state.hit.el !== hit?.el || state.hit.t !== hit?.t)) state.hit.t.leave?.(state.hit.el);
    state.hit = hit;
    hit?.t.over?.(e, payload, hit.el);
    document.body.classList.toggle('drag-refused', !hit);
  }

  function finish(e, payload, state) {
    state.hit?.t.leave?.(state.hit.el);
    document.body.classList.remove('drag-refused');
    if (e && state.hit) state.hit.t.drop?.(e, payload, state.hit.el);
  }

  /// Call from pointerdown: the drag starts once the pointer moves a few pixels, so clicks still work.
  /// `payload()` is read when it starts; `label` is the ghost's text.
  function begin(down, payload, label) {
    if (down.button !== 0) return;
    const start = { x: down.clientX, y: down.clientY };
    const move = (e) => {
      if (!session) {
        if (Math.hypot(e.clientX - start.x, e.clientY - start.y) < DRAG_THRESHOLD) return;
        const ghost = document.createElement('div');
        ghost.className = 'drag-ghost';
        ghost.textContent = typeof label === 'function' ? label() : label;
        document.body.append(ghost);
        session = { payload: payload(), ghost, hit: null };
        closeMenu();
      }
      session.ghost.style.transform = `translate(${e.clientX + 12}px, ${e.clientY + 12}px)`;
      session.last = e;
      update(e, session.payload, session);
    };
    const key = (e) => {
      if (!session) return;
      if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); end(null); return; }
      // Ctrl changes ripple insert mid-drag; replay the last position with the new modifier.
      if (e.key === 'Control' && session.last) update(Object.assign(pointerLike(session.last), { ctrlKey: e.type === 'keydown' }), session.payload, session);
    };
    const up = (e) => end(e);
    const end = (e) => {
      removeEventListener('pointermove', move, true);
      removeEventListener('pointerup', up, true);
      removeEventListener('keydown', key, true);
      removeEventListener('keyup', key, true);
      if (!session) return;
      const s = session;
      session = null;
      s.ghost.remove();
      finish(e, s.payload, s);
      clickSuppressedUntil = performance.now() + 100;
    };
    addEventListener('pointermove', move, true);
    addEventListener('pointerup', up, true);
    addEventListener('keydown', key, true);
    addEventListener('keyup', key, true);
  }

  // The click that ends a drag must not also select what it was dropped on.
  let clickSuppressedUntil = 0;
  addEventListener('click', (e) => { if (performance.now() < clickSuppressedUntil) e.stopPropagation(); }, true);

  const pointerLike = (e) => ({ clientX: e.clientX, clientY: e.clientY, ctrlKey: e.ctrlKey, metaKey: e.metaKey, shiftKey: e.shiftKey });

  // Files from Explorer arrive as { files: [paths] } at physical pixel positions.
  const fileDrop = { hit: null };
  window.__TAURI__.webview.getCurrentWebview().onDragDropEvent(({ payload: event }) => {
    if (event.type === 'leave') { finish(null, null, fileDrop); fileDrop.hit = null; fileDrop.files = null; return; }
    if (event.paths) fileDrop.files = event.paths;
    if (!fileDrop.files?.length) return;
    const e = { clientX: event.position.x / devicePixelRatio, clientY: event.position.y / devicePixelRatio, ctrlKey: false };
    const payload = { files: fileDrop.files };
    if (event.type === 'drop') { update(e, payload, fileDrop); finish(e, payload, fileDrop); fileDrop.hit = null; fileDrop.files = null; return; }
    update(e, payload, fileDrop);
  });

  return { target, begin };
})();
