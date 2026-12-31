//! Match filenames or literal text in ordinary source/config/text files.
//! Content is read by the UI process, never the privileged index service.

use super::{visit_folder, ContentSearchRun, SourcePreview, WalkEnd, EMIT_BATCH};
use std::time::{Duration, Instant};
use crate::domain::file_entry::FileEntry;
use crate::infrastructure::onedrive;
use crate::infrastructure::windows::shell_operations::{comparable_path, final_path_from_file};
use crate::text_viewer::encoding::decode_text;
use mtt_search_protocol::name_query::NameQuery;
use std::fs::OpenOptions;
use std::io::Read;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::path::Path;

// These documented Windows file attributes exclude objects whose content might
// redirect to a different object, or cause an implicit cloud recall.
const DIRECTORY: u32 = 0x10;
const REPARSE_POINT: u32 = 0x400;
const OFFLINE: u32 = 0x1000;
const RECALL_ON_OPEN: u32 = 0x40000;
const RECALL_ON_DATA_ACCESS: u32 = 0x400000;
const CONTENT_SKIP_ATTRIBUTES: u32 =
    DIRECTORY | REPARSE_POINT | OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS;
const OPEN_REPARSE_POINT: u32 = 0x0020_0000;
const OPEN_NO_RECALL: u32 = 0x0010_0000;

/// A deliberately bounded initial content scan. Filename matches are never
/// excluded by this cap. The file is skipped, not searched partially.
pub(crate) const MAX_CONTENT_BYTES: u64 = 8 * 1024 * 1024;
const READ_CHUNK: usize = 64 * 1024;

pub(crate) fn walk_content_subtree(
    root: &Path,
    query: &str,
    show_hidden: bool,
    limit: usize,
    is_cancelled: impl Fn() -> bool,
    run: &ContentSearchRun,
    mut emit: impl FnMut(Vec<FileEntry>),
) -> WalkEnd {
    if is_cancelled() {
        return WalkEnd::Cancelled;
    }
    let query = query.trim();
    if query.is_empty() {
        return WalkEnd::Complete;
    }
    if limit == 0 {
        return WalkEnd::Truncated;
    }
    let name_query = NameQuery::new(query);
    let text_query = query.to_lowercase();
    let is_onedrive = onedrive::is_cloud_sync_path(root);
    // Check the actual open file is still below the resolved folder before
    // reading bytes. If this fails, report an incomplete search rather
    // than silently claiming there was no matching content.
    let Ok(resolved_root) = root.canonicalize() else {
        return WalkEnd::Failed;
    };
    let mut resolved_prefix = comparable_path(&resolved_root);
    resolved_prefix.push('\\');
    let mut pending = vec![root.to_path_buf()];
    let mut batch = Vec::new();
    let mut found = 0;
    let mut end = WalkEnd::Complete;
    let mut last_emit = Instant::now();
    let flush_interval = Duration::from_millis(100);
    // Reuse one input buffer, growing only to the explicit maximum.
    let mut bytes = Vec::new();

    while let Some(folder) = pending.pop() {
        if is_cancelled() {
            end = WalkEnd::Cancelled;
            break;
        }
        run.heartbeat(false);
        let enumerated = visit_folder(&folder, is_onedrive, show_hidden, |entry, descend, attrs| {
            if is_cancelled() {
                end = WalkEnd::Cancelled;
                return false;
            }
            run.heartbeat(false);
            // Flush matches before the next blocking filesystem call.
            if !batch.is_empty() && last_emit.elapsed() >= flush_interval {
                emit(std::mem::take(&mut batch));
                last_emit = Instant::now();
            }
            if let Some(child) = descend {
                // Never traverse any reparse or recalled directory in this
                // mode, even if the default name search can list it.
                if attrs & (REPARSE_POINT | OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS) == 0 {
                    pending.push(child);
                }
            }
            // Actual folder names are handled by the filename/folder mode;
            // virtual archive entries are real files and may match by name.
            if attrs & DIRECTORY != 0 {
                return true;
            }
            let preview = if attrs & CONTENT_SKIP_ATTRIBUTES == 0
                && entry.size <= MAX_CONTENT_BYTES && supported_text_name(&entry.path)
            {
                match file_preview(&entry.path, &resolved_prefix, &text_query, &is_cancelled, run, &mut bytes) {
                    Ok(preview) => preview,
                    Err(()) => {
                        run.skip_unreadable();
                        None
                    }
                }
            } else {
                None
            };
            run.heartbeat(true);
            let matches = name_query.matches(&entry.name) || preview.is_some();
            if is_cancelled() {
                end = WalkEnd::Cancelled;
                return false;
            }
            if matches {
                if let Some(preview) = preview {
                    run.store_preview(&entry, preview);
                }
                batch.push(entry);
                found += 1;
                if found <= 16 || batch.len() >= EMIT_BATCH || last_emit.elapsed() >= flush_interval {
                    emit(std::mem::take(&mut batch));
                    last_emit = Instant::now();
                }
                if found >= limit {
                    end = WalkEnd::Truncated;
                    return false;
                }
            }
            true
        });
        if !enumerated {
            if folder == root {
                end = WalkEnd::Failed;
            } else {
                run.skip_unreadable();
            }
        }
        if end != WalkEnd::Complete {
            break;
        }
        if !batch.is_empty() && last_emit.elapsed() >= flush_interval {
            emit(std::mem::take(&mut batch));
            last_emit = Instant::now();
        }
    }
    if !batch.is_empty() && end != WalkEnd::Cancelled {
        emit(batch);
    }
    end
}

