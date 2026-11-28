import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

enum Iperf3Direction { upload, download }

enum Iperf3Failure { cancelled, connection, protocol, timeout }

final class Iperf3Exception implements Exception {
  const Iperf3Exception(this.kind);

  final Iperf3Failure kind;

  @override
  String toString() => 'Iperf3Exception(${kind.name})';
}

final class Iperf3Request {
  Iperf3Request({
    required String host,
    this.port = defaultPort,
    this.direction = Iperf3Direction.upload,
    this.seconds = 5,
    this.byteLimit = maxBytes,
  }) : host = normalizeHost(host) ?? (throw ArgumentError('Invalid host')) {
    RangeError.checkValueInInterval(port, 1, 65535, 'port');
    RangeError.checkValueInInterval(seconds, 1, 10, 'seconds');
    RangeError.checkValueInInterval(byteLimit, 1, maxBytes, 'byteLimit');
  }

  static const defaultPort = 5201;
  static const maxBytes = 64 * 1024 * 1024;
  static final _label = RegExp(
    r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$',
  );
  static final _numericAddress = RegExp(r'^[0-9.]+$');

  final String host;
  final int port;
  final Iperf3Direction direction;
  final int seconds;
  final int byteLimit;

  static String? normalizeHost(String text) {
    final value = text.trim();
    if (value.isEmpty || value.length > 254 || value.contains('%')) return null;
    if (value.startsWith('[') && value.endsWith(']')) {
      final literal = value.substring(1, value.length - 1);
      return InternetAddress.tryParse(literal)?.type == InternetAddressType.IPv6
          ? literal
          : null;
    }
    if (InternetAddress.tryParse(value) != null) return value;
    if (_numericAddress.hasMatch(value)) return null;
    final name = value.endsWith('.')
        ? value.substring(0, value.length - 1)
        : value;
    return name.length <= 253 && name.split('.').every(_label.hasMatch)
        ? value
        : null;
  }
}

final class Iperf3Measurement {
  const Iperf3Measurement(this.bytes, this.elapsed);

  final int bytes;
  final Duration elapsed;

  double get megabitsPerSecond =>
      elapsed.inMicroseconds == 0 ? 0.0 : bytes * 8 / elapsed.inMicroseconds;
}

final class Iperf3Result {
  const Iperf3Result({
    required this.direction,
    required this.sender,
    required this.receiver,
  });

  final Iperf3Direction direction;
  final Iperf3Measurement sender;
  final Iperf3Measurement receiver;

  Duration get elapsed =>
      direction == Iperf3Direction.upload ? sender.elapsed : receiver.elapsed;
}

final class Iperf3Client {
  const Iperf3Client({this.controlTimeout = _maxControlTimeout});

  static const _maxControlTimeout = Duration(seconds: 5);
  final Duration controlTimeout;

  Iperf3Run start(Iperf3Request request) {
    if (controlTimeout <= Duration.zero ||
        controlTimeout > _maxControlTimeout) {
      throw ArgumentError('Invalid iPerf3 control timeout');
    }
    return Iperf3Run._(request, controlTimeout);
  }
}

final class Iperf3Run {
  Iperf3Run._(Iperf3Request request, Duration controlTimeout) {
    result = _run(request, controlTimeout);
  }

  late final Future<Iperf3Result> result;
  SendPort? _commands;
  bool _cancelled = false;
  bool _finished = false;

  void cancel() {
    if (_cancelled || _finished) return;
    _cancelled = true;
    _commands?.send(false);
  }

  Future<Iperf3Result> _run(
    Iperf3Request request,
    Duration controlTimeout,
  ) async {
    final replies = ReceivePort();
    try {
      await Isolate.spawn(
        _iperf3Worker,
        (request, controlTimeout, replies.sendPort),
        onError: replies.sendPort,
        onExit: replies.sendPort,
        debugName: 'flowcat-iperf3',
      );
      await for (final Object? message in replies) {
        if (message is SendPort) {
          _commands = message;
          message.send(!_cancelled);
          continue;
        }
        if (_cancelled) throw const Iperf3Exception(Iperf3Failure.cancelled);
        if (message is Iperf3Result) return message;
        if (message is Iperf3Exception) throw message;
        break;
      }
      throw const Iperf3Exception(Iperf3Failure.connection);
    } on IsolateSpawnException {
      throw Iperf3Exception(
        _cancelled ? Iperf3Failure.cancelled : Iperf3Failure.connection,
      );
    } finally {
      _finished = true;
      _commands = null;
      replies.close();
    }
  }
}

