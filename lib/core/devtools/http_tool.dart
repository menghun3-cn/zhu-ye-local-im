/// The HTTP request tester for the developer toolbox.
///
/// One explicit, user-initiated request through `dart:io`'s [HttpClient] —
/// the same client the app's own link-transfer server family already
/// trusts. There is no proxy discovery, no cookie jar and no retry: a
/// tester that quietly retried or replayed would be testing something
/// other than what the user sent. Redirects follow `HttpClient`'s
/// semantics capped at [maxRedirects].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The most response-body bytes the tester keeps. A request for a large
/// file would otherwise grow [BytesBuilder] without bound; past the cap the
/// body is cut and [HttpToolResult.bodyTruncated] says so.
const int maxBodyBytes = 5 * 1024 * 1024;

/// The most response headers the tester keeps, and the most values kept
/// per header. A broken or hostile server can answer with thousands of
/// header lines; the tester reports the head and says it was cut rather
/// than letting the header list become its own denial of service.
const int maxResponseHeaders = 100;
const int maxHeaderValues = 20;

/// How many redirects the client follows. `dart:io` defaults to five;
/// pinning it keeps a redirect loop bounded by contract, not by accident.
const int maxRedirects = 5;

/// A cancellation handle for [httpRequest].
///
/// [cancel] force-closes the in-flight exchange's client, which surfaces
/// as a transport error the caller recognises via [isCancelled] — the
/// tester reports "cancelled", never a fabricated failure.
class HttpCancelToken {
  final _completer = Completer<void>();

  /// Whether [cancel] has been called.
  bool get isCancelled => _completer.isCompleted;

  /// Aborts the exchange this token was handed to.
  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }

  Future<void> get _cancelled => _completer.future;
}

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
    required this.headersTruncated,
    required this.charsetHonored,
  });

  /// The HTTP status code, e.g. 200.
  final int statusCode;

  /// The reason phrase the server sent, possibly empty.
  final String reasonPhrase;

  /// Response headers in wire order, name → values.
  final List<({String name, List<String> values})> headers;

  /// The response body decoded with the charset its Content-Type declares
  /// — UTF-8 by default, ISO-8859-1 when asked, anything else falls back
  /// to UTF-8 with malformed sequences replaced. A tester shows what
  /// arrived, and a binary or foreign-charset body shows as mojibake
  /// rather than failing the whole request.
  final String body;

  /// How long the whole exchange took.
  final Duration elapsed;

  /// The URL actually answered — after any redirects the client followed.
  final String url;

  /// Whether the body hit [maxBodyBytes] and was cut short.
  final bool bodyTruncated;

  /// Whether the header list hit [maxResponseHeaders] (or a single header
  /// hit [maxHeaderValues]) and was cut short.
  final bool headersTruncated;

  /// Whether the body was decoded under a charset `dart:convert` actually
  /// honours. False means the declared charset (GBK, Shift_JIS, …) was
  /// not decodable and the body fell back to UTF-8-with-replacement —
  /// the mojibake on screen is a rendering limitation, not the response.
  final bool charsetHonored;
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
/// verbatim. Passing [cancel] lets the caller abort mid-flight: the
/// exchange's client is force-closed and the pending await surfaces as a
/// transport error the caller recognises via [HttpCancelToken.isCancelled].
Future<HttpToolResult> httpRequest({
  required String method,
  required String url,
  Map<String, String> headers = const {},
  String? body,
  Duration timeout = const Duration(seconds: 30),
  HttpCancelToken? cancel,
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
  return _send(verb, uri, headers, body, timeout, cancel);
}

Future<HttpToolResult> _send(
  String method,
  Uri uri,
  Map<String, String> headers,
  String? body,
  Duration timeout,
  HttpCancelToken? cancel,
) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..idleTimeout = timeout;
  if (cancel != null) {
    // Force-closing the client turns every pending await into a transport
    // error; the caller reads [HttpCancelToken.isCancelled] to tell a
    // cancellation apart from a real failure.
    unawaited(cancel._cancelled.then((_) => client.close(force: true)));
  }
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
    request.maxRedirects = maxRedirects;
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
        // Stop reading: draining the rest of a multi-megabyte body just to
        // discard it is what made a 24 MB response take seconds. The
        // finally-block's force close ends the exchange.
        break;
      }
      if (chunk.length > room) {
        builder.add(chunk.sublist(0, room));
        received += room;
        truncated = true;
        break;
      }
      builder.add(chunk);
      received += chunk.length;
    }
    stopwatch.stop();
    final headerEntries = _headerEntries(response.headers);
    final decoded = _decodeBody(builder.takeBytes(), response.headers);
    return HttpToolResult(
      statusCode: response.statusCode,
      reasonPhrase: response.reasonPhrase,
      headers: headerEntries.entries,
      headersTruncated: headerEntries.truncated,
      charsetHonored: decoded.honored,
      body: decoded.text,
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

/// The response body as text, under the charset the response's own
/// Content-Type declares.
///
/// UTF-8 is the default and ISO-8859-1 is honoured when asked — the same
/// two encodings [_encodeBody] supports outbound. A charset `dart:convert`
/// cannot decode (GBK, Shift_JIS, …) falls back to UTF-8 with malformed
/// sequences replaced, and `honored` reports false so the UI can flag the
/// mojibake instead of presenting it as the response.
({String text, bool honored}) _decodeBody(
  List<int> bytes,
  HttpHeaders headers,
) {
  String? charset;
  try {
    charset = headers.contentType?.charset;
  } on Object {
    charset = null;
  }
  switch (charset?.toLowerCase()) {
    case 'iso-8859-1':
    case 'latin1':
      return (text: latin1.decode(bytes), honored: true);
    case null:
    case 'utf-8':
    case 'utf8':
      return (text: utf8.decode(bytes, allowMalformed: true), honored: true);
    default:
      return (text: utf8.decode(bytes, allowMalformed: true), honored: false);
  }
}

/// [HttpHeaders] is not [Iterable]; [HttpHeaders.forEach] is the walk.
///
/// Capped at [maxResponseHeaders] entries and [maxHeaderValues] values per
/// entry — past either the list is cut and `truncated` says so.
({List<({String name, List<String> values})> entries, bool truncated})
_headerEntries(HttpHeaders headers) {
  final entries = <({String name, List<String> values})>[];
  var truncated = false;
  var count = 0;
  headers.forEach((name, values) {
    if (count >= maxResponseHeaders) {
      truncated = true;
      return;
    }
    count++;
    final kept = values.length > maxHeaderValues
        ? values.sublist(0, maxHeaderValues)
        : values;
    if (kept.length < values.length) truncated = true;
    entries.add((name: name, values: List<String>.of(kept)));
  });
  return (entries: entries, truncated: truncated);
}
