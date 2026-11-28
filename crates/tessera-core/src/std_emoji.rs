//! Standard Unicode emoji for the picker and `:shortcode:` completion.

/// Newer emoji render as empty boxes on many devices' fonts; offer them later.
const MAX_UNICODE: (u32, u32) = (16, 0);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EmojiGroup {
    Smileys,
    People,
    Animals,
    Food,
    Travel,
    Activities,
    Objects,
    Symbols,
    Flags,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StandardEmoji {
    pub emoji: &'static str,
    /// The Unicode name, e.g. "grinning face".
    pub name: &'static str,
    /// GitHub-style shortcodes without colons, e.g. "grinning".
    pub shortcodes: Vec<&'static str>,
    pub group: EmojiGroup,
}

fn renders_widely(e: &emojis::Emoji) -> bool {
    let v = e.unicode_version();
    (v.major(), v.minor()) <= MAX_UNICODE
}

fn group(g: emojis::Group) -> EmojiGroup {
    use emojis::Group as G;
    match g {
        G::SmileysAndEmotion => EmojiGroup::Smileys,
        G::PeopleAndBody => EmojiGroup::People,
        G::AnimalsAndNature => EmojiGroup::Animals,
        G::FoodAndDrink => EmojiGroup::Food,
        G::TravelAndPlaces => EmojiGroup::Travel,
        G::Activities => EmojiGroup::Activities,
        G::Objects => EmojiGroup::Objects,
        G::Symbols => EmojiGroup::Symbols,
        G::Flags => EmojiGroup::Flags,
    }
}

fn to_standard(e: &'static emojis::Emoji) -> StandardEmoji {
    StandardEmoji {
        emoji: e.as_str(),
        name: e.name(),
        shortcodes: e.shortcodes().collect(),
        group: group(e.group()),
    }
}

/// All emoji in picker order (by group, as Unicode orders them), without skin-tone
/// variants.
pub fn all() -> Vec<StandardEmoji> {
    emojis::iter().filter(|e| renders_widely(e)).map(to_standard).collect()
}

/// The emoji for a shortcode like `smile` or `+1`, if it renders widely.
pub fn by_shortcode(code: &str) -> Option<&'static str> {
    emojis::get_by_shortcode(code).filter(|e| renders_widely(e)).map(|e| e.as_str())
}

/// Emoji whose shortcode matches `query`: exact, then prefix, then substring; each
/// in Unicode order (which puts common faces first).
pub fn suggest(query: &str, limit: usize) -> Vec<(&'static str, &'static str)> {
    let q = query.to_ascii_lowercase();
    let mut hits: Vec<(u8, usize, &'static str, &'static str)> = Vec::new();
    for (order, e) in emojis::iter().filter(|e| renders_widely(e)).enumerate() {
        let best = e
            .shortcodes()
            .filter_map(|code| {
                let rank = if code == q {
                    0
                } else if code.starts_with(&q) {
                    1
                } else if code.contains(&q) {
                    2
                } else {
                    return None;
                };
                Some((rank, code))
            })
            .min_by_key(|(rank, _)| *rank);
        if let Some((rank, code)) = best {
            hits.push((rank, order, e.as_str(), code));
        }
    }
    hits.sort_by_key(|(rank, order, ..)| (*rank, *order));
    hits.into_iter().take(limit).map(|(_, _, emoji, code)| (emoji, code)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn has_the_usual_emoji_once_each() {
        let all = all();
        assert!(all.len() > 1500, "{}", all.len());
        assert!(all.iter().any(|e| e.emoji == "😀" && e.group == EmojiGroup::Smileys));
        assert!(all.iter().all(|e| !e.emoji.contains('\u{1F3FD}')), "no skin-tone variants");
        let mut seen = std::collections::HashSet::new();
        assert!(all.iter().all(|e| seen.insert(e.emoji)));
    }

    #[test]
    fn shortcodes() {
        assert_eq!(by_shortcode("smile"), Some("😄"));
        assert_eq!(by_shortcode("+1"), Some("👍"));
        assert_eq!(by_shortcode("definitely_not_an_emoji"), None);
    }

    #[test]
    fn suggestions_prefer_exact_and_prefix_matches() {
        let s = suggest("smile", 5);
        assert_eq!(s[0], ("😄", "smile"));
        assert!(s.iter().skip(1).all(|(_, code)| code.contains("smile")));
        assert!(suggest("zzzzqqq", 5).is_empty());
    }
}
