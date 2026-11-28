import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'probe_run.dart';

const _cloudflareDownloadSize = 32 * 1024 * 1024;
const _cacheFlyDownloadSize = 100 * 1024 * 1024;
const _cacheFlyPath = '/100mb.test';
const _ioTimeout = Duration(seconds: 5);
const _responseSamples = 3;
const _uploadAckMaxSize = 64 * 1024;
const _initialUploadSize = 512 * 1024;
const _maxUploadSize = 8 * 1024 * 1024;

enum SpeedSource {
  cloudflare('Cloudflare', 'speed.cloudflare.com', true),
  cacheFly('CacheFly', 'cachefly.cachefly.net', false);

  const SpeedSource(this.label, this.host, this.supportsUpload);

  final String label;
  final String host;
  final bool supportsUpload;

  int get _downloadSize => switch (this) {
    SpeedSource.cloudflare => _cloudflareDownloadSize,
    SpeedSource.cacheFly => _cacheFlyDownloadSize,
  };
}

enum SpeedDuration {
  short(5),
  standard(10),
  long(15);

  const SpeedDuration(this.seconds);

  final int seconds;
}

final class SpeedOptions {
  const SpeedOptions({
    this.source = SpeedSource.cloudflare,
    this.duration = SpeedDuration.standard,
    this.downloadOnly = false,
  });

  final SpeedSource source;
  final SpeedDuration duration;
  final bool downloadOnly;

  bool get includesUpload => source.supportsUpload && !downloadOnly;
}

enum SpeedPhase { response, download, upload }

final class SpeedProgress {
  const SpeedProgress(
    this.phase,
    this.done,
    this.total, {
    this.rate,
    this.bytes,
  });

  final SpeedPhase phase;

  /// Requests during response timing; milliseconds during data transfer.
  final int done;
  final int total;

  /// Download payload received or upload payload accepted by the server.
  final int? bytes;

  final double? rate;

  double get fraction => done / total;
}

final class SpeedSample {
  const SpeedSample(this.bytes, this.elapsed, {this.windows = const []});

  final int bytes;
  final Duration elapsed;
  final List<double> windows;

  double get megabitsPerSecond => bytes * 8 / max(1, elapsed.inMicroseconds);
}

final class SpeedResponseTiming {
  const SpeedResponseTiming(this.medianMs, this.variationMs);

  final double medianMs;
  final double variationMs;
}

final class SpeedResult {
  const SpeedResult(
    this.download,
    this.upload, {
    this.uploadFailure,
    this.timing,
  });

  final SpeedSample download;
  final SpeedSample? upload;
  final ProbeFailure? uploadFailure;
  final SpeedResponseTiming? timing;
}

typedef SpeedProbe =
    Future<SpeedResult> Function(
      ProbeRun run, {
      required SpeedOptions options,
      required void Function(SpeedProgress) onProgress,
    });

/// Measures sequential HTTPS on the app's current network path.
Future<SpeedResult> runSpeedTest(
  ProbeRun run, {
  required SpeedOptions options,
  required void Function(SpeedProgress) onProgress,
}) async {
  final source = options.source;
  final duration = Duration(seconds: options.duration.seconds);
  final timing = await _withClient(run, (client, _) {
    return run
        .wait(_measureResponse(client, run, source, onProgress))
        .timeout(_ioTimeout);
  });
  final download = await _withClient(run, (client, abort) {
    return _measureDownload(client, abort, run, source, duration, onProgress);
  });
  if (!options.includesUpload) {
    return SpeedResult(download, null, timing: timing);
  }

  try {
    final upload = await _withClient(run, (client, abort) {
      return _measureUpload(client, abort, run, source, duration, onProgress);
    });
    return SpeedResult(download, upload, timing: timing);
  } on ProbeException catch (error) {
    run.check();
    return SpeedResult(
      download,
      null,
      uploadFailure: error.failure,
      timing: timing,
    );
  }
}

Future<T> _withClient<T>(
  ProbeRun run,
  Future<T> Function(HttpClient client, void Function() abort) action,
) async {
  run.check();
  final client = HttpClient()
    ..autoUncompress = false
    ..maxConnectionsPerHost = 1
    ..connectionTimeout = _ioTimeout;
  var closed = false;
  void abort() {
    if (closed) return;
    closed = true;
    client.close(force: true);
  }

  final remove = run.onCancel(abort);
  try {
    final value = await run.wait(action(client, abort));
    run.check();
    return value;
  } on TimeoutException {
    run.check();
    throw const ProbeException(ProbeFailure.timeout);
  } on IOException {
    run.check();
    throw const ProbeException(ProbeFailure.network);
  } finally {
    remove();
    abort();
  }
}

