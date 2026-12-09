//! Searching a chat's messages on this device.
//!
//! Matrix servers can't search encrypted chats, so this looks through the
//! events the SDK's event cache keeps (SQLite, already decrypted). It only
//! finds what this device has loaded: older history the device never saw, or
//! messages it couldn't decrypt, aren't there.

use std::collections::{HashMap, HashSet};

use anyhow::{Context, Result};
use matrix_sdk::ruma::{OwnedUserId, RoomId};
use serde::Deserialize;

use crate::timeline::RoomTimeline;

/// At most this many hits, newest first.
const MAX_HITS: usize = 200;

/// Text shown around a hit: this many characters before the first match…
const SNIPPET_BEFORE: usize = 40;
/// …and this many in all, when the message is longer.
const SNIPPET_LEN: usize = 160;

/// A message that matches a search.
#[derive(Clone, Debug, PartialEq)]
pub struct SearchHit {
    /// The event ID: the same key the timeline uses for the message.
    pub key: String,
    pub sender_id: String,
    /// Display name in the chat, else the user ID.
    pub sender_name: String,
    /// Milliseconds since the Unix epoch.
    pub timestamp: u64,
    /// The message (as last edited), shortened around the first match; starts
    /// with "…" when cut at the front.
    pub snippet: String,
}

impl RoomTimeline {
    /// Messages of this chat containing every word of `query` (case ignored),
    /// newest first. Empty for an empty query.
    pub async fn search(&self, query: &str) -> Result<Vec<SearchHit>> {
        search_room(&self.client, <&RoomId>::try_from(self.room_id.as_str())?, query).await
    }
}

pub async fn search_room(
    client: &matrix_sdk::Client,
    room_id: &RoomId,
    query: &str,
) -> Result<Vec<SearchHit>> {
    let words: Vec<String> = query.split_whitespace().map(str::to_lowercase).collect();
    if words.is_empty() {
        return Ok(Vec::new());
    }
    let started = std::time::Instant::now();
    let events = {
        let store = client.event_cache_store().lock().await.context("event cache store is busy")?;
        let store = match &store {
            matrix_sdk::cross_process_lock::MappedCrossProcessLockState::Clean(g)
            | matrix_sdk::cross_process_lock::MappedCrossProcessLockState::Dirty(g) => g.clone(),
        };
        store.get_room_events(room_id, None, None).await?
    };
    let scanned = events.len();
    let messages =
        Messages::collect(events.iter().filter_map(|e| serde_json::from_str(e.raw().json().get()).ok()));
    let mut hits: Vec<(&Message, &str)> = messages
        .originals
        .iter()
        .filter(|m| !messages.redacted.contains(m.event_id.as_str()))
        .filter_map(|m| {
            let body = messages.latest_body(m)?;
            let lower = body.to_lowercase();
            words.iter().all(|w| lower.contains(w.as_str())).then_some((m, body))
        })
        .collect();
    hits.sort_by_key(|(m, _)| std::cmp::Reverse(m.origin_server_ts));
    hits.truncate(MAX_HITS);

    let room = client.get_room(room_id);
    let mut names: HashMap<&OwnedUserId, String> = HashMap::new();
    let mut out = Vec::with_capacity(hits.len());
    for (m, body) in hits {
        if !names.contains_key(&m.sender) {
            let name = match &room {
                Some(room) => room
                    .get_member_no_sync(&m.sender)
                    .await
                    .ok()
                    .flatten()
                    .and_then(|member| member.display_name().map(str::to_owned)),
                None => None,
            };
            names.insert(&m.sender, name.unwrap_or_else(|| m.sender.to_string()));
        }
        out.push(SearchHit {
            key: m.event_id.clone(),
            sender_id: m.sender.to_string(),
            sender_name: names[&m.sender].clone(),
            timestamp: m.origin_server_ts,
            snippet: snippet(body, &words[0]),
        });
    }
    tracing::info!(
        target: "tessera::perf",
        scanned,
        hits = out.len(),
        ms = started.elapsed().as_millis(),
        "chat search"
    );
    Ok(out)
}

/// The parts of a stored event the search needs.
#[derive(Deserialize)]
struct Event {
    #[serde(rename = "type")]
    kind: String,
    event_id: String,
    sender: OwnedUserId,
    #[serde(default)]
    origin_server_ts: u64,
    /// Room versions before 11 put a redaction's target here.
    redacts: Option<String>,
    #[serde(default)]
    content: Content,
}

