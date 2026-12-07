import 'dart:convert';

/// Byte range for a UTF-8 byte sequence. (start and end inclusive)
typedef _MinMax = (int, int);

/// A decoded `unicode` grapheme cluster and the number of UTF-8 bytes or UTF-16
/// code units represented by the `span`.
typedef Unicode = ({int span, int unicode});

/// Empty stub.
const Unicode empty = (span: 0, unicode: -1);

extension UtfUtils on int {
  String readableHex() => '0x${toRadixString(16)}';
}

extension on _MinMax {
  /// Whether the [value] is within the range.
  bool hasValue(int value) => value >= $1 && value <= $2;

  /// Converts the range to "min..max".
  String toRange() => '${$1.toRadixString(16)}..${$2.toRadixString(16)}';
}

/// Default range for the third and fourth byte of a UTF-8 byte sequence. Also
/// applies to the second byte of a byte sequence which doesn't have `0xE0`,
/// `0xED`, `0xF0` and `0xF4` as its first byte.
const _uniformByteRange = (0x80, 0xBF);

/// Obtains the second byte range for the [firstByte] of a UTF-8 byte sequence.
@pragma('vm:prefer-inline')
_MinMax _unicodeSecondByteRange(int firstByte) => switch (firstByte) {
  0xE0 => (0xA0, 0xBF),
  0xED => (0x80, 0x9F),
  0xF0 => (0x90, 0xBF),
  0xF4 => (0x80, 0x8F),
  _ => _uniformByteRange,
};

typedef _MalformedHandler = int Function(String error);

@pragma('vm:prefer-inline')
_MalformedHandler _utfMalformedHandler(bool replaceMalformed) =>
    replaceMalformed
    ? (_) => unicodeReplacementCharacterRune
    : (message) => throw StateError(message);

/// Decodes a UTF-8 byte [source] and allows no malformed byte sequences. This
/// implementaton is based on The Unicode Standard, Version 17.0.
Iterable<Unicode> decodeUtf8(Iterator<int> utf, bool replaceMalformed) sync* {
  var canRead = utf.moveNext();
  if (!canRead) return;

  const boundary = 7;
  var offset = 0;
  final handler = _utfMalformedHandler(replaceMalformed);

  /// Moves the cursor forward and indicates if more characters can be read.
  bool move() {
    if (canRead) {
      ++offset;
      return canRead = utf.moveNext();
    }

    return false;
  }

  /// Reads the next byte if possible. Otherwise, throws.
  int? takeNext() => move() ? utf.current : null;

  /// Obtains the bits stored in the leading byte of a "n"-byte-sequence where
  /// "n" >= 1. Also returns the number of bytes ahead that should be read.
  ({int count, int highs}) unpack(int byte) {
    final (mask, continuation) = switch (byte >> 4) {
      15 => (boundary, 3), // 1111 0uuu & 111 -> uuu
      14 => (0xF, 2), // 1110 zzzz & 1111 -> zzzz
      _ => (0x1F, 1), //  110y yyyy & 11111 -> yyyyy
    };

    return (count: continuation, highs: (byte & mask));
  }

  /// Reads the trailing bytes of a UTF-8 byte sequence.
  ({int decoded, int remainder}) trailing(int count, int highs, int firstByte) {
    const distributed = 0x3F;
    var taken = count;

    // The second byte is the most sensitive.
    var buffer = takeNext();

    if (buffer == null) {
      return (
        decoded: handler(
          'Missing bytes in the byte sequence.\n'
          '\tCurrent offset: $offset\n'
          '\tRemaining unread bytes: $taken',
        ),
        remainder: taken,
      );
    }

    final secondByteRange = _unicodeSecondByteRange(firstByte);

    if (!secondByteRange.hasValue(buffer)) {
      return (
        decoded: handler(
          'Invalid continuation byte after the first byte.\n'
          '\tFirst byte: ${firstByte.readableHex()}\n'
          '\tSecond byte: ${buffer.readableHex()}\n'
          '\tExpected byte range: ${secondByteRange.toRange()}',
        ),
        remainder: taken,
      );
    }

    buffer = (highs << 6) | (buffer & distributed);
    --taken;

    while (taken > 0) {
      final value = takeNext();

      if (value == null || !_uniformByteRange.hasValue(value)) {
        return (
          decoded: handler(
            'Invalid continuation byte:\n'
            '\tCurrent byte: ${value?.readableHex()}\n'
            '\tExpected byte range: ${_uniformByteRange.toRange()}',
          ),
          remainder: taken,
        );
      }

      buffer = (value & distributed) | (buffer! << 6);
      --taken;
    }

    return (decoded: buffer!, remainder: 0);
  }

  Unicode singleRead(int byte) => (span: 1, unicode: byte);

  do {
    var byte = utf.current;

    switch (byte) {
      // ASCII
      case > 0 && <= 0x7F:
        move();
        yield singleRead(byte);

      // First byte of N-byte code sequence
      case >= 0xC2 && <= 0xF4:
        {
          final (:count, :highs) = unpack(byte);
          final (:decoded, :remainder) = trailing(count, highs, byte);

          // Include leading byte
          yield (span: (count - remainder) + 1, unicode: decoded);

          if (remainder <= 0) move();
        }

      default:
        yield singleRead(
          handler(
            '${byte.readableHex()} cannot be the first byte in a UTF-8 byte'
            ' sequence.',
          ),
        );
        move();
    }
  } while (canRead);
}