fn supported_text_name(path: &Path) -> bool {
    let Some(name) = path.file_name().and_then(|value| value.to_str()) else {
        return false;
    };
    let name = name.to_ascii_lowercase();
    if matches!(
        name.as_str(),
        "makefile" | "gnumakefile" | "dockerfile" | "containerfile"
        | "cmakelists.txt" | "rakefile" | "gemfile" | "procfile"
        | ".editorconfig" | ".gitignore" | ".gitattributes" | ".npmignore"
        | ".dockerignore" | ".gitmodules" | ".env" | ".env.example" | ".htaccess"
        | ".bashrc" | ".zshrc" | ".profile" | "license" | "readme" | "notice"
    ) {
        return true;
    }
    let extension = name.rsplit_once('.').map(|(_, ext)| ext).unwrap_or("");
    matches!(
        extension,
        "txt" | "text" | "log" | "md" | "markdown" | "rst" | "adoc"
        | "php" | "php3" | "php4" | "php5" | "phtml" | "inc"
        | "asp" | "aspx" | "ascx" | "ashx" | "asmx" | "master" | "cshtml" | "vbhtml"
        | "jsp" | "jspx" | "cfm" | "cfc" | "twig" | "liquid" | "ejs" | "hbs" | "mustache" | "erb" | "haml" | "pug"
        | "htm" | "html" | "xhtml" | "css" | "scss" | "sass" | "less"
        | "js" | "mjs" | "cjs" | "jsx" | "ts" | "tsx" | "vue" | "svelte"
        | "vb" | "vbs" | "vba" | "bas" | "cls" | "frm" | "ctl" | "vbp" | "vbg"
        | "rs" | "c" | "h" | "cpp" | "cxx" | "cc" | "hpp" | "hxx" | "cs" | "fs" | "fsx"
        | "java" | "kt" | "kts" | "scala" | "go" | "py" | "pyw" | "rb" | "pl" | "pm"
        | "lua" | "r" | "swift" | "dart" | "pas" | "dpr" | "pp" | "m" | "mm"
        | "sql" | "ps1" | "psm1" | "psd1" | "bat" | "cmd" | "sh" | "bash" | "zsh" | "fish"
        | "xml" | "xsl" | "xslt" | "xsd" | "svg" | "json" | "jsonc" | "jsonl"
        | "ini" | "inf" | "cfg" | "conf" | "config" | "properties" | "toml" | "yaml" | "yml"
        | "csv" | "tsv" | "env" | "sln" | "csproj" | "vbproj" | "vcxproj" | "props" | "targets"
        | "gradle" | "lock" | "cmake" | "make" | "asm" | "s" | "proto" | "graphql" | "gql"
        | "diff" | "patch" | "tex" | "bib" | "reg" | "rc" | "manifest" | "resx" | "editorconfig"
    )
}

