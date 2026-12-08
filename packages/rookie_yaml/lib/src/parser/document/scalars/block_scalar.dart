import 'dart:math' as math;

import 'package:rookie_yaml/src/parser/delegates/one_pass_scalars/efficient_scalar_delegate.dart';
import 'package:rookie_yaml/src/parser/parser_utils.dart';
import 'package:rookie_yaml/src/parser/separation.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart';
import 'package:rookie_yaml/src/scanner/encoding/character_encoding.dart'
    as encoding;
import 'package:rookie_yaml/src/scanner/source_iterator.dart';
import 'package:rookie_yaml/src/scanner/span.dart';
import 'package:rookie_yaml/src/schema/yaml_comment.dart';
import 'package:rookie_yaml/src/schema/yaml_node.dart';

typedef _MaybeFold =
    void Function(
      UnicodeConsumer consumer, {
      required bool wroteToBuffer,
      required bool lastLineIndented,
      required int count,
    });

typedef _BlockHeader = ({
  int? trueIndent,
  ScalarStyle style,
  _MaybeFold foldFunction,
  ChompingIndicator indicator,
});

/// Parses a block scalar. Specifically, [ScalarStyle.literal] or
/// [ScalarStyle.folded].
///
/// [onParseComment] ensures comments in a block scalar's header are not
/// discarded but written to the top level parser.
///
/// [minimumIndent] is the minimum indent imposed by the nearest block parent.
/// It should be noted that this indent is a suggestion as the block scalar
/// determines its indent from the first non-empty line.
///
/// This is the parser's low level implementation for parsing a double quoted
/// scalar which returns a [PreScalar]. This is intentional. The delegate that
/// will be assigned to this function will contain more context on how this
/// scalar will be resolved.
///
/// Used for testing.
PreScalar parseBlockScalar(
  SourceIterator iterator, {
  required int minimumIndent,
  required int? blockParentIndent,
  required void Function(YamlComment comment) onParseComment,
}) {
  final buffer = StringDelegate();
  final info = blockScalarParser(
    iterator,
    charBuffer: buffer.onWriteRequest,
    minimumIndent: minimumIndent,
    blockParentIndent: blockParentIndent,
    onParseComment: onParseComment,
  );

  return (
    content: buffer.parsed().scalar.value,
    wroteLineBreak: buffer.bufferedLineBreak,
    scalarInfo: info,
  );
}

/// Folds line breaks only if  [lastLineIndented] is `false`. Line breaks
/// between indented lines are never folded.
@pragma('vm:prefer-inline')
void _blockFold(
  UnicodeConsumer consumer, {
  required bool wroteToBuffer,
  required bool lastLineIndented,
  required int lineBreakCount,
}) {
  if (lineBreakCount == 1) {
    // The first `\n` is included as part of the folding in `folded` block
    // style. We intentionally exclude it if the first line is not empty since
    // it serves no purpose but a transition from the block scalar header.
    if (!wroteToBuffer) return;
    return consumer(encoding.space);
  }

  // Folding skips the first line break.
  writeLF(lastLineIndented ? lineBreakCount : lineBreakCount - 1, consumer);
}

/// Chomps the trailing line breaks of a parsed block scalar.
///
/// [ChompingIndicator.strip] - trims all trailing line breaks.
///
/// [ChompingIndicator.clip] - excludes the final line break and trims all the
/// trailing line breaks after it. It degenerates to [ChompingIndicator.strip]
/// if the scalar is empty or contains only line breaks.
///
/// [ChompingIndicator.keep] - no trailing line break is trimmed.
@pragma('vm:prefer-inline')
void _chompLineBreaks(
  ChompingIndicator indicator, {
  required UnicodeConsumer consumer,
  required bool wroteToBuffer,
  required int lineBreakCount,
}) {
  // Exclude line breaks from content by default
  if (indicator == ChompingIndicator.strip) {
    return;
  } else if (indicator == ChompingIndicator.clip) {
    // We clip all line breaks if the scalar is empty.
    if (!wroteToBuffer) return;
    return consumer(encoding.lineFeed); // All except final ignored.
  }

  // Keep all trailing including EOF.
  final count = math.max(1, lineBreakCount);

  // We have an EOF here and not content. We can't chomp an empty scalar.
  if (count <= 1 && !wroteToBuffer) return;
  writeLF(count, consumer);
}

@pragma('vm:prefer-inline')
(_MaybeFold, ScalarStyle)? _checkBlock(int curent) {
  return switch (curent) {
    encoding.literal => (
      (
        consumer, {
        required count,
        lastLineIndented = false,
        required wroteToBuffer,
      }) {
        if (!wroteToBuffer) count -= 1;
        writeLF(count, consumer);
      },
      ScalarStyle.literal,
    ),
    encoding.folded => (
      (
        consumer, {
        required count,
        required lastLineIndented,
        required wroteToBuffer,
      }) => _blockFold(
        consumer,
        wroteToBuffer: wroteToBuffer,
        lastLineIndented: lastLineIndented,
        lineBreakCount: count,
      ),
      ScalarStyle.folded,
    ),
    _ => null,
  };
}

