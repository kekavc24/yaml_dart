import 'package:rookie_yaml/src/parser/delegates/one_pass_scalars/efficient_scalar_delegate.dart';
import 'package:rookie_yaml/src/parser/document/scalars/flow/flow_scalar_utils.dart';
import 'package:rookie_yaml/src/parser/parser_utils.dart';
import 'package:rookie_yaml/src/parser/separation.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart'
    as encoding;
import 'package:rookie_yaml/src/scanner/source_iterator.dart';
import 'package:rookie_yaml/src/schema/yaml_node.dart';

/// Parses a scalar with [ScalarStyle.singleQuoted].
///
/// This is the parser's low level implementation for parsing a double quoted
/// scalar which returns a [PreScalar]. This is intentional. The delegate that
/// will be assigned to this function will contain more context on how this
/// scalar will be resolved.
PreScalar parseSingleQuoted(
  SourceIterator iterator, {
  required int indent,
  required bool isImplicit,
}) {
  final buffer = StringDelegate();
  final info = singleQuotedParser(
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

/// Parses the single quoted scalar.
///
/// Calls [buffer] for every byte/utf code unit that it reads as valid content
/// from the [iterator].
ParsedScalarInfo singleQuotedParser(
  SourceIterator source, {
  required UnicodeConsumer buffer,
  required int indent,
  required bool isImplicit,
}) {
  var quotes = 0;

  if (source.current != encoding.singleQuote) {
    throwWithSingleOffset(
      source,
      message: "Expected an opening single quote (')",
      offset: source.currentLineInfo.current,
    );
  } else {
    ++quotes;
    source.nextChar();
  }

  final separationBuffer = <int>[];
  var foundLineBreak = false;

  lexer:
  while (!source.isEOF && quotes < 2) {
    var char = source.current;

    switch (char) {
      // Exit/escaping
      quotes:
      case encoding.singleQuote:
        {
          if (source.peekNextChar() == encoding.singleQuote) {
            buffer(char);
            source.nextChar();
          } else {
            ++quotes;
          }

          source.nextChar();
        }

      // Document markers
      case encoding.blockSequenceEntry || encoding.period
          when indent == 0 &&
              source.before.isNullOr((c) => c.isLineBreak()) &&
              source.peekNextChar() == char:
        {
          throwIfDocEndInQuoted(
            source,
            onDocMissing: (missing) => consumeAll(missing, buffer),
            quoteChar: encoding.singleQuote,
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
                  'An implicit single-quoted scalar cannot span multiple '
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
                    "Expected to find ['] that terminates the single-quoted"
                    ' scalar',
              );
            }

            scanSeparationInline(source); // Trim any leading whitespace.
            breaks += lineBreakCount;
          }

          breaks <= 1 ? buffer(encoding.space) : writeLF(breaks - 1, buffer);
          foundLineBreak = true;
        }

      // Single quoted style is restricted to printable characters.
      default:
        {
          consumeAll(separationBuffer, buffer);
          separationBuffer.clear();

          // Consume all printable character.
          while (true) {
            if (!char.isPrintable()) {
              return throwWithSingleOffset(
                source,
                offset: source.currentLineInfo.current,
                message:
                    'Single-quoted scalars are restricted to the printable '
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
            } else if (char == encoding.singleQuote) {
              continue quotes;
            }
          }
        }
    }
  }

  if (quotes != 2) {
    throwWithSingleOffset(
      source,
      offset: source.currentLineInfo.current,
      message: "Missing closing quote ['] for the scalar",
    );
  }

  return (
    scalarStyle: ScalarStyle.singleQuoted,
    scalarIndent: indent,
    docMarkerType: DocumentMarker.none,
    hasLineBreak: foundLineBreak,
    indentDidChange: false,
    indentOnExit: seamlessIndentMarker,
    end: source.currentLineInfo.current,
  );
}
