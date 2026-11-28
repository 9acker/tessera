import '../src/rust/api/emoji.dart' as rust;

/// Standard Unicode emoji, loaded once from Rust.
class StandardEmoji {
  StandardEmoji._();

  static List<rust.UnicodeEmoji>? _all;

  /// Every emoji, in category order.
  static List<rust.UnicodeEmoji> get all => _all ??= rust.standardEmojis();

  /// Standard emoji for `:query` completion, best first.
  static List<rust.EmojiMatch> suggest(String query, {int limit = 6}) =>
      rust.suggestStandardEmojis(query: query, limit: limit);

  static const categoryNames = {
    rust.EmojiCategory.smileys: 'Smileys & emotion',
    rust.EmojiCategory.people: 'People & body',
    rust.EmojiCategory.animals: 'Animals & nature',
    rust.EmojiCategory.food: 'Food & drink',
    rust.EmojiCategory.travel: 'Travel & places',
    rust.EmojiCategory.activities: 'Activities',
    rust.EmojiCategory.objects: 'Objects',
    rust.EmojiCategory.symbols: 'Symbols',
    rust.EmojiCategory.flags: 'Flags',
  };
}