/// Parses block indentation and chomping indicators.
@pragma('vm:prefer-inline')
(ChompingIndicator chomping, int? indentIndicator) _extractIndicators(
  SourceIterator source,
) {
  ChompingIndicator? chomping;
  int? indentIndicator;

  // We only read 2 characters
  for (var count = 0; count < 2; count++) {
    final char = source.current;

    if (iteratedIsEOF(char) ||
        char.isLineBreak() ||
        char.isWhiteSpace() ||
        char == encoding.comment) {
      break;
    }

    if (char.isDigit()) {
      // Allows only a single digit between 1 - 9
      if (indentIndicator != null) {
        throwWithApproximateRange(
          source,
          charCountBefore: 1, // Include the previous digit we read
          current: source.currentLineInfo.current,
          message: 'Duplicate indentation indicator found.',
        );
      }

      indentIndicator = char - encoding.asciiZero;

      if (indentIndicator < 1 || indentIndicator > 9) {
        throwWithSingleOffset(
          source,
          offset: source.currentLineInfo.current,
          message:
              'Invalid block indentation indicator. Value must be '
              'between 1 - 9',
        );
      }
    } else {
      // We must not see duplicate chomping indicators or any other char
      if (chomping != null) {
        throwWithApproximateRange(
          source,
          charCountBefore: 1, // Include the previous digit we read
          current: source.currentLineInfo.current,
          message: 'Duplicate chomping indicator found.',
        );
      }

      chomping = switch (char) {
        encoding.plusSign => ChompingIndicator.keep,
        encoding.blockSequenceEntry => ChompingIndicator.strip,
        _ => throwWithSingleOffset(
          source,
          message:
              'The current character is not allowed in a block scalar'
              ' header',
          offset: source.currentLineInfo.current,
        ),
      };
    }

    source.nextChar();
  }

  return (chomping ?? ChompingIndicator.clip, indentIndicator);
}

/// Parses a block scalar's header info.
@pragma('vm:prefer-inline')
_BlockHeader _parseBlockHeader(
  SourceIterator source, {
  required Consumer<YamlComment> commentConsumer,
  required int? indentFromParent,
}) {
  final block = _checkBlock(source.current);

  if (block == null) {
    throwWithSingleOffset(
      source,
      offset: source.currentLineInfo.current,
      message: 'The current character is not a valid block scalar indicator',
    );
  }

  source.nextChar();

  if (source.isEOF) {
    return (
      trueIndent: null,
      foldFunction: block.$1,
      style: block.$2,
      indicator: ChompingIndicator.clip,
    );
  }

  final (chomping, indentIndicator) = _extractIndicators(source);

  // Eagerly consume separation. We need to enforce the grammar:
  //      s-b-comment
  if (source.current.isWhiteSpace()) {
    scanSeparationInline(source);

    if (source.current == encoding.comment) {
      commentConsumer(parseComment(source).comment);
    }
  } else if (source.current == encoding.comment) {
    throwWithSingleOffset(
      source,
      offset: source.currentLineInfo.current,
      message:
          'A comment must be preceded by a whitespace/line break character',
    );
  }

  // Block header must terminate with a line break/EOF at all times
  if (source.isEOF || source.current.isLineBreak()) {
    return (
      trueIndent: indentIndicator == null
          ? null
          : (indentFromParent ?? 0) + indentIndicator,
      indicator: chomping,
      foldFunction: block.$1,
      style: block.$2,
    );
  }

  throwWithSingleOffset(
    source,
    message: 'The current character is not allowed in a block scalar header',
    offset: source.currentLineInfo.current,
  );
}

