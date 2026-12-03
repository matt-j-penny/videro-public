//! Text measurement for the engine's measureText callback: the bounding box of text laid out the way
//! the preview draws it (windows/ui/text.js `drawTextLayer`), with the faces the preview resolves.

use rustybuzz::ttf_parser::Tag;
use rustybuzz::{Face, UnicodeBuffer, Variation};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap};
use std::sync::{Arc, Mutex, OnceLock};

/// The preview's line height, as a multiple of the font size.
const LINE_HEIGHT: f64 = 1.2;
const WGHT: Tag = Tag::from_bytes(b"wght");
const OPSZ: Tag = Tag::from_bytes(b"opsz");

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Measure {
    pub text: String,
    pub font_name: String,
    pub bold: bool,
    pub italic: bool,
    pub width_scale: f64,
    pub height_scale: f64,
    pub size: f64,
    pub tracking: f64,
    pub line_spacing: f64,
    pub max_width: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Matching {
    weights: HashMap<String, u16>,
    system_fallbacks: HashMap<String, Vec<String>>,
    generic_fallbacks: Vec<String>,
}

/// The font matching tables the canvas uses, from windows/ui/font-matching.js.
fn matching() -> &'static Matching {
    static MATCHING: OnceLock<Matching> = OnceLock::new();
    MATCHING.get_or_init(|| {
        let source = include_str!("../../ui/font-matching.js");
        let json = &source[source.find('{').unwrap()..=source.rfind('}').unwrap()];
        serde_json::from_str(json).expect("font-matching.js holds valid JSON")
    })
}

/// A face to shape with: its font file, index in a collection, and the weight to set on a variable `wght` axis.
struct Resolved {
    data: Arc<Vec<u8>>,
    index: u32,
    weight: u16,
}

struct Bundled {
    family: String,
    data: Arc<Vec<u8>>,
    italic: bool,
    weights: (u16, u16),
}

/// Bundled fonts by family folder name, and the system's fonts for families the app doesn't ship.
pub struct Fonts {
    load: Box<dyn Fn() -> Vec<(String, Vec<u8>)> + Send + Sync>,
    bundled: OnceLock<Vec<Bundled>>,
    system: OnceLock<fontdb::Database>,
    resolved: Mutex<HashMap<(String, bool, bool), Option<Arc<Resolved>>>>,
}

impl Fonts {
    /// `load` returns (family folder, font file bytes) for every bundled font; it runs once, on first use.
    pub fn new(load: impl Fn() -> Vec<(String, Vec<u8>)> + Send + Sync + 'static) -> Self {
        Fonts { load: Box::new(load), bundled: OnceLock::new(), system: OnceLock::new(), resolved: Mutex::new(HashMap::new()) }
    }

    /// Answers one engine callback line.
    pub fn answer(&self, callback: &Value) -> Value {
        if callback["callback"] != "measureText" {
            return json!({"error": format!("unknown callback {}", callback["callback"])});
        }
        let measured = serde_json::from_value::<Measure>(callback.clone())
            .map_err(|e| format!("malformed measureText: {e}"))
            .and_then(|m| self.measure(&m));
        match measured {
            Ok((width, height)) => json!({"width": width, "height": height}),
            Err(e) => json!({"error": e}),
        }
    }

