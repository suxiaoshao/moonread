use moonread_core::*;

fn point(offset_utf8: u64, title: &str) -> ReadingHistoryPosition {
    ReadingHistoryPosition {
        offset_utf8,
        title: title.into(),
    }
}

fn jump(
    history: ReadingHistory,
    departure: Option<ReadingHistoryPosition>,
    target: ReadingHistoryPosition,
) -> ReadingHistory {
    update_reading_history(history, ReadingHistoryEvent::Jump { departure, target })
}

fn offsets(history: &ReadingHistory) -> Vec<u64> {
    history.entries.iter().map(|v| v.offset_utf8).collect()
}

#[test]
fn history_tracks_explicit_visits_and_truncates_forward_branch() {
    let history = jump(
        empty_reading_history(),
        Some(point(0, "原点")),
        point(10, "A"),
    );
    let history = jump(history, Some(point(12, "A")), point(20, "B"));
    let a = history.entries[1].id.clone();
    let b = history.entries[2].id.clone();
    let history =
        select_reading_history(history, a.clone(), Some(point(21, "更新后的 B"))).unwrap();
    assert_eq!(offsets(&history), [0, 12, 21]);
    assert_eq!(history.entries[2].id, b);
    assert_eq!(history.entries[2].title, "更新后的 B");
    let history = jump(history, Some(point(12, "A")), point(30, "C"));
    assert_eq!(offsets(&history), [0, 12, 30]);
    assert_eq!(history.entries[1].id, a);
    assert!(select_reading_history(history, b, None).is_err());
}

#[test]
fn history_keeps_a_return_point_only_when_the_retained_branch_needs_it() {
    let history = jump(
        empty_reading_history(),
        Some(point(0, "原点")),
        point(10, "A"),
    );
    let history = jump(history, Some(point(10, "A")), point(20, "B"));
    let a = history.entries[1].id.clone();
    let history = select_reading_history(history, a.clone(), None).unwrap();
    let history = update_reading_history(
        history,
        ReadingHistoryEvent::Restore {
            from_utf8: 10,
            to_utf8: 0,
        },
    );
    assert!(!history.follows_position);
    let unchanged = jump(history.clone(), Some(point(0, "原点")), point(0, "原点"));
    assert_eq!(offsets(&unchanged), [0, 10, 20]);
    assert_eq!(unchanged.cursor, 1);
    assert!(!unchanged.follows_position);

    let from_known = jump(history.clone(), Some(point(0, "原点")), point(30, "C"));
    assert_eq!(offsets(&from_known), [0, 10, 30]);
    let from_new = jump(history, Some(point(20, "向前分支的落点")), point(30, "C"));
    assert_eq!(offsets(&from_new), [0, 10, 20, 30]);
    assert_eq!(from_new.entries[1].id, a);
    assert_eq!(from_new.entries[2].title, "向前分支的落点");
    assert!(from_new.follows_position);
}

#[test]
fn history_follows_only_recorded_navigation_and_ignores_the_cover() {
    let history = jump(empty_reading_history(), None, point(5, "从封面跳到正文"));
    assert_eq!(offsets(&history), [5]);
    let first = history.entries[0].id.clone();
    let history = jump(history, Some(point(5, "正文")), point(10, "A"));
    for event in [
        ReadingHistoryEvent::Restore {
            from_utf8: 10,
            to_utf8: 10,
        },
        ReadingHistoryEvent::ReturnToSpeech {
            from_utf8: 10,
            to_utf8: 11,
            was_browsing: false,
        },
        ReadingHistoryEvent::ReturnToSpeech {
            from_utf8: 10,
            to_utf8: 10,
            was_browsing: true,
        },
        ReadingHistoryEvent::Synchronize { position: None },
    ] {
        let unchanged = update_reading_history(history.clone(), event);
        assert!(unchanged.follows_position);
        assert_eq!(offsets(&unchanged), [5, 10]);
    }
    for event in [
        ReadingHistoryEvent::ShowCover,
        ReadingHistoryEvent::Restore {
            from_utf8: 10,
            to_utf8: 11,
        },
        ReadingHistoryEvent::ReturnToSpeech {
            from_utf8: 10,
            to_utf8: 11,
            was_browsing: true,
        },
    ] {
        let detached = update_reading_history(history.clone(), event);
        assert!(!detached.follows_position);
        let detached = update_reading_history(
            detached,
            ReadingHistoryEvent::Synchronize {
                position: Some(point(11, "读到这里")),
            },
        );
        assert_eq!(offsets(&detached), [5, 10]);
        let selected =
            select_reading_history(detached, first.clone(), Some(point(11, "读到这里"))).unwrap();
        assert!(selected.follows_position);
        assert_eq!(selected.cursor, 0);
        assert_eq!(offsets(&selected), [5, 10]);
        let selected = update_reading_history(
            selected,
            ReadingHistoryEvent::Synchronize {
                position: Some(point(6, "新视口")),
            },
        );
        assert_eq!(offsets(&selected), [6, 10]);
        assert_eq!(selected.entries[0].id, first);
    }
}

#[test]
fn history_caps_a_jump_with_a_new_return_point_at_32_entries() {
    let mut history = empty_reading_history();
    for n in 0..31 {
        history = jump(history, Some(point(n, "")), point(n + 1, ""));
    }
    assert_eq!(history.entries.len(), 32);
    let history = update_reading_history(
        history,
        ReadingHistoryEvent::Restore {
            from_utf8: 31,
            to_utf8: 100,
        },
    );
    let history = jump(history, Some(point(100, "出发")), point(101, "目标"));
    assert_eq!(
        offsets(&history),
        (2..=31).chain([100, 101]).collect::<Vec<_>>()
    );
    assert_eq!(history.cursor, 31);
}