Future<void> _iperf3Worker((Iperf3Request, Duration, SendPort) message) async {
  final (request, controlTimeout, reply) = message;
  final commands = ReceivePort();
  final start = Completer<bool>();
  final session = _Session(request, controlTimeout);
  final subscription = commands.listen((Object? command) {
    if (!start.isCompleted) {
      start.complete(command == true);
    } else if (command == false) {
      session.abort(Iperf3Failure.cancelled);
    }
  });
  reply.send(commands.sendPort);

  Object outcome;
  try {
    outcome = await start.future
        ? await session.run()
        : const Iperf3Exception(Iperf3Failure.cancelled);
  } on Iperf3Exception catch (error) {
    outcome = error;
  } on SocketException {
    outcome = const Iperf3Exception(Iperf3Failure.connection);
  } finally {
    commands.close();
    await subscription.cancel();
  }
  Isolate.exit(reply, outcome);
}

const _paramExchange = 9;
const _createStreams = 10;
const _testStart = 1;
const _testRunning = 2;
const _testEnd = 4;
const _exchangeResults = 13;
const _displayResults = 14;
const _iperfDone = 16;
const _blockSize = 128 * 1024;
const _maxJsonBytes = 16 * 1024;
const _protocolError = Iperf3Exception(Iperf3Failure.protocol);

final class _Session {
  _Session(this._request, this._controlTimeout);

  final Iperf3Request _request;
  final Duration _controlTimeout;
  final _aborted = Completer<Iperf3Failure>();
  final _channels = <_Channel>[];
  Timer? _deadline;
  Iperf3Failure? _failure;
  void Function()? _cancelConnection;
  Future<_Channel>? _connecting;

  void abort(Iperf3Failure failure) {
    if (_failure != null) return;
    _failure = failure;
    _aborted.complete(failure);
  }

  Future<Iperf3Result> run() async {
    _armControlTimeout();
    try {
      return await Future.any([
        _aborted.future.then<Iperf3Result>(
          (failure) => throw Iperf3Exception(failure),
        ),
        _exchange(),
      ]);
    } finally {
      _deadline?.cancel();
      _cancelConnection?.call();
      final closing = [for (final channel in _channels) channel.close()];
      if (_connecting case final connecting?) {
        try {
          await connecting;
        } on Iperf3Exception {
          // A connection that won the cancellation race is closed by _open.
        } on SocketException {
          // No socket was returned by the connection task.
        }
      }
      await Future.wait(closing);
    }
  }

  void _armControlTimeout() {
    _deadline?.cancel();
    _deadline = Timer(_controlTimeout, () => abort(Iperf3Failure.timeout));
  }

  void _checkActive() {
    if (_failure case final failure?) throw Iperf3Exception(failure);
  }

  Future<_Channel> _connect(InternetAddress address) =>
      _connecting = _open(address);

  Future<_Channel> _open(InternetAddress address) async {
    _checkActive();
    final task = await RawSocket.startConnect(address, _request.port);
    _cancelConnection = task.cancel;
    if (_failure != null) task.cancel();
    try {
      final socket = await task.socket;
      if (_failure != null) {
        await socket.close();
        _checkActive();
      }
      final channel = _Channel(socket, abort);
      _channels.add(channel);
      return channel;
    } finally {
      _cancelConnection = null;
    }
  }

