/// XML pretty-printing and minifying for the developer toolbox.
///
/// Parsing goes through the `xml` package — the same one `flutter_svg`
/// already pulls in transitively — and the pretty printer is ours, because
/// the package serializes compactly and offers no indentation pass. The
/// printer's one judgement call is the usual one: an element whose children
/// are text stays on one line, an element with element children breaks, an
/// element mixing text and elements keeps its compact form because its
/// whitespace is content, and whitespace-only text nodes between elements
/// are dropped because they are the formatting being replaced.
library;

import 'package:xml/xml.dart';

/// Re-serializes [input] as indented XML.
///
/// Throws [FormatException] when [input] is not well-formed XML; the
/// message is the parser's own, because "unclosed token" is more use to a
/// developer than a generic "invalid".
String xmlFormat(String input, {String indent = '  '}) {
  final document = _parse(input);
  final buffer = StringBuffer();
  _writeChildren(document.children, buffer, 0, indent);
  return buffer.toString().trimRight();
}

/// The minified form of [input]: parsed and re-serialized with no added
/// whitespace. Whitespace that was *inside* the source is preserved as text
/// nodes, so this is "no prettier whitespace", not "strip all whitespace".
String xmlMinify(String input) {
  final document = _parse(input);
  return document.toXmlString();
}

XmlDocument _parse(String input) {
  _checkDepth(input);
  try {
    return XmlDocument.parse(input);
  } on XmlException catch (e) {
    throw FormatException(e.message);
  }
}

/// Deepest element nesting accepted, checked *before* parsing.
///
/// `XmlDocument.parse` and `toXmlString` both recurse once per level, and a
/// few thousand nested elements are enough input to overflow the UI
/// isolate's stack — a crash, not a [FormatException]. The scan below walks
/// the markup once, quote-aware inside tags and skipping comments, CDATA,
/// processing instructions and doctypes, so `<` inside text or attributes
/// cannot confuse it. Depth past the cap is refused up front; the pretty
/// printer's own [maxFormatDepth] then only decides how deep the *indent*
/// goes, never whether the document survives.
const int maxXmlDepth = 500;

void _checkDepth(String input) {
  var depth = 0;
  var i = 0;
  while (i < input.length) {
    final lt = input.indexOf('<', i);
    if (lt == -1) return;
    if (_startsWith(input, lt, '<!--')) {
      i = _skipPast(input, '-->', lt + 4);
    } else if (_startsWith(input, lt, '<![CDATA[')) {
      i = _skipPast(input, ']]>', lt + 9);
    } else if (_startsWith(input, lt, '<?')) {
      i = _skipPast(input, '?>', lt + 2);
    } else if (_startsWith(input, lt, '<!')) {
      // DOCTYPE and entity declarations: the first '>' ends them for our
      // purposes; an internal subset's own '<!' chunks simply scan past.
      i = _skipPast(input, '>', lt + 2);
    } else if (_startsWith(input, lt, '</')) {
      depth--;
      i = _skipPast(input, '>', lt + 2);
    } else {
      final end = _tagEnd(input, lt + 1);
      if (end == -1) return; // malformed — the parser reports it properly
      final selfClosing = _isSelfClosing(input, end);
      if (!selfClosing) {
        depth++;
        if (depth > maxXmlDepth) {
          throw const FormatException('XML nested too deeply');
        }
      }
      i = end + 1;
    }
  }
}

bool _startsWith(String input, int at, String prefix) =>
    input.startsWith(prefix, at);

/// Index just past the next [marker] at or after [from], or the end.
int _skipPast(String input, String marker, int from) {
  final end = input.indexOf(marker, from);
  return end == -1 ? input.length : end + marker.length;
}

/// Index of the `>` closing the tag that starts before [from], honouring
/// quoted attribute values which may themselves contain `>` or `<`-free
/// text. Returns -1 when the tag never closes.
int _tagEnd(String input, int from) {
  var quote = 0;
  for (var i = from; i < input.length; i++) {
    final c = input.codeUnitAt(i);
    if (quote != 0) {
      if (c == quote) quote = 0;
    } else if (c == 0x22 || c == 0x27) {
      quote = c;
    } else if (c == 0x3E) {
      return i;
    }
  }
  return -1;
}

/// Whether the tag ending at [end] (the `>` position) is self-closing —
/// the last non-space character before `>` is `/`.
bool _isSelfClosing(String input, int end) {
  var i = end - 1;
  while (i >= 0 && (input[i] == ' ' || input[i] == '\t' || input[i] == '\n')) {
    i--;
  }
  return i >= 0 && input[i] == '/';
}

/// Writes [children] one block per line at [depth].
///
/// Whitespace-only [XmlText] nodes are skipped: between elements they are
/// layout, and the formatter's own layout replaces them.
void _writeChildren(
  Iterable<XmlNode> children,
  StringBuffer out,
  int depth,
  String indent,
) {
  for (final child in children) {
    if (child is XmlText && child.value.trim().isEmpty) continue;
    _writeNode(child, out, depth, indent);
  }
}

void _writeNode(XmlNode node, StringBuffer out, int depth, String indent) {
  final pad = indent * depth;
  switch (node) {
    case XmlElement():
      _writeElement(node, out, depth, indent);
    case XmlText():
      out.write(node.value);
    case XmlCDATA() ||
        XmlComment() ||
        XmlProcessing() ||
        XmlDeclaration() ||
        XmlDoctype():
      out.writeln('$pad${node.toXmlString()}');
    default:
      // Entity, notation and namespace nodes do not appear in a parsed
      // document's child list; if one ever does, its compact form is still
      // the honest serialization.
      out.write(node.toXmlString());
  }
}

/// Deepest nesting the pretty printer recurses into. Pathological input —
/// ten thousand nested elements — would otherwise overflow the stack in the
/// UI isolate; past the cap the subtree serializes compactly, which is still
/// correct output, just not pretty.
const int maxFormatDepth = 200;

void _writeElement(
  XmlElement element,
  StringBuffer out,
  int depth,
  String indent,
) {
  if (depth >= maxFormatDepth) {
    out.writeln('${indent * depth}${element.toXmlString()}');
    return;
  }
  final pad = indent * depth;
  final significant = element.children
      .where((child) => child is! XmlText || child.value.trim().isNotEmpty)
      .toList();
  final hasElementChild = significant.any(
    (child) => child is XmlElement || child is XmlCDATA,
  );
  final hasTextChild = significant.any((child) => child is XmlText);

  if (significant.isEmpty) {
    out.writeln('$pad${element.toXmlString()}');
    return;
  }
  if (!hasElementChild || (hasElementChild && hasTextChild)) {
    // Text-only content stays inline, and mixed content keeps the compact
    // serialization because its whitespace is content, not layout.
    out.writeln('$pad${element.toXmlString()}');
    return;
  }
  out.writeln('$pad${_openTag(element)}');
  _writeChildren(significant, out, depth + 1, indent);
  out.writeln('$pad</${element.name}>');
}

/// The start tag of [element] without its children or end tag.
String _openTag(XmlElement element) {
  final name = element.name.toString();
  if (element.attributes.isEmpty) return '<$name>';
  final attrs = element.attributes
      .map((a) => ' ${a.name}="${_escapeAttr(a.value)}"')
      .join();
  return '<$name$attrs>';
}

String _escapeAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