    /// Width and height in pixels of `m.text` wrapped at `m.max_width`, as the preview lays it out.
    pub fn measure(&self, m: &Measure) -> Result<(f64, f64), String> {
        let valid = |v: f64| v.is_finite();
        if !(valid(m.size) && m.size > 0.0 && valid(m.width_scale) && m.width_scale > 0.0 && valid(m.height_scale)
            && m.height_scale > 0.0 && valid(m.tracking) && valid(m.line_spacing) && m.max_width.map_or(true, valid))
        {
            return Err("measureText needs a positive size and scales and finite spacing".into());
        }
        let resolved = self.resolve(&m.font_name, m.bold, m.italic).ok_or_else(|| format!("no font for {}", m.font_name))?;
        let mut face = Face::from_slice(&resolved.data, resolved.index).ok_or("unreadable font")?;
        // Browsers and CoreText both pick the optical size from the font size.
        let variations: Vec<Variation> = face
            .variation_axes()
            .into_iter()
            .filter_map(|axis| match axis.tag {
                WGHT => Some(Variation { tag: WGHT, value: f32::from(resolved.weight) }),
                OPSZ => Some(Variation { tag: OPSZ, value: (m.size as f32).clamp(axis.min_value, axis.max_value) }),
                _ => None,
            })
            .collect();
        face.set_variations(&variations);
        let px = m.size / f64::from(face.units_per_em());
        let line_width = |line: &str| -> f64 {
            let mut buffer = UnicodeBuffer::new();
            buffer.push_str(line);
            let glyphs = rustybuzz::shape(&face, &[], buffer);
            let advance: i64 = glyphs.glyph_positions().iter().map(|p| i64::from(p.x_advance)).sum();
            advance as f64 * px + m.tracking * line.chars().count() as f64
        };
        // The preview wraps in unscaled glyph space, then stretches the layer by width and height scale.
        let wrap = m.max_width.map(|w| w / m.width_scale);
        let lines = wrap_lines(&m.text, wrap, &line_width);
        let width = lines.iter().map(|l| line_width(l)).fold(0.0, f64::max);
        // CoreText rounds each metric up per line; matching that keeps boxes no shorter than the Mac's.
        let font_line = (f64::from(face.ascender()) * px).ceil()
            + (f64::from(-face.descender()) * px).ceil()
            + (f64::from(face.line_gap()) * px).ceil();
        let line_height = font_line.max(m.size * LINE_HEIGHT);
        let height = lines.len() as f64 * line_height + (lines.len() - 1) as f64 * m.line_spacing.max(0.0);
        Ok((width * m.width_scale, height * m.height_scale))
    }

    /// The face the canvas draws `font_name` with (text.js `cssFont`): SemiBold and heavier fall to Regular unless bold.
    fn resolve(&self, font_name: &str, bold: bool, italic: bool) -> Option<Arc<Resolved>> {
        let key = (font_name.to_string(), bold, italic);
        if let Some(hit) = self.resolved.lock().unwrap().get(&key) {
            return hit.clone();
        }
        let matching = matching();
        let mut parts = font_name.split('-');
        let family = parts.next().unwrap_or_default();
        let variant = parts.next().unwrap_or_default().to_lowercase().replace("italic", "").replace("oblique", "").replace("condensed", "");
        let named = matching.weights.get(if variant.is_empty() { "regular" } else { &variant }).copied().unwrap_or(400);
        let bold_face = named >= 600;
        let weight = match (bold, bold_face) {
            (true, true) => named,
            (true, false) => 700,
            (false, true) => 400,
            (false, false) => named,
        };
        let families = std::iter::once(family.to_string())
            .chain(matching.system_fallbacks.get(family).into_iter().flatten().cloned())
            .chain(matching.generic_fallbacks.iter().cloned());
        let resolved = families.into_iter().find_map(|f| self.bundled_face(&f, weight, italic).or_else(|| self.system_face(&f, weight, italic)));
        self.resolved.lock().unwrap().insert(key, resolved.clone());
        resolved
    }

    /// The font menu's families, as on the Mac: the bundled ones, then every other system family, each sorted.
    pub fn families(&self) -> (Vec<String>, Vec<String>) {
        let featured: BTreeSet<String> = self.bundled().iter().map(|b| b.family.clone()).collect();
        let system: BTreeSet<String> = self
            .system_db()
            .faces()
            .filter_map(|face| face.families.first().map(|(name, _)| name.clone()))
            .filter(|name| !name.starts_with('.') && !featured.contains(name))
            .collect();
        (featured.into_iter().collect(), system.into_iter().collect())
    }

    fn bundled(&self) -> &[Bundled] {
        self.bundled.get_or_init(|| load_bundled((self.load)()))
    }

    fn system_db(&self) -> &fontdb::Database {
        self.system.get_or_init(|| {
            let mut db = fontdb::Database::new();
            db.load_system_fonts();
            db
        })
    }

