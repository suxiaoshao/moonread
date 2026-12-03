use crate::*;
use uuid::Uuid;

#[derive(Clone, Debug, uniffi::Record)]
pub struct ReadingVisit {
    pub id: String,
    pub offset_utf8: u64,
    pub title: String,
}
#[derive(Clone, Debug, uniffi::Record)]
pub struct ReadingHistory {
    pub entries: Vec<ReadingVisit>,
    pub cursor: u32,
    pub follows_position: bool,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct ReadingHistoryPosition {
    pub offset_utf8: u64,
    pub title: String,
}

#[derive(Clone, Debug, uniffi::Enum)]
pub enum ReadingHistoryEvent {
    Jump {
        departure: Option<ReadingHistoryPosition>,
        target: ReadingHistoryPosition,
    },
    Synchronize {
        position: Option<ReadingHistoryPosition>,
    },
    Restore {
        from_utf8: u64,
        to_utf8: u64,
    },
    ShowCover,
    ReturnToSpeech {
        from_utf8: u64,
        to_utf8: u64,
        was_browsing: bool,
    },
}

#[uniffi::export]
pub fn empty_reading_history() -> ReadingHistory {
    ReadingHistory {
        entries: Vec::new(),
        cursor: 0,
        follows_position: true,
    }
}

#[uniffi::export]
pub fn update_reading_history(
    mut history: ReadingHistory,
    event: ReadingHistoryEvent,
) -> ReadingHistory {
    match event {
        ReadingHistoryEvent::Jump { departure, target } => history.jump(departure, target),
        ReadingHistoryEvent::Synchronize { position } => history.synchronize(position),
        ReadingHistoryEvent::Restore { from_utf8, to_utf8 }
        | ReadingHistoryEvent::ReturnToSpeech {
            from_utf8,
            to_utf8,
            was_browsing: true,
        } => {
            if from_utf8 != to_utf8 {
                history.follows_position = false;
            }
        }
        ReadingHistoryEvent::ShowCover => history.follows_position = false,
        ReadingHistoryEvent::ReturnToSpeech { .. } => {}
    }
    history
}

impl ReadingHistory {
    const LIMIT: usize = 32;

    fn replace_current(&mut self, position: &ReadingHistoryPosition) {
        if let Some(entry) = self.entries.get_mut(self.cursor as usize) {
            entry.offset_utf8 = position.offset_utf8;
            entry.title.clone_from(&position.title);
        }
    }

    fn synchronize(&mut self, position: Option<ReadingHistoryPosition>) {
        if self.follows_position
            && let Some(position) = position
        {
            self.replace_current(&position);
        }
    }

    fn push(&mut self, position: &ReadingHistoryPosition) {
        self.entries.push(ReadingVisit {
            id: Uuid::new_v4().to_string(),
            offset_utf8: position.offset_utf8,
            title: position.title.clone(),
        });
    }

    fn jump(&mut self, departure: Option<ReadingHistoryPosition>, target: ReadingHistoryPosition) {
        let cursor = self.cursor as usize;
        let departure = departure.as_ref();
        if !self.follows_position
            && self.entries.get(cursor).is_some()
            && departure.is_some_and(|point| point.offset_utf8 == target.offset_utf8)
        {
            return;
        }

        self.entries.truncate(cursor + 1);
        if self.entries.is_empty() {
            self.push(departure.unwrap_or(&target));
        } else if self.follows_position {
            self.replace_current(departure.unwrap_or(&target));
        } else if let Some(point) = departure
            && !self
                .entries
                .iter()
                .any(|visit| visit.offset_utf8 == point.offset_utf8)
        {
            // After an unrecorded move, keep the old landing and capture an
            // actual departure only if the retained branch has no way back to it.
            self.push(point);
        }
        if self
            .entries
            .last()
            .is_some_and(|visit| visit.offset_utf8 != target.offset_utf8)
        {
            self.push(&target);
        }
        let overflow = self.entries.len().saturating_sub(Self::LIMIT);
        self.entries.drain(..overflow);
        self.cursor = (self.entries.len() - 1) as u32;
        self.follows_position = true;
    }
}

#[uniffi::export]
pub fn select_reading_history(
    mut history: ReadingHistory,
    id: String,
    departure: Option<ReadingHistoryPosition>,
) -> Result<ReadingHistory> {
    let index = history
        .entries
        .iter()
        .position(|e| e.id == id)
        .ok_or(ReaderError::InvalidRange)?;
    history.synchronize(departure);
    history.cursor = index as u32;
    history.follows_position = true;
    Ok(history)
}

#[derive(uniffi::Record)]
pub struct ReadingLocation {
    pub offset_utf8: u64,
    pub percentage: f64,
    pub chapter: Option<ChapterInfo>,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct ReadingContinuation {
    pub offset_utf8: u64,
    pub percentage: f64,
    pub chapter: Option<ChapterInfo>,
}