/// Allowed surrogate range.
const _surrogateRange = (0xD800, 0xDFFF);

typedef _Converter = int Function(int value);

/// Decodes a UTF-16 [source]. This implementaton is based on The Unicode
/// Standard, Version 17.0.
///
/// For UTF-16 code units, surrogate pairs are combined automatically. However,
/// this function throws if any unpaired high-surrogate or low-surrogate code
/// units are present.
///
/// In all other cases, the code units must be in the range of 0x00 - 0xFFFF
/// (inclusive on both ends).
@pragma('vm:prefer-inline')
Iterable<Unicode> _decodeUtf16(Iterator<int> utf, bool replaceMalformed) sync* {
  /// Checks if a code unit is a trailing surrogate pair.
  bool isTrailingSurrogate(int codeUnit) => (codeUnit & 0xFC00) == 0xDC00;

  final handler = _utfMalformedHandler(replaceMalformed);
  var read = utf.moveNext();

  while (read) {
    final codeUnit = utf.current;

    if (!_surrogateRange.hasValue(codeUnit)) {
      yield (
        span: 1,
        unicode: codeUnit < 0 || codeUnit > 0xFFFF
            ? handler(
                'Invalid code unit "${codeUnit.readableHex()}" not in range of '
                '0x00 - 0xFFFF encountered.',
              )
            : codeUnit,
      );
      read = utf.moveNext();
      continue;
    } else if (!utf.moveNext()) {
      // No more UTF-16 code units.
      yield (
        span: 1,
        unicode: handler(
          'Missing trailing low-surrogate code unit after '
          '${codeUnit.readableHex()}.',
        ),
      );
      return;
    }

    final lowSurrogate = utf.current;

    if (isTrailingSurrogate(codeUnit) || !isTrailingSurrogate(lowSurrogate)) {
      yield (
        span: 1,
        unicode: handler(
          'Invalid surrogate pairs found in the byte source.\n'
          '\tHigh-surrogate code unit: ${codeUnit.readableHex()}\n'
          '\tLow-surrogate code unit: ${lowSurrogate.readableHex()}',
        ),
      );

      // Force decoder to eval the low surrogate as a high surrogate.
      continue;
    }

    yield (
      span: 2,
      unicode: 0x10000 + ((codeUnit & 0x3FF) << 10) + (lowSurrogate & 0x3FF),
    );

    read = utf.moveNext();
  }
}

