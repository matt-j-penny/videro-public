// WebGL2 compositor for the preview and export: each layer runs the Mac's FrameRenderer pipeline,
// crop → effects → masks → edge rounding → transform → opacity and blend, with the Mac's kernel math
// (Metal/*.metal) and Core Image's filter math ported to GLSL. Values stay Rec. 709 encoded, as the
// Mac's compositor runs with no working color space. Textures hold rows top first.

const LookGL = (() => {
  const LUMA = 'vec3(0.2126, 0.7152, 0.0722)';
  const VERTEX = `#version 300 es
  const vec2 P[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
  out vec2 uv;
  void main() { gl_Position = vec4(P[gl_VertexID], 0.0, 1.0); uv = P[gl_VertexID] * 0.5 + 0.5; }`;
  const HEADER = `#version 300 es
  precision highp float;
  precision highp sampler3D;
  in vec2 uv; out vec4 o;
  uniform sampler2D src;
  uniform vec2 size;      // output size in texels
  uniform vec2 srcScale;  // texture texels per source pixel
  const vec3 LUMA = ${LUMA};
  vec4 px() { return texture(src, uv); }
  vec2 sourcePx() { return gl_FragCoord.xy / srcScale; }
  vec2 extentPx() { return size / srcScale; }
  `;

  // Per-pixel color passes: `p` is the straight-alpha pixel; each returns the new pixel.
  const COLOR = {
    'color.exposure': `uniform float ev;
      vec3 toLinear(vec3 c) { vec3 a = abs(c); return sign(c) * mix(a / 12.92, pow((a + 0.055) / 1.055, vec3(2.4)), step(0.04045, a)); }
      vec3 toSRGB(vec3 c) { vec3 a = abs(c); return sign(c) * mix(a * 12.92, 1.055 * pow(a, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, a)); }
      vec4 apply(vec4 p) { return vec4(toSRGB(toLinear(p.rgb) * exp2(ev)), p.a); }`,
    'color.contrast': `uniform float amount;
      vec4 apply(vec4 p) { return vec4((p.rgb - 0.5) * amount + 0.5, p.a); }`,
    'color.saturation': `uniform float amount;
      vec4 apply(vec4 p) { float l = dot(p.rgb, vec3(0.2125, 0.7154, 0.0721)); return vec4(mix(vec3(l), p.rgb, amount), p.a); }`,
    'color.temperature': `uniform mat3 matrix;
      vec4 apply(vec4 p) { return vec4(matrix * p.rgb, p.a); }`,
    'color.highlightsShadows': `uniform float highlights; uniform float shadows;
      vec4 apply(vec4 p) {
        float y = dot(clamp(p.rgb, 0.0, 1.0), LUMA);
        float hi = y * y * y, lo = (1.0 - y) * (1.0 - y) * (1.0 - y);
        return vec4(clamp(p.rgb + (highlights * hi + shadows * lo) * 0.5, 0.0, 1.0), p.a);
      }`,
    'color.blacksWhites': `uniform float blacks; uniform float whites;
      vec4 apply(vec4 p) { float bp = -blacks * 0.4, wp = 1.0 - whites * 0.4; return vec4(clamp((p.rgb - bp) / max(0.05, wp - bp), 0.0, 1.0), p.a); }`,
    // ponytail: approximates CIVibrance (saturation-weighted, skin-protecting); Core Image's exact curve isn't published.
    'color.vibrance': `uniform float amount;
      vec4 apply(vec4 p) {
        vec3 c = p.rgb; float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        float avg = (c.r + c.g + c.b) / 3.0, sat = mx - mn;
        float hue = 0.0;
        if (sat > 1e-5) {
          if (mx == c.r) hue = (c.g - c.b) / sat; else if (mx == c.g) hue = (c.b - c.r) / sat + 2.0; else hue = (c.r - c.g) / sat + 4.0;
          hue = fract(hue / 6.0);
        }
        float skin = 1.0 - smoothstep(0.03, 0.09, abs(hue - 0.07));
        float s = amount < 0.0 ? 1.0 + amount * mix(0.6 + 0.25 * sat, 0.25, skin)
                               : 1.0 + amount * (1.0 - sat) * mix(1.2, 0.15, skin);
        vec3 v = mix(vec3(avg), c, s);
        return vec4(amount > 0.0 ? clamp(v, 0.0, max(1.0, mx)) : v, p.a);
      }`,
    'color.wheels': `uniform vec3 lift; uniform vec3 gain; uniform vec3 invGamma;
      vec4 apply(vec4 p) { vec3 lit = max(p.rgb * (1.0 - lift) + lift, vec3(0.0)) * gain; return vec4(clamp(pow(lit, invGamma), 0.0, 1.0), p.a); }`,
    'color.curves': `uniform sampler2D table;
      vec4 row(float x, int r) { float i = clamp(x * 256.0 - 0.5, 0.0, 255.0); float f = fract(i);
        return mix(texelFetch(table, ivec2(int(floor(i)), r), 0), texelFetch(table, ivec2(min(255, int(floor(i)) + 1), r), 0), f); }
      vec4 apply(vec4 p) {
        vec3 rgb = clamp(p.rgb, 0.0, 1.0);
        float y = dot(rgb, LUMA);
        float yp = row(y, 1).r;
        rgb = y > 1e-4 ? rgb * min(yp / y, 8.0) : vec3(yp);
        return vec4(row(rgb.r, 0).r, row(rgb.g, 0).g, row(rgb.b, 0).b, p.a);
      }`,
    'color.hueCurves': `uniform sampler2D table;
      vec3 rgb2hsv(vec3 c) {
        vec4 K = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
        vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
        vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));
        float d = q.x - min(q.w, q.y);
        return vec3(abs(q.z + (q.w - q.y) / (6.0 * d + 1e-10)), d / (q.x + 1e-10), q.x);
      }
      vec3 hsv2rgb(vec3 c) { vec4 K = vec4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0); vec3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www); return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y); }
      vec4 apply(vec4 p) {
        vec3 hsv = rgb2hsv(clamp(p.rgb, 0.0, 1.0));
        float i = clamp(hsv.x * 256.0 - 0.5, 0.0, 255.0);
        vec4 L = mix(texelFetch(table, ivec2(int(floor(i)), 0), 0), texelFetch(table, ivec2(min(255, int(floor(i)) + 1), 0), 0), fract(i));
        float gate = smoothstep(0.04, 0.18, hsv.y);
        return vec4(hsv2rgb(vec3(fract(hsv.x + L.r * gate), clamp(hsv.y * (1.0 + L.g * gate), 0.0, 1.0), clamp(hsv.z + L.b * gate, 0.0, 1.0))), p.a);
      }`,
    'color.lut': `uniform sampler3D cube; uniform float n; uniform float intensity;
      vec3 at(vec3 i) { return texelFetch(cube, ivec3(i), 0).rgb; }
      vec4 apply(vec4 s) {
        vec3 p = clamp(s.rgb, 0.0, 1.0) * (n - 1.0);
        vec3 b0 = clamp(floor(p), 0.0, n - 2.0), f = p - b0, o;
        vec3 c000 = at(b0), c111 = at(b0 + 1.0);
        if (f.r >= f.g) {
          if (f.g >= f.b) o = (1.0 - f.r) * c000 + (f.r - f.g) * at(b0 + vec3(1, 0, 0)) + (f.g - f.b) * at(b0 + vec3(1, 1, 0)) + f.b * c111;
          else if (f.r >= f.b) o = (1.0 - f.r) * c000 + (f.r - f.b) * at(b0 + vec3(1, 0, 0)) + (f.b - f.g) * at(b0 + vec3(1, 0, 1)) + f.g * c111;
          else o = (1.0 - f.b) * c000 + (f.b - f.r) * at(b0 + vec3(0, 0, 1)) + (f.r - f.g) * at(b0 + vec3(1, 0, 1)) + f.g * c111;
        } else {
          if (f.b >= f.g) o = (1.0 - f.b) * c000 + (f.b - f.g) * at(b0 + vec3(0, 0, 1)) + (f.g - f.r) * at(b0 + vec3(0, 1, 1)) + f.r * c111;
          else if (f.b >= f.r) o = (1.0 - f.g) * c000 + (f.g - f.b) * at(b0 + vec3(0, 1, 0)) + (f.b - f.r) * at(b0 + vec3(0, 1, 1)) + f.r * c111;
          else o = (1.0 - f.g) * c000 + (f.g - f.r) * at(b0 + vec3(0, 1, 0)) + (f.r - f.b) * at(b0 + vec3(1, 1, 0)) + f.b * c111;
        }
        return vec4(mix(s.rgb, o, intensity), s.a);
      }`,
    'key.chroma': `uniform float keyHue; uniform float tolerance; uniform float softness; uniform float spill;
      vec4 apply(vec4 s) {
        vec3 rgb = s.rgb; float mx = max(rgb.r, max(rgb.g, rgb.b)), mn = min(rgb.r, min(rgb.g, rgb.b)), dd = mx - mn;
        float sat = mx <= 1e-5 ? 0.0 : dd / mx, hue = 0.0;
        if (dd > 1e-5) {
          if (mx == rgb.r) hue = (rgb.g - rgb.b) / dd; else if (mx == rgb.g) hue = (rgb.b - rgb.r) / dd + 2.0; else hue = (rgb.r - rgb.g) / dd + 4.0;
          hue = fract(hue / 6.0);
        }
        float hd = abs(hue - keyHue); hd = min(hd, 1.0 - hd);
        float inner = tolerance * 0.25;
        float key = (1.0 - smoothstep(inner, inner + softness * 0.3 + 0.02, hd)) * smoothstep(0.12, 0.32, sat) * smoothstep(0.04, 0.12, dd);
        rgb = mix(rgb, vec3(dot(rgb, LUMA)), spill * key);
        return vec4(rgb, s.a * (1.0 - key));
      }`,
    'stylize.invert': `vec4 apply(vec4 p) { return vec4(1.0 - p.rgb, p.a); }`,
    'stylize.grain': `uniform float amount; uniform float grainSize; uniform float frame; uniform vec2 origin;
      float hash13(vec3 p3) { p3 = fract(p3 * 0.1031); p3 += dot(p3, p3.zyx + 31.32); return fract((p3.x + p3.y) * p3.z); }
      vec4 apply(vec4 s) {
        vec2 co = floor(origin + sourcePx()) / max(grainSize, 0.5);
        float n = hash13(vec3(co, frame)) - 0.5, y = dot(s.rgb, LUMA);
        return vec4(clamp(s.rgb + n * amount * 0.35 * 4.0 * y * (1.0 - y), 0.0, 1.0), s.a);
      }`,
    'stylize.vignette': `uniform float amount; uniform float midpoint; uniform float roundness; uniform float feather;
      vec4 apply(vec4 s) {
        vec2 d = (gl_FragCoord.xy - size * 0.5) / max(size * 0.5, vec2(1.0));
        float p = mix(6.0, 2.0, (roundness + 1.0) * 0.5);
        float dist = pow(pow(abs(d.x), p) + pow(abs(d.y), p), 1.0 / p);
        return vec4(clamp(s.rgb * (1.0 + amount * smoothstep(midpoint, midpoint + feather * 1.5 + 0.05, dist)), 0.0, 1.0), s.a);
      }`,
    'glow.bright': `uniform float threshold; uniform float warmth;
      vec4 apply(vec4 s) { vec3 hi = s.rgb * smoothstep(threshold, 1.0, dot(s.rgb, LUMA)); return vec4(mix(hi, hi * vec3(1.0, 0.7, 0.45), warmth), s.a); }`,
  };

  // Passes that read a second, blurred image of the layer.
  const WITH_BLUR = {
    'stylize.glow': `uniform float intensity;
      vec4 apply(vec4 s, vec4 b) { vec3 g = clamp(b.rgb * intensity, 0.0, 1.0); return vec4(1.0 - (1.0 - s.rgb) * (1.0 - g), s.a); }`,
    'detail.clarity': `uniform float clarity; uniform float dehaze;
      vec4 apply(vec4 s, vec4 bl) {
        vec3 b = bl.rgb, rgb = s.rgb + (s.rgb - b) * clarity;
        if (dehaze != 0.0) {
          float w = dehaze * (0.5 + 0.5 * smoothstep(0.05, 0.5, min(s.r, min(s.g, s.b))));
          rgb += (s.rgb - b) * (w * 0.6);
          rgb = mix(vec3(0.45), rgb, 1.0 + w * 0.45);
          rgb = mix(vec3(dot(rgb, LUMA)), rgb, 1.0 + w * 0.5);
        }
        return vec4(clamp(rgb, 0.0, 1.0), s.a);
      }`,
    'blur.sharpen': `uniform float amount;
      vec4 apply(vec4 s, vec4 b) { return vec4(s.rgb + amount * (dot(s.rgb, LUMA) - dot(b.rgb, LUMA)), s.a); }`,
    // ponytail: approximates CINoiseReduction with a luma-thresholded blend toward the blur, then its 0.4 luma sharpen.
    'blur.noiseReduction': `uniform float level;
      vec4 apply(vec4 s, vec4 b) {
        float d = abs(dot(s.rgb, LUMA) - dot(b.rgb, LUMA));
        return vec4(mix(s.rgb, b.rgb, 1.0 - smoothstep(level, level * 2.0 + 1e-4, d)), s.a);
      }`,
    'mask.mix': `uniform sampler2D matte; uniform bool cutOut;
      vec4 apply(vec4 s, vec4 inside) {
        float m = texture(matte, uv).r;
        vec4 mixed = mix(s, inside, m);
        if (cutOut) mixed.a *= m;
        return mixed;
      }`,
  };

  const SPECIAL = {
    blur: `uniform vec2 dir; uniform float sigma;
      void main() {
        int r = int(ceil(sigma * 3.0)); vec2 step = dir / size; vec4 sum = vec4(0.0); float total = 0.0;
        for (int i = -r; i <= r; i++) { float w = exp(-float(i * i) / (2.0 * sigma * sigma)); vec4 c = texture(src, uv + step * float(i)); sum += vec4(c.rgb * c.a, c.a) * w; total += w; }
        sum /= total; o = vec4(sum.a > 1e-6 ? sum.rgb / sum.a : vec3(0.0), sum.a);
      }`,
    copy: `uniform vec4 region;
      void main() { o = texture(src, region.xy + uv * region.zw); }`,
    matte: `uniform vec2 center; uniform vec2 halfSize; uniform float angle; uniform bool ellipse; uniform bool inverted; uniform vec4 crop; uniform vec2 natSize;
      void main() {
        vec2 full = (crop.xy + uv * crop.zw) * natSize;
        vec2 d = full - center; float c = cos(angle), s = sin(angle);
        vec2 q = vec2(c * d.x + s * d.y, -s * d.x + c * d.y);
        float aa = 0.5 * max(1.0 / srcScale.x, 1.0 / srcScale.y), inside;
        if (ellipse) { vec2 e = q / halfSize; float r = length(e); inside = 1.0 - smoothstep(1.0 - aa / min(halfSize.x, halfSize.y), 1.0, r); }
        else { vec2 e = abs(q) - halfSize; inside = 1.0 - smoothstep(-aa, aa, max(e.x, e.y)); }
        o = vec4(vec3(inverted ? 1.0 - inside : inside), 1.0);
      }`,
    finish: `uniform float rounding; uniform float softness;
      void main() {
        vec4 s = px();
        vec2 ext = extentPx(), pos = sourcePx();
        float radius = rounding * min(ext.x, ext.y) * 0.5, feather = softness * min(ext.x, ext.y) * 0.5;
        vec2 q = abs(pos - ext * 0.5) - (ext * 0.5 - radius);
        float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
        float a = (rounding > 0.0 || softness > 0.0) ? s.a * (1.0 - smoothstep(-0.5 - feather, 0.5, dist)) : s.a;
        o = vec4(s.rgb * a, a);
      }`,
    // Draws a premultiplied layer over the canvas accumulator with the Mac's blend semantics.
    // A tilted text layer maps canvas positions back into its raster through `homography` instead of rect and rotation.
    place: `uniform sampler2D backdrop; uniform vec4 rect; uniform float rotation; uniform vec2 flip; uniform vec4 cropRect;
      uniform float opacity; uniform int mode; uniform bool warp; uniform mat3 homography;
      float lum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }
      vec3 clipColor(vec3 c) { float l = lum(c), n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
        if (n < 0.0) c = l + (c - l) * l / (l - n); if (x > 1.0) c = l + (c - l) * (1.0 - l) / (x - l); return c; }
      vec3 setLum(vec3 c, float l) { return clipColor(c + (l - lum(c))); }
      float sat(vec3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
      vec3 setSat(vec3 c, float s) { float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        return mx > mn ? (c - mn) * s / (mx - mn) : vec3(0.0); }
      float softLight(float b, float s) { float d = b <= 0.25 ? ((16.0 * b - 12.0) * b + 4.0) * b : sqrt(b);
        return s <= 0.5 ? b - (1.0 - 2.0 * s) * b * (1.0 - b) : b + (2.0 * s - 1.0) * (d - b); }
      float dodge(float b, float s) { return b == 0.0 ? 0.0 : (s >= 1.0 ? 1.0 : min(1.0, b / (1.0 - s))); }
      float burn(float b, float s) { return b >= 1.0 ? 1.0 : (s <= 0.0 ? 0.0 : 1.0 - min(1.0, (1.0 - b) / s)); }
      vec3 blend(vec3 b, vec3 s) {
        if (mode == 1) return min(b, s);
        if (mode == 2) return b * s;
        if (mode == 3) return vec3(burn(b.r, s.r), burn(b.g, s.g), burn(b.b, s.b));
        if (mode == 4) return max(b, s);
        if (mode == 5) return b + s - b * s;
        if (mode == 6) return vec3(dodge(b.r, s.r), dodge(b.g, s.g), dodge(b.b, s.b));
        if (mode == 7) return mix(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), step(0.5, b));
        if (mode == 8) return vec3(softLight(b.r, s.r), softLight(b.g, s.g), softLight(b.b, s.b));
        if (mode == 9) return mix(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), step(0.5, s));
        if (mode == 10) return abs(b - s);
        if (mode == 11) return b + s - 2.0 * b * s;
        if (mode == 12) return setLum(setSat(s, sat(b)), lum(b));
        if (mode == 13) return setLum(setSat(b, sat(s)), lum(b));
        if (mode == 14) return setLum(s, lum(b));
        if (mode == 15) return setLum(b, lum(s));
        return s;
      }
      void main() {
        vec4 back = texture(backdrop, uv);
        vec2 local;
        if (warp) {
          vec3 q = homography * vec3(uv, 1.0);
          local = q.z > 0.0 ? q.xy / q.z : vec2(-1.0);
        } else {
          vec2 p = uv * size - (rect.xy + rect.zw * 0.5);
          float c = cos(rotation), s = sin(rotation);
          local = vec2(c * p.x + s * p.y, -s * p.x + c * p.y) / rect.zw + 0.5;
          local = mix(local, 1.0 - local, flip);
        }
        vec2 t = (local - cropRect.xy) / cropRect.zw;
        vec2 edge = min(t, 1.0 - t) * cropRect.zw * rect.zw;
        float cover = clamp(min(edge.x, edge.y) + 0.5, 0.0, 1.0);
        vec4 layer = texture(src, clamp(t, 0.0, 1.0)) * cover;
        if (mode == 0) { o = vec4(layer.rgb * opacity + back.rgb * (1.0 - layer.a * opacity), 1.0); return; }
        vec3 cs = layer.a > 1e-6 ? layer.rgb / layer.a : vec3(0.0);
        vec3 blended = (1.0 - layer.a) * back.rgb + layer.a * blend(back.rgb, cs);
        o = vec4(mix(back.rgb, blended, opacity), 1.0);
      }`,
    // Footage-filled text: the backdrop shows through the text mask in `src`, and the matte color covers the rest.
    stencil: `uniform sampler2D backdrop; uniform vec4 matteColor; uniform float opacity;
      void main() {
        vec4 back = texture(backdrop, uv);
        vec3 matted = mix(back.rgb, matteColor.rgb, matteColor.a);
        o = vec4(mix(back.rgb, mix(matted, back.rgb, px().r), opacity), 1.0);
      }`,
    present: `void main() { o = vec4(texture(src, vec2(uv.x, 1.0 - uv.y)).rgb, 1.0); }`,
    grid: `void main() { vec4 s = px(); o = vec4(clamp(s.rgb, 0.0, 1.0), 1.0); }`,
  };

  const IDENTITY = [1, 0, 0, 0, 1, 0, 0, 0, 1];

  /// Row-major map from canvas fractions into the unit square whose corners land on `corners` (TL, TR, BR, BL x,y pairs):
  /// the inverse of Heckbert's square-to-quad projection.
  function unitSquareFrom(corners) {
    const [x0, y0, x1, y1, x2, y2, x3, y3] = corners;
    const dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3;
    const dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3;
    let a, b, d, e, g = 0, h = 0;
    if (Math.abs(dx3) < 1e-12 && Math.abs(dy3) < 1e-12) {
      a = x1 - x0; b = x2 - x1; d = y1 - y0; e = y2 - y1;
    } else {
      const det = dx1 * dy2 - dx2 * dy1;
      g = (dx3 * dy2 - dx2 * dy3) / det;
      h = (dx1 * dy3 - dx3 * dy1) / det;
      a = x1 - x0 + g * x1; b = x3 - x0 + h * x3; d = y1 - y0 + g * y1; e = y3 - y0 + h * y3;
    }
    const c = x0, f = y0;
    const det = a * (e - f * h) - b * (d - f * g) + c * (d * h - e * g);
    return [e - f * h, c * h - b, b * f - c * e, f * g - d, a - c * g, c * d - a * f, d * h - e * g, b * g - a * h, a * e - b * d]
      .map((v) => v / det);
  }

  const BLEND_MODES = ['normal', 'darken', 'multiply', 'colorBurn', 'lighten', 'screen', 'colorDodge', 'overlay', 'softLight',
    'hardLight', 'difference', 'exclusion', 'hue', 'saturation', 'color', 'luminosity'];

  class Compositor {
    constructor() {
      this.canvas = document.createElement('canvas');
      const gl = this.gl = this.canvas.getContext('webgl2', { premultipliedAlpha: false, preserveDrawingBuffer: true, antialias: false });
      if (!gl) throw new Error('WebGL2 is unavailable');
      this.float = !!gl.getExtension('EXT_color_buffer_float');
      this.programs = new Map();
      this.pool = [];
      this.luts = new Map();
      this.vao = gl.createVertexArray();
    }

    program(name, body) {
      let entry = this.programs.get(name);
      if (entry) return entry;
      const gl = this.gl;
      const compile = (type, text) => {
        const shader = gl.createShader(type);
        gl.shaderSource(shader, text);
        gl.compileShader(shader);
        if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(`${name}: ${gl.getShaderInfoLog(shader)}`);
        return shader;
      };
      const program = gl.createProgram();
      gl.attachShader(program, compile(gl.VERTEX_SHADER, VERTEX));
      gl.attachShader(program, compile(gl.FRAGMENT_SHADER, HEADER + body));
      gl.linkProgram(program);
      if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(`${name}: ${gl.getProgramInfoLog(program)}`);
      entry = { program, locations: new Map() };
      this.programs.set(name, entry);
      return entry;
    }

    colorProgram(type) {
      return this.program(type, `${COLOR[type]}\nvoid main() { o = apply(px()); }`);
    }

    blurredProgram(type) {
      return this.program(type, `uniform sampler2D blurred;\n${WITH_BLUR[type]}\nvoid main() { o = apply(px(), texture(blurred, uv)); }`);
    }

    target(w, h) {
      const gl = this.gl;
      w = Math.max(1, Math.round(w)); h = Math.max(1, Math.round(h));
      const i = this.pool.findIndex((t) => t.w === w && t.h === h);
      if (i >= 0) return this.pool.splice(i, 1)[0];
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texStorage2D(gl.TEXTURE_2D, 1, this.float ? gl.RGBA16F : gl.RGBA8, w, h);
      this.clampLinear();
      const fbo = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
      return { texture, fbo, w, h };
    }

    release(...targets) {
      for (const t of targets) if (t && t.fbo && !this.pool.includes(t)) this.pool.push(t);
      while (this.pool.length > 24) {
        const t = this.pool.shift();
        this.gl.deleteTexture(t.texture);
        this.gl.deleteFramebuffer(t.fbo);
      }
    }

    /// Fills `t` with opaque black and returns it.
    clear(t) {
      const gl = this.gl;
      gl.bindFramebuffer(gl.FRAMEBUFFER, t.fbo);
      gl.viewport(0, 0, t.w, t.h);
      gl.clearColor(0, 0, 0, 1);
      gl.clear(gl.COLOR_BUFFER_BIT);
      return t;
    }

    clampLinear() {
      const gl = this.gl;
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    }

    upload(image) {
      const gl = this.gl, texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
      this.clampLinear();
      return { texture, w: image.width, h: image.height };
    }

    floatTexture(width, height, data) {
      const gl = this.gl, texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, width, height, 0, gl.RGBA, gl.FLOAT, data);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      return texture;
    }

    /// Runs one fullscreen pass into `out`; `inputs` maps sampler names to textures, the rest are uniforms.
    pass(entry, out, src, uniforms = {}, inputs = {}) {
      const gl = this.gl;
      gl.useProgram(entry.program);
      gl.bindFramebuffer(gl.FRAMEBUFFER, out ? out.fbo : null);
      const w = out ? out.w : this.canvas.width, h = out ? out.h : this.canvas.height;
      gl.viewport(0, 0, w, h);
      const loc = (name) => {
        if (!entry.locations.has(name)) entry.locations.set(name, gl.getUniformLocation(entry.program, name));
        return entry.locations.get(name);
      };
      let unit = 0;
      const bind = (name, texture, target = gl.TEXTURE_2D) => {
        gl.activeTexture(gl.TEXTURE0 + unit);
        gl.bindTexture(target, texture);
        gl.uniform1i(loc(name), unit++);
      };
      if (src) bind('src', src.texture);
      for (const [name, value] of Object.entries(inputs)) {
        if (value && value.cube) bind(name, value.cube, gl.TEXTURE_3D);
        else bind(name, value.texture ?? value);
      }
      gl.uniform2f(loc('size'), w, h);
      for (const [name, value] of Object.entries(uniforms)) {
        const l = loc(name);
        if (l === null) continue;
        if (typeof value === 'boolean') gl.uniform1i(l, value ? 1 : 0);
        else if (Number.isInteger(value) && name === 'mode') gl.uniform1i(l, value);
        else if (typeof value === 'number') gl.uniform1f(l, value);
        else if (value.length === 2) gl.uniform2fv(l, value);
        else if (value.length === 3) gl.uniform3fv(l, value);
        else if (value.length === 4) gl.uniform4fv(l, value);
        else if (value.length === 9) gl.uniformMatrix3fv(l, true, value);
      }
      gl.bindVertexArray(this.vao);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }

    /// Gaussian blur with `sigma` source pixels per axis, as CIGaussianBlur over a clamped extent. May return a smaller target.
    blur(input, sigma, scale) {
      let sx = sigma * scale[0], sy = sigma * scale[1];
      if (!(sx > 0.05 || sy > 0.05)) return null;
      let current = input, owned = [];
      while (Math.max(sx, sy) > 6 && current.w > 8 && current.h > 8) {
        const half = this.target(current.w / 2, current.h / 2);
        this.pass(this.program('copy', SPECIAL.copy), half, current, { region: [0, 0, 1, 1] });
        owned.push(half);
        sx *= half.w / current.w; sy *= half.h / current.h;
        current = half;
      }
      const blurProgram = this.program('blur', SPECIAL.blur);
      const a = this.target(current.w, current.h), b = this.target(current.w, current.h);
      this.pass(blurProgram, a, current, { dir: [1, 0], sigma: Math.max(sx, 0.01) });
      this.pass(blurProgram, b, a, { dir: [0, 1], sigma: Math.max(sy, 0.01) });
      this.release(a, ...owned);
      return b;
    }

    /// Directional gaussian along `angle` (CIMotionBlur: radius is the deviation, angle counter-clockwise).
    directionalBlur(input, sigma, angle, scale) {
      const dx = Math.cos(angle) * scale[0], dy = -Math.sin(angle) * scale[1];
      const length = Math.hypot(dx, dy);
      if (!(sigma * length > 0.05)) return null;
      const out = this.target(input.w, input.h);
      this.pass(this.program('blur', SPECIAL.blur), out, input, { dir: [dx / length, dy / length], sigma: sigma * length });
      return out;
    }

    async loadLUT(path) {
      if (this.luts.has(path)) return;
      this.luts.set(path, 'pending');
      try {
        this.installLUT(path, (await engine({ command: 'lut', path })).adjust);
      } catch {
        this.luts.set(path, 'failed');
      }
    }

    /// `reply` is the engine's `lut` reply: the cube edge and its RGBA float32 data, base64.
    installLUT(path, reply) {
      const old = this.luts.get(path);
      if (old?.cube) this.gl.deleteTexture(old.cube);
      const bytes = Uint8Array.from(atob(reply.lutData), (c) => c.charCodeAt(0));
      const n = reply.lutDimension, gl = this.gl, cube = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_3D, cube);
      gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA32F, n, n, n, 0, gl.RGBA, gl.FLOAT, new Float32Array(bytes.buffer));
      gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      this.luts.set(path, { cube, n });
    }

    /// Loads what the looks of `layers` need before they can render, such as LUT cubes.
    async prepare(layers) {
      const paths = new Set();
      const collect = (effects) => effects.forEach((e) => { if (e.lutPath) paths.add(e.lutPath); });
      for (const layer of layers) {
        if (!layer.look) continue;
        collect(layer.look.effects);
        layer.look.masks.forEach((m) => collect(m.effects));
      }
      await Promise.all([...paths].map((p) => this.loadLUT(p)));
    }

    /// One effect pass over `input`; returns a new target, or null when it changes nothing.
    effect(input, e, ctx) {
      const v = e.values, scale = ctx.scale;
      switch (e.type) {
        case 'color.lut': {
          const lut = this.luts.get(e.lutPath);
          if (!lut || typeof lut === 'string') return null;
          return this.colorPass(input, e.type, { n: lut.n, intensity: v.intensity }, { cube: { cube: lut.cube } });
        }
        case 'color.curves': case 'color.hueCurves': {
          const rows = e.table.length / 4 / ctx.tableWidth;
          const table = this.floatTexture(ctx.tableWidth, rows, new Float32Array(e.table));
          const out = this.colorPass(input, e.type, {}, { table });
          this.gl.deleteTexture(table);
          return out;
        }
        case 'color.wheels':
          return this.colorPass(input, e.type, { lift: e.wheels.lift, gain: e.wheels.gain, invGamma: e.wheels.invGamma });
        case 'color.temperature':
          return this.colorPass(input, e.type, { matrix: e.matrix });
        case 'key.chroma':
          return v.tolerance > 0 ? this.colorPass(input, e.type, v) : null;
        case 'stylize.grain':
          return v.amount > 0 ? this.colorPass(input, e.type, { amount: v.amount, grainSize: v.size, frame: ctx.frame, origin: ctx.origin, srcScale: scale }) : null;
        case 'stylize.vignette':
          return v.amount !== 0 ? this.colorPass(input, e.type, v) : null;
        case 'stylize.glow': {
          if (!(v.intensity > 0)) return null;
          const bright = this.colorPass(input, 'glow.bright', { threshold: v.threshold, warmth: v.warmth });
          const blurred = this.blur(bright, v.radius, scale) ?? bright;
          const out = this.blurredPass(input, e.type, blurred, { intensity: v.intensity });
          this.release(bright, blurred);
          return out;
        }
        case 'detail.clarity': {
          if (v.clarity === 0 && v.dehaze === 0) return null;
          const blurred = this.blur(input, Math.max(input.w / scale[0], input.h / scale[1]) / 40, scale);
          if (!blurred) return null;
          const out = this.blurredPass(input, e.type, blurred, v);
          this.release(blurred);
          return out;
        }
        case 'blur.gaussian': {
          const premul = this.blur(input, v.radius, scale);
          if (!premul) return null;
          const out = this.target(input.w, input.h);
          this.pass(this.program('copy', SPECIAL.copy), out, premul, { region: [0, 0, 1, 1] });
          this.release(premul);
          return out;
        }
        case 'blur.sharpen': {
          const blurred = this.blur(input, 1.69, scale);
          if (!blurred) return null;
          const out = this.blurredPass(input, e.type, blurred, v);
          this.release(blurred);
          return out;
        }
        case 'blur.noiseReduction': {
          if (!(v.amount > 0)) return null;
          const blurred = this.blur(input, 1, scale);
          if (!blurred) return null;
          const smoothed = this.blurredPass(input, e.type, blurred, { level: v.amount * 0.1 });
          this.release(blurred);
          const detail = this.blur(smoothed, 1.69, scale);
          const out = detail ? this.blurredPass(smoothed, 'blur.sharpen', detail, { amount: 0.4 }) : null;
          if (out) this.release(smoothed, detail);
          return out ?? smoothed;
        }
        case 'blur.motion':
          return v.radius > 0 ? this.directionalBlur(input, v.radius, v.angle * Math.PI / 180, scale) : null;
        default:
          return COLOR[e.type] ? this.colorPass(input, e.type, v) : null;
      }
    }

    colorPass(input, type, uniforms, inputs = {}) {
      const out = this.target(input.w, input.h);
      this.pass(this.colorProgram(type), out, input, uniforms, inputs);
      return out;
    }

    blurredPass(input, type, blurred, uniforms, inputs = {}) {
      const out = this.target(input.w, input.h);
      this.pass(this.blurredProgram(type), out, input, uniforms, { blurred, ...inputs });
      return out;
    }

    /// Runs `effects` over `input` in order, releasing intermediates; never releases `input`.
    effects(input, effects, ctx) {
      let current = input;
      for (const e of effects) {
        const next = this.effect(current, e, ctx);
        if (!next) continue;
        if (current !== input) this.release(current);
        current = next;
      }
      return current;
    }

    /// Crop, effects, masks and edges for one layer's straight-alpha texture; returns a premultiplied target.
    grade(source, look, sourceSize, frameOffset) {
      const crop = look.crop, visW = Math.max(0, 1 - crop.left - crop.right), visH = Math.max(0, 1 - crop.top - crop.bottom);
      const scale = [source.w / sourceSize[0], source.h / sourceSize[1]];
      let current = this.target(Math.max(1, visW * source.w), Math.max(1, visH * source.h));
      this.pass(this.program('copy', SPECIAL.copy), current, source, { region: [crop.left, crop.top, visW, visH] });
      const ctx = { scale, tableWidth: 256, frame: frameOffset,
        origin: [crop.left * sourceSize[0], crop.top * sourceSize[1]] };
      const graded = this.effects(current, look.effects, ctx);
      if (graded !== current) { this.release(current); current = graded; }
      for (const mask of look.masks) {
        const matteScale = sourceSize[1] / 1080, g = mask.geometry;
        let matte = this.target(current.w, current.h);
        this.pass(this.program('matte', SPECIAL.matte), matte, null, {
          center: [g.centerX * sourceSize[0], g.centerY * sourceSize[1]],
          halfSize: [Math.max(1, g.width * sourceSize[0] + 2 * mask.expansion * matteScale) / 2,
            Math.max(1, g.height * sourceSize[1] + 2 * mask.expansion * matteScale) / 2],
          angle: g.rotation * Math.PI / 180, ellipse: mask.shape === 'ellipse', inverted: mask.inverted,
          crop: [crop.left, crop.top, visW, visH], natSize: sourceSize, srcScale: scale,
        });
        if (mask.feather * matteScale > 0.01) {
          const soft = this.blur(matte, mask.feather * matteScale, scale);
          if (soft) { this.release(matte); matte = soft; }
        }
        const inside = this.effects(current, mask.effects, ctx);
        const out = this.blurredPass(current, 'mask.mix', inside, { cutOut: mask.cutOut }, { matte });
        if (inside !== current) this.release(inside);
        this.release(current, matte);
        current = out;
      }
      const finished = this.target(current.w, current.h);
      this.pass(this.program('finish', SPECIAL.finish), finished, current,
        { rounding: look.edgeRounding, softness: look.edgeSoftness, srcScale: scale });
      this.release(current);
      return { finished, crop: [crop.left, crop.top, visW, visH] };
    }

    /// Composites a frame's layers (top first) bottom-up onto a W×H canvas. `images[i]` is layer i's decoded
    /// frame; text layers are drawn by `drawText(ctx, layer)` onto a canvas-sized 2D context.
    render(W, H, layers, images, drawText) {
      const gl = this.gl;
      if (this.canvas.width !== W || this.canvas.height !== H) { this.canvas.width = W; this.canvas.height = H; }
      let accum = this.clear(this.target(W, H)), spare = this.target(W, H);
      const place = this.program('place', SPECIAL.place);
      for (let i = layers.length - 1; i >= 0; i--) {
        const layer = layers[i], p = layer.placement, look = layer.look;
        let source = null, sourceSize = null, rect, rotation = p.rotationDegrees * Math.PI / 180, flip = [p.flipHorizontal ? 1 : 0, p.flipVertical ? 1 : 0];
        if (layer.text) {
          const canvas = this.textCanvas ??= new OffscreenCanvas(W, H);
          if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H; }
          const ctx = canvas.getContext('2d');
          ctx.clearRect(0, 0, W, H);
          drawText(ctx, layer);
          source = this.upload(canvas);
          sourceSize = [W, H];
          rect = [0, 0, W, H]; rotation = 0; flip = [0, 0];
        } else if (images[i]) {
          source = this.upload(images[i]);
          images[i].close?.();
          sourceSize = [layer.sourceWidth || images[i].width, layer.sourceHeight || images[i].height];
          rect = [p.x * W, p.y * H, p.width * W, p.height * H];
        } else if (layer.status === 'offline') {
          source = this.upload(new ImageData(new Uint8ClampedArray([229, 79, 79, 64]), 1, 1));
          sourceSize = [1, 1];
          rect = [p.x * W, p.y * H, p.width * W, p.height * H];
        }
        if (!source) continue;
        const neutral = { crop: { left: 0, top: 0, right: 0, bottom: 0 }, effects: [], masks: [], edgeRounding: 0, edgeSoftness: 0, blendMode: 'normal' };
        const applied = layer.status === 'offline' ? neutral : (look ?? neutral);
        const reference = look?.spatialReferenceHeight;
        if (reference) sourceSize = [W * reference / H, reference];
        const { finished, crop } = this.grade(source, applied, sourceSize, look?.frameOffset ?? 0);
        gl.deleteTexture(source.texture);
        const placement = { rect, rotation, flip, cropRect: crop, warp: !!p.tiltCorners,
          homography: p.tiltCorners ? unitSquareFrom(p.tiltCorners) : IDENTITY };
        if (layer.text?.fillMode === 'footage') {
          const black = this.clear(this.target(W, H)), mask = this.target(W, H), m = layer.text.matteColor;
          this.pass(place, mask, finished, { ...placement, opacity: 1, mode: 0 }, { backdrop: black });
          this.pass(this.program('stencil', SPECIAL.stencil), spare, mask,
            { matteColor: [m.r, m.g, m.b, m.a], opacity: p.opacity }, { backdrop: accum });
          this.release(black, mask);
        } else {
          this.pass(place, spare, finished, {
            ...placement, opacity: p.opacity, mode: Math.max(0, BLEND_MODES.indexOf(applied.blendMode)),
          }, { backdrop: accum });
        }
        this.release(finished);
        [accum, spare] = [spare, accum];
      }
      this.pass(this.program('present', SPECIAL.present), null, accum);
      this.release(accum, spare);
      return this.canvas;
    }

    /// One layer's graded look without placement: a JPEG of it and its `grid`² RGBA8 resample, base64.
    renderLook(image, look, sourceSize, grid) {
      const gl = this.gl;
      const source = this.upload(image);
      const neutral = { crop: { left: 0, top: 0, right: 0, bottom: 0 }, effects: [], masks: [], edgeRounding: 0, edgeSoftness: 0 };
      const { finished } = this.grade(source, look ?? neutral, sourceSize, look?.frameOffset ?? 0);
      gl.deleteTexture(source.texture);
      const read = (w, h) => {
        const texture = gl.createTexture();
        gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, w, h);
        const fbo = gl.createFramebuffer();
        gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
        gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
        this.pass(this.program('grid', SPECIAL.grid), { fbo, w, h }, finished);
        const pixels = new Uint8Array(w * h * 4);
        gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
        gl.deleteFramebuffer(fbo);
        gl.deleteTexture(texture);
        return pixels;
      };
      const full = read(finished.w, finished.h);
      const gridPixels = read(grid, grid);
      this.release(finished);
      const canvas = document.createElement('canvas');
      canvas.width = finished.w; canvas.height = finished.h;
      canvas.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(full.buffer), finished.w, finished.h), 0, 0);
      let binary = '';
      for (let i = 0; i < gridPixels.length; i += 0x8000) binary += String.fromCharCode(...gridPixels.subarray(i, i + 0x8000));
      return { jpeg: canvas.toDataURL('image/jpeg', 0.8).split(',')[1], pixels: btoa(binary) };
    }
  }

  let shared = null, failed = false;
  return {
    get() {
      if (shared || failed) return shared;
      try { shared = new Compositor(); } catch (error) { failed = true; console.error(error); }
      return shared;
    },
  };
})();

// inspect_color: the engine waits on this window to render a source frame with a clip's look, as the preview does.
window.__TAURI__.event.listen('render-look', async ({ payload }) => {
  let reply;
  try {
    const compositor = LookGL.get();
    if (!compositor) throw new Error('WebGL2 is unavailable');
    const sw = payload.sourceWidth || 1920, sh = payload.sourceHeight || 1080;
    const width = Math.max(2, Math.round(Math.min(sw, 1280) / 2) * 2), height = Math.max(2, Math.round(width * sh / sw / 2) * 2);
    const pixels = await invoke('export_media_frame', { path: payload.path, t: payload.sourceSeconds, width, height });
    const image = await createImageBitmap(new ImageData(new Uint8ClampedArray(pixels), width, height));
    for (const [path, lut] of Object.entries(payload.luts ?? {})) compositor.installLUT(path, lut);
    reply = compositor.renderLook(image, payload.look, [sw, sh], payload.gridEdge);
    image.close();
  } catch (error) {
    reply = { error: error.message ?? String(error) };
  }
  invoke('render_look_reply', { token: payload.token, reply });
});
