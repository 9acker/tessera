//! Image packs: custom emoticons and stickers.
//!
//! Implements the "Image packs" module of the Matrix spec (added in v1.19):
//! - `m.room.image_pack` state events define packs inside a room (state key = pack id).
//! - `m.image_pack.rooms` global account data enables room packs in *all* rooms.
//!
//! For interoperability with clients that predate the stable identifiers we also read
//! the legacy MSC2545 namespace (`im.ponies.*`). Its content format is a superset of the
//! stable one (it additionally allows a per-image `usage`), so both share the same types.
//! The legacy namespace also has a *personal* pack in account data
//! (`im.ponies.user_emotes`), which the stable spec replaced by "enable a pack from a
//! private room globally".
//!
//! Unknown fields are preserved everywhere so that editing a pack never drops data
//! written by other clients.

use indexmap::IndexMap;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

/// Stable state event type of a room image pack.
pub const ROOM_PACK_EVENT: &str = "m.room.image_pack";
/// Stable global account data type listing globally enabled room packs.
pub const ENABLED_ROOMS_EVENT: &str = "m.image_pack.rooms";
/// Legacy (MSC2545 unstable) room pack state event type.
pub const LEGACY_ROOM_PACK_EVENT: &str = "im.ponies.room_emotes";
/// Legacy (MSC2545 unstable) personal pack, stored in global account data.
pub const LEGACY_USER_PACK_EVENT: &str = "im.ponies.user_emotes";
/// Legacy (MSC2545 unstable) list of globally enabled room packs.
pub const LEGACY_ENABLED_ROOMS_EVENT: &str = "im.ponies.emote_rooms";

/// Maximum length of a shortcode in bytes.
pub const MAX_SHORTCODE_LEN: usize = 100;
/// Value the spec recommends for the `height` attribute of a sent emote.
pub const EMOTE_HTML_HEIGHT: u32 = 32;

/// What an image (or pack) is meant to be used as.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Usage {
    /// Sent inline inside a message, like an emoji.
    Emoticon,
    /// Sent as a standalone `m.sticker` event.
    Sticker,
}

impl Usage {
    pub fn as_str(self) -> &'static str {
        match self {
            Usage::Emoticon => "emoticon",
            Usage::Sticker => "sticker",
        }
    }
}

