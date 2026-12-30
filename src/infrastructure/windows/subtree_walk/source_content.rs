//! Match filenames or literal text in ordinary source/config/text files.
//! Content is read by the UI process, never the privileged index service.

use super::{visit_folder, WalkEnd, EMIT_BATCH};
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
    // reading bytes. A failed resolution permits filename matches only.
    let resolved_prefix = root.canonicalize().ok().map(|path| {
        let mut prefix = comparable_path(&path);
        prefix.push('\\');
        prefix
    });
    let mut pending = vec![root.to_path_buf()];
    let mut batch = Vec::new();
    let mut found = 0;
    let mut end = WalkEnd::Complete;
    // Reuse one input buffer, growing only to the explicit maximum.
    let mut bytes = Vec::new();

    while let Some(folder) = pending.pop() {
        if is_cancelled() {
            end = WalkEnd::Cancelled;
            break;
        }
        visit_folder(&folder, is_onedrive, show_hidden, |entry, descend, attrs| {
            if is_cancelled() {
                end = WalkEnd::Cancelled;
                return false;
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
            let matches = name_query.matches(&entry.name)
                || (attrs & CONTENT_SKIP_ATTRIBUTES == 0
                    && entry.size <= MAX_CONTENT_BYTES
                    && supported_text_name(&entry.path)
                    && resolved_prefix.as_ref().is_some_and(|prefix| {
                        file_contains(&entry.path, prefix, &text_query, &is_cancelled, &mut bytes)
                    }));
            if is_cancelled() {
                end = WalkEnd::Cancelled;
                return false;
            }
            if matches {
                batch.push(entry);
                found += 1;
                if batch.len() >= EMIT_BATCH {
                    emit(std::mem::take(&mut batch));
                }
                if found >= limit {
                    end = WalkEnd::Truncated;
                    return false;
                }
            }
            true
        });
        if end != WalkEnd::Complete {
            break;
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

fn file_contains(
    path: &Path,
    root_prefix: &str,
    lower_query: &str,
    cancelled: &impl Fn() -> bool,
    bytes: &mut Vec<u8>,
) -> bool {
    if cancelled() {
        return false;
    }
    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return false;
    };
    if !meta.is_file() || meta.file_attributes() & CONTENT_SKIP_ATTRIBUTES != 0
        || meta.len() > MAX_CONTENT_BYTES
    {
        return false;
    }
    let Ok(mut file) = OpenOptions::new()
        .read(true)
        .custom_flags(OPEN_REPARSE_POINT | OPEN_NO_RECALL)
        .open(path)
    else {
        return false;
    };
    let Ok(meta) = file.metadata() else {
        return false;
    };
    if !meta.is_file() || meta.file_attributes() & CONTENT_SKIP_ATTRIBUTES != 0
        || meta.len() > MAX_CONTENT_BYTES
    {
        return false;
    }
    // Don't read through a parent directory which was swapped for a junction
    // since enumeration. If Windows cannot resolve the handle, fail closed.
    let Ok(actual) = final_path_from_file(&file) else {
        return false;
    };
    if !comparable_path(&actual).starts_with(root_prefix) {
        return false;
    }
    bytes.clear();
    let mut chunk = [0u8; READ_CHUNK];
    loop {
        if cancelled() {
            return false;
        }
        let Ok(count) = file.read(&mut chunk) else {
            return false;
        };
        if count == 0 {
            break;
        }
        if bytes.len() as u64 + count as u64 > MAX_CONTENT_BYTES {
            return false;
        }
        bytes.extend_from_slice(&chunk[..count]);
    }
    !cancelled() && content_contains(bytes, lower_query)
}

fn content_contains(bytes: &[u8], lower_query: &str) -> bool {
    if bytes.is_empty() || lower_query.is_empty() {
        return false;
    }
    let Ok(text) = decode_text(bytes, false) else {
        return false;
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
        return false;
    }
    if text.text.to_lowercase().contains(lower_query) {
        return true;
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
            return korean.to_lowercase().contains(lower_query);
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn supported_source_extensions_exclude_binary_formats() {
        for name in ["Main.PHP", "page.asp", "x.aspx", "form.frm", "module.bas",
            "main.rs", "a.html", "a.css", "app.js", "settings.properties", ".env",
            "Dockerfile", "Makefile", "x.vbs"]
        {
            assert!(supported_text_name(Path::new(name)), "{name}");
        }
        for name in ["a.exe", "a.dll", "a.zip", "a.png", "a.mdf", "a.docx", "a.frx"] {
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
        let end = walk_content_subtree(root.path(), "query", true, 10, || false,
            |batch| hits.extend(batch.into_iter().map(|file| file.name)));
        hits.sort();
        assert_eq!(hits, ["legacy.asp", "module.php", "query-both.txt", "query-name.bin"]);
        assert_eq!(end, WalkEnd::Complete);
        let mut count = 0;
        let end = walk_content_subtree(root.path(), "query", true, 1, || false,
            |batch| count += batch.len());
        assert_eq!(end, WalkEnd::Truncated);
        assert_eq!(count, 1);
        let end = walk_content_subtree(root.path(), "query", true, 10, || true,
            |_| panic!("cancelled search emitted results"));
        assert_eq!(end, WalkEnd::Cancelled);
    }
}
