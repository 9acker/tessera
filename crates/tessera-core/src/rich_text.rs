//! Message text as blocks of styled spans, ready to render without an HTML engine.
//!
//! Formatted messages (`formatted_body`, Matrix's HTML subset) are sanitized and
//! flattened; plain messages get their links detected. Custom emoji
//! (`<img data-mx-emoticon>`) become emote spans and mentions (`matrix.to` links to
//! users, or user IDs written out as `@alice:example.org`) become mention spans.

use ruma_html::{Html, NodeData, NodeRef, SanitizerConfig};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RichBlock {
    pub kind: BlockKind,
    /// Number of enclosing quotes.
    pub quote_depth: u8,
    pub spans: Vec<RichSpan>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum BlockKind {
    #[default]
    Paragraph,
    /// `1..=6`.
    Heading(u8),
    /// Preformatted code, with the language if given.
    Code(Option<String>),
    /// A list item at nesting `level` (0 = top). `number` is set for ordered lists.
    ListItem { level: u8, number: Option<u32> },
    /// A horizontal line.
    Rule,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RichSpan {
    /// Text; may contain `\n` for line breaks. Empty for emotes.
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
    pub strike: bool,
    pub code: bool,
    pub spoiler: bool,
    pub link: Option<String>,
    /// Matrix user ID, for mention pills.
    pub mention: Option<String>,
    pub emote: Option<Emote>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Emote {
    /// `mxc://` URI (a media handle).
    pub url: String,
    /// The shortcode, for tooltips and copy; falls back to the alt text.
    pub shortcode: String,
}

impl RichSpan {
    fn styled_like(&self) -> Self {
        Self { text: String::new(), emote: None, ..self.clone() }
    }
}

/// Parses a message: `html` when the message has one, else the plain `body`.
pub fn parse(body: &str, html: Option<&str>) -> Vec<RichBlock> {
    match html {
        Some(html) => parse_html(html),
        None => parse_plain(body),
    }
}

/// Whether the message is only a few emoji / custom emoji, shown larger.
pub fn is_jumbo(blocks: &[RichBlock]) -> bool {
    let [block] = blocks else { return false };
    if block.kind != BlockKind::Paragraph || block.quote_depth > 0 {
        return false;
    }
    let mut count = 0;
    for span in &block.spans {
        if span.emote.is_some() {
            count += 1;
            continue;
        }
        for ch in span.text.chars() {
            if ch.is_whitespace() || is_emoji_joiner(ch) {
                continue;
            }
            if !is_emoji(ch) {
                return false;
            }
            if !is_emoji_modifier(ch) {
                count += 1;
            }
        }
    }
    (1..=5).contains(&count)
}

fn is_emoji(c: char) -> bool {
    matches!(c as u32,
        0x1F000..=0x1FAFF | 0x2600..=0x27BF | 0x2B00..=0x2BFF | 0x2190..=0x21FF
        | 0x2300..=0x23FF | 0x3030 | 0x303D | 0x3297 | 0x3299 | 0x00A9 | 0x00AE | 0x2122)
        || is_emoji_modifier(c)
}

fn is_emoji_modifier(c: char) -> bool {
    matches!(c as u32, 0x1F3FB..=0x1F3FF | 0xFE0F | 0xE0020..=0xE007F)
}

fn is_emoji_joiner(c: char) -> bool {
    c == '\u{200D}' || c == '\u{FE0F}'
}

// --- plain text -------------------------------------------------------------------

fn parse_plain(body: &str) -> Vec<RichBlock> {
    let mut spans = Vec::new();
    for (text, target) in linkify(body) {
        spans.push(RichSpan { text, ..target.styled() });
    }
    vec![RichBlock { spans, ..Default::default() }]
}

/// What a run of plain text points at.
#[derive(Clone, Copy)]
enum Target<'a> {
    Nothing,
    Url(&'a str),
    User(&'a str),
}

impl Target<'_> {
    fn styled(self) -> RichSpan {
        match self {
            Target::Nothing => RichSpan::default(),
            Target::Url(url) => RichSpan { link: Some(url.to_owned()), ..Default::default() },
            Target::User(id) => RichSpan { mention: Some(id.to_owned()), ..Default::default() },
        }
    }
}

/// Splits text into runs, marking `http(s)://` URLs as links and user IDs
/// (`@alice:example.org`) as mentions.
fn linkify(text: &str) -> Vec<(String, Target<'_>)> {
    let mut out = Vec::new();
    let mut rest = text;
    while let Some((start, len, user)) = next_target(rest) {
        let (before, from) = rest.split_at(start);
        let found = &from[..len];
        if !before.is_empty() {
            out.push((before.to_owned(), Target::Nothing));
        }
        out.push((found.to_owned(), if user { Target::User(found) } else { Target::Url(found) }));
        rest = &from[len..];
    }
    if !rest.is_empty() {
        out.push((rest.to_owned(), Target::Nothing));
    }
    out
}

/// The first URL or user ID in `s`: its start, length and whether it's a user.
fn next_target(s: &str) -> Option<(usize, usize, bool)> {
    let url = find_url_start(s).map(|start| (start, url_len(&s[start..]), false));
    let user = find_user_id(s).map(|(start, len)| (start, len, true));
    match (url, user) {
        // A user ID inside a URL (`https://matrix.to/#/@a:b`) belongs to the URL.
        (Some(u), Some(m)) => Some(if m.0 < u.0 { m } else { u }),
        (u, m) => u.or(m),
    }
}

fn url_len(from: &str) -> usize {
    let end = from.find(char::is_whitespace).unwrap_or(from.len());
    let mut url = &from[..end];
    // Trailing punctuation usually belongs to the sentence, not the URL.
    while let Some(last) = url.chars().last()
        && (".,;:!?'\"".contains(last) || (last == ')' && !url.contains('(')))
    {
        url = &url[..url.len() - last.len_utf8()];
    }
    url.len()
}

fn find_url_start(s: &str) -> Option<usize> {
    let lower = s.to_ascii_lowercase();
    [lower.find("https://"), lower.find("http://")].into_iter().flatten().min()
}

/// A Matrix user ID written out: `@localpart:server.name[:port]`, not inside a
/// word (so `me@mail.org` stays an address). Returns its start and length.
pub(crate) fn find_user_id(s: &str) -> Option<(usize, usize)> {
    let bytes = s.as_bytes();
    let mut from = 0;
    while let Some(i) = s[from..].find('@').map(|i| i + from) {
        from = i + 1;
        if i > 0 && (bytes[i - 1].is_ascii_alphanumeric() || b"._-/+=".contains(&bytes[i - 1])) {
            continue;
        }
        let local =
            bytes[i + 1..].iter().take_while(|b| b.is_ascii_alphanumeric() || b"._=-/+".contains(b)).count();
        let colon = i + 1 + local;
        if local == 0 || bytes.get(colon) != Some(&b':') {
            continue;
        }
        let mut host =
            bytes[colon + 1..].iter().take_while(|b| b.is_ascii_alphanumeric() || b".-".contains(b)).count();
        // The sentence's full stop or dash isn't part of the server name.
        while host > 0 && b".-".contains(&bytes[colon + host]) {
            host -= 1;
        }
        let name = &s[colon + 1..colon + 1 + host];
        // A dotted name (or IPv4 address), or `localhost`.
        if name.is_empty() || !(name.contains('.') || name == "localhost") {
            continue;
        }
        let mut end = colon + 1 + host;
        let port =
            bytes[end..].strip_prefix(b":").map(|r| r.iter().take_while(|b| b.is_ascii_digit()).count());
        if let Some(digits @ 1..=5) = port {
            end += 1 + digits;
        }
        return Some((i, end - i));
    }
    None
}

// --- HTML -------------------------------------------------------------------------

fn parse_html(html: &str) -> Vec<RichBlock> {
    let doc = Html::parse(html);
    // `script`/`style` would otherwise leave their source text behind.
    doc.sanitize_with(
        &SanitizerConfig::compat().remove_reply_fallback().remove_elements(["script", "style", "title"]),
    );
    let mut w = Walker::default();
    for child in doc.children() {
        w.node(&child, &RichSpan::default());
    }
    w.flush();
    // Drop empty paragraphs (e.g. from stray whitespace between blocks).
    w.blocks.retain(|b| {
        b.kind == BlockKind::Rule || b.spans.iter().any(|s| s.emote.is_some() || !s.text.trim().is_empty())
    });
    w.blocks
}

#[derive(Default)]
struct Walker {
    blocks: Vec<RichBlock>,
    current: RichBlock,
    quote_depth: u8,
    list_level: u8,
    in_pre: bool,
}

impl Walker {
    /// Ends the current block, if it has content, and starts a new one of `kind`.
    fn start(&mut self, kind: BlockKind) {
        self.flush();
        self.current = RichBlock { kind, quote_depth: self.quote_depth, spans: Vec::new() };
    }

    fn flush(&mut self) {
        let mut block = std::mem::take(&mut self.current);
        if let Some(last) = block.spans.last_mut()
            && !matches!(block.kind, BlockKind::Code(_))
        {
            let trimmed = last.text.trim_end_matches([' ', '\n']).len();
            last.text.truncate(trimmed);
        }
        if !block.spans.is_empty() || block.kind == BlockKind::Rule {
            self.blocks.push(block);
        }
        self.current = RichBlock { quote_depth: self.quote_depth, ..Default::default() };
    }

    fn text(&mut self, text: &str, style: &RichSpan) {
        let text = if self.in_pre {
            text.to_owned()
        } else {
            let collapsed = collapse_whitespace(text);
            // No leading space at the start of a block.
            let at_start = self.current.spans.last().is_none_or(|s| s.text.ends_with('\n'));
            if at_start { collapsed.trim_start().to_owned() } else { collapsed }
        };
        if text.is_empty() {
            return;
        }
        if style.link.is_some() || style.code || self.in_pre {
            self.push(RichSpan { text, ..style.clone() });
            return;
        }
        let in_mention = style.mention.is_some();
        for (run, target) in linkify(&text) {
            let mut span = RichSpan { text: run, ..style.clone() };
            match target {
                Target::Url(url) => span.link = Some(url.to_owned()),
                Target::User(id) if !in_mention => span.mention = Some(id.to_owned()),
                _ => {}
            }
            self.push(span);
        }
    }

    fn push(&mut self, span: RichSpan) {
        // Merge with the previous span when the style is identical.
        if let Some(last) = self.current.spans.last_mut()
            && last.emote.is_none()
            && span.emote.is_none()
            && last.styled_like() == span.styled_like()
        {
            last.text.push_str(&span.text);
            return;
        }
        self.current.spans.push(span);
    }

    fn children(&mut self, node: &NodeRef, style: &RichSpan) {
        for child in node.children() {
            self.node(&child, style);
        }
    }

    fn node(&mut self, node: &NodeRef, style: &RichSpan) {
        let element = match node.data() {
            NodeData::Text(text) => return self.text(&text.borrow(), style),
            NodeData::Element(e) => e,
            NodeData::Document | NodeData::Other => return self.children(node, style),
        };
        let name = element.name.local.as_ref().to_ascii_lowercase();
        let attr = |key: &str| {
            element.attrs.borrow().iter().find(|a| a.name.local.as_ref() == key).map(|a| a.value.to_string())
        };
        let mut s = style.clone();
        match name.as_str() {
            "b" | "strong" => s.bold = true,
            "i" | "em" => s.italic = true,
            "u" => s.underline = true,
            "del" | "s" | "strike" => s.strike = true,
            "code" if !self.in_pre => s.code = true,
            "span" if attr("data-mx-spoiler").is_some() => s.spoiler = true,
            "a" => {
                let href = attr("href").unwrap_or_default();
                match mentioned_user(&href) {
                    Some(user) => s.mention = Some(user),
                    None if !href.is_empty() => s.link = Some(href),
                    None => {}
                }
            }
            "br" => return self.push(RichSpan { text: "\n".into(), ..style.clone() }),
            "img" => {
                // Only custom emoji are inline images; other images show their alt text.
                let src = attr("src").filter(|s| s.starts_with("mxc://"));
                let label = attr("title").or_else(|| attr("alt")).unwrap_or_default();
                match src {
                    Some(url) if attr("data-mx-emoticon").is_some() => {
                        self.push(RichSpan { emote: Some(Emote { url, shortcode: label }), ..style.clone() })
                    }
                    _ if !label.is_empty() => self.text(&label, style),
                    _ => {}
                }
                return;
            }
            "p" | "div" => {
                self.start(BlockKind::Paragraph);
                self.children(node, &s);
                return self.start(BlockKind::Paragraph);
            }
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                let level = name[1..].parse().unwrap_or(1);
                self.start(BlockKind::Heading(level));
                self.children(node, &s);
                return self.start(BlockKind::Paragraph);
            }
            "pre" => {
                let language = node
                    .first_child()
                    .and_then(|c| c.as_element().cloned())
                    .and_then(|e| {
                        e.attrs
                            .borrow()
                            .iter()
                            .find(|a| a.name.local.as_ref() == "class")
                            .map(|a| a.value.to_string())
                    })
                    .and_then(|c| c.strip_prefix("language-").map(str::to_owned));
                self.start(BlockKind::Code(language));
                self.in_pre = true;
                self.children(node, &s);
                self.in_pre = false;
                // Code blocks commonly end with a newline that isn't meant to show.
                if let Some(last) = self.current.spans.last_mut() {
                    let len = last.text.trim_end_matches('\n').len();
                    last.text.truncate(len);
                }
                return self.start(BlockKind::Paragraph);
            }
            "blockquote" => {
                self.start(BlockKind::Paragraph);
                self.quote_depth += 1;
                self.current.quote_depth = self.quote_depth;
                self.children(node, &s);
                self.flush();
                self.quote_depth -= 1;
                return self.start(BlockKind::Paragraph);
            }
            "ul" | "ol" => {
                let ordered = name == "ol";
                let mut number: u32 = attr("start").and_then(|n| n.parse().ok()).unwrap_or(1);
                self.flush();
                for child in node.children() {
                    let is_li = child.as_element().is_some_and(|e| e.name.local.as_ref() == "li");
                    if !is_li {
                        continue;
                    }
                    self.start(BlockKind::ListItem {
                        level: self.list_level,
                        number: ordered.then_some(number),
                    });
                    self.list_level += 1;
                    self.list_item(&child, &s);
                    self.list_level -= 1;
                    number += 1;
                }
                return self.start(BlockKind::Paragraph);
            }
            "hr" => {
                self.start(BlockKind::Rule);
                return self.start(BlockKind::Paragraph);
            }
            _ => {}
        }
        self.children(node, &s);
    }

    /// A list item's own text stays in its block; nested lists become new items.
    fn list_item(&mut self, li: &NodeRef, style: &RichSpan) {
        for child in li.children() {
            let nested = child.as_element().is_some_and(|e| matches!(e.name.local.as_ref(), "ul" | "ol"));
            let para = child.as_element().is_some_and(|e| e.name.local.as_ref() == "p");
            if para && !nested {
                // `<li><p>…</p></li>` (loose lists): keep the text in the item.
                self.children(&child, style);
            } else {
                self.node(&child, style);
            }
        }
    }
}

fn collapse_whitespace(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut space = false;
    for c in s.chars() {
        if c.is_whitespace() {
            if !space {
                out.push(' ');
            }
            space = true;
        } else {
            out.push(c);
            space = false;
        }
    }
    out
}

/// `https://matrix.to/#/@alice:example.org` (or `matrix:u/alice:example.org`) → user ID.
fn mentioned_user(href: &str) -> Option<String> {
    if let Some(rest) = href.strip_prefix("https://matrix.to/#/") {
        let id = rest.split(['?', '/']).next()?;
        let id = percent_decode(id);
        return id.starts_with('@').then_some(id);
    }
    if let Some(rest) = href.strip_prefix("matrix:u/") {
        let id = rest.split(['?', '/']).next()?;
        return Some(format!("@{}", percent_decode(id)));
    }
    None
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let Ok(b) = u8::from_str_radix(std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or(""), 16)
        {
            out.push(b);
            i += 3;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn texts(blocks: &[RichBlock]) -> Vec<String> {
        blocks.iter().map(|b| b.spans.iter().map(|s| s.text.as_str()).collect::<String>()).collect()
    }

    #[test]
    fn plain_text_finds_links_without_trailing_punctuation() {
        let blocks = parse("see https://example.org/a_(b). and http://x.y, ok", None);
        let links: Vec<_> = blocks[0].spans.iter().filter_map(|s| s.link.as_deref()).collect();
        assert_eq!(links, ["https://example.org/a_(b)", "http://x.y"]);
        assert_eq!(texts(&blocks), ["see https://example.org/a_(b). and http://x.y, ok"]);
    }

    #[test]
    fn plain_user_ids_are_mentions() {
        let blocks =
            parse("hi @alice:example.org. mail me@mail.org or @bob:localhost:8448, not @x or @y:z", None);
        let mentions: Vec<_> = blocks[0]
            .spans
            .iter()
            .filter_map(|s| s.mention.as_deref().map(|m| (s.text.as_str(), m)))
            .collect();
        assert_eq!(
            mentions,
            [("@alice:example.org", "@alice:example.org"), ("@bob:localhost:8448", "@bob:localhost:8448")]
        );
        assert_eq!(
            texts(&blocks),
            ["hi @alice:example.org. mail me@mail.org or @bob:localhost:8448, not @x or @y:z"]
        );
        // In a URL the user ID is part of the link.
        let blocks = parse("https://matrix.to/#/@alice:example.org", None);
        assert_eq!(blocks[0].spans.len(), 1);
        assert!(blocks[0].spans[0].link.is_some() && blocks[0].spans[0].mention.is_none());
        // In formatted text, too, but not inside a link.
        let blocks =
            parse("", Some(r#"<b>@carol:example.org</b> <a href="https://x.org">@dan:example.org</a>"#));
        let carol = blocks[0].spans.iter().find(|s| s.text == "@carol:example.org").unwrap();
        assert!(carol.bold && carol.mention.as_deref() == Some("@carol:example.org"));
        assert!(blocks[0].spans.iter().all(|s| s.text != "@dan:example.org" || s.mention.is_none()));
    }

    #[test]
    fn inline_styles_nest() {
        let blocks = parse("", Some("a <b>bold <i>both</i></b> <code>x</code> <del>gone</del> <u>u</u>"));
        let spans = &blocks[0].spans;
        let both = spans.iter().find(|s| s.text == "both").unwrap();
        assert!(both.bold && both.italic);
        assert!(spans.iter().any(|s| s.text == "x" && s.code));
        assert!(spans.iter().any(|s| s.text == "gone" && s.strike));
        assert!(spans.iter().any(|s| s.text == "u" && s.underline));
    }

    #[test]
    fn custom_emoji_and_mentions() {
        let html = r#"hi <a href="https://matrix.to/#/%40alice%3Aexample.org">Alice</a> <img data-mx-emoticon src="mxc://example.org/wave" alt="wave" title=":wave:" height="32">!"#;
        let blocks = parse("", Some(html));
        let spans = &blocks[0].spans;
        let mention = spans.iter().find(|s| s.mention.is_some()).unwrap();
        assert_eq!(
            (mention.text.as_str(), mention.mention.as_deref()),
            ("Alice", Some("@alice:example.org"))
        );
        let emote = spans.iter().find_map(|s| s.emote.as_ref()).unwrap();
        assert_eq!(emote, &Emote { url: "mxc://example.org/wave".into(), shortcode: ":wave:".into() });
    }

    #[test]
    fn non_emote_images_and_unsafe_html_are_neutralised() {
        let html = r#"<img src="mxc://x/y" alt="a photo"><script>alert(1)</script><a href="javascript:evil()">click</a>"#;
        let blocks = parse("", Some(html));
        assert_eq!(texts(&blocks), ["a photoclick"]);
        assert!(blocks[0].spans.iter().all(|s| s.emote.is_none() && s.link.is_none()));
    }

    #[test]
    fn blocks_quotes_lists_code_and_headings() {
        let html = "<h2>Title</h2><p>Intro</p><blockquote><p>quoted</p></blockquote>\
                    <ol start=\"3\"><li>three</li><li>four<ul><li>nested</li></ul></li></ol>\
                    <pre><code class=\"language-rust\">fn main() {\n    x();\n}\n</code></pre><hr><p>end</p>";
        let blocks = parse("", Some(html));
        let kinds: Vec<_> = blocks.iter().map(|b| (b.kind.clone(), b.quote_depth)).collect();
        assert_eq!(
            kinds,
            [
                (BlockKind::Heading(2), 0),
                (BlockKind::Paragraph, 0),
                (BlockKind::Paragraph, 1),
                (BlockKind::ListItem { level: 0, number: Some(3) }, 0),
                (BlockKind::ListItem { level: 0, number: Some(4) }, 0),
                (BlockKind::ListItem { level: 1, number: None }, 0),
                (BlockKind::Code(Some("rust".into())), 0),
                (BlockKind::Rule, 0),
                (BlockKind::Paragraph, 0),
            ]
        );
        assert_eq!(texts(&blocks)[6], "fn main() {\n    x();\n}");
        assert_eq!(texts(&blocks)[4], "four");
    }

    #[test]
    fn reply_fallbacks_are_removed() {
        let html = "<mx-reply><blockquote>In reply to <a href=\"https://matrix.to/#/@bob:x\">bob</a><br>hi</blockquote></mx-reply>yes";
        assert_eq!(texts(&parse("", Some(html))), ["yes"]);
    }

    #[test]
    fn line_breaks_and_whitespace() {
        let blocks = parse("", Some("one<br>two   three\n four"));
        assert_eq!(texts(&blocks), ["one\ntwo three four"]);
    }

    #[test]
    fn spoilers() {
        let blocks = parse("", Some(r#"the end: <span data-mx-spoiler>they win</span>"#));
        assert!(blocks[0].spans.iter().any(|s| s.text == "they win" && s.spoiler));
    }

    #[test]
    fn jumbo_emoji() {
        assert!(is_jumbo(&parse("👍", None)));
        assert!(is_jumbo(&parse("❤️ 🎉", None)));
        assert!(is_jumbo(&parse("👍🏽", None)), "skin tone modifiers don't count extra");
        assert!(is_jumbo(&parse("👨‍👩‍👧", None)), "a family is one emoji");
        assert!(!is_jumbo(&parse("ok 👍", None)));
        assert!(!is_jumbo(&parse("👍👍👍👍👍👍", None)));
        let emote = r#"<img data-mx-emoticon src="mxc://x/a" alt=":a:">"#;
        assert!(is_jumbo(&parse(":a:", Some(emote))));
    }
}
