//! `--read <pdf> --out <json>`: what OSNotepad needs to import a PDF.
//!
//! Writes `{"note": <text|null>, "pages": [<page>, ...], "encrypted": bool}`.
//! `note` is the `notepad-note.json` attachment of a PDF OSNotepad exported;
//! `pages` gives, for any other PDF, each page's size and its lines of text
//! with where they sit and how big they are, so that OSNotepad can tell
//! headings, paragraphs, lists and running headers apart.

use std::collections::BTreeMap;
use std::fs;
use std::panic::{self, AssertUnwindSafe};
use std::path::Path;

use pdf_extract::{
    ColorSpace, Dictionary, Document, MediaBox, Object, OutputDev, OutputError, Path as Shape,
    PathOp, Transform,
};
use serde::Serialize;

const ATTACHMENT: &str = "notepad-note.json";
const MAX_ATTACHMENT: usize = 40 * 1024 * 1024;
const MAX_PAGES: u32 = 500;
const MAX_LINES: usize = 5_000;
const MAX_MARKS: usize = 5_000;

#[derive(Serialize, Debug, PartialEq)]
pub struct Read {
    pub note: Option<String>,
    pub pages: Vec<Page>,
    pub encrypted: bool,
}

/// A page, in points, with its lines in the order they are drawn.
#[derive(Serialize, Debug, PartialEq, Default)]
pub struct Page {
    pub width: f64,
    pub height: f64,
    pub lines: Vec<Line>,
}

/// A line of text: where it starts (`x`) and ends (`right`), its baseline
/// measured down from the top of the page (`y`), and its font size.
#[derive(Serialize, Debug, PartialEq)]
pub struct Line {
    pub text: String,
    pub x: f64,
    pub right: f64,
    pub y: f64,
    pub size: f64,
}

pub fn run(input: &Path, output: &Path) -> Result<(), String> {
    let bytes = fs::read(input).map_err(|e| format!("cannot read {}: {e}", input.display()))?;
    let read = read(&bytes)?;
    let json = serde_json::to_vec(&read).map_err(|e| e.to_string())?;
    fs::write(output, json).map_err(|e| format!("cannot write {}: {e}", output.display()))
}

pub fn read(bytes: &[u8]) -> Result<Read, String> {
    let mut doc = Document::load_mem(bytes).map_err(|e| format!("not a PDF: {e}"))?;

    if doc.is_encrypted() && doc.decrypt("").is_err() {
        return Ok(Read {
            note: None,
            pages: vec![],
            encrypted: true,
        });
    }

    let note = attachment(&doc);
    let pages = if note.is_some() { vec![] } else { pages(&doc) };

    Ok(Read {
        note,
        pages,
        encrypted: false,
    })
}

/// The attachment named `notepad-note.json`, wherever its file
/// specification sits (the EmbeddedFiles name tree or a page's AF).
fn attachment(doc: &Document) -> Option<String> {
    doc.objects.values().find_map(|object| {
        let dict = object.as_dict().ok()?;
        if !is_named(dict) {
            return None;
        }
        let stream = dict
            .get(b"EF")
            .and_then(Object::as_dict)
            .ok()?
            .get(b"F")
            .and_then(|f| f.as_reference())
            .and_then(|id| doc.get_object(id))
            .and_then(Object::as_stream)
            .ok()?;
        let data = stream
            .decompressed_content()
            .unwrap_or_else(|_| stream.content.clone());
        (data.len() <= MAX_ATTACHMENT)
            .then(|| String::from_utf8(data).ok())
            .flatten()
    })
}

fn is_named(dict: &Dictionary) -> bool {
    [b"UF".as_slice(), b"F".as_slice()].iter().any(|key| {
        dict.get(key)
            .and_then(Object::as_str)
            .is_ok_and(|name| name == ATTACHMENT.as_bytes())
    })
}

