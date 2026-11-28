import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/features/network_toolbox/probe_run.dart';
import 'package:fl_clash/features/network_toolbox/speed_probe.dart';
import 'package:flutter_test/flutter_test.dart';

const _mib = 1024 * 1024;
const _cloudflareSize = 32 * _mib;
const _cacheFlySize = 100 * _mib;
const _short = Duration(seconds: 5);
const _shortDownload = SpeedOptions(
  duration: SpeedDuration.short,
  downloadOnly: true,
);
const _shortDuplex = SpeedOptions(duration: SpeedDuration.short);

final class _Headers extends Fake implements HttpHeaders {
  final _values = <String, String>{};

  @override
  ContentType? contentType;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name] = value.toString();
  }

  @override
  String? value(String name) => _values[name];
}

Stream<List<int>> _finiteBody(Iterable<List<int>> chunks) =>
    Stream<List<int>>.fromIterable(chunks);

final class _Response extends Fake implements HttpClientResponse {
  _Response({
    this.statusCode = HttpStatus.ok,
    this.contentLength = 0,
    Stream<List<int>> body = const Stream<List<int>>.empty(),
    String? encoding,
    String? mime,
  }) : _body = body {
    if (encoding != null) {
      headers.set(HttpHeaders.contentEncodingHeader, encoding);
    }
    if (mime != null) headers.set(HttpHeaders.contentTypeHeader, mime);
  }

  final Stream<List<int>> _body;

  @override
  final int statusCode;
  @override
  final int contentLength;
  @override
  final headers = _Headers();

  @override
  Stream<List<int>> timeout(
    Duration timeLimit, {
    void Function(EventSink<List<int>> sink)? onTimeout,
  }) => _body.timeout(timeLimit, onTimeout: onTimeout);
}

final class _Request extends Fake implements HttpClientRequest {
  _Request(this.client, this.method, this.uri);

  final _Client client;
  @override
  final String method;
  @override
  final Uri uri;
  @override
  final headers = _Headers();
  @override
  var followRedirects = true;
  @override
  var bufferOutput = true;
  @override
  var contentLength = -1;
  final _reply = Completer<HttpClientResponse>();
  var sent = 0;
  var waitingForClose = false;

  bool get isTiming => method == 'HEAD' || uri.queryParameters['bytes'] == '0';

  @override
  Future<HttpClientResponse> get done => _reply.future;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      sent += chunk.length;
    }
  }

  @override
  Future<HttpClientResponse> close() {
    _reply.complete(Future<HttpClientResponse>.sync(() => client.reply(this)));
    return done;
  }

  HttpClientResponse openBody(
    int size, {
    int chunkSize = 1024,
    bool tick = true,
  }) {
    final controller = StreamController<List<int>>();
    final chunk = Uint8List(chunkSize);
    if (chunk.isNotEmpty) controller.add(chunk);
    final timer = tick
        ? Timer.periodic(
            const Duration(milliseconds: 3250),
            (_) => controller.add(chunk),
          )
        : null;
    client.onClose.add(() {
      timer?.cancel();
      unawaited(controller.close());
    });
    return _Response(contentLength: size, body: controller.stream);
  }

  Future<HttpClientResponse> waitForClose() {
    waitingForClose = true;
    final stalled = Completer<HttpClientResponse>();
    client.onClose.add(() {
      stalled.completeError(const SocketException('fake transport closed'));
    });
    return stalled.future;
  }
}

final class _Client extends Fake implements HttpClient {
  _Client(this.reply, this.requests);

  final FutureOr<HttpClientResponse> Function(_Request) reply;
  final List<_Request> requests;
  final onClose = <void Function()>[];
  final closures = <bool>[];
  var opensAfterClose = 0;

  @override
  Duration? connectionTimeout;
  @override
  bool autoUncompress = true;
  @override
  int? maxConnectionsPerHost;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (closures.isNotEmpty) opensAfterClose++;
    final request = _Request(this, method, url);
    requests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {
    closures.add(force);
    for (final close in onClose) {
      close();
    }
    onClose.clear();
  }
}

