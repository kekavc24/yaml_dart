import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:rookie_yaml/src/parser/custom_resolvers.dart';
import 'package:rookie_yaml/src/parser/directives/directives.dart';
import 'package:rookie_yaml/src/parser/document/document_parser.dart';
import 'package:rookie_yaml/src/parser/document/state/custom_triggers.dart';
import 'package:rookie_yaml/src/scanner/encoding/utf_utils.dart';
import 'package:rookie_yaml/src/scanner/source_iterator.dart';
import 'package:rookie_yaml/src/scanner/span.dart';

part 'dart_objects.dart';

/// A generic input class for the [DocumentParser].
///
/// {@category dart_objects}
extension type YamlSource._(Iterator<Unicode> source)
    implements Iterator<Unicode> {
  /// Creates an input from an [Iterator] as the [source] which emits UTF-8
  /// bytes. The BOM here has no side effects.
  ///
  /// If [replaceMalformed] is `true`, invalid UTF-8 bytes sequences are
  /// replaced with the unicode replacement character `U+FFFD`.
  YamlSource.utf8Iterator(Iterator<int> source, {bool replaceMalformed = false})
    : this._(decodeUtf8(source, replaceMalformed).iterator);

  /// Creates an input from an UTF-8 [bytes] source. The BOM has no side
  /// effects.
  ///
  /// If [replaceMalformed] is `true`, invalid UTF-8 bytes sequences are
  /// replaced with the unicode replacement character `U+FFFD`.
  YamlSource.utf8(Uint8List bytes, {bool replaceMalformed = false})
    : this.utf8Iterator(bytes.iterator, replaceMalformed: replaceMalformed);

  /// Creates an input from an [Iterator] which emits UTF-16 code units. The
  /// [source] is parsed "as-is" if no BOM (byte order mark) is present.
  ///
  /// If [replaceMalformed] is `true`, invalid or dangling surrogate pairs are
  /// replaced with the unicode replacement character `U+FFFD`.
  ///
  /// If the `U+FEFF` BOM (byte order mark) is present, the input is parsed
  /// "as-is" as UTF-16 Big-Endian.
  ///
  /// If the `U+FFFE` BOM (byte order mark) is present, each code point is
  /// manipulated and read as a big endian integer.
  ///
  /// Most systems, however, handle the endianess issues out of the box when
  /// storing integers. Keep the BOM if you are sure your input will benefit
  /// from it.
  YamlSource.utf16Iterator(
    Iterator<int> source, {
    bool replaceMalformed = false,
  }) : this._(
         iteratorDecodeUtfMin16(
           source,
           isUtf16: true,
           replaceMalformed: replaceMalformed,
         ),
       );

  /// Creates an input from a UTF-16 byte source which is parsed "as-is" if no
  /// BOM (byte order mark) is present.
  ///
  /// If [replaceMalformed] is `true`, invalid or dangling surrogate pairs are
  /// replaced with the unicode replacement character `U+FFFD`.
  ///
  /// If the `U+FEFF` BOM (byte order mark) is present, the input is parsed
  /// "as-is" as UTF-16 Big-Endian.
  ///
  /// If the `U+FFFE` BOM (byte order mark) is present, each code point is
  /// manipulated and read as a big endian integer.
  ///
  /// Most systems, however, handle the endianess issues out of the box when
  /// storing integers. Keep the BOM if you are sure your input will benefit
  /// from it.
  YamlSource.utf16(Iterable<int> source, {bool replaceMalformed = false})
    : this.utf16Iterator(source.iterator, replaceMalformed: replaceMalformed);

  /// Creates an input from a source with UTF-16 [words].
  ///
  /// If the first code unit is a BOM (byte order mark), the input may be
  /// interpreted differently based on the endianess it specifies.
  ///
  /// If [replaceMalformed] is `true`, invalid or dangling surrogate pairs are
  /// replaced with the unicode replacement character `U+FFFD`.
  YamlSource.fixedUtf16(Uint16List words, {bool replaceMalformed = false})
    : this.utf16(words, replaceMalformed: replaceMalformed);

  /// Creates an input from a [yaml] source string that does not allow unpaired
  /// surrogate code units.
  ///
  /// If the first code unit is a BOM (byte order mark), the input may be
  /// interpreted differently based on the endianess it specifies.
  YamlSource.string(String yaml) : this.utf16(yaml.codeUnits);

  /// Creates an input from a UTF-32 iterator which is parsed "as-is" if no
  /// BOM (byte order mark) is present.
  ///
  /// Characters are treated as 32-bit unicode graphemes and any surrogate pairs
  /// are invalid. If [replaceMalformed] is `true`, invalid 32-bit unicode
  /// characters are replaced with the unicode replacement character `U+FFFD`.
  ///
  /// If the `U+0000FEFF` BOM (byte order mark) is present, the input is parsed
  /// "as-is" as UTF-32 Big-Endian.
  ///
  /// If the `U+0000FFFE` BOM (byte order mark) is present, each code point is
  /// manipulated and read as a big endian integer.
  ///
  /// Most systems, however, handle the endianess issues out of the box when
  /// storing integers. Keep the BOM if you are sure your input will benefit
  /// from it.
  YamlSource.fixedUtf32Iterator(
    Iterator<int> source, {
    bool replaceMalformed = false,
  }) : this._(
         iteratorDecodeUtfMin16(
           source,
           isUtf16: false,
           replaceMalformed: replaceMalformed,
         ),
       );

  /// Creates an input from a UTF-32 byte source which is parsed "as-is" if no
  /// BOM (byte order mark) is present. Accepts [Uint32List].
  ///
  /// Characters are treated as 32-bit unicode graphemes and any surrogate pairs
  /// are invalid. If [replaceMalformed] is `true`, invalid 32-bit unicode
  /// characters are replaced with the unicode replacement character `U+FFFD`.
  ///
  /// If the `U+0000FEFF` BOM (byte order mark) is present, the input is parsed
  /// "as-is" as UTF-32 Big-Endian.
  ///
  /// If the `U+0000FFFE` BOM (byte order mark) is present, each code point is
  /// manipulated and read as a big endian integer.
  ///
  /// Most systems, however, handle the endianess issues out of the box when
  /// storing integers. Keep the BOM if you are sure your input will benefit
  /// from it.
  YamlSource.fixedUtf32(Iterable<int> source, {bool replaceMalformed = false})
    : this.fixedUtf32Iterator(
        source.iterator,
        replaceMalformed: replaceMalformed,
      );

  /// Creates a simple input from a [yaml] string.
  YamlSource.simpleString(String yaml) : this._(SpannedIterator.ofString(yaml));
}

