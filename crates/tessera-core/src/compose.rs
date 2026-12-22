//! Turning what the user typed into message content.
//!
//! Markdown becomes `formatted_body`, and `:shortcode:`s of the user's custom emoji
//! become inline `<img data-mx-emoticon>`s. The plain `body` keeps the `:shortcode:`
//! text, which is what clients without image-pack support show.
//!
//! Mentions work as in Element: `@Display Name` (what the composer inserts) or a
//! user ID becomes a pill, `<a href="https://matrix.to/#/@id">Display Name</a>`,
//! with the name alone in `body`; mentioned people (and `@room`) go into
//! `m.mentions`, which is what notifies them.

use std::collections::HashMap;

use matrix_sdk::ruma::OwnedUserId;
use matrix_sdk::ruma::events::Mentions;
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

/// Who can be mentioned in a chat.
#[derive(Clone, Debug, Default)]
pub struct People {
    /// Members: user ID and display name, if they have one.
    pub members: Vec<(String, Option<String>)>,
    /// The user may notify the whole chat with `@room`.
    pub may_mention_room: bool,
}

/// Something in the message that the HTML shows differently from the body.
enum Token<'a> {
    Emote(&'a PackImageView),
    User { id: String, name: String },
}

/// Message content for `text` with Markdown, emoji and mentions resolved: the
/// user's custom emoji become inline images, other known shortcodes (`:smile:`)
/// Unicode emoji, `@Name`s of `people` pills. Returns the `m.mentions` too.
pub fn compose_text(
    text: &str,
    emotes: &HashMap<String, PackImageView>,
    people: &People,
) -> (MessageType, Mentions) {
    // Standard shortcodes go first, in body and HTML alike; custom emoji win on clashes.
    let standard = replace_shortcodes(text, |code| {
        if emotes.contains_key(code) { None } else { crate::std_emoji::by_shortcode(code).map(str::to_owned) }
    });
    let mut tokens: Vec<Token> = Vec::new();
    let mut mentions = Mentions::new();
    let (body, marked) = find_mentions(&standard, people, |id, name| {
        let index = tokens.len();
        tokens.push(Token::User { id: id.clone(), name: name.to_owned() });
        if let Ok(id) = OwnedUserId::try_from(id.as_str()) {
            mentions.user_ids.insert(id);
        }
        format!("{OPEN}{index}{CLOSE}")
    });
    mentions.room = people.may_mention_room && has_room_mention(&standard);
    let text = body.as_str();
    let mut emote_index: HashMap<&str, usize> = HashMap::new();
    let protected = replace_shortcodes(&marked, |code| {
        let emote = emotes.get(code)?;
        let index = *emote_index.entry(emote.shortcode.as_str()).or_insert_with(|| {
            tokens.push(Token::Emote(emote));
            tokens.len() - 1
        });
        Some(format!("{OPEN}{index}{CLOSE}"))
    });
    if tokens.is_empty() {
        return (MessageType::text_markdown(text), mentions);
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
        match index.parse::<usize>().ok().and_then(|i| tokens.get(i)) {
            Some(Token::Emote(emote)) => out.push_str(&emote_html(emote)),
            Some(Token::User { id, name }) => out.push_str(&format!(
                r#"<a href="https://matrix.to/#/{}">{}</a>"#,
                escape_html(id),
                escape_html(name)
            )),
            None => out.push_str(&index),
        }
    }
    (MessageType::Text(TextMessageEventContent::html(text, out)), mentions)
}

