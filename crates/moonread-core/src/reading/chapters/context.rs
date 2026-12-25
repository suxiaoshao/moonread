//! Resolve local numbering and repeated headings before publishing append-only results.
//! Only short candidates survive chunk boundaries. No body text or book-sized history.
use super::super::text_count::count_text_scalars;
use super::IndexedChapter;
use super::syntax::{self, Kind, Style, Volume, volume_name};
use std::collections::VecDeque;

const MAX_PENDING: usize = 256;

struct Candidate {
    heading: IndexedChapter,
    kind: Kind,
    prefix: Option<(Volume, String, u64)>,
    running_number: bool,
    lines_after: usize,
    chars_after: u64,
}

impl Candidate {
    fn volume(&self) -> Option<(Volume, &str)> {
        match &self.prefix {
            Some((key, title, _)) => Some((*key, title)),
            None => match self.kind {
                Kind::Volume(key) => Some((key, &self.heading.title)),
                _ => None,
            },
        }
    }

    fn has_body(&self, inside_chapter: bool) -> bool {
        // Short explanations between list items are common inside a named
        // chapter. A single unbroken paragraph must outgrow a title line.
        let minimum_lines =
            if inside_chapter && matches!(self.kind, Kind::Number(Style::Enumeration, _)) {
                3
            } else {
                2
            };
        self.lines_after >= minimum_lines || self.chars_after > 80
    }
}

#[derive(Default)]
pub(super) struct Resolver {
    pending: VecDeque<Candidate>,
    // A caller can drain the output at any chunk boundary. Keep the last
    // heading here until no adjacent copy can extend its body boundary.
    unpublished: Option<IndexedChapter>,
    volume: Option<(Volume, String)>,
    numbered: Option<(Style, u32)>,
    previous_part: bool,
    previous_explicit: Option<(u32, u64)>,
    in_contents: bool,
    in_notes: bool,
}

impl Resolver {
    pub(super) fn line(
        &mut self,
        s: &str,
        offset: u64,
        start: u64,
        end: u64,
        out: &mut Vec<IndexedChapter>,
    ) {
        let trimmed = s.trim_start();
        let Some(parsed) = syntax::parse(trimmed) else {
            let marker = matches!(trimmed, "目录" | "目錄" | "目录：" | "目錄：");
            // A chapter can end with several numbered notes. They neither
            // establish a sequence nor end the sequence of chapter titles.
            self.in_notes = matches!(trimmed, "注释" | "註釋" | "注释：" | "註釋：")
                || (self.in_notes && trimmed.starts_with(['(', '（']));
            if self.in_contents && matches!(trimmed, "正文" | "正文：" | "正文:") {
                self.pending.clear();
            }
            if marker {
                self.flush(out);
                self.numbered = None;
            }
            self.in_contents = marker;
            if let Some(last) = self.pending.back_mut() {
                last.lines_after += 1;
                last.chars_after += end - start;
            } else {
                self.publish(out);
            }
            return;
        };
        if self.in_notes
            && matches!(
                parsed.kind,
                Kind::Number(Style::Parenthesis | Style::Enumeration, _)
            )
        {
            return;
        }
        self.in_notes = false;
        // A repeated first heading marks the end of a copied contents list.
        // If the book only has these explicit headings, do not erase them.
        if self.in_contents
            && (self.pending.len() >= MAX_PENDING
                || self.pending.iter().any(|c| c.heading.title == parsed.title))
        {
            self.pending.clear();
        }
        let prefix = parsed.prefix.map(|(key, title)| {
            (
                key,
                title.to_owned(),
                offset + (s.len() - parsed.title.len()) as u64,
            )
        });
        self.pending.push_back(Candidate {
            heading: IndexedChapter {
                title: parsed.title.to_owned(),
                level: 1,
                start_utf8: offset,
                start_char_count: start,
                body_char_count: end,
            },
            kind: parsed.kind,
            running_number: prefix.is_none() && parsed.title.len() != trimmed.len(),
            prefix,
            lines_after: 0,
            chars_after: 0,
        });
        if !self.in_contents {
            self.drain(false, out);
        }
    }

    pub(super) fn flush(&mut self, out: &mut Vec<IndexedChapter>) {
        if self.in_contents {
            self.pending.clear();
        }
        self.drain(true, out);
        self.publish(out);
    }