final class _HttpFixture {
  _HttpFixture(this.reply);

  final FutureOr<HttpClientResponse> Function(_Request) reply;
  final requests = <_Request>[];
  final clients = <_Client>[];
  final progress = <SpeedProgress>[];

  Iterable<_Request> get uploads => requests.where((r) => r.method == 'POST');
  Iterable<_Request> get downloads =>
      requests.where((r) => !r.isTiming && r.method == 'GET');

  Future<SpeedResult> start(SpeedOptions options, {ProbeRun? run}) =>
      HttpOverrides.runZoned(
        () => runSpeedTest(
          run ?? ProbeRun(),
          options: options,
          onProgress: progress.add,
        ),
        createHttpClient: (_) {
          final client = _Client(reply, requests);
          clients.add(client);
          return client;
        },
      );

  void expectClosed(int count) {
    expect(clients, hasLength(count));
    for (final client in clients) {
      expect(client.closures, [true]);
      expect(client.opensAfterClose, 0);
      expect(client.autoUncompress, isFalse);
      expect(client.maxConnectionsPerHost, 1);
    }
  }
}

Object? Function() _observeOutcome(Future<SpeedResult> operation) {
  Object? outcome;
  unawaited(
    operation.then<void>(
      (result) {
        outcome = result;
      },
      onError: (Object error, StackTrace _) {
        outcome = error;
      },
    ),
  );
  return () => outcome;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() reached, {
  required String milestone,
}) async {
  for (var step = 0; step < 100 && !reached(); step++) {
    await tester.pump(const Duration(milliseconds: 1));
    if (!reached()) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  }
  expect(reached(), isTrue, reason: 'The fixture did not reach $milestone');
}

SpeedResult _expectResult(Object? Function() outcome) {
  final value = outcome();
  expect(value, isA<SpeedResult>());
  return value as SpeedResult;
}

Matcher _failure(ProbeFailure failure) =>
    isA<ProbeException>().having((error) => error.failure, 'failure', failure);

