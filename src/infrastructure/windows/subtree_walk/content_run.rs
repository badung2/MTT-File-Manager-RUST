//! A generation-owned scan and its bounded, already-read source previews.

use crate::domain::file_entry::{FileEntry, FileVersion};
use rustc_hash::FxHashMap;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicU8, AtomicUsize, Ordering};
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

const MAX_PREVIEW_LINES: usize = 30;
const LINE_CHARS: usize = 200;
const STALL: Duration = Duration::from_secs(30);

#[derive(Debug)]
pub(crate) struct PreviewLine {
    pub number: usize,
    pub text: String,
    pub highlights: Vec<Range<usize>>,
}

#[derive(Debug)]
pub(crate) struct SourcePreview {
    pub match_line: usize,
    pub matching_lines: usize,
    pub lines: Vec<PreviewLine>,
}

impl SourcePreview {
    pub(super) fn from_text(text: &str, query: &str) -> Option<Self> {
        if query.is_empty() {
            return None;
        }
        // Locate matches in the decoded text, not in the filename or raw bytes.
        // Lowercasing can change a Unicode character's byte length.
        let lower = text.to_lowercase();
        let first = lower.find(query)?;
        let match_line = lower[..first].bytes().filter(|&byte| byte == b'\n').count() + 1;
        let (line_count, matching_lines) = lower.lines().fold((0, 0), |(total, matches), line| {
            (total + 1, matches + usize::from(line.contains(query)))
        });
        let count = line_count.min(MAX_PREVIEW_LINES);
        let start = context_start(line_count, match_line.saturating_sub(1), count);
        let lines = text.lines().zip(lower.lines()).enumerate()
            .skip(start)
            .take(count)
            .map(|(index, (line, lower_line))| preview_line(index + 1, line, lower_line, query))
            .collect();
        Some(Self { match_line, matching_lines: matching_lines.max(1), lines })
    }

    /// Smaller windows keep the first match visible, with context filled
    /// around it from the same already-decoded, versioned snapshot.
    pub(crate) fn lines_for_display(&self, limit: usize) -> &[PreviewLine] {
        let count = self.lines.len().min(limit);
        let matched = self.lines.first().map_or(0, |line| {
            self.match_line.saturating_sub(line.number)
        });
        let start = context_start(self.lines.len(), matched, count);
        &self.lines[start..start + count]
    }
}

fn context_start(total: usize, matched: usize, count: usize) -> usize {
    matched.saturating_sub(count.saturating_sub(1) / 2)
        .min(total.saturating_sub(count))
}

