import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/core/core.dart';

import 'target.dart';

final _decimalPort = RegExp(r'^[0-9]{1,5}$');

int? parseRoutePort(String text) {
  final digits = text.trim();
  if (_decimalPort.matchAsPrefix(digits)?.end != digits.length) return null;
  final port = int.parse(digits);
  return port == 0 || port > 65535 ? null : port;
}

final class RouteProbeKey {
  const RouteProbeKey({
    required this.target,
    required this.targetPort,
    required this.mixedPort,
    required this.sourcePort,
    required this.sentAt,
  });

  final RuleToolTarget target;
  final int targetPort;
  final int mixedPort;
  final int sourcePort;
  final int sentAt;

  bool matches(ConnectionInfo connection) =>
      connection.network.toLowerCase() == 'tcp' &&
      connection.inboundType == 'HTTPS' &&
      connection.inboundPort == mixedPort &&
      connection.sourceIp == InternetAddress.loopbackIPv4.address &&
      connection.sourcePort == sourcePort &&
      (connection.timing?.accepted ?? connection.start) >= sentAt &&
      connection.destinationPort == targetPort &&
      target.matches(connection.host, connection.destinationIp);
}

enum RouteProbeStatus { observed, unavailable, noEvidence, cancelled }

typedef RouteProbeOutcome = ({
  RouteProbeStatus status,
  ConnectionInfo? connection,
});

Future<RouteProbeOutcome> observeToolboxRoute({
  required CoreApi core,
  required RuleToolTarget target,
  required int targetPort,
  required int mixedPort,
  required String credential,
  required CoreCancellationToken cancellation,
  required bool Function() isCurrent,
  Duration timeout = const Duration(seconds: 10),
}) async {
  if (targetPort < 1 ||
      targetPort > 65535 ||
      mixedPort < 1 ||
      mixedPort > 65535) {
    return (status: RouteProbeStatus.unavailable, connection: null);
  }
  if (cancellation.isCancelled) {
    return (status: RouteProbeStatus.cancelled, connection: null);
  }
  final ready = Completer<void>();
  final result = Completer<RouteProbeOutcome>();
  StreamSubscription<ConnectionUpdate>? feed;
  ConnectionTask<Socket>? pendingSocket;
  Socket? socket;
  RouteProbeKey? key;

  void finish(RouteProbeStatus status, [ConnectionInfo? connection]) {
    if (result.isCompleted) return;
    result.complete((status: status, connection: connection));
    if (!ready.isCompleted) ready.complete();
  }

  void cancel() => finish(RouteProbeStatus.cancelled);

  Future<void> connect() async {
    try {
      await ready.future;
      if (result.isCompleted) return;
      if (!isCurrent()) {
        finish(RouteProbeStatus.unavailable);
        return;
      }
      final startedAt = DateTime.now().millisecondsSinceEpoch;
      final task = await Socket.startConnect(
        InternetAddress.loopbackIPv4,
        mixedPort,
      );
      pendingSocket = task;
      if (result.isCompleted) task.cancel();
      final connected = await task.socket;
      pendingSocket = null;
      if (result.isCompleted || !isCurrent()) {
        connected.destroy();
        finish(RouteProbeStatus.unavailable);
        return;
      }
      socket = connected;
      unawaited(connected.done.then<void>((_) {}, onError: (Object _) {}));
      final authority = target.authority(targetPort);
      final authorization = credential.isEmpty
          ? ''
          : 'Proxy-Authorization: Basic ${base64Encode(utf8.encode(credential))}\r\n';
      key = RouteProbeKey(
        target: target,
        targetPort: targetPort,
        mixedPort: mixedPort,
        sourcePort: connected.port,
        sentAt: startedAt,
      );
      // Concord sends CONNECT 200 before routing. Only its event is evidence.
      connected.add(
        ascii.encode(
          'CONNECT $authority HTTP/1.1\r\nHost: $authority\r\n$authorization\r\n',
        ),
      );
      await connected.flush();
    } catch (_) {
      if (key == null) finish(RouteProbeStatus.unavailable);
    }
  }

  final deadline = Timer(timeout, () => finish(RouteProbeStatus.noEvidence));
  cancellation.addListener(cancel);
  try {
    feed = core
        .watchConnections(maxBatchMs: 0, counters: false)
        .listen(
          (update) {
            if (result.isCompleted) return;
            switch (update) {
              case ConnectionsReset():
                if (!ready.isCompleted) {
                  ready.complete();
                } else {
                  finish(RouteProbeStatus.noEvidence);
                }
              case ConnectionsChanged(:final delta):
                final probe = key;
                if (probe == null) return;
                for (final connection in delta.opened) {
                  if (probe.matches(connection)) {
                    finish(RouteProbeStatus.observed, connection);
                    break;
                  }
                }
            }
          },
          onError: (Object _) => finish(RouteProbeStatus.unavailable),
          onDone: () => finish(RouteProbeStatus.noEvidence),
        );
    unawaited(connect());
    return await result.future;
  } catch (_) {
    return (status: RouteProbeStatus.unavailable, connection: null);
  } finally {
    cancellation.removeListener(cancel);
    deadline.cancel();
    pendingSocket?.cancel();
    socket?.destroy();
    unawaited(feed?.cancel());
  }
}
