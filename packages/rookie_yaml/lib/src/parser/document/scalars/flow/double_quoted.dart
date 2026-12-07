import 'package:rookie_yaml/src/parser/delegates/one_pass_scalars/efficient_scalar_delegate.dart';
import 'package:rookie_yaml/src/parser/document/scalars/flow/flow_scalar_utils.dart';
import 'package:rookie_yaml/src/parser/parser_utils.dart';
import 'package:rookie_yaml/src/parser/separation.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart'
    as encoding;
import 'package:rookie_yaml/src/scanner/source_iterator.dart';
import 'package:rookie_yaml/src/schema/yaml_node.dart';

const _utf8Marker = 0x78;
const _utf16Marker = 0x75;
const _utf32Marker = 0x55;

/// Returns the number of hex digits represent by the escaped unicode.
///   - `x` - 8 bit Unicode, 2 hex digits
///   - `u` - 16 bit Unicode, 4 hex digits
///   - `U` - 32 bit Unicode, 8 hex digits
///
/// Returns `null` otherwise.
int? _checkHexWidth(int unicode) => switch (unicode) {
  _utf8Marker => 2,
  _utf16Marker => 4,
  _utf32Marker => 8,
  _ => null,
};

/// Resolves an escaped character in a double quoted string to its unescaped
/// form in unicode
int? _resolveDoubleQuotedEscaped(int unicode) => switch (unicode) {
  encoding.backSlash ||
  encoding.slash ||
  encoding.space ||
  encoding.tab ||
  encoding.doubleQuote => unicode,
  0x30 => encoding.unicodeNull, // 0
  0x61 => encoding.bell, // a
  0x65 => encoding.asciiEscape, // e
  0x4E => encoding.nextLine, // N
  0x5F => encoding.nbsp, // _
  0x4C => encoding.lineSeparator, // L
  0x50 => encoding.paragraphSeparator, // P
  0x62 => encoding.backspace, // b
  0x74 => encoding.tab, // t
  0x6E => encoding.lineFeed, // n
  0x76 => encoding.verticalTab, // v
  0x66 => encoding.formFeed, // f
  0x72 => encoding.carriageReturn, // r
  _ => null,
};

/// Parses a scalar with [ScalarStyle.doubleQuoted].
///
/// This is the parser's low level implementation for parsing a double quoted
/// scalar which returns a [PreScalar]. This is intentional. The delegate that
/// will be assigned to this function will contain more context on how this
/// scalar will be resolved.
///
/// Used for testing.
PreScalar parseDoubleQuoted(
  SourceIterator iterator, {
  required int indent,
  required bool isImplicit,
}) {
  final buffer = StringDelegate();
  final info = doubleQuotedParser(
    iterator,
    buffer: buffer.onWriteRequest,
    indent: indent,
    isImplicit: isImplicit,
  );

  return (
    content: buffer.parsed().scalar.value,
    wroteLineBreak: buffer.bufferedLineBreak,
    scalarInfo: info,
  );
}

