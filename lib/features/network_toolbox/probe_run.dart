import 'dart:async';

/// Owns the transports for one explicit toolbox run, never shared with Core.
final class ProbeRun {
  final _cancelled = Completer<void>();
  final _closers = <void Function()>{};
  bool get cancelled => _cancelled.isCompleted;

  void Function() onCancel(void Function() close) {
    if (cancelled) {
      close();
    } else {
      _closers.add(close);
    }
    return () => _closers.remove(close);
  }

  void cancel() {
    if (cancelled) return;
    _cancelled.complete();
    for (final close in [..._closers]) {
      close();
    }
    _closers.clear();
  }

  void check() {
    if (cancelled) throw const ProbeException(ProbeFailure.cancelled);
  }

  Future<T> wait<T>(Future<T> operation) => Future.any([
    operation,
    _cancelled.future.then<T>(
      (_) => throw const ProbeException(ProbeFailure.cancelled),
    ),
  ]);
}

enum ProbeFailure { cancelled, unavailable, timeout, network }

final class ProbeException implements Exception {
  const ProbeException(this.failure);
  final ProbeFailure failure;
}
