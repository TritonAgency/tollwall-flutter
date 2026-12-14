// No Flutter types, like the core: this runs in plain `dart test`.

/// An analytics event the SDK has handled, for forwarding to your own analytics tool
/// (see `Tollwall.onEvent`).
///
/// [name] is the bare event type, the same as `tollwall_event_type` on the server:
/// `placement_registered`, `paywall_open`, `paywall_close`, `paywall_decline`, `holdout`,
/// `purchase_start`, `purchase_cancel`, `purchase_fail`, `purchase_complete`, `restore`, and the
/// client-only `entitlements_changed`.
///
/// [properties] are flat (String, num or bool values) and a key is absent when unknown:
/// `placement`, `paywall_id`, `variant_id`, `rule_id`, `product_identifier`, `environment`
/// (`test` or `live`), and `entitlements` (comma-separated active entitlement ids) on
/// `entitlements_changed`, `purchase_complete` and `restore`. There is no customer id.
class TollwallAnalyticsEvent {
  const TollwallAnalyticsEvent(this.name, this.properties);

  final String name;
  final Map<String, Object> properties;

  @override
  String toString() => 'TollwallAnalyticsEvent($name, $properties)';
}

/// Receives each [TollwallAnalyticsEvent], synchronously, after the SDK handled it.
typedef TollwallEventListener = void Function(TollwallAnalyticsEvent event);

/// The listeners registered with `Tollwall.onEvent`. Listeners that throw are ignored.
class EventHub {
  /// Where a throwing listener is reported. The SDK points it at its logger.
  void Function(String message) warn = (_) {};

  final List<TollwallEventListener> _listeners = [];

  bool get hasListeners => _listeners.isNotEmpty;

  /// Adds [listener]; call the returned function to remove it.
  void Function() add(TollwallEventListener listener) {
    // A wrapper, so the same function added twice is removed one at a time.
    void entry(TollwallAnalyticsEvent e) => listener(e);
    _listeners.add(entry);
    return () => _listeners.remove(entry);
  }

  void dispatch(TollwallAnalyticsEvent event) {
    for (final l in List.of(_listeners)) {
      try {
        l(event);
      } catch (e) {
        warn('An onEvent listener threw: $e');
      }
    }
  }
}

/// Sends TollWall events to Microsoft Clarity. Pass the two functions of your Clarity SDK, so
/// TollWall does not depend on it:
///
/// ```dart
/// Tollwall.onEvent(ClarityAdapter(sendCustomEvent: Clarity.sendCustomEvent, setCustomTag: Clarity.setCustomTag).call);
/// ```
///
/// Each property becomes a custom tag `tollwall_<key>` (value cut to 255 characters), then the
/// event is sent as `tollwall_<name>`.
class ClarityAdapter {
  const ClarityAdapter({required this.sendCustomEvent, required this.setCustomTag});

  /// Clarity's `sendCustomEvent(String value)`.
  final void Function(String value) sendCustomEvent;

  /// Clarity's `setCustomTag(String key, String value)`.
  final void Function(String key, String value) setCustomTag;

  static const maxValueLength = 255;

  void call(TollwallAnalyticsEvent event) {
    event.properties.forEach((k, v) {
      var s = '$v';
      if (s.length > maxValueLength) s = s.substring(0, maxValueLength);
      try {
        setCustomTag('tollwall_$k', s);
      } catch (_) {}
    });
    try {
      sendCustomEvent('tollwall_${event.name}');
    } catch (_) {}
  }
}