/// Decodes a UTF-32 [source]. This implementaton is based on The Unicode
/// Standard, Version 17.0.
///
/// Any surrogate code units are considered ill-formed. In all other cases,
/// the code units must be in the range of 0x00 - 0x10FFFF.
@pragma('vm:prefer-inline')
Iterable<int> _decodeUtf32(Iterator<int> source, bool replaceMalformed) sync* {
  final handler = _utfMalformedHandler(replaceMalformed);

  while (source.moveNext()) {
    final codeUnit = source.current;

    yield codeUnit < 0 || codeUnit > 0x10FFFF
        ? handler(
            'Invalid code unit "${codeUnit.readableHex()}" not in range of '
            '0x00 - 0x10FFFF encountered.',
          )
        : _surrogateRange.hasValue(codeUnit)
        ? handler(
            'Ill-formed surrogate code unit "${codeUnit.readableHex()}" not'
            ' allowed in UTF-32.',
          )
        : codeUnit;
  }
}

typedef _WideDecoder = Iterator<Unicode> Function(Iterator<int> source);

/// Converts the endianess of a `UTF-16` code unit.
@pragma('vm:prefer-inline')
int utf16Converter(int codeUnit) =>
    (((0x00FF & codeUnit) << 8) | (codeUnit >> 8));

/// Converts the endianess of a `UTF-32` code unit.
@pragma('vm:prefer-inline')
int utf32Converter(int codeUnit) =>
    ((0xFF & codeUnit) << 24) |
    ((0xFF00 & codeUnit) << 8) |
    ((codeUnit >> 8) & 0xFF00) |
    (codeUnit >> 24);

/// Helper function for obtaining the [_Converter] and [_WideDecoder] for
/// `UTF-16` if [isUtf16] is `true`. Otherwise, defaults to `UTF-32`.
@pragma('vm:prefer-inline')
(_Converter, _WideDecoder) _wideUtfHelper(
  bool isUtf16,
  bool replaceMalformed,
) => isUtf16
    ? (utf16Converter, (i) => _decodeUtf16(i, replaceMalformed).iterator)
    : (
        utf32Converter,
        ((i) => SpannedIterator.fixed(
          1,
          _decodeUtf32(i, replaceMalformed).iterator,
        )),
      );

/// Decodes a `UTF-16` or `UTF-32` [input] whose source is an [Iterator].
Iterator<Unicode> iteratorDecodeUtfMin16(
  Iterator<int> input, {
  required bool isUtf16,
  required bool replaceMalformed,
}) {
  if (!input.moveNext()) return Iterable<Unicode>.empty().iterator;
  final (converter, decoder) = _wideUtfHelper(isUtf16, replaceMalformed);
  final peeked = input.current;
  final unread = Iterable.withIterator(() => input);
  return decoder(
    (peeked == 0xFFFE ? unread.map(converter) : [peeked].followedBy(unread))
        .iterator,
  );
}

/// A callback that obtains the span from its iterator.
typedef Spanned<Iter extends Iterator<int>> = int Function(Iter iterator);

/// A [Unicode] iterator.
final class SpannedIterator<Iter extends Iterator<int>>
    implements Iterator<Unicode> {
  /// Creates a [SpannedIterator] from the [iterator].
  SpannedIterator.iterator(this.iterator, {required this.spanned});

  /// Creates a [SpannedIterator] with a fixed [span] for each code unit.
  ///
  /// This constructor should be called for an [iterator] whose code units
  /// have no surrogate pairs or each code unit contains a constant fixed size
  /// of surrogate pairs.
  SpannedIterator.fixed(int span, Iter iterator)
    : this.iterator(iterator, spanned: (_) => span);

  /// Obtains the number of surrogate code units present in the current unicode.
  final Spanned<Iter> spanned;

  /// Underlying iterator with code units.
  final Iter iterator;

  /// Creates a [SpannedIterator] using the [yaml] string's [RuneIterator].
  factory SpannedIterator.ofString(String yaml) {
    return SpannedIterator.iterator(
          yaml.runes.iterator,
          spanned: (iterator) => iterator.currentSize,
        )
        as SpannedIterator<Iter>;
  }

  /// Current code unit with its span information.
  Unicode? _current;

  @override
  Unicode get current => _current ?? empty;

  @override
  bool moveNext() {
    if (!iterator.moveNext()) {
      _current = null;
      return false;
    }

    _current = (span: spanned(iterator), unicode: iterator.current);
    return true;
  }
}