  Future<Iperf3Result> _exchange() async {
    final address =
        InternetAddress.tryParse(_request.host) ??
        (await InternetAddress.lookup(_request.host)).firstOrNull;
    if (address == null) throw const Iperf3Exception(Iperf3Failure.connection);
    _checkActive();

    final cookie = _makeCookie();
    final reverse = _request.direction == Iperf3Direction.download;
    final control = await _connect(address);
    control.noDelay();
    await control.write(cookie);
    await _expect(control, _paramExchange);
    await control.write(
      _jsonFrame({
        'tcp': true,
        'omit': 0,
        'time': _request.seconds,
        'num': 0,
        'blockcount': 0,
        'parallel': 1,
        'len': _blockSize,
        if (reverse) 'reverse': true,
      }),
    );
    await _expect(control, _createStreams);
    final data = await _connect(address);
    final payload = reverse ? null : _makePayload();
    await data.write(cookie);
    await _expect(control, _testStart);
    await _expect(control, _testRunning);
    _deadline?.cancel();

    var endSent = false;
    final ready = _expect(control, _exchangeResults).then<void>((_) {
      if (!endSent) throw _protocolError;
    });
    unawaited(ready.onError<Iperf3Exception>((error, _) => abort(error.kind)));
    final local = await data.transfer(_request, payload);
    _armControlTimeout();
    await control.write(
      Uint8List.fromList([_testEnd]),
      onWritten: () {
        endSent = true;
      },
    );
    await ready;
    // ESnet's result exchange requires these counters even for TCP.
    await control.write(
      _jsonFrame({
        'cpu_util_total': 0,
        'cpu_util_user': 0,
        'cpu_util_system': 0,
        'sender_has_retransmits': reverse ? -1 : 0,
        'streams': [
          {
            'id': 1,
            'bytes': local.bytes,
            'retransmits': -1,
            'jitter': 0,
            'errors': 0,
            'omitted_errors': 0,
            'packets': 0,
            'omitted_packets': 0,
            'start_time': 0,
            'end_time':
                local.elapsed.inMicroseconds / Duration.microsecondsPerSecond,
          },
        ],
      }),
    );
    final header = await control.read(4);
    final length = ByteData.sublistView(header).getUint32(0, Endian.big);
    if (length == 0 || length > _maxJsonBytes) throw _protocolError;
    final peer = _parseMeasurement(await control.read(length), local.elapsed);
    if (!reverse && peer.bytes > local.bytes) throw _protocolError;
    await _expect(control, _displayResults);
    await control.write(Uint8List.fromList([_iperfDone]));
    return Iperf3Result(
      direction: _request.direction,
      sender: reverse ? peer : local,
      receiver: reverse ? local : peer,
    );
  }
}

Future<void> _expect(_Channel channel, int expected) async {
  if ((await channel.read(1)).single != expected) throw _protocolError;
}

Uint8List _makeCookie() {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  final random = Random.secure();
  final cookie = Uint8List(37);
  for (var i = 0; i < cookie.length - 1; i++) {
    cookie[i] = alphabet.codeUnitAt(random.nextInt(alphabet.length));
  }
  return cookie;
}

Uint8List _makePayload() {
  final random = Random();
  final payload = Uint8List(_blockSize);
  for (var i = 0; i < payload.length; i++) {
    payload[i] = random.nextInt(256);
  }
  return payload;
}

Uint8List _jsonFrame(Map<String, Object?> object) {
  final json = utf8.encode(jsonEncode(object));
  final frame = Uint8List(json.length + 4);
  ByteData.sublistView(frame).setUint32(0, json.length, Endian.big);
  frame.setRange(4, frame.length, json);
  return frame;
}

Iperf3Measurement _parseMeasurement(Uint8List json, Duration localElapsed) {
  final Object? value;
  try {
    final text = utf8.decode(json);
    _checkJsonDepth(text);
    value = jsonDecode(text);
  } on FormatException {
    throw _protocolError;
  }
  if (value is! Map<String, Object?>) throw _protocolError;
  final streams = value['streams'];
  if (streams is! List<Object?> || streams.length != 1) throw _protocolError;
  final stream = streams.single;
  if (stream is! Map<String, Object?>) throw _protocolError;
  final bytes = stream['bytes'];
  if (stream['id'] != 1 ||
      bytes is! num ||
      !bytes.isFinite ||
      bytes < 0 ||
      bytes > (1 << 40) ||
      bytes != bytes.toInt()) {
    throw _protocolError;
  }
  final start = stream['start_time'];
  final end = stream['end_time'];
  if (!stream.containsKey('start_time') && !stream.containsKey('end_time')) {
    return Iperf3Measurement(bytes.toInt(), localElapsed);
  }
  if (start is! num ||
      end is! num ||
      !start.isFinite ||
      !end.isFinite ||
      start < 0 ||
      end < start ||
      end > 30) {
    throw _protocolError;
  }
  final micros = ((end - start) * Duration.microsecondsPerSecond).round();
  if (micros == 0 && bytes != 0) throw _protocolError;
  return Iperf3Measurement(bytes.toInt(), Duration(microseconds: micros));
}

void _checkJsonDepth(String text) {
  var depth = 0;
  var quoted = false;
  var escaped = false;
  for (final unit in text.codeUnits) {
    if (escaped) {
      escaped = false;
    } else if (unit == 0x22) {
      quoted = !quoted;
    } else if (quoted) {
      escaped = unit == 0x5c;
    } else if (unit == 0x7b || unit == 0x5b) {
      if (++depth > 16) throw _protocolError;
    } else if (unit == 0x7d || unit == 0x5d) {
      if (--depth < 0) throw _protocolError;
    }
  }
}