Future<HttpClientRequest> _open(
  HttpClient client,
  ProbeRun run,
  SpeedSource source,
  SpeedPhase phase,
) async {
  run.check();
  final (method, path, query) = switch ((source, phase)) {
    (SpeedSource.cloudflare, SpeedPhase.response) => (
      'GET',
      '/__down',
      const {'bytes': '0'},
    ),
    (SpeedSource.cloudflare, SpeedPhase.download) => (
      'GET',
      '/__down',
      {'bytes': '$_cloudflareDownloadSize'},
    ),
    (SpeedSource.cloudflare, SpeedPhase.upload) => ('POST', '/__up', null),
    (SpeedSource.cacheFly, SpeedPhase.response) => (
      'HEAD',
      _cacheFlyPath,
      null,
    ),
    (SpeedSource.cacheFly, SpeedPhase.download) => ('GET', _cacheFlyPath, null),
    (SpeedSource.cacheFly, SpeedPhase.upload) => throw const ProbeException(
      ProbeFailure.unavailable,
    ),
  };
  final request = await client.openUrl(
    method,
    Uri.https(source.host, path, query),
  );
  request.done.ignore();
  run.check();
  request.followRedirects = false;
  request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-store');
  return request;
}

void _validateResponse(HttpClientResponse response, {bool payload = false}) {
  final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
  if (response.statusCode != HttpStatus.ok ||
      (encoding != null && encoding.trim().toLowerCase() != 'identity')) {
    throw const ProbeException(ProbeFailure.network);
  }
  final type = response.headers.value(HttpHeaders.contentTypeHeader);
  final mime = type?.split(';').first.trim().toLowerCase();
  if (mime == 'text/html' ||
      mime == 'application/xhtml+xml' ||
      (payload && mime == 'application/json')) {
    throw const ProbeException(ProbeFailure.network);
  }
}

Future<int> _drainLimited(HttpClientResponse response, int limit) async {
  var bytes = 0;
  await for (final chunk in response.timeout(_ioTimeout)) {
    bytes += chunk.length;
    if (bytes > limit) throw const ProbeException(ProbeFailure.network);
  }
  return bytes;
}

Future<SpeedResponseTiming> _measureResponse(
  HttpClient client,
  ProbeRun run,
  SpeedSource source,
  void Function(SpeedProgress) onProgress,
) async {
  const total = _responseSamples + 1;
  final samples = <double>[];
  onProgress(const SpeedProgress(SpeedPhase.response, 0, total));
  // The warmup establishes the connection and is not an HTTPS timing sample.
  for (var i = 0; i < total; i++) {
    final timer = Stopwatch()..start();
    final request = await _open(client, run, source, SpeedPhase.response);
    final response = await request.close();
    timer.stop();
    run.check();
    _validateResponse(response, payload: source == SpeedSource.cacheFly);
    final length = response.contentLength;
    if (source == SpeedSource.cacheFly
        ? length != _cacheFlyDownloadSize
        : length > 0) {
      throw const ProbeException(ProbeFailure.network);
    }
    await _drainLimited(response, 0);
    run.check();
    if (i > 0) samples.add(timer.elapsedMicroseconds / 1000);
    onProgress(SpeedProgress(SpeedPhase.response, i + 1, total));
  }
  final sorted = samples.toList()..sort();
  var totalVariation = 0.0;
  for (var i = 1; i < samples.length; i++) {
    totalVariation += (samples[i] - samples[i - 1]).abs();
  }
  return SpeedResponseTiming(sorted[1], totalVariation / (samples.length - 1));
}

Future<SpeedSample> _measureDownload(
  HttpClient client,
  void Function() abort,
  ProbeRun run,
  SpeedSource source,
  Duration duration,
  void Function(SpeedProgress) onProgress,
) async {
  final count = source._downloadSize;
  Future<HttpClientResponse> openDownload() async {
    final request = await _open(client, run, source, SpeedPhase.download);
    final response = await request.close();
    run.check();
    _validateResponse(response, payload: true);
    if (response.contentLength >= 0 && response.contentLength != count) {
      throw const ProbeException(ProbeFailure.network);
    }
    return response;
  }

  final meter = _TransferMeter(run, SpeedPhase.download, duration, onProgress);
  meter.reportStart();
  var response = await run.wait(openDownload()).timeout(_ioTimeout);
  return meter.measure(abort, () async {
    while (meter.active) {
      var received = 0;
      var bytesUntilYield = 2 * 1024 * 1024;
      await for (final chunk in response.timeout(_ioTimeout)) {
        if (!meter.active) return;
        received += chunk.length;
        if (received > count) throw const ProbeException(ProbeFailure.network);
        meter.record(chunk.length);
        bytesUntilYield -= chunk.length;
        if (bytesUntilYield <= 0) {
          bytesUntilYield = 2 * 1024 * 1024;
          await Future<void>.delayed(Duration.zero);
        }
      }
      if (!meter.active) return;
      if (received != count) throw const ProbeException(ProbeFailure.network);
      response = await run.wait(openDownload()).timeout(_ioTimeout);
    }
  });
}