void main() {
  testWidgets('Cloudflare streams beyond the old cap and ends on time', (
    tester,
  ) async {
    final chunk = Uint8List(_mib);
    var fullSegments = 0;
    final http = _HttpFixture((request) {
      if (request.isTiming) return _Response();
      if (++fullSegments <= 2) {
        return _Response(
          contentLength: _cloudflareSize,
          body: _finiteBody(List.filled(32, chunk)),
        );
      }
      return request.openBody(_cloudflareSize, tick: false);
    });
    final outcome = _observeOutcome(http.start(_shortDownload));
    await _pumpUntil(
      tester,
      () => http.downloads.length >= 3,
      milestone: 'the request after two complete download segments',
    );
    expect(http.requests.where((r) => r.isTiming), hasLength(4));
    expect(http.downloads, hasLength(3));
    expect(http.progress.last.done, lessThan(5000));
    await tester.pump(const Duration(seconds: 4));
    expect(http.clients.last.closures, isEmpty);
    await tester.pump(const Duration(seconds: 1));

    await _pumpUntil(
      tester,
      () => outcome() != null,
      milestone: 'the terminal speed result',
    );
    final result = _expectResult(outcome);
    expect(result.timing, isNotNull);
    expect(result.download.bytes, 2 * _cloudflareSize + 1024);
    expect(result.download.elapsed, _short);
    expect(result.upload, isNull);
    expect(result.uploadFailure, isNull);
    expect(http.uploads, isEmpty);
    expect(http.requests.map((r) => r.uri.host).toSet(), {
      SpeedSource.cloudflare.host,
    });
    expect(http.requests.every((r) => r.uri.path == '/__down'), isTrue);
    for (final request in http.downloads) {
      expect(request.uri.queryParameters['bytes'], '$_cloudflareSize');
      expect(request.followRedirects, isFalse);
      expect(
        request.headers.value(HttpHeaders.acceptEncodingHeader),
        'identity',
      );
    }
    expect(http.progress.first.bytes, isNull);
    expect(http.progress.last.phase, SpeedPhase.download);
    expect(http.progress.last.done, 5000);
    expect(http.progress.last.total, 5000);
    expect(http.progress.last.bytes, result.download.bytes);
    http.expectClosed(2);
  });

  testWidgets('CacheFly uses HEAD timing and only GET for a 15-second run', (
    tester,
  ) async {
    final http = _HttpFixture(
      (request) => request.isTiming
          ? _Response(contentLength: _cacheFlySize)
          : request.openBody(_cacheFlySize),
    );
    final outcome = _observeOutcome(
      http.start(
        const SpeedOptions(
          source: SpeedSource.cacheFly,
          duration: SpeedDuration.long,
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => http.downloads.isNotEmpty,
      milestone: 'the first CacheFly download request',
    );
    await tester.pump(const Duration(seconds: 14));
    expect(http.clients.last.closures, isEmpty);
    await tester.pump(const Duration(seconds: 1));

    await _pumpUntil(
      tester,
      () => outcome() != null,
      milestone: 'the terminal speed result',
    );
    final result = _expectResult(outcome);
    expect(result.download.bytes, 5 * 1024);
    expect(result.download.elapsed, const Duration(seconds: 15));
    expect(result.upload, isNull);
    expect(result.uploadFailure, isNull);
    expect(http.requests.map((r) => r.method), [
      'HEAD',
      'HEAD',
      'HEAD',
      'HEAD',
      'GET',
    ]);
    for (final request in http.requests) {
      expect(request.uri, Uri.https('cachefly.cachefly.net', '/100mb.test'));
    }
    expect(http.progress.last.total, 15000);
    http.expectClosed(2);
  });

  for (final malformed in <(String, _Response Function())>[
    ('redirect', () => _Response(statusCode: HttpStatus.found)),
    (
      'compressed payload',
      () => _Response(contentLength: _cloudflareSize, encoding: 'gzip'),
    ),
    (
      'HTML payload',
      () => _Response(
        contentLength: _cloudflareSize,
        mime: 'text/html; charset=utf-8',
      ),
    ),
    ('invalid Content-Length', () => _Response(contentLength: 1024)),
    (
      'premature EOF',
      () => _Response(
        contentLength: _cloudflareSize,
        body: _finiteBody(const [
          [0],
        ]),
      ),
    ),
  ]) {
    testWidgets('download rejects ${malformed.$1} without fallback', (
      tester,
    ) async {
      final http = _HttpFixture(
        (r) => r.isTiming ? _Response() : malformed.$2(),
      );
      final outcome = _observeOutcome(http.start(_shortDownload));
      await _pumpUntil(
        tester,
        () => outcome() != null,
        milestone: 'the malformed response failure',
      );
      expect(outcome(), _failure(ProbeFailure.network));
      expect(http.downloads, hasLength(1));
      expect(http.uploads, isEmpty);
      http.expectClosed(2);
    });
  }

  testWidgets('stalled initial headers and zero-byte transfers time out', (
    tester,
  ) async {
    for (final headersArrived in [false, true]) {
      final http = _HttpFixture((r) {
        if (r.isTiming) return _Response();
        return headersArrived
            ? r.openBody(_cloudflareSize, chunkSize: 0, tick: false)
            : r.waitForClose();
      });
      final outcome = _observeOutcome(http.start(_shortDownload));
      await _pumpUntil(
        tester,
        () => http.downloads.isNotEmpty,
        milestone: 'the stalled request',
      );
      expect(http.downloads, hasLength(1));
      await tester.pump(_short);
      await _pumpUntil(
        tester,
        () => outcome() != null,
        milestone: 'the stalled request timeout',
      );
      expect(outcome(), _failure(ProbeFailure.timeout));
      expect(http.uploads, isEmpty);
      http.expectClosed(2);
    }
  });

  testWidgets('upload counts acknowledged POSTs, never a queued last POST', (
    tester,
  ) async {
    var accepted = 0;
    final http = _HttpFixture((r) {
      if (r.isTiming) return _Response();
      if (r.method != 'POST') return r.openBody(_cloudflareSize, tick: false);
      if (accepted == 0) {
        accepted = r.sent;
        return _Response(
          contentLength: 2,
          body: _finiteBody(const [
            [111, 107],
          ]),
        );
      }
      return r.waitForClose();
    });
    final outcome = _observeOutcome(http.start(_shortDuplex));
    await tester.pump(Duration.zero);
    await tester.pump(_short);
    await _pumpUntil(
      tester,
      () => http.uploads.any((request) => request.waitingForClose),
      milestone: 'the second POST waiting for its acknowledgment',
    );
    expect(http.uploads, hasLength(2));
    for (final upload in http.uploads) {
      expect(upload.uri, Uri.https('speed.cloudflare.com', '/__up'));
      expect(upload.sent, upload.contentLength);
      expect(upload.bufferOutput, isFalse);
    }
    await tester.pump(_short);

    await _pumpUntil(
      tester,
      () => outcome() != null,
      milestone: 'the terminal speed result',
    );
    final result = _expectResult(outcome);
    expect(accepted, greaterThan(0));
    expect(result.upload?.bytes, accepted);
    expect(result.upload?.elapsed, _short);
    expect(result.uploadFailure, isNull);
    expect(http.progress.last.phase, SpeedPhase.upload);
    expect(http.progress.last.done, 5000);
    expect(http.progress.last.bytes, accepted);
    expect(
      http.progress
          .where((p) => p.phase == SpeedPhase.upload)
          .map((p) => p.rate),
      everyElement(isNull),
    );
    http.expectClosed(3);
  });

  testWidgets('an invalid upload reply preserves only the real download', (
    tester,
  ) async {
    final http = _HttpFixture((r) {
      if (r.isTiming) return _Response();
      if (r.method != 'POST') return r.openBody(_cloudflareSize, tick: false);
      return _Response(
        contentLength: 3,
        body: _finiteBody(const [
          [0],
        ]),
      );
    });
    final outcome = _observeOutcome(http.start(_shortDuplex));
    await tester.pump(Duration.zero);
    await tester.pump(_short);

    await _pumpUntil(
      tester,
      () => outcome() != null,
      milestone: 'the terminal speed result',
    );
    final result = _expectResult(outcome);
    expect(result.download.bytes, 1024);
    expect(result.upload, isNull);
    expect(result.uploadFailure, ProbeFailure.network);
    expect(http.uploads, hasLength(1));
    http.expectClosed(3);
  });

  testWidgets('cancellation closes an unacknowledged upload immediately', (
    tester,
  ) async {
    final run = ProbeRun();
    final http = _HttpFixture((r) {
      if (r.isTiming) return _Response();
      if (r.method != 'POST') return r.openBody(_cloudflareSize, tick: false);
      return r.waitForClose();
    });
    final outcome = _observeOutcome(http.start(_shortDuplex, run: run));
    await tester.pump(Duration.zero);
    await tester.pump(_short);
    await _pumpUntil(
      tester,
      () => http.uploads.any((request) => request.waitingForClose),
      milestone: 'the POST waiting for its acknowledgment',
    );
    expect(http.uploads, hasLength(1));
    final reported = http.progress.length;
    run.cancel();
    await _pumpUntil(
      tester,
      () => outcome() != null,
      milestone: 'the cancelled probe result',
    );
    expect(outcome(), _failure(ProbeFailure.cancelled));
    expect(http.progress.length, reported);
    http.expectClosed(3);
  });
}