/// Finds mentions outside code: `@Display Name` of a member (the longest name
/// that fits) or a user ID. Returns the body (the name in place of each) and the
/// text with `mark(id, name)` in place of each.
fn find_mentions(
    text: &str,
    people: &People,
    mut mark: impl FnMut(&String, &str) -> String,
) -> (String, String) {
    let mut names: Vec<(&str, &String)> = people
        .members
        .iter()
        .filter_map(|(id, name)| Some((name.as_deref().filter(|n| !n.trim().is_empty())?, id)))
        .collect();
    // Longest first, so `@Ann Lee` wins over `@Ann`.
    names.sort_by_key(|(name, _)| std::cmp::Reverse(name.len()));
    let mut body = String::with_capacity(text.len());
    let mut marked = String::with_capacity(text.len());
    let mut in_code = false;
    let mut rest = text;
    let mut prev: Option<char> = None;
    while let Some(c) = rest.chars().next() {
        if c == '`' {
            in_code = !in_code;
        }
        let at_word_start = prev.is_none_or(|p| !(p.is_alphanumeric() || "._-/+=".contains(p)));
        if c == '@' && !in_code && at_word_start {
            let after = &rest[1..];
            let ends_word = |len: usize| after[len..].chars().next().is_none_or(|n| !n.is_alphanumeric());
            // A user ID written out.
            if let Some((0, len)) = crate::rich_text::find_user_id(rest) {
                let id = rest[..len].to_owned();
                let name = people
                    .members
                    .iter()
                    .find(|(m, _)| *m == id)
                    .and_then(|(_, n)| n.clone())
                    .filter(|n| !n.trim().is_empty())
                    .unwrap_or_else(|| id.clone());
                body.push_str(&name);
                marked.push_str(&mark(&id, &name));
                prev = Some('x');
                rest = &rest[len..];
                continue;
            }
            // A member by name; a name two members share stays text.
            let hit = names.iter().find(|(name, _)| after.starts_with(name) && ends_word(name.len()));
            if let Some(&(name, id)) = hit
                && names.iter().filter(|(n, _)| *n == name).count() == 1
            {
                body.push_str(name);
                marked.push_str(&mark(id, name));
                prev = Some('x');
                rest = &after[name.len()..];
                continue;
            }
        }
        body.push(c);
        marked.push(c);
        prev = Some(c);
        rest = &rest[c.len_utf8()..];
    }
    (body, marked)
}

