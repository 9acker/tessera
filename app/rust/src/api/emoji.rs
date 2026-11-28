//! Standard Unicode emoji for the picker and completion.

use flutter_rust_bridge::frb;
use tessera_core::std_emoji::{self, EmojiGroup};

pub enum EmojiCategory {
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

pub struct UnicodeEmoji {
    pub emoji: String,
    pub name: String,
    /// Without colons, e.g. "smile".
    pub shortcodes: Vec<String>,
    pub category: EmojiCategory,
}

pub struct EmojiMatch {
    pub emoji: String,
    pub shortcode: String,
}

/// Every emoji the picker offers, in category order.
#[frb(sync)]
pub fn standard_emojis() -> Vec<UnicodeEmoji> {
    std_emoji::all()
        .into_iter()
        .map(|e| UnicodeEmoji {
            emoji: e.emoji.to_owned(),
            name: e.name.to_owned(),
            shortcodes: e.shortcodes.into_iter().map(str::to_owned).collect(),
            category: match e.group {
                EmojiGroup::Smileys => EmojiCategory::Smileys,
                EmojiGroup::People => EmojiCategory::People,
                EmojiGroup::Animals => EmojiCategory::Animals,
                EmojiGroup::Food => EmojiCategory::Food,
                EmojiGroup::Travel => EmojiCategory::Travel,
                EmojiGroup::Activities => EmojiCategory::Activities,
                EmojiGroup::Objects => EmojiCategory::Objects,
                EmojiGroup::Symbols => EmojiCategory::Symbols,
                EmojiGroup::Flags => EmojiCategory::Flags,
            },
        })
        .collect()
}

/// Standard emoji for `:query` completion, best first.
#[frb(sync)]
pub fn suggest_standard_emojis(query: String, limit: u32) -> Vec<EmojiMatch> {
    std_emoji::suggest(&query, limit as usize)
        .into_iter()
        .map(|(emoji, code)| EmojiMatch { emoji: emoji.to_owned(), shortcode: code.to_owned() })
        .collect()
}