/// Parses the double quoted scalar.
///
/// Calls [buffer] for every byte/utf code unit that it reads as valid content
/// from the [iterator]. Always calls [onParsingComplete] and returns the
/// object [T] after the closing quote has been skipped.
ParsedScalarInfo doubleQuotedParser(
  SourceIterator source, {
  required UnicodeConsumer buffer,
  required int indent,
  required bool isImplicit,
}) {
  var quotes = 0;

  if (source.current != encoding.doubleQuote) {
    return throwWithSingleOffset(
      source,
      offset: source.currentLineInfo.current,
      message: 'A double-quoted scalar must start with a ["]',
    );
  } else {
    ++quotes;
    source.nextChar();
  }

  final separationBuffer = <int>[];
  var foundLineBreak = false;

  lexer:
  while (!source.isEOF && quotes <= 2) {
    var char = source.current;

    switch (char) {
      // Terminate scalar.
      terminate:
      case encoding.doubleQuote:
        ++quotes;
        source.nextChar();
        break lexer;

      // Document markers
      case encoding.blockSequenceEntry || encoding.period
          when indent == 0 &&
              source.before.isNullOr((c) => c.isLineBreak()) &&
              source.peekNextChar() == char:
        {
          throwIfDocEndInQuoted(
            source,
            onDocMissing: (missed) => consumeAll(missed, buffer),
            quoteChar: doubleQuote,
          );
        }

      // Consume separation. We want to capture any trailing whitespaces.
      separation:
      case encoding.space || encoding.tab:
        consumeContent(
          source,
          consumer: separationBuffer.add,
          canConsume: (_, current) => current.isWhiteSpace(),
        );

      // Folding
      folding:
      case encoding.lineFeed || encoding.carriageReturn:
        {
          if (isImplicit) {
            throwWithSingleOffset(
              source,
              offset: source.currentLineInfo.current,
              message:
                  'An implicit double-quoted scalar cannot span multiple '
                  'lines',
            );
          }

          separationBuffer.clear(); // Trailing white spaces not allowed.
          var breaks = 0;

          while (source.current.isLineBreak()) {
            final (indent: scannedIndent, :lineBreakCount) = scanToParsableChar(
              source,
              maxIndent: indent,
            );

            if (scannedIndent == null || scannedIndent < indent) {
              throwWithSingleOffset(
                source,
                offset: source.currentLineInfo.current,
                message:
                    'Expected to find ["] that terminates the double-quoted'
                    ' scalar',
              );
            }

            scanSeparationInline(source); // Trim any leading whitespace.
            breaks += lineBreakCount;
          }

          breaks <= 1 ? buffer(encoding.space) : writeLF(breaks - 1, buffer);
          foundLineBreak = true;
        }

      // Normalize escaped characters.
      escaped:
      case encoding.backSlash:
        {
          if (source.peekNextChar() == null) {
            throwWithSingleOffset(
              source,
              offset: source.currentLineInfo.current,
              message: r'Dangling "\" not allowed in double-quoted scalars',
            );
          }

          source.nextChar();
          char = source.current;

          // Flush the separation buffer if line break is escaped.
          if (char.isLineBreak()) {
            consumeAll(separationBuffer, buffer);
            separationBuffer.clear();

            // Manually exclude the line break
            source.nextChar();
            final manualIndent = scanIndent(source, max: indent);

            if (manualIndent == null || manualIndent < indent) {
              throwWithSingleOffset(
                source,
                offset: source.currentLineInfo.current,
                message:
                    'Expected to find ["] that terminates the double-quoted'
                    ' scalar',
              );
            }

            scanSeparationInline(source);
            break;
          } else if (_checkHexWidth(char) case final count?) {
            // Attempt to normalize hex characters.
            var hexToRead = count;
            var normalized = 0;

            do {
              source.nextChar();
              char = source.current;

              if (!char.isHexDigit()) {
                throwWithSingleOffset(
                  source,
                  offset: source.currentLineInfo.current,
                  message:
                      'Invalid hex character found in unicode escape '
                      'sequence',
                );
              }

              --hexToRead;
              normalized =
                  (normalized << 4) |
                  (char > encoding.asciiNine
                      ? (10 +
                            (char -
                                (char > encoding.capF
                                    ? encoding.lowerA
                                    : encoding.capA)))
                      : (char - encoding.asciiZero));
            } while (hexToRead > 0 && !source.isEOF);

            if (hexToRead > 0) {
              throwWithApproximateRange(
                source,
                message:
                    '$hexToRead digit(s) missing from unicode escape'
                    ' sequence',
                current: source.currentLineInfo.current,
                charCountBefore: (count - hexToRead) + 2, // Include escape seq
              );
            }

            buffer(normalized);
            source.nextChar();
            separationBuffer.clear(); // Dead content
            break;
          } else if (_resolveDoubleQuotedEscaped(char) case final escaped?) {
            buffer(escaped);
            source.nextChar();
            separationBuffer.clear(); // Dead content
            break;
          }

          throwWithSingleOffset(
            source,
            offset: source.currentLineInfo.current,
            message:
                'Unknown escape sequence found in the double-quoted scalar',
          );
        }

      default:
        {
          consumeAll(separationBuffer, buffer);
          separationBuffer.clear();

          while (true) {
            if (!char.isPrintable()) {
              throwWithSingleOffset(
                source,
                offset: source.currentLineInfo.current,
                message:
                    'Double-quoted scalars are restricted to the printable '
                    'character set',
              );
            }

            buffer(char);
            source.nextChar();
            char = source.current;

            if (iteratedIsEOF(char)) {
              break lexer;
            } else if (char.isWhiteSpace()) {
              continue separation;
            } else if (char.isLineBreak()) {
              continue folding;
            } else if (char == encoding.doubleQuote) {
              continue terminate;
            } else if (char == encoding.backSlash) {
              continue escaped;
            }
          }
        }
    }
  }

  if (quotes < 2) {
    throwWithSingleOffset(
      source,
      offset: source.currentLineInfo.current,
      message: 'Missing closing quote ["] for the scalar',
    );
  }

  return (
    scalarStyle: ScalarStyle.doubleQuoted,
    scalarIndent: indent,
    docMarkerType: DocumentMarker.none,
    hasLineBreak: foundLineBreak,
    indentDidChange: false,
    indentOnExit: seamlessIndentMarker,
    end: source.currentLineInfo.current,
  );
}