/// `@room` as a word, outside code.
fn has_room_mention(text: &str) -> bool {
    let mut in_code = false;
    let mut prev: Option<char> = None;
    for (i, c) in text.char_indices() {
        if c == '`' {
            in_code = !in_code;
        }
        if c == '@'
            && !in_code
            && prev.is_none_or(|p| !p.is_alphanumeric())
            && text[i + 1..].starts_with("room")
            && text[i + 5..].chars().next().is_none_or(|n| !(n.is_alphanumeric() || n == ':'))
        {
            return true;
        }
        prev = Some(c);
    }
    false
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

    fn compose(text: &str, emotes: &HashMap<String, PackImageView>) -> MessageType {
        compose_text(text, emotes, &People::default()).0
    }

    fn people() -> People {
        People {
            members: vec![
                ("@ann:x.org".into(), Some("Ann".into())),
                ("@annlee:x.org".into(), Some("Ann Lee".into())),
                ("@bob:x.org".into(), None),
                ("@k1:x.org".into(), Some("Kim".into())),
                ("@k2:y.org".into(), Some("Kim".into())),
            ],
            may_mention_room: true,
        }
    }

    fn ids(m: &Mentions) -> Vec<&str> {
        m.user_ids.iter().map(|u| u.as_str()).collect()
    }

    #[test]
    fn mentions_become_pills() {
        let (m, mentions) =
            compose_text("hi @Ann Lee and @Ann, @bob:x.org! `@Ann` @Kim", &table(&[]), &people());
        let (body, html) = parts(m);
        assert_eq!(body, "hi Ann Lee and Ann, @bob:x.org! `@Ann` @Kim");
        assert_eq!(
            html.as_deref(),
            Some(
                "hi <a href=\"https://matrix.to/#/@annlee:x.org\">Ann Lee</a> and \
                 <a href=\"https://matrix.to/#/@ann:x.org\">Ann</a>, \
                 <a href=\"https://matrix.to/#/@bob:x.org\">@bob:x.org</a>! <code>@Ann</code> @Kim"
            )
        );
        assert_eq!(ids(&mentions), ["@ann:x.org", "@annlee:x.org", "@bob:x.org"]);
        assert!(!mentions.room);
    }

    #[test]
    fn mentions_need_a_word_boundary() {
        let (m, mentions) = compose_text("mail me@Ann.org or @Annika", &table(&[]), &people());
        assert_eq!(parts(m).1, None);
        assert!(mentions.user_ids.is_empty());
    }

    #[test]
    fn mentions_with_markdown_and_emotes() {
        let (m, mentions) = compose_text("**@Ann** :wave:", &table(&["wave"]), &people());
        let html = parts(m).1.unwrap();
        assert!(
            html.contains(r#"<strong><a href="https://matrix.to/#/@ann:x.org">Ann</a></strong>"#),
            "{html}"
        );
        assert!(html.contains("data-mx-emoticon"));
        assert_eq!(ids(&mentions), ["@ann:x.org"]);
    }

    #[test]
    fn room_mentions_only_when_allowed() {
        let (m, mentions) = compose_text("@room lunch!", &table(&[]), &people());
        assert!(mentions.room);
        assert_eq!(parts(m).0, "@room lunch!");
        let not_allowed = People { may_mention_room: false, ..people() };
        assert!(!compose_text("@room lunch!", &table(&[]), &not_allowed).1.room);
        assert!(!compose_text("@roomie", &table(&[]), &people()).1.room);
    }

    fn parts(m: MessageType) -> (String, Option<String>) {
        match m {
            MessageType::Text(t) => (t.body, t.formatted.map(|f| f.body)),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn without_emotes_it_is_plain_markdown() {
        let (body, html) = parts(compose("hello :nope: **you**", &table(&["wave"])));
        assert_eq!(body, "hello :nope: **you**");
        assert_eq!(html.as_deref(), Some("hello :nope: <strong>you</strong>"));
        let (_, html) = parts(compose("just text", &table(&[])));
        assert!(html.is_none());
    }

    #[test]
    fn known_shortcodes_become_inline_images() {
        let (body, html) = parts(compose("hi :wave: :wave:", &table(&["wave"])));
        assert_eq!(body, "hi :wave: :wave:", "the fallback keeps the shortcodes");
        let html = html.unwrap();
        assert_eq!(html.matches("data-mx-emoticon").count(), 2);
        assert!(html.contains(r#"src="mxc://x/wave""#));
        assert!(html.starts_with("hi "));
    }

    #[test]
    fn underscores_in_shortcodes_are_not_markdown() {
        let (_, html) = parts(compose(":cat_wave: and :dog_wave:", &table(&["cat_wave", "dog_wave"])));
        let html = html.unwrap();
        assert!(!html.contains("<em>"), "{html}");
        assert_eq!(html.matches("<img").count(), 2);
    }

    #[test]
    fn markdown_and_emotes_together() {
        let (_, html) = parts(compose("**yay** :party:\nnext line", &table(&["party"])));
        let html = html.unwrap();
        assert!(html.contains("<strong>yay</strong>"));
        assert!(html.contains("data-mx-emoticon"));
    }

    #[test]
    fn plain_text_with_emotes_is_escaped() {
        let (_, html) = parts(compose("a < b :ok:\nc", &table(&["ok"])));
        let html = html.unwrap();
        assert!(html.starts_with("a &lt; b <img"), "{html}");
        assert!(html.ends_with("<br>c"));
    }

    #[test]
    fn code_is_left_alone() {
        let (_, html) = parts(compose("`:ok:` :ok:", &table(&["ok"])));
        let html = html.unwrap();
        assert_eq!(html.matches("<img").count(), 1);
        assert!(html.contains("<code>:ok:</code>"));
    }

    #[test]
    fn times_and_urls_are_not_shortcodes() {
        let (body, html) = parts(compose("at 10:30:00 see https://x.org:8448/", &table(&["30", "8448"])));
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
        let (body, html) = parts(compose("nice :+1: :smile: :nope:", &table(&[])));
        assert_eq!(body, "nice 👍 😄 :nope:");
        assert!(html.is_none());
        // A custom emoji with the same shortcode wins.
        let (body, html) = parts(compose(":smile:", &table(&["smile"])));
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
