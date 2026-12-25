//! Parse the shape of one short line. Ambiguous numbers need evidence from adjacent headings.
use super::{
    chapter_heading, has_heading_boundary, heading_level, is_chapter_numeral,
    is_chinese_chapter_heading,
};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) struct Volume(pub char, pub u32);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum Style {
    Parenthesis,
    Enumeration,
    Bare,
    Compact,
}

#[derive(Clone, Copy, Debug)]
pub(super) enum Kind {
    Volume(Volume),
    Part,
    Chapter(Option<u32>),
    Number(Style, u32),
}

pub(super) struct Parsed<'a> {
    pub title: &'a str,
    pub kind: Kind,
    pub prefix: Option<(Volume, &'a str)>,
}

fn digit(c: char) -> Option<u32> {
    Some(match c {
        '０'..='９' => c as u32 - '０' as u32,
        '零' | '〇' => 0,
        '一' | '壹' => 1,
        '二' | '两' | '兩' | '贰' | '貳' => 2,
        '三' | '叁' | '參' => 3,
        '四' | '肆' => 4,
        '五' | '伍' => 5,
        '六' | '陆' | '陸' => 6,
        '七' | '柒' => 7,
        '八' | '捌' => 8,
        '九' | '玖' => 9,
        _ => return c.to_digit(10),
    })
}

fn number(s: &str) -> Option<u32> {
    if s.is_empty() {
        return None;
    }
    let (mut value, mut block, mut current) = (0u32, 0u32, 0u32);
    for c in s.chars() {
        if let Some(d) = digit(c) {
            current = current.checked_mul(10)?.checked_add(d)?;
            continue;
        }
        let scale = match c {
            '十' | '拾' => 10,
            '百' | '佰' => 100,
            '千' | '仟' => 1000,
            '万' | '萬' => 10000,
            '亿' | '億' => 100000000,
            '廿' => 20,
            '卅' => 30,
            '卌' => 40,
            _ => return None,
        };
        if scale >= 10000 {
            value = value.checked_add(block.checked_add(current)?.max(1).checked_mul(scale)?)?;
            block = 0;
        } else {
            block = block.checked_add(current.max(1).checked_mul(scale)?)?;
        }
        current = 0;
    }
    value.checked_add(block)?.checked_add(current)
}

fn ordinal(s: &str) -> Option<(char, u32, &str)> {
    let s = s.strip_prefix('第')?.trim_start();
    let rest = s.trim_start_matches(is_chapter_numeral);
    let n = number(&s[..s.len() - rest.len()])?;
    let rest = rest.trim_start();
    let unit = rest.chars().next()?;
    Some((unit, n, &rest[unit.len_utf8()..]))
}

fn leaf(s: &str) -> Option<u32> {
    let (u, n, _) = ordinal(s)?;
    (matches!(
        u,
        '章' | '回' | '节' | '節' | '话' | '話' | '讲' | '講' | '幕'
    ) && is_chinese_chapter_heading(s))
    .then_some(n)
}

fn decimal(c: char) -> bool {
    c.is_ascii_digit() || matches!(c, '０'..='９')
}

fn volume(s: &str) -> Option<(Volume, &str)> {
    if let Some(t) = s.strip_prefix('卷') {
        let t = t.trim_start();
        let tail = t.trim_start_matches(is_chapter_numeral);
        let n = number(&t[..t.len() - tail.len()])?;
        return (has_heading_boundary(tail) || leaf(tail).is_some())
            .then_some((Volume('卷', n), tail));
    }
    let (unit, n, rest) = ordinal(s)?;
    let u = match unit {
        '冊' => '册',
        '卷' | '部' | '集' | '本' | '册' => unit,
        _ => return None,
    };
    if !has_heading_boundary(rest)
        && leaf(rest).is_none()
        && !(u == '卷' && rest.starts_with(decimal))
    {
        return None;
    }
    Some((Volume(u, n), rest))
}

pub(super) fn volume_name(s: &str) -> &str {
    volume(s).map_or(s, |(_, rest)| {
        rest.trim_start_matches([' ', '　', '\t', ':', '：', '-', '—', '、'])
    })
}

fn weak(s: &str) -> Option<(Style, u32)> {
    let paren = s.starts_with(['(', '（']);
    let digits = if paren {
        s[s.chars().next()?.len_utf8()..].trim_start()
    } else {
        s
    };
    let arabic = digits.starts_with(decimal);
    let tail = if arabic {
        digits.trim_start_matches(decimal)
    } else {
        digits.trim_start_matches(is_chapter_numeral)
    };
    let n = number(&digits[..digits.len() - tail.len()])?;
    let tail = tail.trim_start();
    let (style, title) = if paren {
        (
            Style::Parenthesis,
            tail.strip_prefix([')', '）'])?.trim_start(),
        )
    } else if let Some(name) = tail.strip_prefix('、') {
        (Style::Enumeration, name.trim_start())
    } else if tail.is_empty() {
        (Style::Bare, tail)
    } else if arabic && tail.starts_with(char::is_alphabetic) {
        (Style::Compact, tail)
    } else {
        return None;
    };
    if n > 999_999
        || title.chars().count() > 30
        || title.contains(['。', '；', ';', '\t', '…', '\u{2022}'])
        || (style == Style::Compact
            && (title.starts_with(['元', '岁', '歲'])
                || (title.starts_with('年') && n >= 1000)
                || (title.starts_with(['年', '月', '日', '时', '時', '点', '點'])
                    && title
                        .chars()
                        .nth(1)
                        .is_none_or(|c| decimal(c) || c.is_whitespace()))))
        || ["注：", "注:", "注释", "註釋", "备注", "備註", "参考文献"]
            .iter()
            .any(|prefix| title.starts_with(prefix))
    {
        return None;
    }
    Some((style, n))
}

pub(super) fn parse(s: &str) -> Option<Parsed<'_>> {
    if s.is_empty() || s.len() > 320 || s.chars().take(81).count() > 80 {
        return None;
    }
    let heading = |title, kind| Parsed {
        title,
        kind,
        prefix: None,
    };
    if let Some((key, tail)) = volume(s) {
        for (i, _) in tail.match_indices('第') {
            let child = &tail[i..];
            if let Some(n) = leaf(child) {
                let prefix = s[..s.len() - child.len()]
                    .trim_end_matches([' ', '　', '\t', ':', '：', '-', '—']);
                return Some(Parsed {
                    title: child,
                    kind: Kind::Chapter(Some(n)),
                    prefix: Some((key, prefix)),
                });
            }
        }
        let child = tail;
        if child.starts_with(decimal)
            && let Some((style, n)) = weak(child)
        {
            return Some(Parsed {
                title: child,
                kind: Kind::Number(style, n),
                prefix: Some((key, s[..s.len() - tail.len()].trim_end())),
            });
        }
        if has_heading_boundary(tail) {
            return Some(heading(s, Kind::Volume(key)));
        }
        return None;
    }
    // Some sources prepend a typesetter's running number to an explicit chapter.
    if s.starts_with(decimal) {
        let rest = s.trim_start_matches(decimal).trim_start();
        if let Some(n) = leaf(rest) {
            return Some(heading(rest, Kind::Chapter(Some(n))));
        }
    }
    if let Some((style, n)) = weak(s) {
        return Some(heading(s, Kind::Number(style, n)));
    }
    chapter_heading(s)?;
    let kind = if matches!(ordinal(s), Some(('篇', _, _))) {
        Kind::Part
    } else if heading_level(s) == 0 {
        Kind::Volume(Volume('V', 0))
    } else {
        Kind::Chapter(leaf(s))
    };
    Some(heading(s, kind))
}
