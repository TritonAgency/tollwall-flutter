// Persistence and the analytics event queue. Pure Dart.
import 'dart:convert';

/// Where the SDK keeps its caches. One instance per API key.
abstract class KeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> remove(String key);
}

class MemoryStore implements KeyValueStore {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> remove(String key) async => data.remove(key);
}

class QueuedEvent {
  QueuedEvent(this.userId, this.event, this.queuedAt);
  final String userId;
  final Map<String, Object?> event;
  final int queuedAt;

  Map<String, Object?> toJson() => {'user': userId, 'event': event, 'queued_at': queuedAt};
}

class EventBatch {
  EventBatch(this.userId, this.entries);
  final String userId;
  final List<QueuedEvent> entries;
}

/// Bounded, persisted queue of analytics events: at most [maxEvents], none older than [maxAge].
class EventQueue {
  EventQueue(this._store, this._clock);

  static const key = 'events';
  static const maxEvents = 200;
  static const maxBatch = 50;
  static const maxAgeMillis = 7 * 24 * 3600 * 1000;

  final KeyValueStore _store;
  final int Function() _clock;
  final List<QueuedEvent> _items = [];

  int get length => _items.length;

  Future<void> load() async {
    final raw = await _store.read(key);
    if (raw == null) return;
    try {
      for (final e in jsonDecode(raw) as List) {
        final m = (e as Map).cast<String, Object?>();
        _items.add(QueuedEvent(m['user'] as String, (m['event'] as Map).cast<String, Object?>(), (m['queued_at'] as num).toInt()));
      }
    } catch (_) {
      _items.clear();
    }
    _prune();
  }

  Future<void> add(String userId, Map<String, Object?> event) async {
    _items.add(QueuedEvent(userId, event, _clock()));
    _prune();
    await _persist();
  }

  /// The oldest events of one customer, up to [maxBatch].
  EventBatch? peek() {
    if (_items.isEmpty) return null;
    final user = _items.first.userId;
    final out = <QueuedEvent>[];
    for (final e in _items) {
      if (e.userId != user || out.length >= maxBatch) break;
      out.add(e);
    }
    return EventBatch(user, out);
  }

  Future<void> remove(EventBatch batch) async {
    _items.removeWhere((e) => batch.entries.any((b) => identical(b, e)));
    await _persist();
  }

  Future<void> prune() async {
    _prune();
    await _persist();
  }

  void _prune() {
    final cutoff = _clock() - maxAgeMillis;
    _items.removeWhere((e) => e.queuedAt < cutoff);
    if (_items.length > maxEvents) _items.removeRange(0, _items.length - maxEvents);
  }

  Future<void> _persist() => _store.write(key, jsonEncode(_items.map((e) => e.toJson()).toList()));
}