    fn drain(&mut self, ending: bool, out: &mut Vec<IndexedChapter>) {
        while let Some(first) = self.pending.front() {
            let force = ending || self.pending.len() >= MAX_PENDING;
            if first.running_number {
                if self.pending.len() == 1 && !force {
                    break;
                }
                if first.lines_after == 0
                    && self.pending.get(1).is_some_and(|next| {
                        next.heading.title == first.heading.title && !next.running_number
                    })
                {
                    self.pending.pop_front();
                    continue;
                }
            }
            let level = match first.kind {
                Kind::Part => match self.part_level() {
                    Some(level) => level,
                    None if !force => break,
                    None => 1,
                },
                Kind::Number(style, n) => match self.numbered_heading(style, n, force) {
                    None => break,
                    Some(false) => {
                        self.pending.pop_front();
                        continue;
                    }
                    Some(true) => 1,
                },
                Kind::Volume(_) => 0,
                Kind::Chapter(_) => 1,
            };
            let mut fuller = None;
            if let Some((key, title)) = first.volume()
                && volume_name(title).is_empty()
                && !self.same_volume(key, title)
            {
                let next = self
                    .pending
                    .iter()
                    .skip(1)
                    .filter_map(Candidate::volume)
                    .find(|(other, name)| *other != key || !volume_name(name).is_empty());
                if next.is_none() && !force && self.pending.len() < 16 {
                    break;
                }
                if let Some((other, name)) = next
                    && other == key
                    && !volume_name(name).is_empty()
                {
                    fuller = Some(name.to_owned());
                }
            }
            // A repeated named prefix may introduce one unnumbered title
            // between two numbered children. Do not split unrelated names.
            let mut unnumbered = None;
            if let Kind::Volume(key) = first.kind
                && let Some((current, name)) = &self.volume
                && key == *current
                && !volume_name(name).is_empty()
                && let Some(rest) = first.heading.title.strip_prefix(name)
                && rest.starts_with(char::is_whitespace)
            {
                if self.pending.len() == 1 && !force {
                    break;
                }
                if self
                    .pending
                    .get(1)
                    .and_then(|c| c.prefix.as_ref())
                    .is_some_and(|(k, title, _)| *k == key && name == title)
                {
                    unnumbered = Some(rest.trim().to_owned());
                }
            }
            let mut c = self.pending.pop_front().unwrap();
            if let Some(title) = unnumbered {
                c.heading.title = title;
                self.numbered = None;
                self.emit(c.heading, out);
                continue;
            }
            c.heading.level = level;
            if let Some((key, name, split)) = c.prefix {
                if !self.same_volume(key, &name) {
                    let mid = c.heading.body_char_count - count_text_scalars(&c.heading.title);
                    let volume = IndexedChapter {
                        title: fuller.unwrap_or(name),
                        level: 0,
                        body_char_count: mid,
                        ..c.heading.clone()
                    };
                    self.emit_volume(key, volume, out);
                    c.heading.start_utf8 = split;
                    c.heading.start_char_count = mid;
                }
            } else if let Kind::Volume(key) = c.kind {
                if self.same_volume(key, &c.heading.title) {
                    self.extend_duplicate(&c.heading);
                } else {
                    if let Some(full) = fuller {
                        c.heading.title = full;
                    }
                    self.emit_volume(key, c.heading, out);
                }
                continue;
            }
            if matches!(c.kind, Kind::Part) {
                self.previous_part = level == 0;
                if level == 0 {
                    self.volume = None;
                }
            }
            if let Kind::Chapter(Some(n)) = c.kind {
                self.previous_explicit = Some((n, c.heading.body_char_count));
            }
            self.numbered = if let Kind::Number(style, n) = c.kind {
                Some((style, n))
            } else {
                None
            };
            self.emit(c.heading, out);
        }
    }

    fn same_volume(&self, key: Volume, name: &str) -> bool {
        self.volume.as_ref().is_some_and(|(known, title)| {
            key == *known
                && (volume_name(name).is_empty()
                    || volume_name(title).is_empty()
                    || volume_name(name) == volume_name(title))
        })
    }