fn file_preview(
    path: &Path,
    root_prefix: &str,
    lower_query: &str,
    cancelled: &impl Fn() -> bool,
    run: &ContentSearchRun,
    bytes: &mut Vec<u8>,
) -> Result<Option<SourcePreview>, ()> {
    if cancelled() {
        return Ok(None);
    }
    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return Err(());
    };
    if !meta.is_file() || meta.file_attributes() & CONTENT_SKIP_ATTRIBUTES != 0
        || meta.len() > MAX_CONTENT_BYTES
    {
        return Ok(None);
    }
    let Ok(mut file) = OpenOptions::new()
        .read(true)
        .custom_flags(OPEN_REPARSE_POINT | OPEN_NO_RECALL)
        .open(path)
    else {
        return Err(());
    };
    let Ok(meta) = file.metadata() else {
        return Err(());
    };
    if !meta.is_file() || meta.file_attributes() & CONTENT_SKIP_ATTRIBUTES != 0
        || meta.len() > MAX_CONTENT_BYTES
    {
        return Ok(None);
    }
    // Don't read through a parent directory which was swapped for a junction
    // since enumeration. If Windows cannot resolve the handle, fail closed.
    let Ok(actual) = final_path_from_file(&file) else {
        return Err(());
    };
    if !comparable_path(&actual).starts_with(root_prefix) {
        return Ok(None);
    }
    bytes.clear();
    let mut chunk = [0u8; READ_CHUNK];
    loop {
        if cancelled() {
            return Ok(None);
        }
        let Ok(count) = file.read(&mut chunk) else {
            return Err(());
        };
        if count == 0 {
            break;
        }
        if bytes.len() as u64 + count as u64 > MAX_CONTENT_BYTES {
            return Ok(None);
        }
        bytes.extend_from_slice(&chunk[..count]);
        run.heartbeat(false);
    }
    Ok(if cancelled() { None } else { content_preview(bytes, lower_query) })
}