Future<SpeedSample> _measureUpload(
  HttpClient client,
  void Function() abort,
  ProbeRun run,
  SpeedSource source,
  Duration duration,
  void Function(SpeedProgress) onProgress,
) async {
  final meter = _TransferMeter(run, SpeedPhase.upload, duration, onProgress);
  meter.reportStart();
  final buffer = _uploadBuffer();
  Future<HttpClientRequest> openUpload() => run
      .wait(_open(client, run, source, SpeedPhase.upload))
      .timeout(_ioTimeout);

  var request = await openUpload();
  return meter.measure(abort, () async {
    var count = _initialUploadSize;
    final segment = Stopwatch();
    while (meter.active) {
      segment
        ..reset()
        ..start();
      request.bufferOutput = false;
      request.headers.contentType = ContentType.binary;
      request.contentLength = count;
      await request.addStream(_payload(count, buffer, meter));
      if (!meter.active) return;
      final response = await run.wait(request.close()).timeout(_ioTimeout);
      if (!meter.active) return;
      _validateResponse(response);
      final length = response.contentLength;
      if (length > _uploadAckMaxSize) {
        throw const ProbeException(ProbeFailure.network);
      }
      final received = await _drainLimited(response, _uploadAckMaxSize);
      if (!meter.active) return;
      if (length >= 0 && received != length) {
        throw const ProbeException(ProbeFailure.network);
      }
      meter.record(count);
      segment.stop();
      if (!meter.active) return;
      final targetUs = min(500000, meter.remaining.inMicroseconds ~/ 2);
      // Size each new POST from an acknowledged segment, not queued writes.
      final targetBytes =
          count * targetUs ~/ max(1, segment.elapsedMicroseconds);
      count = min(_maxUploadSize, max(32 * 1024, targetBytes));
      request = await openUpload();
    }
  });
}

final class _TransferMeter {
  _TransferMeter(this.run, this.phase, this.duration, this.onProgress)
    : _windowUs = max(200000, (duration.inMicroseconds + 31) ~/ 32);

  final ProbeRun run;
  final SpeedPhase phase;
  final Duration duration;
  final void Function(SpeedProgress) onProgress;
  final int _windowUs;
  final _watch = Stopwatch();
  final _windows = <double>[];
  var _bytes = 0;
  var _previousBytes = 0;
  var _windowStart = 0;

  bool get active =>
      _watch.isRunning && !run.cancelled && _watch.elapsed < duration;
  Duration get remaining => duration - _watch.elapsed;

  void reportStart() {
    run.check();
    onProgress(SpeedProgress(phase, 0, duration.inMilliseconds, bytes: 0));
  }

  void record(int bytes) {
    _bytes += bytes;
    final now = _watch.elapsedMicroseconds;
    final elapsed = now - _windowStart;
    if (elapsed < _windowUs) return;
    final rate = phase == SpeedPhase.download
        ? (_bytes - _previousBytes) * 8 / elapsed
        : null;
    if (rate != null) _windows.add(rate);
    _windowStart = now;
    _previousBytes = _bytes;
    final total = duration.inMilliseconds;
    onProgress(
      SpeedProgress(
        phase,
        min(total, now ~/ 1000),
        total,
        rate: rate,
        bytes: _bytes,
      ),
    );
  }

  Future<SpeedSample> measure(
    void Function() abort,
    Future<void> Function() transfer,
  ) async {
    run.check();
    _watch.start();
    try {
      // Install the phase timer before any per-request inactivity timers.
      await run
          .wait(Future<void>.microtask(transfer))
          .timeout(
            duration,
            onTimeout: () {
              _watch.stop();
              abort();
            },
          );
      abort();
      run.check();
      if (_bytes == 0) throw const ProbeException(ProbeFailure.timeout);
      final total = duration.inMilliseconds;
      onProgress(SpeedProgress(phase, total, total, bytes: _bytes));
      return SpeedSample(
        _bytes,
        duration,
        windows: List.unmodifiable(_windows),
      );
    } finally {
      _watch.stop();
    }
  }
}

Uint8List _uploadBuffer() {
  final buffer = Uint8List(256 * 1024);
  final words = Uint32List.view(buffer.buffer);
  final random = Random();
  for (var i = 0; i < words.length; i++) {
    words[i] = random.nextInt(1 << 32);
  }
  return buffer;
}

Stream<Uint8List> _payload(
  int bytes,
  Uint8List buffer,
  _TransferMeter meter,
) async* {
  const chunkSize = 32 * 1024;
  var offset = 0;
  while (bytes > 0 && meter.active) {
    final count = min(bytes, chunkSize);
    yield Uint8List.sublistView(buffer, offset, offset + count);
    bytes -= count;
    offset = (offset + chunkSize) % buffer.length;
    if (offset == 0 && bytes > 0) await Future<void>.delayed(Duration.zero);
  }
}