/// The lines of each page. A page whose fonts the extractor cannot handle
/// gives no lines instead of stopping the import.
fn pages(doc: &Document) -> Vec<Page> {
    let hook = panic::take_hook();
    panic::set_hook(Box::new(|_| {}));
    let pages = doc
        .get_pages()
        .keys()
        .take_while(|&&n| n <= MAX_PAGES)
        .map(|&n| {
            panic::catch_unwind(AssertUnwindSafe(|| {
                let mut output = LineOutput::default();
                match pdf_extract::output_doc_page(doc, &mut output, n) {
                    Ok(()) => output.finish(),
                    Err(_) => Page::default(),
                }
            }))
            .unwrap_or_default()
        })
        .collect();
    panic::set_hook(hook);
    pages
}

/// Collects characters into lines. A character starts a new line when its
/// baseline moves by more than half the font size, or when it goes back to
/// the left of the line's end (text drawn twice to look bold). A gap at the
/// start of a run of text is a space; a wide one, as between table columns,
/// is a tab. Text that is not upright and horizontal is left out.
///
/// Browsers draw list bullets as shapes, not text: a small disc or square
/// just before the start of a line puts "•" in front of it, and a small
/// ring "◦".
#[derive(Default)]
struct LineOutput {
    left: f64,
    top: f64,
    page: Page,
    line: Option<Building>,
    word_start: bool,
    marks: Vec<Mark>,
}

/// A small shape that may be a bullet: its box on the page, from the top.
struct Mark {
    x: f64,
    right: f64,
    top: f64,
    bottom: f64,
    filled: bool,
}

struct Building {
    text: String,
    x: f64,
    end: f64,
    y: f64,
    size: f64,
    sizes: BTreeMap<u32, usize>,
    /// Whether the last glyph's width was known, so `end` is exact.
    known: bool,
}

impl LineOutput {
    fn close_line(&mut self) {
        let Some(line) = self.line.take() else {
            return;
        };
        let text = line.text.trim_end().to_string();
        if text.trim().is_empty() || self.page.lines.len() >= MAX_LINES {
            return;
        }
        // The size most of the line's characters have.
        let size = line
            .sizes
            .iter()
            .max_by_key(|(_, count)| **count)
            .map_or(line.size, |(quarter, _)| f64::from(*quarter) / 4.0);
        self.page.lines.push(Line {
            text,
            x: round(line.x),
            right: round(line.end),
            y: round(line.y),
            size: round(size),
        });
    }

    fn finish(mut self) -> Page {
        self.close_line();
        for line in &mut self.page.lines {
            let bullet = self.marks.iter().find(|m| {
                let gap = line.x - m.right;
                let middle = (m.top + m.bottom) / 2.0;
                gap > 0.0
                    && gap <= line.size * 2.0
                    && middle < line.y
                    && middle > line.y - line.size * 0.8
                    && m.bottom - m.top <= line.size * 0.6
            });
            if let Some(mark) = bullet {
                line.text = format!("{} {}", if mark.filled { '•' } else { '◦' }, line.text);
                line.x = round(mark.x);
            }
        }
        self.page
    }

    /// Notes a shape that is small and about as wide as it is high.
    fn mark(&mut self, ctm: &Transform, path: &Shape, filled: bool) {
        if self.marks.len() >= MAX_MARKS || path.ops.len() > 40 {
            return;
        }
        let points: Vec<(f64, f64)> = path
            .ops
            .iter()
            .flat_map(|op| match *op {
                PathOp::MoveTo(x, y) | PathOp::LineTo(x, y) => vec![(x, y)],
                PathOp::CurveTo(x1, y1, x2, y2, x, y) => vec![(x1, y1), (x2, y2), (x, y)],
                PathOp::Rect(x, y, w, h) => vec![(x, y), (x + w, y + h)],
                PathOp::Close => vec![],
            })
            .map(|(x, y)| {
                let px = x * ctm.m11 + y * ctm.m21 + ctm.m31;
                let py = x * ctm.m12 + y * ctm.m22 + ctm.m32;
                (px - self.left, self.top - py)
            })
            .collect();
        let Some(&(x0, y0)) = points.first() else {
            return;
        };
        let (mut x, mut right, mut top, mut bottom) = (x0, x0, y0, y0);
        for &(px, py) in &points {
            x = x.min(px);
            right = right.max(px);
            top = top.min(py);
            bottom = bottom.max(py);
        }
        let (w, h) = (right - x, bottom - top);
        if (1.5..=8.0).contains(&w) && (1.5..=8.0).contains(&h) && (w / h - 1.0).abs() <= 0.4 {
            self.marks.push(Mark {
                x,
                right,
                top,
                bottom,
                filled,
            });
        }
    }
}