/// Internal logger used when no logger is provided
final _logger = Logger('rookie_yaml')
  ..level = Level.INFO
  ..onRecord.listen(
    (record) => print(
      '${record.level == Level.WARNING ? '[WARNING]' : '[INFO]'}: '
      '${record.message}',
    ),
  );

/// Logs [message] based on its status. [message] is always logged with
/// [Level.INFO] if [isInfo] is true. Otherwise, logs as warning.
void defaultLogger(bool isInfo, String message) =>
    isInfo ? _logger.info(message) : _logger.warning(message);

/// Throws a [YamlParseException] if [throwOnMapDuplicate] is true. Otherwise,
/// logs the message at `Level.info`.
void onParsedDuplicateKey(
  SourceIterator iterator, {
  required RuneOffset start,
  required RuneOffset end,
  required String message,
  required bool throwOnMapDuplicate,
}) {
  if (throwOnMapDuplicate) {
    throwWithRangedOffset(
      iterator,
      message: message,
      start: start,
      end: end,
    );
  }

  _logger.info(message);
}

/// Loads all yaml documents using the provided [parser].
List<Doc> loadYamlDocuments<Doc, R>(DocumentParser<Doc, R> parser) {
  hierarchicalLoggingEnabled = true;
  final objects = <Doc>[];

  do {
    if (parser.parseNext() case (true, Doc object)) {
      objects.add(object);
      continue;
    }

    break;
  } while (true);

  return objects;
}