    fn bundled_face(&self, family: &str, weight: u16, italic: bool) -> Option<Arc<Resolved>> {
        let bundled = self.bundled();
        let candidates: Vec<&Bundled> = bundled.iter().filter(|b| b.family == family).collect();
        let styled: Vec<&Bundled> = candidates.iter().copied().filter(|b| b.italic == italic).collect();
        let pool = if styled.is_empty() { candidates } else { styled };
        let distance = |b: &&Bundled| {
            let (lo, hi) = b.weights;
            if weight < lo { lo - weight } else { weight.saturating_sub(hi) }
        };
        pool.into_iter().min_by_key(distance).map(|b| {
            Arc::new(Resolved { data: b.data.clone(), index: 0, weight: weight.clamp(b.weights.0, b.weights.1) })
        })
    }

    fn system_face(&self, family: &str, weight: u16, italic: bool) -> Option<Arc<Resolved>> {
        let db = self.system_db();
        let family = match family {
            "sans-serif" => fontdb::Family::SansSerif,
            "serif" => fontdb::Family::Serif,
            "monospace" => fontdb::Family::Monospace,
            "system-ui" if cfg!(windows) => fontdb::Family::Name("Segoe UI"),
            "system-ui" => return None,
            name => fontdb::Family::Name(name),
        };
        let id = db.query(&fontdb::Query {
            families: &[family],
            weight: fontdb::Weight(weight),
            stretch: fontdb::Stretch::Normal,
            style: if italic { fontdb::Style::Italic } else { fontdb::Style::Normal },
        })?;
        db.with_face_data(id, |data, index| Arc::new(Resolved { data: Arc::new(data.to_vec()), index, weight }))
    }
}

fn load_bundled(files: Vec<(String, Vec<u8>)>) -> Vec<Bundled> {
    files
        .into_iter()
        .filter_map(|(family, bytes)| {
            let face = rustybuzz::ttf_parser::Face::parse(&bytes, 0).ok()?;
            let weight = face.weight().to_number();
            let weights = face
                .variation_axes()
                .into_iter()
                .find(|axis| axis.tag == WGHT)
                .map_or((weight, weight), |axis| (axis.min_value as u16, axis.max_value as u16));
            let italic = face.is_italic();
            Some(Bundled { family, data: Arc::new(bytes), italic, weights })
        })
        .collect()
}

/// Greedy word wrap, as text.js `wrapLines`: paragraphs split on newlines, a line breaks before the word that overflows.
fn wrap_lines(text: &str, max_width: Option<f64>, width: &dyn Fn(&str) -> f64) -> Vec<String> {
    let mut lines = Vec::new();
    for paragraph in text.split('\n') {
        let Some(max_width) = max_width else {
            lines.push(paragraph.trim_end().to_string());
            continue;
        };
        let mut line = String::new();
        for token in tokens(paragraph) {
            let candidate = format!("{line}{token}");
            if !line.trim().is_empty() && width(candidate.trim_end()) > max_width {
                lines.push(line.trim_end().to_string());
                line = token.trim_start().to_string();
            } else {
                line = candidate;
            }
        }
        lines.push(line.trim_end().to_string());
    }
    lines
}

