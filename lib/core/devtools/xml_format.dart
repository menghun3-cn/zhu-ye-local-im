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

import 'devtools.dart';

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
  final XmlDocument document;
  try {
    document = XmlDocument.parse(input);
  } on XmlException catch (e) {
    throw FormatException(e.message);
  }
  // `toXmlString` — and this file's own pretty printer past its indent cap —
  // recurse once per element level, so depth is gated on the *parsed tree*.
  // Measuring the tree rather than scanning the source is what keeps the gate
  // honest: a legal DOCTYPE's quoted `>` and entity values are markup the
  // parser understands and a hand-rolled lexer does not, and the serializer
  // is where the stack actually runs out. The walk is iterative on purpose —
  // the tree can be deeper than the serializer's stack survives, which is the
  // whole reason the check exists.
  if (_elementDepth(document) > maxXmlDepth) {
    throw DevtoolsTooComplexException('XML nested too deeply');
  }
  return document;
}

/// Deepest element nesting accepted, measured on the parsed tree.
///
/// Both serializers recurse once per level, and a few thousand nested
/// elements are enough input to overflow the UI isolate's stack — a crash,
/// not a [FormatException]. The pretty printer's own [maxFormatDepth] then
/// only decides how deep the *indent* goes, never whether the document
/// survives.
const int maxXmlDepth = 500;

/// The maximum [XmlElement] nesting in [document], found with an explicit
/// stack so measuring never recurses.
int _elementDepth(XmlDocument document) {
  var max = 0;
  final stack = <(XmlElement, int)>[
    for (final child in document.children)
      if (child is XmlElement) (child, 1),
  ];
  while (stack.isNotEmpty) {
    final (element, depth) = stack.removeLast();
    if (depth > max) max = depth;
    for (final child in element.children) {
      if (child is XmlElement) stack.add((child, depth + 1));
    }
  }
  return max;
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