/// Returns whether `shortcode` follows the spec grammar: 1–100 bytes of `[A-Za-z0-9_-]`.
///
/// Packs with malformed shortcodes must still be *rendered* (so users can fix them);
/// this check is for creating and editing packs.
pub fn is_valid_shortcode(shortcode: &str) -> bool {
    !shortcode.is_empty()
        && shortcode.len() <= MAX_SHORTCODE_LEN
        && shortcode.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// Content of an `m.room.image_pack` (or legacy `im.ponies.*`) event.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ImagePackContent {
    /// Shortcode → image. Insertion order of the JSON is preserved, so packs keep the
    /// order their author gave them.
    #[serde(default)]
    pub images: IndexMap<String, PackImage>,
    /// Metadata about the pack as a whole.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pack: Option<PackMeta>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

/// One image in a pack.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct PackImage {
    /// `mxc://` URI of the image. Kept as a string so malformed packs still parse.
    pub url: String,
    /// Textual description, used as `alt` for emotes and `body` for stickers.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
    /// `ImageInfo` (mimetype, w, h, size, …), kept verbatim.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub info: Option<Value>,
    /// Legacy per-image usage override (not part of the stable spec).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub usage: Vec<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

/// Pack-level metadata.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct PackMeta {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub avatar_url: Option<String>,
    /// Intended usages; absent or empty means "all usages".
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub usage: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attribution: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

/// Content of `m.image_pack.rooms` (and legacy `im.ponies.emote_rooms`):
/// room ID → pack state key → reserved object (kept opaque).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct EnabledRoomPacks {
    #[serde(default)]
    pub rooms: IndexMap<String, IndexMap<String, Value>>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl EnabledRoomPacks {
    /// Iterates over all `(room_id, state_key)` references.
    pub fn references(&self) -> impl Iterator<Item = (&str, &str)> {
        self.rooms.iter().flat_map(|(room, packs)| packs.keys().map(move |key| (room.as_str(), key.as_str())))
    }

    pub fn is_enabled(&self, room_id: &str, state_key: &str) -> bool {
        self.rooms.get(room_id).is_some_and(|packs| packs.contains_key(state_key))
    }

    /// Enables a room pack globally. Existing entries (and their contents) are kept.
    pub fn enable(&mut self, room_id: &str, state_key: &str) {
        self.rooms
            .entry(room_id.to_owned())
            .or_default()
            .entry(state_key.to_owned())
            .or_insert_with(|| Value::Object(Map::new()));
    }

    /// Disables a room pack globally, dropping the room entry once it is empty.
    pub fn disable(&mut self, room_id: &str, state_key: &str) {
        if let Some(packs) = self.rooms.get_mut(room_id) {
            packs.shift_remove(state_key);
            if packs.is_empty() {
                self.rooms.shift_remove(room_id);
            }
        }
    }
}

/// Parses a usage list, ignoring unknown values. `None` means "unrestricted".
fn parse_usages(raw: &[String]) -> Option<Vec<Usage>> {
    let parsed: Vec<Usage> = raw
        .iter()
        .filter_map(|u| match u.as_str() {
            "emoticon" => Some(Usage::Emoticon),
            "sticker" => Some(Usage::Sticker),
            _ => None,
        })
        .collect();
    (!parsed.is_empty()).then_some(parsed)
}

impl ImagePackContent {
    /// Whether the image may be used as `usage`.
    ///
    /// The legacy per-image usage wins over the pack usage; if neither restricts it,
    /// every usage is allowed.
    pub fn image_allows(&self, image: &PackImage, usage: Usage) -> bool {
        let pack_usage = self.pack.as_ref().map(|p| p.usage.as_slice()).unwrap_or_default();
        match parse_usages(&image.usage).or_else(|| parse_usages(pack_usage)) {
            Some(usages) => usages.contains(&usage),
            None => true,
        }
    }
}

/// Where a pack comes from. Also the identity used for deduplication.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum PackSource {
    /// An `m.room.image_pack` (or legacy) state event.
    Room { room_id: String, state_key: String },
    /// The legacy personal pack in account data.
    LegacyUser,
}

/// Why a pack is offered in the current context. Ordered by the spec's priority.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum PackOrigin {
    /// Enabled globally by the user (or the legacy personal pack).
    Global,
    /// Defined in the current room.
    CurrentRoom,
    /// Defined in the current room's canonical space hierarchy.
    Space,
}

/// A pack resolved for display: defaults filled in, ready for a picker.
#[derive(Clone, Debug, PartialEq)]
pub struct ImagePack {
    pub source: PackSource,
    pub origin: PackOrigin,
    pub display_name: String,
    pub avatar_url: Option<String>,
    pub attribution: Option<String>,
    /// Read from the legacy `im.ponies.*` namespace.
    pub legacy: bool,
    pub images: Vec<PackImageView>,
}

/// An image resolved for display.
#[derive(Clone, Debug, PartialEq)]
pub struct PackImageView {
    pub shortcode: String,
    pub url: String,
    /// `body`, falling back to the shortcode as the spec requires.
    pub description: String,
    pub info: Option<Value>,
    pub emoticon: bool,
    pub sticker: bool,
    pub valid_shortcode: bool,
}

impl ImagePack {
    /// Resolves raw content into a display pack.
    ///
    /// `room_name` / `room_avatar` are the fallbacks the spec mandates when the pack has
    /// no display name or avatar of its own.
    pub fn resolve(
        source: PackSource,
        origin: PackOrigin,
        legacy: bool,
        content: &ImagePackContent,
        room_name: Option<&str>,
        room_avatar: Option<&str>,
    ) -> Self {
        let meta = content.pack.as_ref();
        let display_name = meta
            .and_then(|m| m.display_name.clone())
            .filter(|n| !n.trim().is_empty())
            .or_else(|| room_name.map(str::to_owned))
            .unwrap_or_else(|| match &source {
                PackSource::Room { state_key, .. } if !state_key.is_empty() => state_key.clone(),
                PackSource::Room { .. } => "Room pack".to_owned(),
                PackSource::LegacyUser => "My pack".to_owned(),
            });
        let avatar_url = meta
            .and_then(|m| m.avatar_url.clone())
            .or_else(|| room_avatar.map(str::to_owned))
            .or_else(|| content.images.values().next().map(|i| i.url.clone()));

        let images = content
            .images
            .iter()
            .filter(|(_, image)| image.url.starts_with("mxc://"))
            .map(|(shortcode, image)| PackImageView {
                shortcode: shortcode.clone(),
                url: image.url.clone(),
                description: image
                    .body
                    .clone()
                    .filter(|b| !b.is_empty())
                    .unwrap_or_else(|| shortcode.clone()),
                info: image.info.clone(),
                emoticon: content.image_allows(image, Usage::Emoticon),
                sticker: content.image_allows(image, Usage::Sticker),
                valid_shortcode: is_valid_shortcode(shortcode),
            })
            .collect();

        Self {
            source,
            origin,
            display_name,
            avatar_url,
            attribution: meta.and_then(|m| m.attribution.clone()),
            legacy,
            images,
        }
    }

