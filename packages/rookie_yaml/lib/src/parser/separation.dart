import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart'
    as encoding;
import 'package:rookie_yaml/src/scanner/source_iterator.dart';

/// Scans and skips any ASCII [encoding.space] characters starting with the
/// [source]'s current character.
///
/// Returns `null` if the source has no characters. Otherwise, returns the
/// number of spaces skipped.
@pragma('vm:prefer-inline')
int? scanIndent(SourceIterator source, {required int? max}) {
  var count = 0;
  final checkIndent = max == null
      ? (int _) => true
      : (int value) => value < max;

  while (source.current.isIndent() && checkIndent(count)) {
    ++count;
    source.nextChar();
  }

  return source.isEOF ? null : count;
}

/// Scans and skips any ASCII [encoding.space] and [encoding.tab] characters
/// starting with the source's current character.
@pragma('vm:prefer-inline')
int scanSeparationInline(SourceIterator source) {
  var count = 0;

  while (source.current.isWhiteSpace()) {
    ++count;
    source.nextChar();
  }

  return count;
}

/// Scans ahead and skips any line breaks until a non-ASCII [encoding.space],
/// [encoding.carriageReturn] or [encoding.lineFeed] character is found.
///
/// Callers should be aware that this function skips leading whitespace
/// characters ([encoding.space] and [encoding.tab]) while looking for the
/// first line break.
@pragma('vm:prefer-inline')
({int? indent, int lineBreakCount}) scanToParsableChar(
  SourceIterator source, {
  int? maxIndent,
}) {
  scanSeparationInline(source);
  int? indent;
  var count = 0;

  while (source.current.isLineBreak()) {
    ++count;
    source.nextChar();
    indent = scanIndent(source, max: maxIndent);
  }

  return (indent: indent, lineBreakCount: count);
}