/// Alternating runs of non-space and space, like `split(/(\s+)/)`.
fn tokens(paragraph: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let mut start = 0;
    let mut space = None;
    for (i, c) in paragraph.char_indices() {
        let is_space = c.is_whitespace();
        if space.is_some_and(|s| s != is_space) {
            out.push(&paragraph[start..i]);
            start = i;
        }
        space = Some(is_space);
    }
    if start < paragraph.len() {
        out.push(&paragraph[start..]);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    /// Bundled fonts from a folder of family folders, as `scripts/copy-fonts.mjs` lays them out.
    fn fonts_in_directory(dir: &std::path::Path) -> Vec<(String, Vec<u8>)> {
        let mut fonts = Vec::new();
        for family in std::fs::read_dir(dir).into_iter().flatten().flatten() {
            let name = family.file_name().to_string_lossy().into_owned();
            for file in std::fs::read_dir(family.path()).into_iter().flatten().flatten() {
                let path = file.path();
                let is_font = path.extension().is_some_and(|e| e.eq_ignore_ascii_case("ttf") || e.eq_ignore_ascii_case("otf"));
                if let (true, Ok(bytes)) = (is_font, std::fs::read(&path)) {
                    fonts.push((name.clone(), bytes));
                }
            }
        }
        fonts
    }

    fn repo_fonts() -> Fonts {
        Fonts::new(|| fonts_in_directory(&PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../Sources/Videro/Resources/Fonts")))
    }

    fn measure(text: &str, font_name: &str, bold: bool, max_width: Option<f64>) -> Measure {
        Measure {
            text: text.into(),
            font_name: font_name.into(),
            bold,
            italic: false,
            width_scale: 1.0,
            height_scale: 1.0,
            size: 100.0,
            tracking: 0.0,
            line_spacing: 0.0,
            max_width,
        }
    }

    #[test]
    fn the_shared_matching_tables_parse() {
        assert_eq!(matching().weights["semibold"], 600);
        assert_eq!(matching().system_fallbacks["Helvetica"].last().map(String::as_str), Some("Arial"));
    }

    #[test]
    fn semibold_falls_to_regular_unless_bold_and_bold_is_wider() {
        let fonts = repo_fonts();
        let regular = fonts.measure(&measure("Videro", "Inter-Regular", false, None)).unwrap();
        let semibold = fonts.measure(&measure("Videro", "Inter-SemiBold", false, None)).unwrap();
        let bold = fonts.measure(&measure("Videro", "Inter-SemiBold", true, None)).unwrap();
        assert_eq!(regular, semibold);
        assert!(bold.0 > regular.0);
    }

    #[test]
    fn static_faces_follow_the_bold_flag() {
        let fonts = repo_fonts();
        let regular = fonts.measure(&measure("Videro", "Poppins-Bold", false, None)).unwrap();
        let bold = fonts.measure(&measure("Videro", "Poppins-Bold", true, None)).unwrap();
        assert!(bold.0 > regular.0);
    }

    #[test]
    fn wrapping_adds_lines_and_spacing_but_never_negative_spacing() {
        let fonts = repo_fonts();
        let one = fonts.measure(&measure("one two three", "Inter", false, None)).unwrap();
        let wrapped = fonts.measure(&measure("one two three", "Inter", false, Some(one.0 * 0.6))).unwrap();
        assert!(wrapped.0 < one.0 && (wrapped.1 / one.1 - 2.0).abs() < 1e-9);
        let mut spaced = measure("a\nb", "Inter", false, None);
        spaced.line_spacing = 30.0;
        let mut tight = measure("a\nb", "Inter", false, None);
        tight.line_spacing = -30.0;
        let plain = fonts.measure(&measure("a\nb", "Inter", false, None)).unwrap();
        assert!((fonts.measure(&spaced).unwrap().1 - plain.1 - 30.0).abs() < 1e-9);
        assert_eq!(fonts.measure(&tight).unwrap().1, plain.1);
    }

    #[test]
    fn tracking_and_scales_apply_like_the_preview() {
        let fonts = repo_fonts();
        let plain = fonts.measure(&measure("abcd", "Inter", false, None)).unwrap();
        let mut tracked = measure("abcd", "Inter", false, None);
        tracked.tracking = 5.0;
        tracked.width_scale = 2.0;
        tracked.height_scale = 0.5;
        let (w, h) = fonts.measure(&tracked).unwrap();
        assert!((w - (plain.0 + 20.0) * 2.0).abs() < 1e-9 && (h - plain.1 * 0.5).abs() < 1e-9);
    }

    #[test]
    fn a_trailing_newline_measures_an_empty_last_line() {
        let fonts = repo_fonts();
        let one = fonts.measure(&measure("a", "Inter", false, None)).unwrap();
        let two = fonts.measure(&measure("a\n", "Inter", false, None)).unwrap();
        assert!((two.1 - one.1 * 2.0).abs() < 1e-9);
    }

    #[test]
    fn callbacks_answer_a_size_or_an_error() {
        let fonts = repo_fonts();
        let ok = fonts.answer(&json!({"callback": "measureText", "id": 1, "text": "Hi", "fontName": "Anton-Regular",
            "bold": false, "italic": false, "widthScale": 1, "heightScale": 1, "size": 96, "tracking": 0, "lineSpacing": 0}));
        assert!(ok["width"].as_f64().unwrap() > 0.0 && ok["height"].as_f64().unwrap() > 0.0);
        assert!(fonts.answer(&json!({"callback": "measureText", "text": "Hi"}))["error"].is_string());
        assert!(fonts.answer(&json!({"callback": "other"}))["error"].is_string());
    }

    #[test]
    fn wrap_matches_the_canvas_tokenizer() {
        let width = |s: &str| s.chars().count() as f64;
        assert_eq!(wrap_lines("aa bb  cc", Some(5.0), &width), vec!["aa bb", "cc"]);
        assert_eq!(wrap_lines("verylongword x", Some(4.0), &width), vec!["verylongword", "x"]);
        assert_eq!(wrap_lines(" lead", Some(10.0), &width), vec![" lead"]);
    }

    /// Compares against CoreText, which sizes the same boxes on the Mac. Run with `--nocapture` to see the table.
    #[cfg(target_os = "macos")]
    #[test]
    fn measurements_track_coretext() {
        use std::io::Write as _;
        use std::process::{Command, Stdio};
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        let fonts_dir = root.join("../../Sources/Videro/Resources/Fonts");
        let case = |text: &str, font: &str, bold: bool, italic: bool, size: f64, tracking: f64, spacing: f64, max: Option<f64>| {
            json!({"text": text, "fontName": font, "bold": bold, "italic": italic, "widthScale": 1.0, "heightScale": 1.0,
                   "size": size, "tracking": tracking, "lineSpacing": spacing, "maxWidth": max})
        };
        let cases = vec![
            case("Hello, world", "Helvetica", false, false, 96.0, 0.0, 0.0, None),
            case("Hello, world", "Helvetica", true, false, 48.0, 0.0, 0.0, None),
            case("The quick brown fox", "Inter-SemiBold", true, false, 96.0, 0.0, 0.0, None),
            case("The quick brown fox", "Inter-Regular", false, false, 64.0, 3.0, 0.0, None),
            case("BREAKING NEWS", "Anton-Regular", false, false, 120.0, 0.0, 0.0, None),
            case("Caption text that wraps onto more lines", "Poppins-Regular", false, false, 72.0, 0.0, 20.0, Some(700.0)),
            case("Playfair italic", "PlayfairDisplay-Regular", false, true, 80.0, 0.0, 0.0, None),
            case("Geist Mono 0123", "GeistMono-Regular", false, false, 50.0, 0.0, 0.0, None),
            case("Two\nlines", "BebasNeue-Regular", false, false, 100.0, 0.0, 0.0, None),
        ];
        let script = root.join("tests/coretext-measure.swift");
        let Ok(mut child) = Command::new("xcrun").args(["swift", script.to_str().unwrap()])
            .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn()
        else {
            eprintln!("skipped: no Swift toolchain");
            return;
        };
        let input = json!({"fontsDir": fonts_dir, "cases": cases});
        child.stdin.take().unwrap().write_all(input.to_string().as_bytes()).unwrap();
        let output = child.wait_with_output().unwrap();
        assert!(output.status.success(), "the CoreText script failed");
        let coretext: Vec<(f64, f64)> = serde_json::from_slice(&output.stdout).unwrap();
        let fonts = repo_fonts();
        let mut drifted = Vec::new();
        for (case, (ct_w, ct_h)) in cases.iter().zip(coretext) {
            let (w, h) = fonts.measure(&serde_json::from_value(case.clone()).unwrap()).unwrap();
            println!("{:<44} {:<24} CoreText {:7.1}×{:6.1}  Rust {:7.1}×{:6.1}  Δ {:+6.1}×{:+6.1}",
                format!("{:?}", case["text"].as_str().unwrap()), case["fontName"].as_str().unwrap(), ct_w, ct_h, w, h, w - ct_w, h - ct_h);
            // System fonts differ between the platforms anyway; within the 4 px slack is enough for them.
            let tolerance = if case["fontName"] == "Helvetica" { 4.0 } else { 1.0 };
            if (w - ct_w).abs() > ct_w * 0.02 + 1.0 || h < ct_h - tolerance {
                drifted.push(case["text"].clone());
            }
        }
        assert!(drifted.is_empty(), "measurements drifted from CoreText for {drifted:?}");
    }
}