    pub fn has_usage(&self, usage: Usage) -> bool {
        self.images.iter().any(|i| match usage {
            Usage::Emoticon => i.emoticon,
            Usage::Sticker => i.sticker,
        })
    }
}

/// Orders packs by the spec's source priority and removes duplicates.
///
/// A pack can show up several times (e.g. enabled globally *and* defined in the current
/// room, or present under both the stable and legacy event type). We keep one entry per
/// [`PackSource`]: the highest-priority origin, preferring the stable event type.
///
/// Copies of a pack under other sources (imported twice, a different state key
/// for the stable and the legacy event, the same pack in a room and its space)
/// are hidden too: the same images, or the same name with the same shortcodes
/// (re-uploaded images get new URLs).
pub fn merge_packs(mut packs: Vec<ImagePack>) -> Vec<ImagePack> {
    // Stable sort keeps the caller's order within the same origin.
    packs.sort_by_key(|p| (p.origin, p.legacy));
    let mut sources = std::collections::HashSet::new();
    let mut urls = std::collections::HashSet::new();
    let mut names = std::collections::HashSet::new();
    packs.retain(|p| {
        if !sources.insert(p.source.clone()) {
            return false;
        }
        if p.images.is_empty() {
            return true;
        }
        let mut image_urls: Vec<&str> = p.images.iter().map(|i| i.url.as_str()).collect();
        image_urls.sort_unstable();
        let mut shortcodes: Vec<&str> = p.images.iter().map(|i| i.shortcode.as_str()).collect();
        shortcodes.sort_unstable();
        let image_urls = image_urls.join("\n");
        let named = format!("{}\n{}", p.display_name, shortcodes.join("\n"));
        // Both sets learn this pack, so a later copy matching either is dropped.
        let new_urls = urls.insert(image_urls);
        let new_name = names.insert(named);
        new_urls && new_name
    });
    packs
}

/// Builds the `<img>` element for sending a custom emote in `formatted_body`.
pub fn emote_html(image: &PackImageView) -> String {
    format!(
        r#"<img data-mx-emoticon src="{}" alt="{}" title="{}" height="{EMOTE_HTML_HEIGHT}" />"#,
        escape_attr(&image.url),
        escape_attr(&image.description),
        escape_attr(&image.shortcode),
    )
}