/// Parses the block scalar.
///
/// Calls [charBuffer] for every byte/utf code unit that it reads as valid content
/// from the [iterator]..
ParsedScalarInfo blockScalarParser(
  SourceIterator source, {
  required UnicodeConsumer charBuffer,
  required int minimumIndent,
  required int? blockParentIndent,
  required void Function(YamlComment comment) onParseComment,
}) {
  final headerInfo = _parseBlockHeader(
    source,
    commentConsumer: onParseComment,
    indentFromParent: blockParentIndent,
  );

  var wroteToBuffer = false;
  UnicodeConsumer sink;

  // I want this function to be called once. Can Dart help? Maybe.
  void callOnce(int char) {
    charBuffer(char);
    wroteToBuffer = true;
    sink = charBuffer;
  }

  // Wrapped consumer
  sink = callOnce;

  //
  // State that will be hoisted
  int? indentOnExit;
  var docMarkerType = DocumentMarker.none;
  RuneOffset? end;
  var foundLineBreak = false;

  //
  // Within parsing context
  final foldIfCanFold = headerInfo.foldFunction;
  var trueIndent = headerInfo.trueIndent;
  int? maxIndent;
  var lineBreaksToFold = 0;
  var lastLineWasIndented = false;

  lexer:
  while (!source.isEOF) {
    final concreteIndent = trueIndent ?? minimumIndent;
    var char = source.current;

    switch (char) {
      yamlBreaks:
      case encoding.carriageReturn || encoding.lineFeed:
        {
          final scanned = scanToParsableChar(source, maxIndent: concreteIndent);
          var scannedIndent = scanned.indent;
          lineBreaksToFold += scanned.lineBreakCount;
          foundLineBreak = true;

          if (scannedIndent == null) {
            end = source.currentLineInfo.current;
            break lexer;
          } else if (scannedIndent < concreteIndent) {
            indentOnExit = scannedIndent;
            end = source.currentLineInfo.start;
            break lexer;
          } else if (trueIndent != null) {
            break;
          }

          // We attempt to infer the indent. We skip any remaining spaces
          scannedIndent += scanIndent(source, max: null) ?? 0;
          char = source.current;

          if (iteratedIsEOF(char)) {
            lineBreaksToFold += 1; // EOF as b-break
            break lexer;
          } else if (char.isLineBreak()) {
            maxIndent = math.max(maxIndent ?? 0, scannedIndent);
            continue yamlBreaks;
          } else if (char == encoding.tab) {
            // Fold everything we had before.
            foldIfCanFold(
              sink,
              wroteToBuffer: wroteToBuffer,
              lastLineIndented: false, // No indent; not possible.
              count: lineBreaksToFold,
            );

            lineBreaksToFold = 0;

            // Consume any separation/whitespace.
            consumeContent(
              source,
              consumer: sink,
              canConsume: (_, value) => value.isWhiteSpace(),
            );

            lastLineWasIndented = true;

            // If empty, this cannot be used for indentation.
            if (source.current.isLineBreak()) {
              maxIndent = math.max(maxIndent ?? 0, scannedIndent);
              continue yamlBreaks;
            }
          }

          // This isn't the most indented line!
          if (maxIndent != null && maxIndent > scannedIndent) {
            throwWithApproximateRange(
              source,
              message:
                  'A previous line indented with $maxIndent space(s). '
                  'Indent must be greater or equal to [$maxIndent]',
              current: source.currentLineInfo.current,
              charCountBefore: scannedIndent + 1,
            );
          }

          trueIndent = scannedIndent;
        }

      // Document markers.
      case encoding.blockSequenceEntry || encoding.period
          when trueIndent == 0 &&
              source.before.isNotNullAnd((c) => c.isLineBreak()) &&
              char == source.peekNextChar():
        {
          // Ends when we see first "-" of "---" or "." of "..."
          final maybeEnd = source.currentLineInfo.current;

          docMarkerType = checkForDocumentMarkers(
            source,
            onMissing: (chars) => consumeAll(chars, sink),
            throwIfDocEndInvalid: true,
          );

          if (docMarkerType.stopIfParsingDoc) {
            end = maybeEnd;
            break lexer;
          }
        }

      // Possiblly indented
      case encoding.space || encoding.tab:
        {
          // Only empty lines separating folded lines and indented lines are
          // ignored. See folded section productions [180] & [181].
          // TODO(test): I refactored code which had a convoluted conditon here!
          if (lineBreaksToFold > 1 || wroteToBuffer) {
            writeLF(lineBreaksToFold, sink);
            lineBreaksToFold = 0;
          }

          lastLineWasIndented = true;

          // Bypass the default consumer and consume the current line to
          // preserve its "indented" status.
          consumeContent(
            source,
            consumer: sink,
            canConsume: (_, char) => char.isNonBreakChar(),
          );
        }

      default:
        {
          if (!char.isNonBreakChar()) {
            throwWithSingleOffset(
              source,
              offset: source.currentLineInfo.current,
              message:
                  'Block scalars are restricted to the printable '
                  'character set',
            );
          } else if (lastLineWasIndented) {
            writeLF(lineBreaksToFold, sink);
            lastLineWasIndented = false;
          } else {
            foldIfCanFold(
              sink,
              wroteToBuffer: wroteToBuffer,
              lastLineIndented: lastLineWasIndented,
              count: lineBreaksToFold,
            );
          }

          lineBreaksToFold = 0;
          consumeContent(
            source,
            consumer: sink,
            canConsume: (_, current) => current.isNonBreakChar(),
          );
        }
    }
  }

  _chompLineBreaks(
    headerInfo.indicator,
    consumer: sink,
    wroteToBuffer: wroteToBuffer,
    lineBreakCount: lineBreaksToFold,
  );

  return (
    docMarkerType: docMarkerType,
    hasLineBreak: foundLineBreak,
    scalarStyle: headerInfo.style,
    indentDidChange: indentOnExit != null,
    scalarIndent: trueIndent ?? minimumIndent,
    end: end ?? source.currentLineInfo.current,
    indentOnExit: indentOnExit ?? seamlessIndentMarker,
  );
}
