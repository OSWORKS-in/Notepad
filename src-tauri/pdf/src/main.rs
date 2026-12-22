//! `osworks-notepad-pdf`: makes the PDF files for Notepad's export.
//!
//! A small, offline Typst runner. Notepad writes each note as `note.json`
//! (plus its pictures) into a folder of its own, then runs:
//!
//! ```text
//! osworks-notepad-pdf --template note.typ --fonts <dir> --jobs jobs.json
//! ```
//!
//! `jobs.json` is a list of `{"dir": "...", "output": "..."}`. For each job the
//! template is compiled with that folder as its project root, so the template
//! reads `note.json` and the pictures from there, and the PDF is written to
//! `output`. Fonts are loaded once for all jobs: the app's own (`--fonts`)
//! first, then the computer's, which cover Indian scripts.
//!
//! Nothing is downloaded: the template may not import packages. The note's
//! text is read as JSON data, never parsed as Typst markup.
//!
//! Exit code 0 when every PDF was written; otherwise 1, with one line per
//! failed job on stderr.
//!
//! For importing, `osworks-notepad-pdf --read <pdf> --out <json>` writes what
//! Notepad needs from a PDF (see `read.rs`).

// On Windows, run without opening a console window; Notepad reads the
// output through pipes.
#![windows_subsystem = "windows"]

mod read;

use std::fs;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use serde::Deserialize;
use typst::diag::{FileError, FileResult, Severity};
use typst::foundations::{Bytes, Datetime, Duration};
use typst::syntax::{FileId, RootedPath, Source, VirtualPath, VirtualRoot};
use typst::text::{Font, FontBook};
use typst::utils::LazyHash;
use typst::{Library, LibraryExt, World};
use typst_kit::fonts::{self, FontStore};
use typst_layout::PagedDocument;

#[derive(Deserialize)]
struct Job {
    dir: PathBuf,
    output: PathBuf,
}

enum Args {
    Make {
        template: PathBuf,
        fonts: Option<PathBuf>,
        jobs: PathBuf,
    },
    Read {
        input: PathBuf,
        output: PathBuf,
    },
}

/// One compile: the template, a job folder as the root, and the shared fonts.
struct NoteWorld<'a> {
    library: &'a LazyHash<Library>,
    fonts: &'a FontStore,
    main: FileId,
    template: Source,
    root: PathBuf,
}

impl World for NoteWorld<'_> {
    fn library(&self) -> &LazyHash<Library> {
        self.library
    }

    fn book(&self) -> &LazyHash<FontBook> {
        self.fonts.book()
    }

    fn main(&self) -> FileId {
        self.main
    }

    fn source(&self, id: FileId) -> FileResult<Source> {
        if id == self.main {
            Ok(self.template.clone())
        } else {
            Err(FileError::NotSource)
        }
    }

    fn file(&self, id: FileId) -> FileResult<Bytes> {
        if id == self.main {
            return Ok(Bytes::from_string(self.template.text().to_owned()));
        }
        let rooted = id.get();
        if *rooted.root() != VirtualRoot::Project {
            return Err(FileError::Other(Some("packages are not available".into())));
        }
        let path = rooted
            .vpath()
            .realize(&self.root)
            .map_err(FileError::Realize)?;
        fs::read(&path)
            .map(Bytes::new)
            .map_err(|err| FileError::from_io(err, &path))
    }

    fn font(&self, index: usize) -> Option<Font> {
        self.fonts.font(index)
    }

    fn today(&self, _offset: Option<Duration>) -> Option<Datetime> {
        None
    }
}

fn parse_args() -> Result<Args, String> {
    let mut template = None;
    let mut fonts = None;
    let mut jobs = None;
    let mut input = None;
    let mut output = None;
    let mut args = std::env::args_os().skip(1);
    while let Some(flag) = args.next() {
        let value = args
            .next()
            .map(PathBuf::from)
            .ok_or_else(|| format!("{} needs a value", flag.to_string_lossy()))?;
        match flag.to_str() {
            Some("--template") => template = Some(value),
            Some("--fonts") => fonts = Some(value),
            Some("--jobs") => jobs = Some(value),
            Some("--read") => input = Some(value),
            Some("--out") => output = Some(value),
            _ => return Err(format!("unknown option {}", flag.to_string_lossy())),
        }
    }
    if let Some(input) = input {
        return Ok(Args::Read {
            input,
            output: output.ok_or("--out is required")?,
        });
    }
    Ok(Args::Make {
        template: template.ok_or("--template is required")?,
        fonts,
        jobs: jobs.ok_or("--jobs is required")?,
    })
}

fn load_fonts(dir: Option<&Path>) -> FontStore {
    let mut store = FontStore::new();
    if let Some(dir) = dir {
        store.extend(fonts::scan(dir));
    }
    store.extend(fonts::system());
    store
}

fn compile(world: &NoteWorld) -> Result<Vec<u8>, String> {
    let document = typst::compile::<PagedDocument>(world)
        .output
        .map_err(|errors| messages(&errors))?;
    typst_pdf::pdf(&document, &typst_pdf::PdfOptions::default()).map_err(|errors| messages(&errors))
}

fn messages(errors: &[typst::diag::SourceDiagnostic]) -> String {
    errors
        .iter()
        .filter(|e| e.severity == Severity::Error)
        .map(|e| e.message.as_str())
        .collect::<Vec<_>>()
        .join("; ")
}

/// Writes next to the target first, so a half-written PDF is never left behind.
fn write(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let mut part = path.as_os_str().to_owned();
    part.push(".part");
    let part = PathBuf::from(part);
    fs::write(&part, bytes)?;
    fs::rename(&part, path).inspect_err(|_| {
        let _ = fs::remove_file(&part);
    })
}

fn run() -> Result<usize, String> {
    match parse_args()? {
        Args::Read { input, output } => read::run(&input, &output).map(|()| 0),
        Args::Make {
            template,
            fonts,
            jobs,
        } => make(&template, fonts.as_deref(), &jobs),
    }
}

fn make(template: &Path, fonts: Option<&Path>, jobs: &Path) -> Result<usize, String> {
    let text = fs::read_to_string(template)
        .map_err(|e| format!("cannot read {}: {e}", template.display()))?;
    let jobs: Vec<Job> = fs::read(jobs)
        .map_err(|e| e.to_string())
        .and_then(|bytes| serde_json::from_slice(&bytes).map_err(|e| e.to_string()))
        .map_err(|e| format!("cannot read {}: {e}", jobs.display()))?;

    let main = RootedPath::new(
        VirtualRoot::Project,
        VirtualPath::new("main.typ").map_err(|e| e.to_string())?,
    )
    .intern();
    let template = Source::new(main, text);
    let library = LazyHash::new(Library::default());
    let fonts = load_fonts(fonts);

    let mut failed = 0;
    for job in &jobs {
        let world = NoteWorld {
            library: &library,
            fonts: &fonts,
            main,
            template: template.clone(),
            root: job.dir.clone(),
        };
        let result =
            compile(&world).and_then(|pdf| write(&job.output, &pdf).map_err(|e| e.to_string()));
        if let Err(message) = result {
            failed += 1;
            eprintln!("{}: {message}", job.dir.display());
        }
    }
    Ok(failed)
}

fn main() -> ExitCode {
    match run() {
        Ok(0) => ExitCode::SUCCESS,
        Ok(_) => ExitCode::FAILURE,
        Err(message) => {
            eprintln!("osworks-notepad-pdf: {message}");
            ExitCode::from(2)
        }
    }
}
