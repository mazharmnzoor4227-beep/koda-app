import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Monotonic latency trace for a single chat turn, live call connect, or wake word.
@immutable
class ChatLatencySample {
  const ChatLatencySample({
    required this.kind,
    required this.recordedAt,
    this.route = '',
    this.engineReadyMs,
    this.requestSentMs,
    this.firstTokenMs,
    this.firstVisibleMs,
    this.completeMs,
  });

  /// `'chat'`, `'fast_chat'`, `'live_call'`, or `'wake'`.
  final String kind;
  final DateTime recordedAt;
  final String route;
  final int? engineReadyMs;
  final int? requestSentMs;
  final int? firstTokenMs;
  final int? firstVisibleMs;
  final int? completeMs;

  String summaryLine() {
    final parts = <String>[
      if (engineReadyMs != null) 'engine=${engineReadyMs}ms',
      if (requestSentMs != null) 'sent=${requestSentMs}ms',
      if (firstTokenMs != null) 'token=${firstTokenMs}ms',
      if (firstVisibleMs != null) 'visible=${firstVisibleMs}ms',
      if (completeMs != null) 'done=${completeMs}ms',
    ];
    final label = route.isEmpty ? kind : '$kind($route)';
    return '$label: ${parts.join(' · ')}';
  }
}

/// Active timer for one in-flight operation.
class LatencyStopwatch {
  LatencyStopwatch({required this.kind, this.route = ''}) : _sw = Stopwatch()..start();

  final String kind;
  final String route;
  final Stopwatch _sw;
  int? _engineReadyMs;
  int? _requestSentMs;
  int? _firstTokenMs;
  int? _firstVisibleMs;
  int? _completeMs;
  bool _committed = false;

  int get elapsedMs => _sw.elapsedMilliseconds;

  void markEngineReady() => _engineReadyMs ??= _sw.elapsedMilliseconds;
  void markRequestSent() => _requestSentMs ??= _sw.elapsedMilliseconds;
  void markFirstToken() => _firstTokenMs ??= _sw.elapsedMilliseconds;
  void markFirstVisible() => _firstVisibleMs ??= _sw.elapsedMilliseconds;
  void markComplete() {
    _completeMs ??= _sw.elapsedMilliseconds;
    _sw.stop();
  }

  ChatLatencySample toSample() => ChatLatencySample(
    kind: kind,
    recordedAt: DateTime.now(),
    route: route,
    engineReadyMs: _engineReadyMs,
    requestSentMs: _requestSentMs,
    firstTokenMs: _firstTokenMs,
    firstVisibleMs: _firstVisibleMs,
    completeMs: _completeMs,
  );

  bool get committed => _committed;
  void markCommitted() => _committed = true;
}

class ChatLatencyNotifier extends Notifier<List<ChatLatencySample>> {
  static const maxSamples = 25;

  @override
  List<ChatLatencySample> build() => const [];

  void record(ChatLatencySample sample) {
    final next = [sample, ...state];
    state = next.length > maxSamples ? next.sublist(0, maxSamples) : next;
  }

  void commit(LatencyStopwatch sw) {
    if (sw.committed) return;
    sw.markCommitted();
    record(sw.toSample());
  }

  ChatLatencySample? latestOf(String kind) {
    for (final s in state) {
      if (s.kind == kind) return s;
    }
    return null;
  }
}

final chatLatencyProvider = NotifierProvider<ChatLatencyNotifier, List<ChatLatencySample>>(ChatLatencyNotifier.new);
