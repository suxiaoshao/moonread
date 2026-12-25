use super::{ChapterScanner, IndexedChapter};
use crate::reading::text_count::count_text_scalars;
use crate::{
    ChapterInfo, ParagraphKind, TextChunk, TextImportMode, advance_text_import, begin_text_import,
    classify_reading_paragraphs,
};

fn scan(text: &str) -> Vec<IndexedChapter> {
    let mut scanner = ChapterScanner::default();
    scanner.push_chunk(0, text);
    scanner.finish()
}

fn outline(text: &str) -> Vec<(u32, String)> {
    scan(text).into_iter().map(|h| (h.level, h.title)).collect()
}

#[test]
fn inline_headings_have_distinct_source_offsets_but_a_single_paragraph() {
    let text = "　卷二 第十七章 归途  \n正文。\n卷二 第十八章 航线\n星光。\n第三卷：远行 第五百四十九节：归途";
    let items = scan(text);
    assert_eq!(
        items
            .iter()
            .map(|h| (h.level, h.title.as_str()))
            .collect::<Vec<_>>(),
        [
            (0, "卷二"),
            (1, "第十七章 归途"),
            (1, "第十八章 航线"),
            (0, "第三卷：远行"),
            (1, "第五百四十九节：归途")
        ]
    );
    for (item, token) in
        items
            .iter()
            .zip(["　卷二", "第十七章", "卷二 第十八章", "第三卷", "第五百"])
    {
        let start = text.find(token).unwrap();
        assert_eq!(item.start_utf8, start as u64);
        assert_eq!(item.start_char_count, count_text_scalars(&text[..start]));
    }
    assert_eq!(items[0].body_char_count, items[1].start_char_count);
    assert_eq!(
        items[1].body_char_count,
        count_text_scalars(text.lines().next().unwrap())
    );
    let chunks = || {
        vec![TextChunk {
            index: 0,
            start_utf8: 0,
            end_utf8: text.len() as u64,
            text: text.into(),
        }]
    };
    for include_volume in [true, false] {
        let heads = items
            .iter()
            .filter(|c| include_volume || c.level == 1)
            .map(|h| ChapterInfo {
                start_utf8: h.start_utf8,
                level: h.level,
                title: h.title.clone(),
            })
            .collect();
        let blocks = classify_reading_paragraphs(chunks(), heads, vec![], false);
        assert_eq!(blocks.len(), 5);
        assert_eq!(
            blocks[0].kind,
            if include_volume {
                ParagraphKind::Volume
            } else {
                ParagraphKind::Heading
            }
        );
        assert_eq!(blocks[2].kind, ParagraphKind::Heading);
    }
}

#[test]
fn abbreviated_volume_uses_first_full_name_without_merging_other_volumes() {
    let text = "第一集\n第一章 甲\n正文\n第一集\n第二章 乙\n正文\n第1集 远行\n第三章 丙\n正文\n第一集 远行\n第四章 丁\n第二集 远行\n第一章 甲\n第一集 新篇";
    let items = scan(text);
    assert_eq!(items[0].start_utf8, 0);
    assert_eq!(
        items
            .iter()
            .filter(|h| h.level == 0)
            .map(|h| h.title.as_str())
            .collect::<Vec<_>>(),
        ["第1集 远行", "第二集 远行", "第一集 新篇"]
    );
    assert_eq!(items.len(), 8);
    let decorated =
        "第三卷：远行 第一节：起点\n正文\n第三卷：远行 幕间\n正文\n第三卷：远行 第二节：返航";
    assert_eq!(
        outline(decorated).iter().map(|x| x.0).collect::<Vec<_>>(),
        [0, 1, 1, 1]
    );
}

#[test]
fn part_needs_a_restarted_chapter_sequence_on_both_sides() {
    for (text, volumes) in [
        (
            "第一篇\n第一章\n甲\n第二章\n乙\n第二篇\n第１章\n丙\n第２章",
            2,
        ),
        (
            "第一篇\n第一章\n甲\n第二章\n乙\n第二篇\n第三章\n丙\n第四章",
            0,
        ),
        ("第一篇\n第一章\n甲\n第二篇\n第一章\n乙", 0),
        ("第一篇\n甲\n第二篇\n乙", 0),
    ] {
        assert_eq!(scan(text).iter().filter(|h| h.level == 0).count(), volumes);
    }
}

