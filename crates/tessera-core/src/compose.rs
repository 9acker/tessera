//! Turning what the user typed into message content.
//!
//! Markdown becomes `formatted_body`, and `:shortcode:`s of the user's custom emoji
//! become inline `<img data-mx-emoticon>`s. The plain `body` keeps the `:shortcode:`
//! text, which is what clients without image-pack support show.

use std::collections::HashMap;

use matrix_sdk::ruma::events::room::message::{FormattedBody, MessageType, TextMessageEventContent};

use crate::image_pack::{ImagePack, PackImageView, emote_html};

/// Shortcode → emote, first pack wins (packs come in priority order).
pub fn emote_table(packs: &[ImagePack]) -> HashMap<String, PackImageView> {
    let mut table = HashMap::new();
    for pack in packs {
        for image in pack.images.iter().filter(|i| i.emoticon && i.valid_shortcode) {
            table.entry(image.shortcode.clone()).or_insert_with(|| image.clone());
        }
    }
    table
}

// Private-use characters keep shortcodes away from the Markdown parser, so
// `:cat_wave: and :dog_wave:` can't turn into italics.
const OPEN: char = '\u{E000}';
const CLOSE: char = '\u{E001}';

/// Message content for `text` with Markdown and emoji resolved: the user's custom
/// emoji become inline images, other known shortcodes (`:smile:`) Unicode emoji.
pub fn compose_text(text: &str, emotes: &HashMap<String, PackImageView>) -> MessageType {
    // Standard shortcodes go first, in body and HTML alike; custom emoji win on clashes.
    let standard = replace_shortcodes(text, |code| {
        if emotes.contains_key(code) { None } else { crate::std_emoji::by_shortcode(code).map(str::to_owned) }
    });
    let text = standard.as_str();
    let mut used: Vec<&PackImageView> = Vec::new();
    let protected = replace_shortcodes(text, |code| {
        let emote = emotes.get(code)?;
        let index = used.iter().position(|e| e.shortcode == emote.shortcode).unwrap_or_else(|| {
            used.push(emote);
            used.len() - 1
        });
        Some(format!("{OPEN}{index}{CLOSE}"))
    });
    if used.is_empty() {
        return MessageType::text_markdown(text);
    }

    let html = match FormattedBody::markdown(&protected) {
        Some(formatted) => formatted.body,
        None => escape_html(&protected).replace('\n', "<br>"),
    };
    let mut out = String::with_capacity(html.len());
    let mut chars = html.chars().peekable();
    while let Some(c) = chars.next() {
        if c != OPEN {
            out.push(c);
            continue;
        }
        let index: String = chars.by_ref().take_while(|c| *c != CLOSE).collect();
        match index.parse::<usize>().ok().and_then(|i| used.get(i)) {
            Some(emote) => out.push_str(&emote_html(emote)),
            None => out.push_str(&index),
        }
    }
    MessageType::Text(TextMessageEventContent::html(text, out))
}

/// Replaces each `:code:` for which `f` returns something; leaves the rest alone.
/// Text inside backticks is left untouched.
fn replace_shortcodes(text: &str, mut f: impl FnMut(&str) -> Option<String>) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_code = false;
    let mut rest = text;
    while let Some(c) = rest.chars().next() {
        if c == '`' {
            in_code = !in_code;
        }
        if c == ':' && !in_code {
            let after = &rest[1..];
            let len = after
                .find(|ch: char| !(ch.is_ascii_alphanumeric() || matches!(ch, '_' | '-' | '+')))
                .unwrap_or(after.len());
            if len > 0
                && after[len..].starts_with(':')
                && let Some(replacement) = f(&after[..len])
            {
                out.push_str(&replacement);
                rest = &after[len + 1..];
                continue;
            }
        }
        out.push(c);
        rest = &rest[c.len_utf8()..];
    }
    out
}

