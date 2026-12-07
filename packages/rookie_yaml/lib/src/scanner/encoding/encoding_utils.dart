part of 'character_encoding.dart';

extension Flattened on int? {
  /// Converts the UTF char to string if not null.
  String asString() => this == null ? '<null>' : String.fromCharCode(this!);

  /// Whether `null` or [matcher] is `true`.
  bool isNullOr(bool Function(int value) matcher) =>
      this == null || this!.matches(matcher);

  /// Whether not `null` and [matcher] is `true`.
  bool isNotNullAnd(bool Function(int value) matcher) =>
      this != null && this!.matches(matcher);
}

extension MatchInt on int {
  /// Whether [match] matches.
  bool matches(bool Function(int value) match) => match(this);
}

extension SpacingUtils on int {
  /// Whether this char is an indentation space.
  bool isIndent() => this == space;

  /// Whether this char is a space or a `\t`.
  bool isWhiteSpace() => isIndent() || this == tab;

  /// Whether this char is a line break. `\n` or `\r`
  bool isLineBreak() => this == lineFeed || this == carriageReturn;
}

const capA = 0x41;
const capF = 0x46;
const _capZ = 0x5A;

const lowerA = 0x61;
const lowerF = 0x66;
const _lowerZ = 0x7A;

/// Hex value of `0` in ASCII
const asciiZero = 0x30;
const asciiNine = 0x39;

const _lowerPrintableAscii = 0x20;
const _upperPrintableAscii = 0x7E;

const _lowerBMP = 0xA0;
const _upperBMP = 0xD7FF;

const _lowerAdditionalSet = 0xE000;
const _upperAdditionalSet = 0xFFFD;

const _lowerSupplementalPlane = 0x010000;
const _upperSupplementalPlane = 0x10FFFF;

extension CharUtils on int {
  /// Whether this char is a digit. `0x30 - 0x39`
  bool isDigit() => this >= asciiZero && this <= asciiNine;

  /// Whether this char is a hex digit.
  ///   - Valid digit `0x30 - 0x39`
  ///   - `A - F`
  ///   - `a - f`
  bool isHexDigit() =>
      isDigit() ||
      (this >= capA && this <= capF) ||
      (this >= lowerA && this <= lowerF);

  /// Whether this char is a valid ASCII letter, that is, alphabetic.
  bool isAsciiLetter() =>
      (this >= capA && this <= _capZ) || (this >= lowerA && this <= _lowerZ);

  /// Whether this char is a digit, ascii letter or `-`.
  bool isAlphaNumeric() =>
      isDigit() || isAsciiLetter() || this == blockSequenceEntry;

  /// Whether this char is printable.
  bool isPrintable() =>
      this == tab ||
      this == lineFeed ||
      this == carriageReturn ||
      this == nextLine ||
      (this >= _lowerPrintableAscii && this <= _upperPrintableAscii) ||
      (this >= _lowerBMP && this <= _upperBMP) ||
      (this >= _lowerAdditionalSet && this <= _upperAdditionalSet) ||
      (this >= _lowerSupplementalPlane && this <= _upperSupplementalPlane);

  /// Whether this char is a flow collection delimiter. `{`  `}`  `[`  `]`  `,`
  bool isFlowDelimiter() =>
      this == mappingStart ||
      this == mappingEnd ||
      this == flowSequenceStart ||
      this == flowSequenceEnd ||
      this == flowEntryEnd;

  /// Whether this char is printable and not:
  ///   - A whitespace character
  ///   - Line break i.e. `\r` or `\n`
  bool isNonSpaceChar() => !isWhiteSpace() && !isLineBreak() && isPrintable();

  /// Whether this is a non-break char.
  bool isNonBreakChar() =>
      !isByteOrderMark() && !isLineBreak() && isPrintable();

  /// Whether the current character is the unicode BOM (byte order mark)
  /// `U+FEFF`.
  bool isByteOrderMark({bool checkLE = false}) =>
      this == unicodeBomCharacterRune || (checkLE && this == 0xFFFE);
}

/// Characters allowed in a `URI` not included in `isAlphaNumeric` or
/// `isHexDigit` or `isFlowDelimiter`
const _miscUriChars = <int>{
  comment, // #
  0x3B, // ;
  slash, // /
  mappingKey, // ?
  mappingValue, // :
  reservedAtSign, // @
  anchor, // &
  0x3D, // =
  0x2B, // +
  0x24, // $
  flowEntryEnd, // ,
  0x5F, // _
  0x2E, // .
  tag, // !
  0xFE, // ~
  alias, // *
  singleQuote, // '
  0x28, // (
  0x29, // )
  flowSequenceStart, // [
  flowSequenceEnd, // ]
};

/// Checks with bias if [uriChar] is a valid uri character.
///
/// The bias comes in when non-escaped characters, that is, characters not
/// in `hex` form (`.%[0-9A-Fa-f]{2}`), must pass in a single character in
/// [uriChar].
///
/// Escaped `hex` characters must pass in `List<int>`.
bool isUriChar<T>(T uriChar) {
  if (uriChar is int) {
    return _isValidSingleUriChar(uriChar);
  }

  assert(uriChar is Iterable<int>, 'Expected list of unicode integers');
  return _isValidHexInUri(uriChar as Iterable<int>);
}

/// Checks if a single [unicode] is a valid [Uri] character
bool _isValidSingleUriChar(int unicode) =>
    unicode.isAlphaNumeric() || _miscUriChars.contains(unicode);

/// Checks if a sequence of escaped `hex` characters are valid
bool _isValidHexInUri(Iterable<int> chars) {
  return chars.length == 3 &&
      chars.first == directive &&
      chars.skip(1).every((c) => c.isHexDigit());
}