#[test]
fn only_consecutive_numbered_headings_across_prose_survive_format_changes() {
    let titles = [
        "1、明月",
        "２、山川",
        "三、远方",
        "（一）",
        "(二） 雨夜",
        "（3)",
        "９９",
        "一百",
        "一百零一",
        "003启程",
        "004出发",
        "005靠岸",
        "第一卷349远航",
        "第一卷350到达",
        "23第二十二章 终点",
    ];
    let text = titles
        .iter()
        .map(|h| format!("{h}\n风吹过甲板。\n潮水退去。\n"))
        .collect::<String>();
    let items = scan(&text);
    assert_eq!(
        items.iter().map(|h| h.title.as_str()).collect::<Vec<_>>(),
        [
            "1、明月",
            "２、山川",
            "三、远方",
            "（一）",
            "(二） 雨夜",
            "（3)",
            "９９",
            "一百",
            "一百零一",
            "003启程",
            "004出发",
            "005靠岸",
            "第一卷",
            "349远航",
            "350到达",
            "第二十二章 终点"
        ]
    );
}

#[test]
fn reject_lists_prices_notes_and_numbers_next_to_explicit_chapters() {
    for text in [
        "1、物品\n2、工具\n3、衣物\n收起行李。\n出发。",
        "(1)\n注解。\n（2）\n短注。\n（3）\n说明。",
        "1\n风吹过甲板。\n潮水退去。",
        "1、单项\n甲\n乙\n3、间断\n丙\n丁",
        "2024年3月\n甲\n乙\n2025年3月\n丙\n丁\n90元\n甲\n乙\n91元\n丙\n丁",
        "(1) 注：甲\n说明\n说明\n(2) 注：乙\n说明\n说明",
        "目录\n第一章 甲\n第二章 乙\n第三章 丙\n正文",
        "1、清单\n甲\n2、清单\n乙\n3、清单\n丙\n4、清单\n丁",
    ] {
        assert!(scan(text).is_empty(), "{text}");
    }
    let book = "1、甲\n第一章 甲\n甲\n乙\n２\n第二章 乙\n丙\n丁\n3\n提示\n说明\n第三章 丙\n甲\n乙\n4\n第四章 丁";
    assert_eq!(scan(book).len(), 4);
    let nested = "第一章\n1\n甲\n乙\n2\n丙\n丁\n第二章\n1\n甲\n乙\n2\n丙\n丁\n第三章";
    assert_eq!(scan(nested).len(), 3);
    let short = "简短的说明。".repeat(8);
    let list =
        format!("第一章 清单\n一、甲\n{short}\n二、乙\n{short}\n三、丙\n{short}\n说明。\n第二章");
    assert_eq!(scan(&list).len(), 2);
}

#[test]
fn keep_an_original_heading_over_a_repeated_running_number_and_ignore_asides() {
    let text = "目录\n第一章 甲\n第二章 乙\n第一章 甲\n正文。\n23第二章 乙\n第二章 乙\n正文。";
    let headings = scan(text);
    assert_eq!(headings.len(), 2);
    for item in headings {
        assert_eq!(
            item.start_utf8,
            text.rfind(item.title.as_str()).unwrap() as u64
        );
    }
    let mixed = "卷一\n01近岸\n甲\n乙\n注释：\n（1）注解\n(2）注解\n02远山\n甲\n乙\n03靠岸\n甲\n乙";
    assert_eq!(
        scan(mixed)
            .iter()
            .map(|h| h.title.as_str())
            .collect::<Vec<_>>(),
        ["卷一", "01近岸", "02远山", "03靠岸"]
    );
}

#[test]
fn repeated_headings_merge_only_without_body() {
    let text = "第一章 同名\n　\n第一章 同名\n第一章 同名\n有正文。\n第一章 同名\n第一章 同名（上）\n第一章 同名（下）\n卷二\n第一章 同名";
    let chapters = scan(text);
    assert_eq!(chapters.len(), 6);
    assert_eq!(chapters[0].start_utf8, 0);
    assert_eq!(
        chapters[1].start_utf8,
        text.find("第一章 同名\n第一章 同名（上）").unwrap() as u64
    );
}