fn content_preview(bytes: &[u8], lower_query: &str) -> Option<SourcePreview> {
    if bytes.is_empty() || lower_query.is_empty() {
        return None;
    }
    let Ok(text) = decode_text(bytes, false) else {
        return None;
    };
    // A source extension is not proof of text. Reject unexpected control
    // data and malformed/replacement-heavy decodes across the entire file.
    let mut controls = 0usize;
    let mut invalid = 0usize;
    let mut chars = 0usize;
    for c in text.text.chars() {
        chars += 1;
        controls += usize::from(c.is_control()
            && !matches!(c, '\n' | '\r' | '\t' | '\u{000c}'));
        invalid += usize::from(c == '\u{fffd}');
    }
    if controls > 4 || invalid > 4.max(chars / 100) {
        return None;
    }
    if let Some(preview) = SourcePreview::from_text(&text.text, lower_query) {
        return Some(preview);
    }
    // The legacy viewer guesses encoding from the document as a whole.
    // Where a Korean search string is present, disambiguate valid CP949
    // data if the detector selected a different non-UTF encoding.
    if !text.encoding.starts_with("UTF-")
        && text.encoding != "EUC-KR"
        && lower_query.chars().any(|c| ('가'..='힣').contains(&c))
    {
        if let Some(korean) = encoding_rs::EUC_KR
            .decode_without_bom_handling_and_without_replacement(bytes)
        {
            return SourcePreview::from_text(&korean, lower_query);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn content_contains(bytes: &[u8], query: &str) -> bool {
        content_preview(bytes, query).is_some()
    }

    #[test]
    fn supported_source_extensions_exclude_binary_formats() {
        for name in ["Main.PHP", "page.asp", "x.aspx", "form.frm", "module.bas",
            "main.rs", "a.html", "a.css", "app.js", "settings.properties", ".env",
            "Dockerfile", "Makefile", "x.vbs"]
        {
            assert!(supported_text_name(Path::new(name)), "{name}");
        }
        for name in ["a.exe", "a.dll", "a.zip", "a.png", "a.mdf", "a.docx", "a.frx", "hash.body", "a4b0f123456789"] {
            assert!(!supported_text_name(Path::new(name)), "{name}");
        }
    }

    #[test]
    fn utf8_utf16_and_cp949_literal_case_insensitive() {
        let sample = "개발자 SELECT * FROM 학생";
        let query = "select * from 학생";
        assert!(content_contains(sample.as_bytes(), query));
        let mut bom = vec![0xef, 0xbb, 0xbf];
        bom.extend_from_slice(sample.as_bytes());
        assert!(content_contains(&bom, query));
        for little_endian in [true, false] {
            let mut bytes = if little_endian { vec![0xff, 0xfe] } else { vec![0xfe, 0xff] };
            for unit in sample.encode_utf16() {
                bytes.extend(if little_endian { unit.to_le_bytes() } else { unit.to_be_bytes() });
            }
            assert!(content_contains(&bytes, query));
        }
        let (legacy, _, errors) = encoding_rs::EUC_KR.encode(sample);
        assert!(!errors);
        assert!(content_contains(&legacy, query));
        assert!(content_contains(b"caf\xe9 SELECT 42", "café"));
        let bomless = "SELECT * FROM table;".encode_utf16()
            .flat_map(u16::to_le_bytes).collect::<Vec<_>>();
        assert!(content_contains(&bomless, "select * from"));
        assert!(!content_contains(sample.as_bytes(), "select * from teacher"));
    }

    #[test]
    fn binary_disguised_as_source_is_rejected() {
        assert!(!content_contains(b"SELECT\0\x01\x02\x03", "select"));
        let mut bytes = vec![0x01; 32];
        bytes.extend_from_slice(b"SELECT");
        assert!(!content_contains(&bytes, "select"));
        assert!(!content_contains(b"hello", ""));
    }

    #[test]
    fn decoded_preview_uses_actual_matching_text_and_context() {
        let source = "첫줄\n다음\n검색어 SELECT select\n끝";
        let (cp949, _, errors) = encoding_rs::EUC_KR.encode(source);
        assert!(!errors);
        let preview = content_preview(&cp949, "검색어").unwrap();
        assert_eq!(preview.match_line, 3);
        assert_eq!(preview.lines[2].text, "검색어 SELECT select");
        let utf16 = [0xff, 0xfe].into_iter().chain(source.encode_utf16().flat_map(u16::to_le_bytes)).collect::<Vec<_>>();
        let preview = content_preview(&utf16, "select").unwrap();
        assert_eq!(preview.match_line, 3);
        assert_eq!(preview.lines[2].highlights.len(), 2);
    }

    #[test]
    fn first_hit_is_emitted_and_previews_are_path_and_version_specific() {
        use crate::domain::file_entry::FileVersion;
        let root = tempfile::tempdir().unwrap();
        for (folder, line) in [("one", "needle first"), ("two", "needle second")] {
            std::fs::create_dir(root.path().join(folder)).unwrap();
            std::fs::write(root.path().join(folder).join("same.asp"), line).unwrap();
        }
        let run = ContentSearchRun::new(1);
        let mut batch_lengths = Vec::new();
        let mut emitted = Vec::new();
        let end = walk_content_subtree(root.path(), "needle", true, 10, || false, &run, |batch| {
            batch_lengths.push(batch.len());
            for file in batch {
                let preview = run.preview(&file.path, FileVersion::from(&file)).unwrap().unwrap();
                emitted.push(preview.lines[0].text.clone());
            }
        });
        assert_eq!(end, WalkEnd::Complete);
        assert_eq!(batch_lengths.first(), Some(&1));
        emitted.sort();
        assert_eq!(emitted, ["needle first", "needle second"]);
        assert_eq!(run.scanned(), 2);
        assert!(ContentSearchRun::new(2).preview(&root.path().join("one/same.asp"), FileVersion::default()).unwrap().is_none());
    }

    #[test]
    fn missing_root_is_failed_not_an_empty_success() {
        let root = tempfile::tempdir().unwrap();
        let run = ContentSearchRun::new(1);
        assert_eq!(walk_content_subtree(&root.path().join("missing"), "needle", true, 10, || false, &run, |_| {}), WalkEnd::Failed);
    }

    #[test]
    fn actual_recursive_or_search_and_limit() {
        let root = tempfile::tempdir().unwrap();
        let nested = root.path().join("query-directory");
        std::fs::create_dir_all(nested.join("deep")).unwrap();
        std::fs::write(root.path().join("query-name.bin"), b"X").unwrap();
        std::fs::write(nested.join("module.php"), b"<?php echo 'QUERY';").unwrap();
        std::fs::write(nested.join("deep").join("legacy.asp"), br#"<% Response.Write("QUERY") %>"#).unwrap();
        std::fs::write(nested.join("query-both.txt"), b"query").unwrap();
        std::fs::write(root.path().join("other.bin"), b"query").unwrap();
        std::fs::write(root.path().join("fake.txt"), b"query\0").unwrap();
        let oversize = root.path().join("oversize.txt");
        std::fs::write(&oversize, b"query").unwrap();
        let big = std::fs::OpenOptions::new().write(true).open(&oversize).unwrap();
        big.set_len(MAX_CONTENT_BYTES + 1).unwrap();
        drop(big);
        let mut hits = Vec::new();
        let end = walk_content_subtree(root.path(), "query", true, 10, || false, &ContentSearchRun::new(1),
            |batch| hits.extend(batch.into_iter().map(|file| file.name)));
        hits.sort();
        assert_eq!(hits, ["legacy.asp", "module.php", "query-both.txt", "query-name.bin"]);
        assert_eq!(end, WalkEnd::Complete);
        let mut count = 0;
        let end = walk_content_subtree(root.path(), "query", true, 1, || false, &ContentSearchRun::new(1),
            |batch| count += batch.len());
        assert_eq!(end, WalkEnd::Truncated);
        assert_eq!(count, 1);
        let end = walk_content_subtree(root.path(), "query", true, 10, || true, &ContentSearchRun::new(1),
            |_| panic!("cancelled search emitted results"));
        assert_eq!(end, WalkEnd::Cancelled);
    }
}
