//! `--read <pdf> --out <json>`: what Notepad needs to import a PDF.
//!
//! Writes `{"note": <text|null>, "pages": [<text>, ...], "encrypted": bool}`.
//! `note` is the `notepad-note.json` attachment of a PDF Notepad exported;
//! `pages` is the text of each page, for any other PDF.

use std::fs;
use std::panic::{self, AssertUnwindSafe};
use std::path::Path;

use pdf_extract::{Dictionary, Document, Object, PlainTextOutput};
use serde::Serialize;

const ATTACHMENT: &str = "notepad-note.json";
const MAX_ATTACHMENT: usize = 40 * 1024 * 1024;
const MAX_PAGES: u32 = 500;

#[derive(Serialize, Debug, PartialEq)]
pub struct Read {
    pub note: Option<String>,
    pub pages: Vec<String>,
    pub encrypted: bool,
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

/// The text of each page. A page whose fonts the extractor cannot handle
/// gives an empty string instead of stopping the import.
fn pages(doc: &Document) -> Vec<String> {
    let hook = panic::take_hook();
    panic::set_hook(Box::new(|_| {}));
    let pages = doc
        .get_pages()
        .keys()
        .take_while(|&&n| n <= MAX_PAGES)
        .map(|&n| {
            panic::catch_unwind(AssertUnwindSafe(|| {
                let mut text = String::new();
                let mut output = PlainTextOutput::new(&mut text);
                pdf_extract::output_doc_page(doc, &mut output, n)
                    .map(|_| text)
                    .unwrap_or_default()
            }))
            .unwrap_or_default()
        })
        .collect();
    panic::set_hook(hook);
    pages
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

    /// A one-page PDF showing `text` in Helvetica, with an optional
    /// attachment, saved to bytes.
    fn pdf(text: &str, attachment: Option<(&str, &str)>) -> Vec<u8> {
        let mut doc = Document::with_version("1.7");
        let pages_id = doc.new_object_id();

        let font = doc.add_object(dict(vec![
            ("Type", name("Font")),
            ("Subtype", name("Type1")),
            ("BaseFont", name("Helvetica")),
        ]));
        let content = format!("BT /F1 12 Tf 72 720 Td ({text}) Tj ET");
        let content = doc.add_object(Stream::new(Dictionary::new(), content.into_bytes()));
        let resources = dict(vec![(
            "Font",
            Object::Dictionary(dict(vec![("F1", font.into())])),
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
        assert!(read.pages[0].contains("Hello from another program"));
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
        assert!(json["pages"][0].as_str().unwrap().contains("Hi"));
        fs::remove_dir_all(&dir).unwrap();
    }
}
