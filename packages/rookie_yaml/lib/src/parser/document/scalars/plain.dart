import 'package:rookie_yaml/src/parser/delegates/one_pass_scalars/efficient_scalar_delegate.dart';
import 'package:rookie_yaml/src/parser/parser_utils.dart';
import 'package:rookie_yaml/src/parser/separation.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart'
    as encoding;
import 'package:rookie_yaml/src/scanner/source_iterator.dart';
import 'package:rookie_yaml/src/scanner/span.dart';
import 'package:rookie_yaml/src/schema/yaml_node.dart';

/// Parses a scalar with [ScalarStyle.plain].
///
/// This is the parser's low level implementation for parsing a double quoted
/// scalar which returns a [PreScalar]. This is intentional. The delegate that
/// will be assigned to this function will contain more context on how this
/// scalar will be resolved.
///
/// Used for testing.
PreScalar parsePlain(
  SourceIterator iterator, {
  required int indent,
  required String charsOnGreedy,
  required bool isImplicit,
  required bool isInFlowContext,
}) {
  final buffer = StringDelegate();
  final info = plainParser(
    iterator,
    buffer: buffer.onWriteRequest,
    indent: indent,
    charsOnGreedy: charsOnGreedy,
    isImplicit: isImplicit,
    isInFlowContext: isInFlowContext,
  );

  return (
    // Cannot have leading and trailing whitespace (line breaks included).
    content: buffer.parsed().scalar.value.trim(),
    wroteLineBreak: buffer.bufferedLineBreak,
    scalarInfo: info,
  );
}

/// Parses the plain scalar. [charsOnGreedy] may represent the leading
/// `--` of a directive end marker that were consumed by the top level parser as
/// it tried to parse a [DocumentMarker.directiveEnd] production. This is
/// because a plain scalar has no explicit markers that signifiy its start or
/// termination. It relies on indentation like a block scalar.
///
/// Unlike other parse functions for a scalar, this may return `null` if the
/// top level parser did not handle the leading `(? | -) + (s-whitespace)`
/// production correctly.
///
/// Calls [buffer] for every byte/utf code unit that it reads as valid content
/// from the [iterator].
ParsedScalarInfo plainParser(
  SourceIterator source, {
  required UnicodeConsumer buffer,
  required int indent,
  required String charsOnGreedy,
  required bool isImplicit,
  required bool isInFlowContext,
}) {
  // Never start with tabs or whitespace
  if (charsOnGreedy.isEmpty && source.current.isWhiteSpace()) {
    throwWithSingleOffset(
      source,
      offset: source.currentLineInfo.current,
      message: 'Plain scalars cannot start with a white space character',
    );
  }

  // Will always be empty or '--' or '---' but not a directive end marker.
  consumeAll(charsOnGreedy.codeUnits, buffer);

  // Document info
  var docMarkerType = DocumentMarker.none;
  RuneOffset? end;

  // Block-like markers
  int? indentOnExit;
  var foundLineBreak = false;

  // Contextual scan buffer
  final separationBuffer = <int>[];

  // Relies on forward parsing and bypasses look-behinds.
  lexer:
  while (!source.isEOF) {
    var char = source.current;

    switch (char) {
      // Document markers
      case encoding.blockSequenceEntry || encoding.period
          when indent == 0 &&
              source.before.isNullOr((c) => c.isLineBreak()) &&
              source.peekNextChar() == char:
        {
          final maybeEnd = source.currentLineInfo.current;

          docMarkerType = checkForDocumentMarkers(
            source,
            onMissing: (chars) => consumeAll(chars, buffer),
            throwIfDocEndInvalid: true,
          );

          if (docMarkerType.stopIfParsingDoc) {
            end = maybeEnd;
            break lexer;
          }
        }

      // ": " grammar. Test for EOF with `isNullOr`. Let the global lexer
      // handle this in its context.
      keyScan:
      case encoding.mappingValue:
        {
          if (source.peekNextChar().isNullOr(
            (c) =>
                c.isWhiteSpace() ||
                c.isLineBreak() ||
                (isInFlowContext && c.isFlowDelimiter()),
          )) {
            end = source.currentLineInfo.current;
            break lexer;
          }

          consumeAll(separationBuffer, buffer);
          buffer(char);
          source.nextChar();
          separationBuffer.clear();
        }

      // Skip any separation. We *intentionally* don't care about the context
      // here lest we make this guard too complex.
      separation:
      case encoding.space || encoding.tab:
        {
          consumeContent(
            source,
            consumer: separationBuffer.add,
            canConsume: (_, current) => current.isWhiteSpace(),
          );

          // A comment terminates a plain scalar in any context.
          if (source.current == encoding.comment) {
            end = source.currentLineInfo.current;
            break lexer;
          }
        }

      // Folding.
      folding:
      case encoding.carriageReturn || encoding.lineFeed:
        {
          // We don't know the full context. Let it be handled globally.
          if (isImplicit) break lexer;

          foundLineBreak = true;
          separationBuffer.clear(); // Trailing white spaces not allowed.
          var breaks = 0;

          while (source.current.isLineBreak()) {
            final (indent: scannedIndent, :lineBreakCount) = scanToParsableChar(
              source,
              maxIndent: indent,
            );

            if (scannedIndent == null) {
              end = source.currentLineInfo.current;
              break lexer;
            } else if (scannedIndent < indent) {
              end = source.currentLineInfo.start;
              indentOnExit = scannedIndent;
              break lexer;
            }

            scanSeparationInline(source); // Trim any leading whitespace.
            breaks += lineBreakCount;
          }

          // Avoid folding any line breaks. Plain scalars cannot have trailing
          // whitespaces.
          if (source.isEOF ||
              source.current == encoding.comment ||
              (isInFlowContext && source.current.isFlowDelimiter())) {
            end = source.currentLineInfo.current;
            break lexer;
          }

          // Prefer folding into the separation buffer. Plain scalars can also
          // be used in a flow context where it is highly prone to trailing
          // whitespaces.
          breaks <= 1
              ? separationBuffer.add(encoding.space)
              : writeLF(breaks - 1, separationBuffer.add);
        }

      default:
        {
          if (isInFlowContext && char.isFlowDelimiter()) {
            end = source.currentLineInfo.current;
            break lexer;
          } else if (separationBuffer.isNotEmpty) {
            consumeAll(separationBuffer, buffer);
            separationBuffer.clear();
          }

          // Consume all [nb-char]s
          while (true) {
            if (!char.isNonBreakChar()) {
              throwWithSingleOffset(
                source,
                offset: source.currentLineInfo.current,
                message:
                    'Plain scalars are restricted to the printable '
                    'non-break character set',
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
            } else if (char == encoding.mappingValue) {
              continue keyScan;
            } else if (isInFlowContext && char.isFlowDelimiter()) {
              end = source.currentLineInfo.current;
              break lexer;
            }
          }
        }
    }
  }

  return (
    docMarkerType: docMarkerType,
    end: end ?? source.currentLineInfo.current,
    hasLineBreak: foundLineBreak,
    indentDidChange: indentOnExit != null,
    indentOnExit: indentOnExit ?? seamlessIndentMarker,
    scalarIndent: indent,
    scalarStyle: ScalarStyle.plain,
  );
}
