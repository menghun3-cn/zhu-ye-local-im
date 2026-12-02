/// The HTTP request tester for the developer toolbox.
///
/// One explicit, user-initiated request through `dart:io`'s [HttpClient] —
/// the same client the app's own link-transfer server family already
/// trusts. There is no proxy discovery, no cookie jar and no redirect
/// policy beyond the client's defaults: a tester that quietly retried or
/// replayed would be testing something other than what the user sent.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The most response-body bytes the tester keeps. A request for a large
/// file would otherwise grow [BytesBuilder] without bound; past the cap the
/// body is cut and [HttpToolResult.bodyTruncated] says so.
const int maxBodyBytes = 5 * 1024 * 1024;

/// What [httpRequest] returns: everything needed to judge a response.
class HttpToolResult {
  /// Creates a result.
  const HttpToolResult({
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required this.body,
    required this.elapsed,
    required this.url,
    required this.bodyTruncated,
  });

  /// The HTTP status code, e.g. 200.
  final int statusCode;

  /// The reason phrase the server sent, possibly empty.
  final String reasonPhrase;

  /// Response headers in wire order, name → values.
  final List<({String name, List<String> values})> headers;

  /// The response body decoded as UTF-8 with malformed sequences replaced —
  /// a tester shows what arrived, and a binary body shows as mojibake
  /// rather than failing the whole request.
  final String body;

  /// How long the whole exchange took.
  final Duration elapsed;

  /// The URL actually answered — after any redirects the client followed.
  final String url;

  /// Whether the body hit [maxBodyBytes] and was cut short.
  final bool bodyTruncated;
}

/// Sends one HTTP request and returns the response.
///
/// [method] is upper-cased; anything [HttpClient] does not know still goes
/// out verbatim, because a tester should be able to send `PROPFIND`.
/// [headers] are `Name: value` pairs already parsed by the caller.
/// [body] is written as UTF-8 when non-null.
///
/// Throws [ArgumentError] for a non-http(s) URL or a bad method, and
/// whatever [HttpClient] throws — [SocketException], [TimeoutException],
/// [HandshakeException] — for transport failures, which the tool shows
/// verbatim.
Future<HttpToolResult> httpRequest({
  required String method,
  required String url,
  Map<String, String> headers = const {},
  String? body,
  Duration timeout = const Duration(seconds: 30),
}) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw ArgumentError.value(url, 'url', 'Not an http(s) URL');
  }
  final verb = method.trim().toUpperCase();
  if (verb.isEmpty) {
    throw ArgumentError.value(method, 'method', 'Empty method');
  }
  return _send(verb, uri, headers, body, timeout);
}

Future<HttpToolResult> _send(
  String method,
  Uri uri,
  Map<String, String> headers,
  String? body,
  Duration timeout,
) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..idleTimeout = timeout;
  final stopwatch = Stopwatch()..start();
  try {
    // `request.write` encodes with the request's `encoding`, which defaults
    // to Latin-1 — non-ASCII bodies would silently degrade. The bytes are
    // encoded before connecting, honouring the charset the caller declared
    // in Content-Type: UTF-8 when they did not pick one, because that is
    // what the header this code adds claims. A charset we cannot encode —
    // GBK, Shift_JIS — is refused before any packet leaves, rather than
    // silently sent as UTF-8 bytes under a lying header or surfaced as a
    // socket error from a request that was never going to be honest.
    String? contentType;
    List<int>? bodyBytes;
    if (body != null) {
      for (final entry in headers.entries) {
        if (entry.key.toLowerCase() == 'content-type') {
          contentType = entry.value;
          break;
        }
      }
      bodyBytes = _encodeBody(body, contentType);
    }
    final request = await client
        .openUrl(method, uri)
        .timeout(timeout, onTimeout: () => throw TimeoutException('connect'));
    headers.forEach(request.headers.set);
    if (bodyBytes != null) {
      if (contentType == null) {
        request.headers.contentType = ContentType(
          'text',
          'plain',
          charset: 'utf-8',
        );
      }
      request.add(bodyBytes);
    }
    final response = await request.close().timeout(
      timeout,
      onTimeout: () => throw TimeoutException('response'),
    );
    final builder = BytesBuilder(copy: false);
    var received = 0;
    var truncated = false;
    await for (final chunk in response.timeout(
      timeout,
      onTimeout: (sink) => sink.addError(TimeoutException('body')),
    )) {
      final room = maxBodyBytes - received;
      if (room <= 0) {
        truncated = true;
        continue;
      }
      if (chunk.length > room) {
        builder.add(chunk.sublist(0, room));
        received += room;
        truncated = true;
      } else {
        builder.add(chunk);
        received += chunk.length;
      }
    }
    stopwatch.stop();
    return HttpToolResult(
      statusCode: response.statusCode,
      reasonPhrase: response.reasonPhrase,
      headers: [for (final entry in _headerEntries(response.headers)) entry],
      body: utf8.decode(builder.takeBytes(), allowMalformed: true),
      elapsed: stopwatch.elapsed,
      url: response.redirects.isEmpty
          ? uri.toString()
          : response.redirects.last.location.toString(),
      bodyTruncated: truncated,
    );
  } finally {
    client.close(force: true);
  }
}

/// The bytes [body] goes out as, under the charset [contentType] declares.
///
/// Only the two encodings `dart:convert` ships are honoured: UTF-8 (the
/// default, and what the auto-added header claims) and ISO-8859-1/Latin-1,
/// which a caller can legitimately ask for. Anything else throws
/// [FormatException] — sending UTF-8 bytes under `charset=gbk` would be a
/// request that lies about its own encoding.
List<int> _encodeBody(String body, String? contentType) {
  String? charset;
  if (contentType != null) {
    try {
      charset = ContentType.parse(contentType).charset;
    } on Object {
      charset = null; // an unparseable header carries no usable charset
    }
  }
  switch (charset?.toLowerCase()) {
    case null:
    case 'utf-8':
    case 'utf8':
      return utf8.encode(body);
    case 'iso-8859-1':
    case 'latin1':
      try {
        return latin1.encode(body);
      } on Object catch (e) {
        throw FormatException('Body is not encodable as $charset', e);
      }
    default:
      throw FormatException('Unsupported charset: $charset');
  }
}

/// [HttpHeaders] is not [Iterable]; [HttpHeaders.forEach] is the walk.
List<({String name, List<String> values})> _headerEntries(HttpHeaders headers) {
  final entries = <({String name, List<String> values})>[];
  headers.forEach((name, values) {
    entries.add((name: name, values: List<String>.of(values)));
  });
  return entries;
}