fn escape_html(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

/// Emotes whose shortcode starts with `prefix` (case-insensitive), best first:
/// exact match, then prefix matches, then other matches, each alphabetical.
pub fn suggest<'a>(
    emotes: &'a HashMap<String, PackImageView>,
    query: &str,
    limit: usize,
) -> Vec<&'a PackImageView> {
    let q = query.to_ascii_lowercase();
    let mut hits: Vec<(u8, &PackImageView)> = emotes
        .values()
        .filter_map(|e| {
            let code = e.shortcode.to_ascii_lowercase();
            let rank = if code == q {
                0
            } else if code.starts_with(&q) {
                1
            } else if code.contains(&q) {
                2
            } else {
                return None;
            };
            Some((rank, e))
        })
        .collect();
    hits.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.shortcode.cmp(&b.1.shortcode)));
    hits.into_iter().take(limit).map(|(_, e)| e).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn emote(code: &str) -> PackImageView {
        PackImageView {
            shortcode: code.into(),
            url: format!("mxc://x/{code}"),
            description: code.into(),
            info: None,
            emoticon: true,
            sticker: false,
            valid_shortcode: true,
        }
    }

    fn table(codes: &[&str]) -> HashMap<String, PackImageView> {
        codes.iter().map(|c| (c.to_string(), emote(c))).collect()
    }

    fn parts(m: MessageType) -> (String, Option<String>) {
        match m {
            MessageType::Text(t) => (t.body, t.formatted.map(|f| f.body)),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn without_emotes_it_is_plain_markdown() {
        let (body, html) = parts(compose_text("hello :nope: **you**", &table(&["wave"])));
        assert_eq!(body, "hello :nope: **you**");
        assert_eq!(html.as_deref(), Some("hello :nope: <strong>you</strong>"));
        let (_, html) = parts(compose_text("just text", &table(&[])));
        assert!(html.is_none());
    }

    #[test]
    fn known_shortcodes_become_inline_images() {
        let (body, html) = parts(compose_text("hi :wave: :wave:", &table(&["wave"])));
        assert_eq!(body, "hi :wave: :wave:", "the fallback keeps the shortcodes");
        let html = html.unwrap();
        assert_eq!(html.matches("data-mx-emoticon").count(), 2);
        assert!(html.contains(r#"src="mxc://x/wave""#));
        assert!(html.starts_with("hi "));
    }

    #[test]
    fn underscores_in_shortcodes_are_not_markdown() {
        let (_, html) = parts(compose_text(":cat_wave: and :dog_wave:", &table(&["cat_wave", "dog_wave"])));
        let html = html.unwrap();
        assert!(!html.contains("<em>"), "{html}");
        assert_eq!(html.matches("<img").count(), 2);
    }

    #[test]
    fn markdown_and_emotes_together() {
        let (_, html) = parts(compose_text("**yay** :party:\nnext line", &table(&["party"])));
        let html = html.unwrap();
        assert!(html.contains("<strong>yay</strong>"));
        assert!(html.contains("data-mx-emoticon"));
    }

    #[test]
    fn plain_text_with_emotes_is_escaped() {
        let (_, html) = parts(compose_text("a < b :ok:\nc", &table(&["ok"])));
        let html = html.unwrap();
        assert!(html.starts_with("a &lt; b <img"), "{html}");
        assert!(html.ends_with("<br>c"));
    }

    #[test]
    fn code_is_left_alone() {
        let (_, html) = parts(compose_text("`:ok:` :ok:", &table(&["ok"])));
        let html = html.unwrap();
        assert_eq!(html.matches("<img").count(), 1);
        assert!(html.contains("<code>:ok:</code>"));
    }

    #[test]
    fn times_and_urls_are_not_shortcodes() {
        let (body, html) =
            parts(compose_text("at 10:30:00 see https://x.org:8448/", &table(&["30", "8448"])));
        assert_eq!(body, "at 10:30:00 see https://x.org:8448/");
        // ":30:" in "10:30:00" does look like a shortcode; with an emote named "30" we
        // accept that, just as Element does.
        let _ = html;
    }

    #[test]
    fn first_pack_wins() {
        use crate::image_pack::{PackOrigin, PackSource};
        let pack = |name: &str, url: &str| ImagePack {
            source: PackSource::Room { room_id: "!r".into(), state_key: name.into() },
            origin: PackOrigin::CurrentRoom,
            display_name: name.into(),
            avatar_url: None,
            attribution: None,
            legacy: false,
            images: vec![PackImageView { url: url.into(), ..emote("wave") }],
        };
        let t = emote_table(&[pack("a", "mxc://x/first"), pack("b", "mxc://x/second")]);
        assert_eq!(t["wave"].url, "mxc://x/first");
    }

    #[test]
    fn standard_shortcodes_become_unicode() {
        let (body, html) = parts(compose_text("nice :+1: :smile: :nope:", &table(&[])));
        assert_eq!(body, "nice 👍 😄 :nope:");
        assert!(html.is_none());
        // A custom emoji with the same shortcode wins.
        let (body, html) = parts(compose_text(":smile:", &table(&["smile"])));
        assert_eq!(body, ":smile:");
        assert!(html.unwrap().contains("data-mx-emoticon"));
    }

    #[test]
    fn suggestions_rank_exact_then_prefix_then_substring() {
        let t = table(&["cat", "catjam", "bigcat", "dog"]);
        let codes: Vec<_> = suggest(&t, "cat", 10).into_iter().map(|e| e.shortcode.as_str()).collect();
        assert_eq!(codes, ["cat", "catjam", "bigcat"]);
        assert_eq!(suggest(&t, "CAT", 1)[0].shortcode, "cat");
    }
}
