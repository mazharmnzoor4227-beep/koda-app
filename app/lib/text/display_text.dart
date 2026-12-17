// Display sanitization for community/catalog text.
//
// The app UI is English-only, but community catalogs (Workshop, plugin
// market, imported theme packs) carry author-supplied titles, authors,
// descriptions and tags that are often Chinese — sometimes even in the
// field labelled English. Anything containing CJK script is therefore not
// shown as-is: callers drop it or substitute an English fallback. The
// underlying catalog data is untouched, so installs, search and receipts
// keep working exactly as before; only what is rendered changes.

bool _isCjkRune(int rune) =>
    (rune >= 0x2E80 && rune <= 0x9FFF) || // CJK radicals, symbols, kana, Han
    (rune >= 0xF900 && rune <= 0xFAFF) || // compatibility ideographs
    (rune >= 0xAC00 && rune <= 0xD7AF) || // Hangul syllables
    (rune >= 0x20000 && rune <= 0x2FA1F); // Han extension planes

/// Whether [value] contains any CJK character.
bool containsCjkText(String? value) => value != null && value.runes.any(_isCjkRune);

/// [value] trimmed, or null when it is blank or contains CJK script.
String? cleanDisplayText(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty || containsCjkText(trimmed)) return null;
  return trimmed;
}

/// The tags in [tags] that may be shown: CJK tags are dropped, not translated.
List<String> cleanDisplayTags(Iterable<String> tags) => [for (final tag in tags) ?cleanDisplayText(tag)];