fn round(value: f64) -> f64 {
    (value * 100.0).round() / 100.0
}

impl OutputDev for LineOutput {
    fn begin_page(
        &mut self,
        _page_num: u32,
        media_box: &MediaBox,
        _art_box: Option<(f64, f64, f64, f64)>,
    ) -> Result<(), OutputError> {
        self.close_line();
        self.left = media_box.llx;
        self.top = media_box.ury;
        self.page = Page {
            width: round(media_box.urx - media_box.llx),
            height: round(media_box.ury - media_box.lly),
            lines: vec![],
        };
        Ok(())
    }

    fn end_page(&mut self) -> Result<(), OutputError> {
        self.close_line();
        Ok(())
    }

    fn output_character(
        &mut self,
        trm: &Transform,
        width: f64,
        _spacing: f64,
        font_size: f64,
        text: &str,
    ) -> Result<(), OutputError> {
        let upright = trm.m11 > 0.0 && trm.m12.abs() <= trm.m11 * 0.05;
        let size = font_size * ((trm.m11 + trm.m21) * (trm.m12 + trm.m22)).abs().sqrt();
        if !upright || !size.is_finite() || size <= 0.0 {
            return Ok(());
        }
        let x = trm.m31 - self.left;
        let y = self.top - trm.m32;
        let blank = text.trim().is_empty();
        // Some fonts give no width for a glyph (Chrome's PDFs do for digits
        // and punctuation): half the size stands in for it, and only a wider
        // gap after it counts as a space.
        let known = width > 0.0 || blank;
        let end = x + if known { width * size } else { size * 0.5 };

        let same_line = self.line.as_ref().is_some_and(|line| {
            (y - line.y).abs() <= line.size.max(size) * 0.5 && x >= line.end - size
        });
        if !same_line {
            self.close_line();
        }

        let word_start = std::mem::take(&mut self.word_start);
        if blank
            && self
                .line
                .as_ref()
                .is_none_or(|line| line.text.ends_with([' ', '\t']))
        {
            // No space at the start of a line, and none after another.
            if let Some(line) = self.line.as_mut() {
                line.end = line.end.max(end);
            }
            return Ok(());
        }
        let line = self.line.get_or_insert_with(|| Building {
            text: String::new(),
            x,
            end: x,
            y,
            size,
            sizes: BTreeMap::new(),
            known: true,
        });

        let gap = x - line.end;
        let space = if line.known { 0.1 } else { 0.3 };
        if !line.text.is_empty() && !line.text.ends_with([' ', '\t']) {
            if gap > size * 2.5 {
                line.text.push('\t');
            } else if word_start && gap > size * space {
                line.text.push(' ');
            }
        }
        line.text.push_str(text);
        line.end = line.end.max(end);
        line.known = known;
        if !text.trim().is_empty() {
            // Sizes in quarter points, counted by character.
            *line.sizes.entry((size * 4.0).round() as u32).or_default() += 1;
        }
        Ok(())
    }

    fn fill(
        &mut self,
        ctm: &Transform,
        _colorspace: &ColorSpace,
        _color: &[f64],
        path: &Shape,
    ) -> Result<(), OutputError> {
        self.mark(ctm, path, true);
        Ok(())
    }

    fn stroke(
        &mut self,
        ctm: &Transform,
        _colorspace: &ColorSpace,
        _color: &[f64],
        path: &Shape,
    ) -> Result<(), OutputError> {
        self.mark(ctm, path, false);
        Ok(())
    }

    fn begin_word(&mut self) -> Result<(), OutputError> {
        self.word_start = true;
        Ok(())
    }

    fn end_word(&mut self) -> Result<(), OutputError> {
        Ok(())
    }

    fn end_line(&mut self) -> Result<(), OutputError> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pdf_extract::{Object, Stream};