#[test]
fn repeated_headings_exclude_all_copies_from_body_across_publications() {
    let title = "第一章 同名";
    let prefix = format!("{title}\n　\n{title}\n{title}\n");
    let text = format!("{prefix}正文。\n第二章\n第二章");
    let mut scanner = ChapterScanner::default();
    let mut published = Vec::new();
    let mut offset = 0;
    for line in text.split_inclusive('\n') {
        scanner.push_chunk(offset, line);
        offset += line.len() as u64;
        published.append(&mut scanner.chapters);
        if line == "正文。\n" {
            assert_eq!(published.len(), 1);
        }
    }
    published.extend(scanner.finish());
    assert_eq!(published.len(), 2);
    assert_eq!(published[0].start_utf8, 0);
    assert_eq!(published[0].body_char_count, count_text_scalars(&prefix));
    assert_eq!(
        published[1].start_char_count - published[0].body_char_count,
        3
    );
    assert_eq!(published[1].body_char_count, count_text_scalars(&text));
    assert_eq!(published, scan(&text));

    let volumes = scan("第一卷 海\n第一卷 海\n正文。\n第二卷 山");
    assert_eq!(volumes.len(), 2);
    assert_eq!(volumes[1].start_char_count - volumes[0].body_char_count, 3);
}

#[test]
fn prefix_replay_finishes_a_heading_awaiting_possible_duplicates() {
    let prefix = "第一章 天亮\n\n";
    for suffix in ["正文。\n第二章", "第一章 天亮\n正文。\n第二章"] {
        let text = format!("{prefix}{suffix}");
        let mut scanner = ChapterScanner::default();
        scanner.push_chunk(0, prefix);
        assert!(scanner.chapters.is_empty());
        let old = TextChunk {
            index: 0,
            start_utf8: 0,
            end_utf8: prefix.len() as u64,
            text: prefix.into(),
        };
        let state = begin_text_import("utf-8".into(), TextImportMode::Index, 1).unwrap();
        let result = advance_text_import(state, text.as_bytes().into(), true, vec![old]).unwrap();
        assert_eq!(result.chapters, scan(&text));
        assert_eq!(result.chapters.len(), 2);
        assert_eq!(
            result.chapters[1].start_char_count - result.chapters[0].body_char_count,
            3
        );
    }
}

#[test]
fn chunking_publication_and_resume_do_not_change_evidence() {
    let text = "卷一\n第一章 月\n甲\n卷一 夜色\n第二章 影\n乙\n（1）\n甲\n乙\n(2）\n丙\n丁\n卷二 第一章 星\n正文🌙";
    let expected = scan(text);
    for (i, _) in text.char_indices() {
        let mut scanner = ChapterScanner::default();
        scanner.push_chunk(0, &text[..i]);
        let mut published = std::mem::take(&mut scanner.chapters);
        scanner.push_chunk(i as u64, &text[i..]);
        published.extend(scanner.finish());
        assert_eq!(published, expected, "split at byte {i}");
    }
    let prefix = "1、海岸\n开篇\n正文\n";
    let body = format!("{prefix}{}2、山脊\n甲\n乙", "合成段落。\n".repeat(4000));
    let mut ticket = begin_text_import("utf-8".into(), TextImportMode::Index, 1).unwrap();
    let mut found = Vec::new();
    let mut replay = true;
    let old = || {
        vec![TextChunk {
            index: 0,
            start_utf8: 0,
            end_utf8: prefix.len() as u64,
            text: prefix.into(),
        }]
    };
    for bytes in body.as_bytes().chunks(4096).chain([&[][..]]) {
        let step = advance_text_import(
            ticket.clone(),
            bytes.to_vec(),
            bytes.is_empty(),
            if replay { old() } else { vec![] },
        )
        .unwrap();
        replay = step.next_replay_chunk.is_some();
        found.extend(step.chapters);
        if let Some(next) = step.next {
            ticket = next;
        }
    }
    assert_eq!(found.len(), 2);
    assert_eq!(found, scan(&body));
}