/// Convert lowercase matches back to original UTF-8 offsets. Clip long lines
/// around the first hit rather than hiding it beyond the edge of the preview.
fn preview_line(number: usize, line: &str, lower: &str, query: &str) -> PreviewLine {
    let mut matches = lower.match_indices(query).peekable();
    let mut ranges = Vec::new();
    if matches.peek().is_some() {
        let mut lower_offset = 0;
        let mut original_start = None;
        let mut current = matches.next().map(|(start, value)| start..start + value.len());
        for (offset, ch) in line.char_indices() {
            let next = lower_offset + ch.to_lowercase().map(char::len_utf8).sum::<usize>();
            while let Some(range) = current.as_ref() {
                if range.start >= next {
                    break;
                }
                let start = *original_start.get_or_insert(offset);
                if range.end > next {
                    break;
                }
                ranges.push(start..offset + ch.len_utf8());
                original_start = None;
                current = matches.next().map(|(start, value)| start..start + value.len());
            }
            if current.is_none() || ranges.first().is_some_and(|first| {
                offset.saturating_sub(first.start) >= LINE_CHARS * 4
            }) {
                break;
            }
            lower_offset = next;
        }
    }

    let first = ranges.first().map_or(0, |range| range.start);
    // The byte limit also bounds memory for very long lines in a large tree.
    let start = line[..first].char_indices().rev().nth(30).map_or(0, |(pos, _)| pos);
    let end = line[start..].char_indices().nth(LINE_CHARS)
        .map_or(line.len(), |(pos, _)| start + pos);
    let mut text = String::new();
    if start > 0 {
        text.push('…');
    }
    let prefix = text.len();
    text.push_str(&line[start..end]);
    if end < line.len() {
        text.push('…');
    }
    let highlights = ranges.into_iter().filter_map(|range| {
        let left = range.start.max(start);
        let right = range.end.min(end);
        (left < right).then(|| prefix + left - start..prefix + right - start)
    }).fold(Vec::<Range<usize>>::new(), |mut ranges, range| {
        // Lowercase expansion can yield multiple matches in one original glyph.
        if let Some(last) = ranges.last_mut() {
            if range.start <= last.end {
                last.end = last.end.max(range.end);
                return ranges;
            }
        }
        ranges.push(range);
        ranges
    });
    PreviewLine { number, text, highlights }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum ContentSearchStatus {
    Scanning,
    Complete,
    Truncated,
    Cancelled,
    TimedOut,
    Failed,
}

/// State belongs to one search invocation. No content is read on hover, or
/// sent to the filename indexing service.
pub(crate) struct ContentSearchRun {
    pub generation: usize,
    started: Instant,
    last_activity_ms: AtomicU64,
    scanned: AtomicUsize,
    unreadable_items: AtomicUsize,
    status: AtomicU8,
    previews: RwLock<FxHashMap<PathBuf, (FileVersion, Arc<SourcePreview>)>>,
}

impl ContentSearchRun {
    pub(crate) fn new(generation: usize) -> Self {
        Self {
            generation,
            started: Instant::now(),
            last_activity_ms: AtomicU64::new(0),
            scanned: AtomicUsize::new(0),
            unreadable_items: AtomicUsize::new(0),
            status: AtomicU8::new(ContentSearchStatus::Scanning as u8),
            previews: RwLock::default(),
        }
    }

    pub(super) fn heartbeat(&self, file_scanned: bool) {
        if file_scanned {
            self.scanned.fetch_add(1, Ordering::Relaxed);
        }
        self.last_activity_ms.store(self.started.elapsed().as_millis() as u64, Ordering::Relaxed);
    }

    pub(super) fn skip_unreadable(&self) {
        self.unreadable_items.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn scanned(&self) -> usize {
        self.scanned.load(Ordering::Relaxed)
    }

    pub(crate) fn unreadable_items(&self) -> usize {
        self.unreadable_items.load(Ordering::Relaxed)
    }

    pub(crate) fn stalled(&self) -> bool {
        self.status() == ContentSearchStatus::Scanning
            && (self.started.elapsed().as_millis() as u64)
                .saturating_sub(self.last_activity_ms.load(Ordering::Relaxed)) > STALL.as_millis() as u64
    }

    pub(crate) fn status(&self) -> ContentSearchStatus {
        use ContentSearchStatus::*;
        match self.status.load(Ordering::Acquire) {
            x if x == Scanning as u8 => Scanning,
            x if x == Complete as u8 => Complete,
            x if x == Truncated as u8 => Truncated,
            x if x == Cancelled as u8 => Cancelled,
            x if x == TimedOut as u8 => TimedOut,
            _ => Failed,
        }
    }

    /// Cancel, timeout and normal completion compete for a single terminal state.
    pub(crate) fn finish(&self, status: ContentSearchStatus) -> bool {
        self.status.compare_exchange(
            ContentSearchStatus::Scanning as u8, status as u8,
            Ordering::AcqRel, Ordering::Acquire,
        ).is_ok()
    }

    pub(crate) fn stopped(&self) -> bool {
        matches!(self.status(), ContentSearchStatus::Cancelled | ContentSearchStatus::TimedOut)
    }

    pub(super) fn store_preview(&self, entry: &FileEntry, preview: SourcePreview) {
        if let Ok(mut map) = self.previews.write() {
            map.insert(entry.path.clone(), (FileVersion::from(entry), Arc::new(preview)));
        }
    }

    // UI never waits for the worker's map write. A failed try_read is retried
    // next frame; no asynchronous hover request can outlive that hover.
    pub(crate) fn preview(&self, path: &Path, version: FileVersion) -> Result<Option<Arc<SourcePreview>>, ()> {
        let map = self.previews.try_read().map_err(|_| ())?;
        Ok(map.get(path).filter(|(existing, _)| *existing == version).map(|(_, preview)| preview.clone()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_has_context_and_original_unicode_highlights() {
        let text = (1..=20).map(|i| match i {
            7 => "한국어 İ Select SELECT".to_owned(),
            15 => "select again".to_owned(),
            _ => format!("line {i}"),
        }).collect::<Vec<_>>().join("\n");
        let preview = SourcePreview::from_text(&text, "select").unwrap();
        assert_eq!(preview.match_line, 7);
        assert_eq!(preview.matching_lines, 2);
        assert_eq!(preview.lines.first().unwrap().number, 1);
        assert_eq!(preview.lines.last().unwrap().number, 20);
        let line = &preview.lines[6];
        assert_eq!(line.highlights.iter().map(|range| &line.text[range.clone()]).collect::<Vec<_>>(), ["Select", "SELECT"]);
        assert!(SourcePreview::from_text(&text, "not here").is_none());
    }

    #[test]
    fn thirty_lines_refill_at_both_file_boundaries_and_clamp_around_match() {
        for (hit, first, last) in [(1, 1, 30), (25, 11, 40), (60, 31, 60)] {
            let text = (1..=60).map(|i| {
                if i == hit { "needle".to_owned() } else { format!("line {i}") }
            }).collect::<Vec<_>>().join("\r\n");
            let preview = SourcePreview::from_text(&text, "needle").unwrap();
            assert_eq!(preview.match_line, hit);
            assert_eq!(preview.lines.len(), 30);
            assert_eq!(preview.lines.first().unwrap().number, first);
            assert_eq!(preview.lines.last().unwrap().number, last);
            for limit in [1, 2, 7, 16, 30, 40] {
                let visible = preview.lines_for_display(limit);
                assert_eq!(visible.len(), limit.min(30));
                assert!(visible.iter().any(|line| line.number == hit && !line.highlights.is_empty()));
                assert!(visible.windows(2).all(|rows| rows[0].number + 1 == rows[1].number));
            }
            assert!(preview.lines_for_display(0).is_empty());
        }
    }

    #[test]
    fn long_lines_are_bounded_around_the_hit() {
        let text = format!("{} NEEDLE {}", "한".repeat(800), "x".repeat(800));
        let preview = SourcePreview::from_text(&text, "needle").unwrap();
        let line = &preview.lines[0];
        assert!(line.text.chars().count() <= LINE_CHARS + 2);
        assert_eq!(&line.text[line.highlights[0].clone()], "NEEDLE");
        let repeated = "a".repeat(100_000);
        let repeated = SourcePreview::from_text(&repeated, "a").unwrap();
        assert!(repeated.lines[0].highlights.len() <= LINE_CHARS);
    }

    #[test]
    fn preview_is_scoped_to_exact_path_version_and_search_generation() {
        let path = PathBuf::from("synthetic-search-source.txt");
        let mut entry = FileEntry::from_path(path.clone(), false);
        entry.size = 5;
        entry.modified = 7;
        entry.created = Some(1);
        let run = ContentSearchRun::new(11);
        run.store_preview(&entry, SourcePreview::from_text("needle", "needle").unwrap());
        let version = FileVersion::from(&entry);
        assert!(run.preview(&path, version).unwrap().is_some());
        assert!(run.preview(Path::new("name-only.txt"), version).unwrap().is_none());
        assert!(ContentSearchRun::new(12).preview(&path, version).unwrap().is_none());
        entry.size += 1;
        assert!(run.preview(&path, FileVersion::from(&entry)).unwrap().is_none());
    }

    #[test]
    fn cancelled_or_timed_out_scan_cannot_be_reported_complete() {
        let run = ContentSearchRun::new(1);
        run.heartbeat(true);
        assert_eq!(run.scanned(), 1);
        assert!(run.finish(ContentSearchStatus::TimedOut));
        assert!(run.stopped());
        assert!(!run.finish(ContentSearchStatus::Complete));
        assert_eq!(run.status(), ContentSearchStatus::TimedOut);
    }
}