    fn name(n: &str) -> Object {
        Object::Name(n.as_bytes().to_vec())
    }

    fn dict(pairs: Vec<(&str, Object)>) -> Dictionary {
        let mut d = Dictionary::new();
        for (k, v) in pairs {
            d.set(k, v);
        }
        d
    }

    /// A one-page PDF showing `text` in 12 pt Helvetica, with an optional
    /// attachment, saved to bytes.
    fn pdf(text: &str, attachment: Option<(&str, &str)>) -> Vec<u8> {
        pdf_with(
            &format!("BT /F1 12 Tf 72 720 Td ({text}) Tj ET"),
            attachment,
        )
    }

    /// A one-page US Letter PDF drawing `content` with Helvetica as /F1.
    fn pdf_with(content: &str, attachment: Option<(&str, &str)>) -> Vec<u8> {
        let mut doc = Document::with_version("1.7");
        let pages_id = doc.new_object_id();

        let font = doc.add_object(dict(vec![
            ("Type", name("Font")),
            ("Subtype", name("Type1")),
            ("BaseFont", name("Helvetica")),
        ]));
        // F2 gives no widths, as some PDFs do.
        let no_widths = doc.add_object(dict(vec![
            ("Type", name("Font")),
            ("Subtype", name("Type1")),
            ("BaseFont", name("Helvetica")),
            ("FirstChar", 32.into()),
            ("LastChar", 126.into()),
            ("Widths", Object::Array(vec![0.into(); 95])),
        ]));
        let content = doc.add_object(Stream::new(Dictionary::new(), content.as_bytes().to_vec()));
        let resources = dict(vec![(
            "Font",
            Object::Dictionary(dict(vec![("F1", font.into()), ("F2", no_widths.into())])),
        )]);
        let page = doc.add_object(dict(vec![
            ("Type", name("Page")),
            ("Parent", pages_id.into()),
            ("Contents", content.into()),
            ("Resources", Object::Dictionary(resources)),
            (
                "MediaBox",
                Object::Array(vec![0.into(), 0.into(), 612.into(), 792.into()]),
            ),
        ]));
        doc.objects.insert(
            pages_id,
            Object::Dictionary(dict(vec![
                ("Type", name("Pages")),
                ("Kids", Object::Array(vec![page.into()])),
                ("Count", 1.into()),
            ])),
        );

        let mut catalog = dict(vec![("Type", name("Catalog")), ("Pages", pages_id.into())]);

        if let Some((file, data)) = attachment {
            let stream = doc.add_object(Stream::new(
                dict(vec![("Type", name("EmbeddedFile"))]),
                data.as_bytes().to_vec(),
            ));
            let spec = doc.add_object(dict(vec![
                ("Type", name("Filespec")),
                ("F", Object::string_literal(file)),
                ("UF", Object::string_literal(file)),
                ("EF", Object::Dictionary(dict(vec![("F", stream.into())]))),
            ]));
            let files = dict(vec![(
                "Names",
                Object::Array(vec![Object::string_literal(file), spec.into()]),
            )]);
            catalog.set(
                "Names",
                Object::Dictionary(dict(vec![("EmbeddedFiles", Object::Dictionary(files))])),
            );
        }

        let catalog = doc.add_object(catalog);
        doc.trailer.set("Root", catalog);

        let mut bytes = Vec::new();
        doc.save_to(&mut bytes).unwrap();
        bytes
    }

    #[test]
    fn reads_notepads_attachment_and_skips_the_text() {
        let json = r#"{"notepad":1,"title":"Rent ₹"}"#;
        let read = read(&pdf("Rent", Some((ATTACHMENT, json)))).unwrap();
        assert_eq!(read.note.as_deref(), Some(json));
        assert!(read.pages.is_empty());
        assert!(!read.encrypted);
    }

    #[test]
    fn reads_the_text_of_a_pdf_without_the_attachment() {
        let read = read(&pdf(
            "Hello from another program",
            Some(("other.json", "{}")),
        ))
        .unwrap();
        assert_eq!(read.note, None);
        assert_eq!(read.pages.len(), 1);
        assert_eq!(read.pages[0].lines[0].text, "Hello from another program");
    }

