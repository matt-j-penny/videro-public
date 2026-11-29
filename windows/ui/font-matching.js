// How a style's fontName resolves to a face, shared by the canvas (text.js) and text measurement
// (src-tauri/src/text_measure.rs reads the object below as JSON, so keep it JSON).
const FONT_MATCHING = {
  "weights": {
    "thin": 100, "ultralight": 200, "extralight": 200, "light": 300, "regular": 400, "book": 400, "roman": 400,
    "medium": 500, "semibold": 600, "demibold": 600, "bold": 700, "extrabold": 800, "heavy": 800, "black": 900
  },
  "systemFallbacks": {
    "Helvetica": ["Helvetica Neue", "Helvetica", "Arial"],
    "HelveticaNeue": ["Helvetica Neue", "Helvetica", "Arial"],
    "Arial": ["Arial"],
    "Menlo": ["Menlo", "Consolas", "Cascadia Mono", "monospace"],
    "Courier": ["Courier New", "Courier", "monospace"],
    "Georgia": ["Georgia", "serif"],
    "Times": ["Times New Roman", "Times", "serif"],
    "Futura": ["Futura", "Century Gothic", "sans-serif"],
    "Avenir": ["Avenir", "Segoe UI", "sans-serif"],
    "AvenirNext": ["Avenir Next", "Avenir", "Segoe UI", "sans-serif"]
  },
  "genericFallbacks": ["system-ui", "sans-serif"]
};
