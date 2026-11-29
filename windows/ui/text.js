// Draws a text layer the way the Mac TextFrameRenderer lays it out: wrapped in the clip box, centred vertically,
// sizes scaled from a 1080-pixel reference height. Styles arrive from the engine already keyframed and font-scaled.

const REFERENCE_CANVAS_HEIGHT = 1080;
const LINE_HEIGHT = 1.2;
const FONT_WEIGHTS = {
  thin: 100, ultralight: 200, extralight: 200, light: 300, regular: 400, book: 400, roman: 400, medium: 500,
  semibold: 600, demibold: 600, bold: 700, extrabold: 800, heavy: 800, black: 900,
};
// Mac system fonts a project may name, and what stands in for them elsewhere.
const SYSTEM_FONT_FALLBACKS = {
  Helvetica: '"Helvetica Neue", Helvetica, Arial',
  HelveticaNeue: '"Helvetica Neue", Helvetica, Arial',
  Arial: 'Arial',
  Menlo: 'Menlo, Consolas, "Cascadia Mono", monospace',
  Courier: '"Courier New", Courier, monospace',
  Georgia: 'Georgia, serif',
  Times: '"Times New Roman", Times, serif',
  Futura: 'Futura, "Century Gothic", sans-serif',
  Avenir: 'Avenir, "Segoe UI", sans-serif',
  AvenirNext: '"Avenir Next", Avenir, "Segoe UI", sans-serif',
};

function cssFont(style, sizePx) {
  const [family, variant = ''] = style.fontName.split('-');
  const condensed = /condensed/i.test(variant);
  const named = FONT_WEIGHTS[variant.replace(/italic|oblique|condensed/gi, '').toLowerCase() || 'regular'] ?? 400;
  // The Mac sets the bold and italic traits from the flags, so SemiBold and heavier fall to Regular without isBold.
  const isBoldFace = named >= 600;
  const weight = style.isBold ? (isBoldFace ? named : 700) : (isBoldFace ? 400 : named);
  const families = [`"${family}"`, SYSTEM_FONT_FALLBACKS[family], 'system-ui', 'sans-serif'].filter(Boolean).join(', ');
  return `${style.isItalic ? 'italic ' : ''}${condensed ? 'condensed ' : ''}${weight} ${sizePx}px ${families}`;
}

function rgba({ r, g, b, a }) {
  return `rgba(${Math.round(r * 255)}, ${Math.round(g * 255)}, ${Math.round(b * 255)}, ${a})`;
}

function wrapLines(ctx, content, maxWidth) {
  const lines = [];
  for (const paragraph of content.split('\n')) {
    let line = '';
    for (const word of paragraph.split(/(\s+)/)) {
      const candidate = line + word;
      if (line.trim() && ctx.measureText(candidate.trimEnd()).width > maxWidth) {
        lines.push(line.trimEnd());
        line = word.trimStart();
      } else {
        line = candidate;
      }
    }
    lines.push(line.trimEnd());
  }
  return lines;
}

/// The CSS font a text layer draws with on a canvas `canvasHeight` pixels tall.
function textLayerFont(text, canvasHeight) {
  return cssFont(text.style, text.style.fontSize * canvasHeight / REFERENCE_CANVAS_HEIGHT);
}

/// Draws `text` centred on the origin inside a `w`×`h` box, for a canvas `canvasHeight` pixels tall.
function drawTextLayer(ctx, text, w, h, canvasHeight) {
  const style = text.style;
  const scale = canvasHeight / REFERENCE_CANVAS_HEIGHT;
  const size = style.fontSize * scale;
  let box = { x: -w / 2, y: -h / 2, w, h };

  if (style.background.enabled) {
    const bg = style.background;
    ctx.save();
    ctx.beginPath();
    ctx.roundRect(box.x + bg.offsetX * scale, box.y + bg.offsetY * scale, box.w, box.h, Math.max(0, bg.cornerRadius * scale));
    ctx.fillStyle = rgba(bg.color);
    ctx.fill();
    if (bg.outlineWidth > 0 && bg.outlineColor.a > 0) {
      ctx.lineWidth = bg.outlineWidth * scale;
      ctx.strokeStyle = rgba(bg.outlineColor);
      ctx.stroke();
    }
    ctx.restore();
    const dx = Math.max(0, bg.paddingX * scale), dy = Math.max(0, bg.paddingY * scale);
    if (box.w - dx * 2 >= 1 && box.h - dy * 2 >= 1) box = { x: box.x + dx, y: box.y + dy, w: box.w - dx * 2, h: box.h - dy * 2 };
  }
  if (!text.content) return;

  const font = textLayerFont(text, canvasHeight);
  // Canvas text never triggers an @font-face load; ask for it, and the editor repaints on `loadingdone`.
  if (!document.fonts.check(font, text.content)) document.fonts.load(font, text.content);
  ctx.save();
  ctx.font = font;
  ctx.letterSpacing = `${style.tracking * scale}px`;
  ctx.textBaseline = 'middle';
  const widthScale = style.widthScale || 1, heightScale = style.heightScale || 1;
  ctx.scale(widthScale, heightScale);
  const local = { x: box.x / widthScale, y: box.y / heightScale, w: box.w / widthScale, h: box.h / heightScale };
  const lines = wrapLines(ctx, text.content, local.w);
  const lineHeight = size * LINE_HEIGHT + style.lineSpacing * scale;
  const total = lines.length * lineHeight - style.lineSpacing * scale;
  const firstY = local.y + (local.h - total) / 2 + size * LINE_HEIGHT / 2;
  const align = style.alignment;
  ctx.textAlign = align === 'left' ? 'left' : align === 'right' ? 'right' : 'center';
  const x = align === 'left' ? local.x : align === 'right' ? local.x + local.w : local.x + local.w / 2;

  if (style.shadow.enabled) {
    ctx.shadowColor = rgba(style.shadow.color);
    ctx.shadowBlur = Math.max(0, style.shadow.blur * scale);
    ctx.shadowOffsetX = style.shadow.offsetX * scale;
    ctx.shadowOffsetY = style.shadow.offsetY * scale;
  }
  const outlined = style.border.enabled && style.border.width > 0;
  lines.forEach((line, i) => {
    const y = firstY + i * lineHeight;
    if (outlined) {
      ctx.lineJoin = 'round';
      ctx.lineWidth = style.border.width * 2 * scale;
      ctx.strokeStyle = rgba(style.border.color);
      ctx.strokeText(line, x, y);
      ctx.shadowColor = 'transparent';
    }
    ctx.fillStyle = rgba(style.color);
    ctx.fillText(line, x, y);
    const decorations = [style.isUnderlined && size * 0.42, style.isStruckThrough && 0, style.isOverlined && -size * 0.42];
    if (decorations.some((d) => d !== false)) {
      const width = ctx.measureText(line).width;
      const left = align === 'left' ? x : align === 'right' ? x - width : x - width / 2;
      for (const offset of decorations) {
        if (offset !== false) ctx.fillRect(left, y + offset - size * 0.03, width, Math.max(1, size * 0.06));
      }
    }
  });
  ctx.restore();
}