final class _Channel {
  _Channel(this._socket, this._abort) {
    _socket.readEventsEnabled = false;
    _socket.writeEventsEnabled = false;
    _events = _socket.listen(
      _onEvent,
      onError: (Object _, StackTrace _) => _peerClosed(),
      onDone: _peerClosed,
    );
  }

  final RawSocket _socket;
  final void Function(Iperf3Failure) _abort;
  late final StreamSubscription<RawSocketEvent> _events;
  Timer? _timer;
  Timer? _yield;
  void Function()? _onRead;
  void Function()? _onWrite;
  bool _allowPeerClose = false;
  bool _closed = false;

  void noDelay() {
    _socket.setOption(SocketOption.tcpNoDelay, true);
  }

  Future<Uint8List> read(int length) {
    final done = Completer<Uint8List>();
    final message = Uint8List(length);
    var offset = 0;
    _onRead = () {
      final bytes = _socket.read(length - offset);
      if (bytes == null) return;
      message.setRange(offset, offset + bytes.length, bytes);
      offset += bytes.length;
      if (offset == length) {
        _onRead = null;
        _socket.readEventsEnabled = false;
        done.complete(message);
      }
    };
    _socket.readEventsEnabled = true;
    return done.future;
  }

  Future<void> write(Uint8List bytes, {void Function()? onWritten}) {
    final done = Completer<void>();
    var offset = 0;
    _onWrite = () {
      offset += _socket.write(bytes, offset);
      if (offset == bytes.length) {
        _onWrite = null;
        onWritten?.call();
        done.complete();
      } else {
        _socket.writeEventsEnabled = true;
      }
    };
    _socket.writeEventsEnabled = true;
    return done.future;
  }

  Future<Iperf3Measurement> transfer(
    Iperf3Request request,
    Uint8List? payload,
  ) {
    const stepsPerTurn = 8;
    final limit = Duration(seconds: request.seconds);
    final done = Completer<Iperf3Measurement>();
    final clock = Stopwatch()..start();
    var bytes = 0;
    var remainingSteps = stepsPerTurn;

    void finish() {
      _allowPeerClose = true;
      _timer?.cancel();
      _yield?.cancel();
      _onRead = null;
      _onWrite = null;
      _socket.readEventsEnabled = false;
      _socket.writeEventsEnabled = false;
      clock.stop();
      done.complete(Iperf3Measurement(bytes, clock.elapsed));
    }

    void enableEvents() {
      _socket.readEventsEnabled = true;
      if (payload != null) _socket.writeEventsEnabled = true;
    }

    void step() {
      if (clock.elapsed >= limit) {
        finish();
        return;
      }
      final size = min(_blockSize, request.byteLimit - bytes);
      bytes += payload == null
          ? _socket.read(size)?.length ?? 0
          : _socket.write(payload, 0, size);
      if (bytes == request.byteLimit) {
        finish();
      } else if (--remainingSteps == 0) {
        // Ready sockets otherwise chain microtasks ahead of cancel and deadline.
        _socket.readEventsEnabled = false;
        _socket.writeEventsEnabled = false;
        _yield = Timer(Duration.zero, () {
          remainingSteps = stepsPerTurn;
          enableEvents();
        });
      } else if (payload != null) {
        _socket.writeEventsEnabled = true;
      }
    }

    _timer = Timer(limit, finish);
    if (payload == null) {
      _onRead = step;
    } else {
      _onRead = () {
        if (_socket.available() > 0) _abort(Iperf3Failure.protocol);
      };
      _onWrite = step;
    }
    enableEvents();
    return done.future;
  }

  void _onEvent(RawSocketEvent event) {
    if (_closed) return;
    try {
      if (event == RawSocketEvent.read) {
        _onRead?.call();
      } else if (event == RawSocketEvent.write) {
        _onWrite?.call();
      } else {
        _peerClosed();
      }
    } on SocketException {
      _peerClosed();
    }
  }

  void _peerClosed() {
    if (!_closed && !_allowPeerClose) _abort(Iperf3Failure.connection);
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    _yield?.cancel();
    _onRead = null;
    _onWrite = null;
    try {
      await _socket.close();
    } finally {
      await _events.cancel();
    }
  }
}