fn escape_attr(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '"' => out.push_str("&quot;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn spec_example() -> Value {
        json!({
            "images": {
                "cat_wave": {
                    "url": "mxc://example.org/abc123",
                    "body": "a waving cat",
                    "info": { "mimetype": "image/png", "w": 512, "h": 512, "size": 84400 }
                },
                "cat_nap": { "url": "mxc://example.org/def456", "body": "a sleeping cat" }
            },
            "pack": {
                "display_name": "Cats",
                "avatar_url": "mxc://example.org/abc123",
                "usage": ["emoticon"],
                "attribution": "drawn by @alice:example.org"
            }
        })
    }

    fn room(room_id: &str, key: &str) -> PackSource {
        PackSource::Room { room_id: room_id.into(), state_key: key.into() }
    }

    #[test]
    fn parses_spec_example_in_order() {
        // Parsed from text like the real code path (`json!` values have sorted keys).
        let ordered: ImagePackContent =
            serde_json::from_str(r#"{"images":{"zebra":{"url":"mxc://x/z"},"apple":{"url":"mxc://x/a"}}}"#)
                .unwrap();
        assert_eq!(ordered.images.keys().collect::<Vec<_>>(), ["zebra", "apple"]);

        let content: ImagePackContent = serde_json::from_value(spec_example()).unwrap();
        let pack = ImagePack::resolve(room("!r", ""), PackOrigin::CurrentRoom, false, &content, None, None);
        assert_eq!(pack.display_name, "Cats");
        assert_eq!(pack.attribution.as_deref(), Some("drawn by @alice:example.org"));
        assert!(pack.images.iter().all(|i| i.emoticon && !i.sticker));
        assert!(!pack.has_usage(Usage::Sticker));
    }

    #[test]
    fn missing_usage_means_all() {
        let content: ImagePackContent = serde_json::from_value(
            json!({ "images": { "a": { "url": "mxc://x/a" } }, "pack": { "usage": [] } }),
        )
        .unwrap();
        let img = &content.images["a"];
        assert!(content.image_allows(img, Usage::Emoticon));
        assert!(content.image_allows(img, Usage::Sticker));
    }

    #[test]
    fn legacy_per_image_usage_overrides_pack() {
        let content: ImagePackContent = serde_json::from_value(json!({
            "images": {
                "big": { "url": "mxc://x/big", "usage": ["sticker"] },
                "small": { "url": "mxc://x/small" }
            },
            "pack": { "usage": ["emoticon"] }
        }))
        .unwrap();
        assert!(content.image_allows(&content.images["big"], Usage::Sticker));
        assert!(!content.image_allows(&content.images["big"], Usage::Emoticon));
        assert!(content.image_allows(&content.images["small"], Usage::Emoticon));
    }

    #[test]
    fn unknown_usage_values_are_ignored() {
        let content: ImagePackContent = serde_json::from_value(json!({
            "images": { "a": { "url": "mxc://x/a" } },
            "pack": { "usage": ["hologram"] }
        }))
        .unwrap();
        assert!(content.image_allows(&content.images["a"], Usage::Sticker));
    }

    #[test]
    fn fallbacks_for_name_avatar_and_body() {
        let content: ImagePackContent =
            serde_json::from_value(json!({ "images": { "blob": { "url": "mxc://x/blob" } } })).unwrap();
        let pack = ImagePack::resolve(
            room("!r", "k"),
            PackOrigin::CurrentRoom,
            false,
            &content,
            Some("Blob Fans"),
            Some("mxc://x/room"),
        );
        assert_eq!(pack.display_name, "Blob Fans");
        assert_eq!(pack.avatar_url.as_deref(), Some("mxc://x/room"));
        assert_eq!(pack.images[0].description, "blob");

        let pack = ImagePack::resolve(room("!r", "k"), PackOrigin::CurrentRoom, false, &content, None, None);
        assert_eq!(pack.display_name, "k");
        assert_eq!(pack.avatar_url.as_deref(), Some("mxc://x/blob"));
    }

    #[test]
    fn non_mxc_images_are_dropped_but_bad_shortcodes_kept() {
        let content: ImagePackContent = serde_json::from_value(json!({ "images": {
            "evil": { "url": "https://tracker.example/pixel.png" },
            "has space": { "url": "mxc://x/ok" }
        }}))
        .unwrap();
        let pack = ImagePack::resolve(room("!r", ""), PackOrigin::CurrentRoom, false, &content, None, None);
        assert_eq!(pack.images.len(), 1);
        assert!(!pack.images[0].valid_shortcode);
    }

    #[test]
    fn unknown_fields_roundtrip() {
        let raw = json!({
            "images": { "a": { "url": "mxc://x/a", "com.example.flag": true } },
            "pack": { "display_name": "P", "com.example.meta": 1 },
            "com.example.top": "keep me"
        });
        let content: ImagePackContent = serde_json::from_value(raw.clone()).unwrap();
        assert_eq!(serde_json::to_value(&content).unwrap(), raw);
    }

    #[test]
    fn shortcode_grammar() {
        assert!(is_valid_shortcode("cat_wave-2"));
        assert!(!is_valid_shortcode(""));
        assert!(!is_valid_shortcode("cat:wave"));
        assert!(!is_valid_shortcode("cat/pack"));
        assert!(!is_valid_shortcode("ünï"));
        assert!(is_valid_shortcode(&"a".repeat(100)));
        assert!(!is_valid_shortcode(&"a".repeat(101)));
    }

    #[test]
    fn enabled_rooms_edit_preserves_opaque_data() {
        let mut enabled: EnabledRoomPacks = serde_json::from_value(json!({
            "rooms": { "!a:x": { "": {}, "extra": { "future": 1 } } }
        }))
        .unwrap();
        assert!(enabled.is_enabled("!a:x", ""));
        enabled.enable("!b:x", "pack");
        enabled.disable("!a:x", "");
        assert_eq!(
            serde_json::to_value(&enabled).unwrap(),
            json!({ "rooms": { "!a:x": { "extra": { "future": 1 } }, "!b:x": { "pack": {} } } })
        );
        enabled.disable("!a:x", "extra");
        assert!(!enabled.rooms.contains_key("!a:x"));
        assert_eq!(enabled.references().collect::<Vec<_>>(), [("!b:x", "pack")]);
    }

    #[test]
    fn merge_orders_by_priority_and_dedupes() {
        let content = ImagePackContent::default();
        let mk = |src, origin, legacy| ImagePack::resolve(src, origin, legacy, &content, Some("n"), None);
        let merged = merge_packs(vec![
            mk(room("!space", ""), PackOrigin::Space, false),
            mk(room("!here", ""), PackOrigin::CurrentRoom, true),
            mk(room("!here", ""), PackOrigin::CurrentRoom, false),
            mk(room("!fav", ""), PackOrigin::CurrentRoom, false),
            mk(room("!fav", ""), PackOrigin::Global, false),
            mk(PackSource::LegacyUser, PackOrigin::Global, true),
        ]);
        let got: Vec<_> = merged.iter().map(|p| (p.source.clone(), p.origin, p.legacy)).collect();
        assert_eq!(
            got,
            vec![
                (room("!fav", ""), PackOrigin::Global, false),
                (PackSource::LegacyUser, PackOrigin::Global, true),
                (room("!here", ""), PackOrigin::CurrentRoom, false),
                (room("!space", ""), PackOrigin::Space, false),
            ]
        );
    }

    #[test]
    fn merge_hides_copies_of_a_pack() {
        let pack = |src, origin, name: &str, images: &[(&str, &str)]| {
            let content: ImagePackContent = serde_json::from_value(json!({
                "pack": { "display_name": name },
                "images": images.iter().map(|(code, url)| (code.to_string(), json!({ "url": url })))
                    .collect::<Map<String, Value>>(),
            }))
            .unwrap();
            ImagePack::resolve(src, origin, false, &content, None, None)
        };
        let cats = [("cat", "mxc://x/1"), ("dog", "mxc://x/2")];
        let merged = merge_packs(vec![
            pack(room("!here", "cats"), PackOrigin::CurrentRoom, "Cats", &cats),
            // Imported again under another key: same images.
            pack(room("!here", "cats2"), PackOrigin::CurrentRoom, "Cats (2)", &cats),
            // Re-uploaded: new URLs, same name and shortcodes.
            pack(
                room("!space", "cats"),
                PackOrigin::Space,
                "Cats",
                &[("dog", "mxc://y/2"), ("cat", "mxc://y/1")],
            ),
            // Same name, other stickers: a pack of its own.
            pack(room("!here", "more"), PackOrigin::CurrentRoom, "Cats", &[("cow", "mxc://x/3")]),
            // A subset is a pack of its own as well.
            pack(room("!here", "one"), PackOrigin::CurrentRoom, "Cat", &[("cat", "mxc://x/1")]),
        ]);
        let got: Vec<_> = merged.iter().map(|p| p.source.clone()).collect();
        assert_eq!(got, vec![room("!here", "cats"), room("!here", "more"), room("!here", "one")]);
    }

    #[test]
    fn emote_html_is_escaped() {
        let view = PackImageView {
            shortcode: "cat".into(),
            url: "mxc://x/a".into(),
            description: r#"a "quoted" <cat> & dog"#.into(),
            info: None,
            emoticon: true,
            sticker: false,
            valid_shortcode: true,
        };
        assert_eq!(
            emote_html(&view),
            r#"<img data-mx-emoticon src="mxc://x/a" alt="a &quot;quoted&quot; &lt;cat&gt; &amp; dog" title="cat" height="32" />"#
        );
    }
}