#[derive(Deserialize, Default)]
struct Content {
    body: Option<String>,
    redacts: Option<String>,
    #[serde(rename = "m.new_content")]
    new_content: Option<NewContent>,
    #[serde(rename = "m.relates_to")]
    relates_to: Option<RelatesTo>,
}

#[derive(Deserialize)]
struct NewContent {
    body: Option<String>,
}

#[derive(Deserialize)]
struct RelatesTo {
    rel_type: Option<String>,
    event_id: Option<String>,
}

struct Message {
    event_id: String,
    sender: OwnedUserId,
    origin_server_ts: u64,
    body: String,
}

struct Edit {
    sender: OwnedUserId,
    origin_server_ts: u64,
    body: String,
}

#[derive(Default)]
struct Messages {
    originals: Vec<Message>,
    /// Newest edit per original (any sender; checked against the original's).
    edits: HashMap<String, Vec<Edit>>,
    redacted: HashSet<String>,
}

impl Messages {
    fn collect(events: impl Iterator<Item = Event>) -> Self {
        let mut out = Self::default();
        for e in events {
            match e.kind.as_str() {
                "m.room.redaction" => {
                    if let Some(target) = e.content.redacts.or(e.redacts) {
                        out.redacted.insert(target);
                    }
                }
                "m.room.message" => {
                    let replaces = e
                        .content
                        .relates_to
                        .as_ref()
                        .filter(|r| r.rel_type.as_deref() == Some("m.replace"))
                        .and_then(|r| r.event_id.clone());
                    match replaces {
                        Some(original) => {
                            if let Some(body) = e.content.new_content.and_then(|c| c.body) {
                                out.edits.entry(original).or_default().push(Edit {
                                    sender: e.sender,
                                    origin_server_ts: e.origin_server_ts,
                                    body,
                                });
                            }
                        }
                        None => {
                            if let Some(body) = e.content.body {
                                out.originals.push(Message {
                                    event_id: e.event_id,
                                    sender: e.sender,
                                    origin_server_ts: e.origin_server_ts,
                                    body,
                                });
                            }
                        }
                    }
                }
                _ => {}
            }
        }
        out
    }

    /// The message's text as last edited by its sender (others' edits don't count).
    fn latest_body<'a>(&'a self, m: &'a Message) -> Option<&'a str> {
        let edit = self
            .edits
            .get(&m.event_id)
            .into_iter()
            .flatten()
            .filter(|e| e.sender == m.sender)
            .max_by_key(|e| e.origin_server_ts);
        Some(edit.map_or(m.body.as_str(), |e| e.body.as_str()))
    }
}

/// `body` on one line, cut to about [`SNIPPET_LEN`] characters so `word`
/// (lower case) is in view.
fn snippet(body: &str, word: &str) -> String {
    let flat: String = body.split_whitespace().collect::<Vec<_>>().join(" ");
    let chars: Vec<char> = flat.chars().collect();
    if chars.len() <= SNIPPET_LEN {
        return flat;
    }
    let lower: Vec<char> = chars.iter().map(|c| c.to_lowercase().next().unwrap_or(*c)).collect();
    let needle: Vec<char> = word.chars().collect();
    let at = lower.windows(needle.len().max(1)).position(|w| w == needle.as_slice()).unwrap_or(0);
    let start = at.saturating_sub(SNIPPET_BEFORE).min(chars.len() - SNIPPET_LEN);
    let end = (start + SNIPPET_LEN).min(chars.len());
    let mut s = String::new();
    if start > 0 {
        s.push('…');
    }
    s.extend(&chars[start..end]);
    if end < chars.len() {
        s.push('…');
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn short_messages_stay_whole_on_one_line() {
        assert_eq!(snippet("hello\n  world", "world"), "hello world");
    }

    #[test]
    fn long_messages_are_cut_around_the_match() {
        let body = format!("{} needle {}", "a".repeat(300), "b".repeat(300));
        let s = snippet(&body, "needle");
        assert!(s.starts_with('…') && s.ends_with('…'));
        assert!(s.contains("needle"));
        assert_eq!(s.chars().count(), SNIPPET_LEN + 2);
    }

    #[test]
    fn a_match_near_the_end_shows_the_end() {
        let body = format!("{} needle", "a".repeat(300));
        let s = snippet(&body, "needle");
        assert!(s.starts_with('…') && s.ends_with("needle"));
    }
}