    #[test]
    fn gives_each_line_with_its_place_and_size() {
        let read = read(&pdf_with(
            "BT /F1 24 Tf 72 720 Td (Big title) Tj ET \
             BT /F1 12 Tf 90 690 Td (Body text) Tj ET \
             BT /F1 12 Tf 72 670 Td (Name) Tj 200 0 Td (Value) Tj ET",
            None,
        ))
        .unwrap();
        let page = &read.pages[0];
        assert_eq!((page.width, page.height), (612.0, 792.0));

        let lines: Vec<_> = page
            .lines
            .iter()
            .map(|l| (l.text.as_str(), l.x, l.y, l.size))
            .collect();
        assert_eq!(
            lines,
            vec![
                ("Big title", 72.0, 72.0, 24.0),
                ("Body text", 90.0, 102.0, 12.0),
                ("Name\tValue", 72.0, 122.0, 12.0),
            ]
        );
        assert!(page.lines[1].right > 90.0 + 40.0);
    }

    #[test]
    fn spaces_glyphs_that_have_no_width_by_their_place() {
        // Each glyph placed on its own, as Chrome does, in a font that gives
        // no widths: "044 12." with one space, not "0 4 4  1 2 .".
        let read = read(&pdf_with(
            "BT /F2 10 Tf 72 700 Td (0) Tj 5.6 0 Td (4) Tj 5.6 0 Td (4) Tj 5.6 0 Td ( ) Tj \
             2.8 0 Td (1) Tj 5.6 0 Td (2) Tj 5.6 0 Td (.) Tj 2.8 0 Td ( ) Tj 2.8 0 Td (A) Tj \
             20 0 Td (B) Tj ET",
            None,
        ))
        .unwrap();
        assert_eq!(read.pages[0].lines[0].text, "044 12. A B");
    }

    #[test]
    fn puts_bullets_drawn_as_shapes_in_front_of_their_lines() {
        // A disc, a ring, a wide box behind text, and a dot after a line.
        let read = read(&pdf_with(
            "72 696 4 4 re f BT /F1 12 Tf 84 694 Td (First) Tj ET \
             72 676 4 4 re S BT /F1 12 Tf 84 674 Td (Second) Tj ET \
             60 650 300 20 re f BT /F1 12 Tf 72 654 Td (Third) Tj ET 200 656 4 4 re f",
            None,
        ))
        .unwrap();
        let lines: Vec<_> = read.pages[0]
            .lines
            .iter()
            .map(|l| (l.text.as_str(), l.x))
            .collect();
        assert_eq!(
            lines,
            vec![("• First", 72.0), ("◦ Second", 72.0), ("Third", 72.0)]
        );
    }

    #[test]
    fn leaves_out_text_that_is_not_horizontal() {
        let read = read(&pdf_with(
            "BT /F1 12 Tf 0 1 -1 0 30 400 Tm (Sideways) Tj ET \
             BT /F1 12 Tf 72 720 Td (Upright) Tj ET",
            None,
        ))
        .unwrap();
        let texts: Vec<_> = read.pages[0].lines.iter().map(|l| &l.text).collect();
        assert_eq!(texts, vec!["Upright"]);
    }

    #[test]
    fn refuses_what_is_not_a_pdf() {
        assert!(read(b"just some text").is_err());
    }

    #[test]
    fn run_writes_json() {
        let dir = std::env::temp_dir().join(format!("notepad-read-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let input = dir.join("in.pdf");
        let output = dir.join("out.json");
        fs::write(&input, pdf("Hi", None)).unwrap();

        run(&input, &output).unwrap();
        let json: serde_json::Value = serde_json::from_slice(&fs::read(&output).unwrap()).unwrap();
        assert_eq!(json["note"], serde_json::Value::Null);
        assert_eq!(json["encrypted"], false);
        assert_eq!(json["pages"][0]["lines"][0]["text"], "Hi");
        assert_eq!(json["pages"][0]["lines"][0]["size"], 12.0);
        fs::remove_dir_all(&dir).unwrap();
    }
}