    fn emit_volume(&mut self, key: Volume, heading: IndexedChapter, out: &mut Vec<IndexedChapter>) {
        self.volume = Some((key, heading.title.clone()));
        self.numbered = None;
        self.previous_part = false;
        self.previous_explicit = None;
        self.emit(heading, out);
    }

    fn extend_duplicate(&mut self, heading: &IndexedChapter) -> bool {
        if let Some(last) = &mut self.unpublished
            && last.body_char_count == heading.start_char_count
            && last.title == heading.title
            && last.level == heading.level
        {
            last.body_char_count = heading.body_char_count;
            return true;
        }
        false
    }

    fn emit(&mut self, heading: IndexedChapter, out: &mut Vec<IndexedChapter>) {
        if !self.extend_duplicate(&heading) {
            self.publish(out);
            self.unpublished = Some(heading);
        }
    }

    fn publish(&mut self, out: &mut Vec<IndexedChapter>) {
        if let Some(heading) = self.unpublished.take() {
            out.push(heading);
        }
    }

    // A new Part must have a run of its own, with a restart in an adjacent Part.
    fn part_level(&self) -> Option<u32> {
        let mut expected = 1;
        let mut second = false;
        for c in self.pending.iter().skip(1) {
            match c.kind {
                Kind::Chapter(Some(n)) if n == expected => {
                    expected += 1;
                    if expected >= 3 && (self.previous_part || second) {
                        return Some(0);
                    }
                }
                Kind::Part if expected >= 3 => {
                    second = true;
                    expected = 1;
                }
                Kind::Number(..) | Kind::Chapter(None) => {}
                Kind::Volume(_) | Kind::Part => return Some(1),
                Kind::Chapter(Some(_)) if expected < 3 => return Some(1),
                _ => {}
            }
        }
        None
    }

    // Wait for the following body as well as the number. A list or a second
    // rendering of the formal chapter number should never establish a run.
    fn numbered_heading(&self, style: Style, n: u32, force: bool) -> Option<bool> {
        let first = &self.pending[0];
        if self.previous_explicit.is_some_and(|(number, end)| {
            number == n && first.heading.start_char_count.saturating_sub(end) < 96
        }) {
            return Some(false);
        }
        let follows = self.numbered == Some((style, n.saturating_sub(1))) && n > 0;
        if self.pending.len() < 2 && !force {
            return None;
        }
        if !first.has_body(self.previous_explicit.is_some()) {
            return Some(false);
        }
        let Some(next) = self.pending.get(1) else {
            return Some(follows);
        };
        if matches!(next.kind, Kind::Chapter(Some(other)) if other == n) && first.lines_after <= 4 {
            return Some(false);
        }
        if follows {
            return Some(true);
        }
        // A parenthetical aside or a quantity inside a long chapter
        // shouldn't break a compact title series. Never cross a formal heading.
        let mut index = 1;
        if style == Style::Compact {
            while index < 4
                && self.pending.get(index).is_some_and(|c| {
                    matches!(c.kind, Kind::Number(..))
                        && !matches!(c.kind, Kind::Number(other, m) if other == style && m == n + 1)
                })
            {
                index += 1;
            }
        }
        let Some(next) = self.pending.get(index) else {
            return force.then_some(false);
        };
        if !matches!(next.kind, Kind::Number(other, m) if other == style && m == n + 1) {
            return Some(false);
        }
        if self.pending.len() <= index + 1 && !force {
            return None;
        }
        if self.pending.get(index + 1).is_some_and(|third| {
            matches!(third.kind, Kind::Chapter(Some(other)) if other == n + 1)
                && next.lines_after <= 4
        }) {
            return Some(false);
        }
        if !next.has_body(self.previous_explicit.is_some()) {
            return Some(false);
        }
        // Short 1/2/3 counters inside already numbered chapters commonly
        // number paragraphs or pages. Require a sustained local format switch.
        if style == Style::Bare && self.previous_explicit.is_some() {
            for i in 2..=3 {
                match self.pending.get(i) {
                    Some(c) if matches!(c.kind, Kind::Number(Style::Bare, m) if m == n + i as u32) =>
                        {}
                    Some(c) if matches!(c.kind, Kind::Chapter(Some(_))) => return Some(false),
                    None if !force => return None,
                    _ => break,
                }
            }
        }
        Some(true)
    }
}
