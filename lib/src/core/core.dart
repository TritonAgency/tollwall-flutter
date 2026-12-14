// The SDK engine. No Flutter types: storage, network, clock, device, store and UI are injected, so
// everything here runs in plain `dart test`. Mirrors tollwall-android's Core and PaywallSession.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../events.dart';
import '../models.dart';
import '../options.dart';
import 'api.dart';
import 'config.dart';
import 'evaluator.dart';
import 'native_store.dart';
import 'storage.dart';

const anonymousPrefix = r'$tw_anon:';
const _reserved = {'null', 'none', 'unknown', 'anonymous', 'guest', '0', '-1'};

/// The spec's app_user_id rules, so a bad id fails here and not on every request.
bool isValidUserId(String id) =>
    id.isNotEmpty &&
    id.length <= 100 &&
    id == id.trim() &&
    !id.contains('/') &&
    !id.codeUnits.any((c) => c < 0x20 || (c >= 0x7f && c <= 0x9f)) &&
    !_reserved.contains(id.toLowerCase());

class Logger {
  Logger(this.level, this.sink);
  final TollwallLogLevel level;
  final void Function(String) sink;

  void _log(TollwallLogLevel l, String m) {
    if (level != TollwallLogLevel.none && l.index <= level.index) sink('[Tollwall] ${l.name.toUpperCase()} $m');
  }

  void error(String m) => _log(TollwallLogLevel.error, m);
  void warn(String m) => _log(TollwallLogLevel.warn, m);
  void info(String m) => _log(TollwallLogLevel.info, m);
  void debug(String m) => _log(TollwallLogLevel.debug, m);

  static String redactKey(String key) {
    final i = key.lastIndexOf('_');
    final prefix = i > 0 ? key.substring(0, i + 1) : '';
    return '$prefix…${key.length > 4 ? key.substring(key.length - 4) : ''}';
  }
}

/// What the purchase flow needs from the screen.
abstract class PurchaseUi {
  /// Shows the native "Test purchase" sheet. True: simulate the purchase; false: cancel.
  Future<bool> confirmTestPurchase(ProductDef product);

  /// Opens the web checkout. False when no browser could open it.
  Future<bool> openCheckout(String url);
}

class CancelToken {
  final Completer<void> _c = Completer<void>();
  bool get isCancelled => _c.isCompleted;
  Future<void> get whenCancelled => _c.future;
  void cancel() {
    if (!_c.isCompleted) _c.complete();
  }
}

class Decision {
  const Decision(this.evaluation, this.paywall, {this.failedOpen = false});
  final Evaluation evaluation;
  final PaywallDef? paywall;
  final bool failedOpen;
}

/// Shows a paywall. Completes with null when it could not be shown.
typedef PaywallPresenter = Future<PaywallResult?> Function(PaywallSession session);

class _Identity {
  _Identity(this.appUserId, this.anonymousId);
  String appUserId;
  String anonymousId;
  String? aliasPending;
  String? userSignature;
  bool identifyPending = false;
  final Map<String, Object?> attributes = {};
  final Map<String, Object?> pendingAttributes = {};

  Map<String, Object?> toJson() => {
        'app_user_id': appUserId,
        'anonymous_id': anonymousId,
        'alias_pending': aliasPending,
        'identify_pending': identifyPending,
        'user_signature': userSignature,
        'attributes': attributes,
        'pending_attributes': pendingAttributes,
      };
}

class Core {
  Core({
    required this.apiKey,
    required this.options,
    required KeyValueStore store,
    required http.Client httpClient,
    required this.platform,
    int Function()? clock,
    Map<String, Object?> Function()? device,
    Map<String, String> clientHeaders = const {},
    required String Function() newUuid,
    this.nativeStore,
    Logger? log,
    this.requestedUserId,
    this.requestedSignature,
    EventHub? eventHub,
  })  : _store = store,
        eventHub = eventHub ?? EventHub(),
        _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch),
        _device = device,
        _newUuid = newUuid,
        log = log ?? Logger(options.logLevel, (_) {}) {
    api = Api(httpClient, options.apiBaseUrl, apiKey, {'X-Tollwall-Platform': platform, ...clientHeaders}, options.requestTimeout);
    _events = EventQueue(_store, _clock);
    this.eventHub.warn = this.log.warn;
  }

  static const fileIdentity = 'identity';
  static const fileConfig = 'config';
  static const fileCustomer = 'customer';
  static const flushAt = 20;
  static const flushDelay = Duration(seconds: 5);
  static const flushBackoffMillis = 30000;
  static const maxEventParamsBytes = 1000;

  /// Backoff between customer reads after a web checkout: about 60 seconds in total.
  static const pollDelaysMillis = [0, 1000, 1500, 2000, 3000, 4000, 5000, 6000, 8000, 9000, 10000, 10500];

  final String apiKey;
  final TollwallOptions options;
  final String platform;
  final NativeStore? nativeStore;
  final Logger log;
  final String? requestedUserId;
  final String? requestedSignature;
  late final Api api;

  /// The `onEvent` listeners (SPEC §8.3).
  final EventHub eventHub;

  final KeyValueStore _store;
  final int Function() _clock;
  final Map<String, Object?> Function()? _device;
  final String Function() _newUuid;
  late final EventQueue _events;

  final Completer<void> _loaded = Completer<void>();
  _Identity _identity = _Identity('', '');
  SdkConfig? _config;
  String? _configEtag;
  int _configFetchedAt = 0;
  CustomerInfo? _info;
  int _customerFetchedAt = 0;
  Map<String, Object?> _deviceInfo = const {};
  bool _warnedSignatureRequired = false;
  int _lastFlushFailureAt = 0;
  Timer? _flushTimer;
  bool _flushing = false;
  Future<bool>? _configInFlight;
  Future<Object?>? _customerInFlight;
  Future<void>? _identityInFlight;
  bool _identityAgain = false;
  PaywallSession? _session;
  Completer<void>? _returnWaiter;
  String? _returnHint;
  bool _purchaseInFlight = false;
  StreamSubscription<NativePurchase>? _nativeSub;
  bool _closed = false;

  /// The active entitlements the listeners last heard about; null before the first load.
  String? _lastEntitlements;

  final StreamController<TollwallEvent> _eventsOut = StreamController<TollwallEvent>.broadcast();
  final StreamController<CustomerInfo?> _infoOut = StreamController<CustomerInfo?>.broadcast();

  Stream<TollwallEvent> get events => _eventsOut.stream;
  Stream<CustomerInfo?> get customerInfoStream => _infoOut.stream;
  CustomerInfo? get currentCustomerInfo => _info;
  Future<void> get loaded => _loaded.future;
  SdkConfig? get config => _config;
  int get pendingEventCount => _events.length;
  PaywallSession? get activeSession => _session;

  // ------------------------------------------------------------------ start and persistence

  /// Loads the caches, then syncs with the server in the background.
  Future<void> start() async {
    try {
      await _load();
    } catch (e) {
      log.warn('Could not load the cache: $e');
    } finally {
      if (!_loaded.isCompleted) _loaded.complete();
    }
    log.info('Configured with ${Logger.redactKey(apiKey)}');
    _nativeSub = nativeStore?.unsolicited.listen(_onUnsolicitedPurchase);
    unawaited(() async {
      await _syncIdentity();
      await refreshConfig(force: false);
      await refreshCustomer(force: false);
      await _flushEvents();
    }());
  }

  Future<void> close() async {
    _closed = true;
    _flushTimer?.cancel();
    await _nativeSub?.cancel();
    await _eventsOut.close();
    await _infoOut.close();
  }

  Map<String, Object?>? _readJson(String? raw) {
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw);
      return j is Map ? j.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _load() async {
    try {
      _deviceInfo = _device?.call() ?? const {};
    } catch (_) {
      _deviceInfo = const {};
    }
    await _events.load();
    final saved = _readJson(await _store.read(fileIdentity));
    var switched = false;
    final savedAnon = saved?['anonymous_id'] as String?;
    _Identity id;
    if (saved != null && savedAnon != null) {
      id = _Identity((saved['app_user_id'] as String?) ?? savedAnon, savedAnon)
        ..aliasPending = saved['alias_pending'] as String?
        ..identifyPending = saved['identify_pending'] == true
        ..userSignature = saved['user_signature'] as String?;
      if (saved['attributes'] is Map) id.attributes.addAll((saved['attributes'] as Map).cast<String, Object?>());
      if (saved['pending_attributes'] is Map) id.pendingAttributes.addAll((saved['pending_attributes'] as Map).cast<String, Object?>());
    } else {
      final anon = anonymousPrefix + _newUuid();
      id = _Identity(anon, anon);
      switched = true;
    }
    final req = requestedUserId;
    final requested = req != null && isValidUserId(req) ? req : null;
    if (req != null && requested == null) log.error('Ignoring an invalid appUserId');
    if (requested != null && requested != id.appUserId) {
      _switchUser(id, requested);
      switched = true;
    }
    if (requested != null && requestedSignature != null && requestedSignature!.isNotEmpty && !requested.startsWith(anonymousPrefix)) {
      if (id.userSignature != requestedSignature) {
        id.userSignature = requestedSignature;
        id.identifyPending = true;
        switched = true;
      }
    }
    _identity = id;

    final savedConfig = _readJson(await _store.read(fileConfig));
    final parsed = SdkConfig.parse(savedConfig?['body'] as String?);
    if (parsed != null) {
      _config = parsed;
      _configEtag = savedConfig?['etag'] as String?;
      _configFetchedAt = (savedConfig?['fetched_at'] as num?)?.toInt() ?? 0;
    }
    final savedCustomer = _readJson(await _store.read(fileCustomer));
    if (savedCustomer != null && savedCustomer['app_user_id'] == id.appUserId) {
      final info = CustomerInfo.fromJson(_readJson(savedCustomer['body'] as String?), id.appUserId);
      if (info != null) {
        _info = info;
        _lastEntitlements = _entitlementList(info);
        _customerFetchedAt = (savedCustomer['fetched_at'] as num?)?.toInt() ?? 0;
        _infoOut.add(info);
      }
    }
    if (switched) await _persistIdentity();
  }

  void _switchUser(_Identity target, String appUserId) {
    final wasAnonymous = target.appUserId == target.anonymousId;
    final toAnonymous = appUserId.startsWith(anonymousPrefix);
    if (!wasAnonymous) {
      target.attributes.clear();
      target.pendingAttributes.clear();
    }
    target.aliasPending = wasAnonymous && !toAnonymous ? target.anonymousId : null;
    target.userSignature = null; // a signature belongs to one customer id
    target.identifyPending = true;
    target.appUserId = appUserId;
  }

  Future<void> _persistIdentity() => _store.write(fileIdentity, jsonEncode(_identity.toJson()));

  // ------------------------------------------------------------------ identity

  String get userId => _identity.appUserId;

  /// The signature to send for [userId]: none for anonymous ids, otherwise the one given to
  /// identify() or, failing that, whatever the app's provider returns (asked once, then kept).
  Future<String?> signatureFor(String userId) async {
    if (userId.startsWith(anonymousPrefix)) return null;
    if (_identity.appUserId != userId) return null;
    if (_identity.userSignature != null) return _identity.userSignature;
    final provider = options.userSignatureProvider;
    if (provider == null) return null;
    String? provided;
    try {
      provided = await provider(userId);
    } catch (e) {
      log.warn('The user signature provider threw: $e');
    }
    if (provided == null || provided.trim().isEmpty) return null;
    if (_identity.appUserId == userId) {
      _identity.userSignature = provided;
      await _persistIdentity();
    }
    return provided;
  }

  bool _blockedWithoutSignature(String userId, String? signature) {
    if (signature != null || userId.startsWith(anonymousPrefix)) return false;
    if (_config?.signedUserIdsRequired != true) return false;
    if (!_warnedSignatureRequired) {
      _warnedSignatureRequired = true;
      log.warn('This project requires signed user ids, and there is no user signature for the current customer. '
          'Pass userSignature to Tollwall.identify() or set TollwallOptions.userSignatureProvider '
          '(compute it on your server). Using cached entitlements until then.');
    }
    return true;
  }

  Future<void> _noteSignatureError(String userId, Object error) async {
    if (error is! ApiError || !error.isSignatureError) return;
    log.warn('User signature problem (${error.code}): cached entitlements are kept');
    if (error.code == ApiError.codeSignatureInvalid && options.userSignatureProvider != null) {
      if (_identity.appUserId == userId && _identity.userSignature != null) {
        _identity.userSignature = null;
        await _persistIdentity();
      }
    }
  }

  Future<void> identify(String appUserId, {Map<String, Object?> attributes = const {}, String? userSignature}) async {
    if (!isValidUserId(appUserId)) {
      log.error('identify: invalid appUserId, ignored');
      return;
    }
    final cleaned = _cleanAttributes(attributes);
    await _loaded.future;
    var switched = false;
    if (_identity.appUserId != appUserId) {
      _switchUser(_identity, appUserId);
      switched = true;
      _customerFetchedAt = 0;
      _setInfo(null);
    }
    if (userSignature != null && userSignature.isNotEmpty && !appUserId.startsWith(anonymousPrefix)) {
      if (_identity.userSignature != userSignature) {
        _identity.userSignature = userSignature;
        _identity.identifyPending = true; // tell the server again, now with proof
      }
    }
    _mergeAttributes(cleaned);
    if (switched) await _store.remove(fileCustomer);
    await _persistIdentity();
    await _syncIdentity();
    await refreshCustomer(force: false);
  }

  Future<void> setAttributes(Map<String, Object?> attributes) async {
    final cleaned = _cleanAttributes(attributes);
    if (cleaned.isEmpty) return;
    await _loaded.future;
    _mergeAttributes(cleaned);
    await _persistIdentity();
    await _syncIdentity();
  }

  /// Forgets the current customer and starts a new anonymous one (sign out).
  Future<void> reset() async {
    await _loaded.future;
    final anon = anonymousPrefix + _newUuid();
    _identity = _Identity(anon, anon);
    _customerFetchedAt = 0;
    _setInfo(null);
    await _store.remove(fileCustomer);
    await _persistIdentity();
    await refreshCustomer(force: true);
  }

  void _mergeAttributes(Map<String, Object?> attributes) {
    attributes.forEach((k, v) {
      if (v == null) {
        _identity.attributes.remove(k);
      } else {
        _identity.attributes[k] = v;
      }
      _identity.pendingAttributes[k] = v;
    });
  }

  Map<String, Object?> _cleanAttributes(Map<String, Object?> attributes) {
    final out = <String, Object?>{};
    attributes.forEach((k, v) {
      if (k.isEmpty || k.length > 40) {
        log.warn('Attribute key dropped (1 to 40 characters allowed)');
        return;
      }
      if (v == null || v is bool || v is num) {
        out[k] = v;
      } else {
        final s = '$v';
        out[k] = s.length > 500 ? s.substring(0, 500) : s;
      }
    });
    return out;
  }

  Future<void> _syncIdentity() {
    if (_identityInFlight != null) {
      _identityAgain = true;
      return _identityInFlight!;
    }
    final f = () async {
      do {
        _identityAgain = false;
        await _syncIdentityOnce();
      } while (_identityAgain);
    }();
    _identityInFlight = f.whenComplete(() => _identityInFlight = null);
    return _identityInFlight!;
  }

  Future<void> _syncIdentityOnce() async {
    final userId = _identity.appUserId;
    final alias = _identity.aliasPending;
    final doIdentify = _identity.identifyPending;
    final attrs = Map<String, Object?>.from(_identity.pendingAttributes);
    if (!doIdentify && attrs.isEmpty) return;
    final signature = await signatureFor(userId);
    if (_blockedWithoutSignature(userId, signature)) return; // stays pending
    var done = false;
    String? body;
    try {
      body = doIdentify ? await api.identify(userId, alias, attrs, signature) : await api.setAttributes(userId, attrs, signature);
      done = true;
    } on NetworkError {
      log.debug('Identity sync postponed: offline');
    } on ApiError catch (e) {
      if (e.isSignatureError) {
        await _noteSignatureError(userId, e);
      } else {
        log.warn('Identity sync rejected: ${e.code}');
        done = e.isFinal;
      }
    }
    if (!done) return;
    if (_identity.appUserId == userId) {
      if (doIdentify) {
        _identity.identifyPending = false;
        _identity.aliasPending = null;
      }
      attrs.forEach((k, v) {
        if (_identity.pendingAttributes.containsKey(k) && _identity.pendingAttributes[k] == v) _identity.pendingAttributes.remove(k);
      });
    }
    await _persistIdentity();
    if (body != null) await applyCustomer(userId, body);
  }

  // ------------------------------------------------------------------ config

  ProductDef? product(String identifier) => _config?.products[identifier];

  /// Revalidates the project configuration. True when a usable config is in memory.
  Future<bool> refreshConfig({required bool force}) {
    final inFlight = _configInFlight;
    if (inFlight != null) return inFlight;
    final f = _refreshConfig(force);
    _configInFlight = f.whenComplete(() => _configInFlight = null);
    return _configInFlight!;
  }

  Future<bool> _refreshConfig(bool force) async {
    final has = _config != null;
    final fresh = has && _clock() - _configFetchedAt < options.configStaleness.inMilliseconds;
    if (fresh && !force) return true;
    try {
      final res = await api.config(has ? _configEtag : null);
      if (res.notModified) {
        _configFetchedAt = _clock();
        final body = _readJson(await _store.read(fileConfig))?['body'] as String?;
        if (body != null) await _persistConfig(body, _configEtag);
      } else {
        final parsed = SdkConfig.parse(res.body);
        if (parsed == null) {
          log.warn('The configuration could not be read');
        } else {
          _config = parsed;
          _configEtag = res.etag;
          _configFetchedAt = _clock();
          await _persistConfig(res.body!, res.etag);
        }
      }
    } on NetworkError {
      log.debug('Configuration refresh failed: offline');
    } on ApiError catch (e) {
      if (e.status == 401) {
        log.error('The API key ${Logger.redactKey(apiKey)} was rejected');
      } else {
        log.warn('Configuration refresh failed: ${e.code}');
      }
    }
    return _config != null;
  }

  Future<void> _persistConfig(String body, String? etag) =>
      _store.write(fileConfig, jsonEncode({'etag': etag, 'fetched_at': _clock(), 'body': body}));

  // ------------------------------------------------------------------ customer

  /// Re-reads the customer when the cache is stale (or [force]). Returns the failure, if any.
  Future<Object?> refreshCustomer({required bool force}) {
    final inFlight = _customerInFlight;
    if (inFlight != null && !force) return inFlight;
    final f = _refreshCustomer(force);
    _customerInFlight = f.whenComplete(() => _customerInFlight = null);
    return _customerInFlight!;
  }

  Future<Object?> _refreshCustomer(bool force) async {
    await _loaded.future;
    final userId = _identity.appUserId;
    final fresh = _info != null && _clock() - _customerFetchedAt < options.customerInfoStaleness.inMilliseconds;
    if (fresh && !force) return null;
    final signature = await signatureFor(userId);
    if (_blockedWithoutSignature(userId, signature)) {
      return const ApiError(401, ApiError.codeSignatureRequired, 'A user signature is required for this customer');
    }
    try {
      await applyCustomer(userId, await api.customer(userId, signature));
      return null;
    } on NetworkError catch (e) {
      log.debug('Customer refresh failed: offline');
      return e;
    } on ApiError catch (e) {
      if (e.isSignatureError) {
        await _noteSignatureError(userId, e);
      } else {
        log.warn('Customer refresh failed: ${e.code}');
      }
      return e;
    }
  }

  /// One direct read for [userId], ignoring staleness. Null when it fails.
  Future<CustomerInfo?> fetchCustomer(String userId) async {
    try {
      return await applyCustomer(userId, await api.customer(userId, await signatureFor(userId)));
    } on NetworkError {
      return null;
    } on ApiError catch (e) {
      await _noteSignatureError(userId, e);
      return null;
    }
  }

  void _setInfo(CustomerInfo? info) {
    _info = info;
    if (!_infoOut.isClosed) _infoOut.add(info);
    if (info != null) {
      // After a sign-out (null) the comparison is with the previous customer's set: what the app
      // last saw through hasEntitlement.
      final now = _entitlementList(info);
      final before = _lastEntitlements;
      _lastEntitlements = now;
      if (before != null && before != now) _notify('entitlements_changed', const {}, entitlements: now);
    }
  }

  static String _entitlementList(CustomerInfo info) => (info.activeEntitlements.toSet().toList()..sort()).join(',');

  static const _eventKeys = ['placement', 'paywall_id', 'variant_id', 'rule_id', 'product_identifier'];

  /// `test` or `live`, from the key; null when the key says neither.
  String? get environment => apiKey.startsWith('tw_pk_test_')
      ? 'test'
      : apiKey.startsWith('tw_pk_live_')
          ? 'live'
          : null;

  /// Tells the `onEvent` listeners about [name] (SPEC §8.3). Synchronous; never throws.
  void _notify(String name, Map<String, Object?>? fields, {String? entitlements}) {
    if (_closed || !eventHub.hasListeners) return;
    final props = <String, Object>{};
    for (final k in _eventKeys) {
      final v = fields?[k];
      if (v is String || v is num || v is bool) props[k] = v!;
    }
    final env = environment;
    if (env != null) props['environment'] = env;
    if (entitlements != null) props['entitlements'] = entitlements;
    eventHub.dispatch(TollwallAnalyticsEvent(name, Map.unmodifiable(props)));
  }

  void emit(TollwallEvent e) {
    if (!_eventsOut.isClosed) _eventsOut.add(e);
  }

  /// Stores a CustomerInfo response for [userId] when that is still the current customer.
  /// Returns the parsed object either way; null when the body is not a CustomerInfo.
  Future<CustomerInfo?> applyCustomer(String userId, String body) async {
    final info = CustomerInfo.fromJson(_readJson(body), userId);
    if (info == null) return null;
    if (_identity.appUserId != userId) return info;
    _customerFetchedAt = _clock();
    final changed = !info.sameAs(_info);
    _setInfo(info);
    await _store.write(fileCustomer, jsonEncode({'app_user_id': userId, 'fetched_at': _clock(), 'body': body}));
    if (changed) emit(CustomerInfoUpdated(info));
    return info;
  }

  /// Entitlements that grant access right now, from the cache. An entitlement the server reported
  /// as active stays active until its cached expiry plus the offline grace.
  Set<String> activeEntitlements() {
    final info = _info;
    if (info == null) return const {};
    final now = _clock();
    final out = <String>{};
    for (final id in info.activeEntitlements) {
      final exp = info.entitlements[id]?.expiresAt?.millisecondsSinceEpoch;
      if (exp == null || now < exp + options.offlineGrace.inMilliseconds) out.add(id);
    }
    return out;
  }

  Future<CustomerInfo> customerInfo({bool forceRefresh = false}) async {
    await _loaded.future;
    final failure = await refreshCustomer(force: forceRefresh);
    final info = _info;
    if (info != null) return info;
    throw Api.toPublic(failure ?? const NetworkError(false));
  }

  Future<CustomerInfo> restore({PaywallInfo? via}) async {
    await _loaded.future;
    final userId = _identity.appUserId;
    try {
      final native = nativeStore;
      if (native != null && options.storePurchases && await native.isAvailable()) {
        List<NativePurchase> owned = const [];
        try {
          owned = await native.restorePurchases();
        } catch (e) {
          log.warn('Store restore failed: $e');
        }
        for (final p in owned) {
          try {
            await _submitReceipt(userId, p, null);
            await native.finish(p);
          } catch (e) {
            log.warn('A restored store purchase was not accepted: ${Api.toPublic(e).code}');
          }
        }
      }
      final info = await applyCustomer(userId, await api.restore(userId, await signatureFor(userId)));
      if (info == null) throw const ApiError(200, 'internal', 'Unexpected restore response');
      track('restore', userId, _fields(via, null), entitlements: _entitlementList(info));
      emit(RestoreCompleted(info));
      return info;
    } catch (e) {
      await _noteSignatureError(userId, e);
      throw Api.toPublic(e);
    }
  }

  /// Mints a short-lived manage link for the current customer. Open it right away.
  Future<String> manageSubscriptionsUrl() async {
    await _loaded.future;
    final userId = _identity.appUserId;
    try {
      final url = (await api.manageSession(userId, await signatureFor(userId)))['url'];
      if (url is! String || !PaywallUrls.isHttps(url)) throw const ApiError(201, 'internal', 'Manage session without a URL');
      return url;
    } catch (e) {
      await _noteSignatureError(userId, e);
      throw Api.toPublic(e);
    }
  }

  // ------------------------------------------------------------------ placements

  Future<T?> _withTimeout<T>(Future<T> f) => f.then<T?>((v) => v).timeout(options.requestTimeout, onTimeout: () => null);

  /// Evaluates [placement] for the current customer (spec section 4). Never throws.
  Future<Decision> decide(String placement, Map<String, Object?> params) async {
    await _loaded.future;
    if (_config == null) {
      // First run: wait briefly for the configuration, then fail open.
      await _withTimeout(refreshConfig(force: false));
      if (_config == null) {
        log.warn('No configuration available: "$placement" is allowed');
        return const Decision(Evaluation.allow, null, failedOpen: true);
      }
    } else if (_clock() - _configFetchedAt >= options.configStaleness.inMilliseconds) {
      unawaited(refreshConfig(force: false));
    }
    if (_info == null) await _withTimeout(refreshCustomer(force: false));
    var evaluation = _evaluate(placement, params);
    final stale = _clock() - _customerFetchedAt >= options.customerInfoStaleness.inMilliseconds;
    if (stale) {
      if (evaluation.outcome == Outcome.paywall) {
        // Before asking for money, make sure the customer did not buy elsewhere.
        await _withTimeout(refreshCustomer(force: false));
        evaluation = _evaluate(placement, params);
      } else {
        unawaited(refreshCustomer(force: false));
      }
    }
    final pw = evaluation.paywallId == null ? null : _config?.paywalls[evaluation.paywallId];
    return Decision(evaluation, pw);
  }

  Evaluation _evaluate(String placement, Map<String, Object?> params) => evaluatePlacement(
        placement: _config?.placements[placement],
        activeEntitlements: activeEntitlements(),
        params: params,
        user: Map.of(_identity.attributes),
        device: _deviceInfo,
        appUserId: _identity.appUserId,
      );

  /// The gate: runs [feature] or presents the paywall through [presenter].
  Future<RegisterResult> register(String placement, Map<String, Object?> params, void Function()? feature, PaywallPresenter? presenter) async {
    final normalized = _normalizeParams(params);
    Decision decision;
    try {
      decision = await decide(placement, normalized);
    } catch (e) {
      log.error('Placement evaluation failed: "$placement" is allowed ($e)');
      decision = const Decision(Evaluation.allow, null, failedOpen: true);
    }
    final ev = decision.evaluation;
    final userId = _identity.appUserId;
    track('placement_registered', userId, {
      'placement': placement,
      'rule_id': ev.ruleId,
      'variant_id': ev.variantId,
      'paywall_id': ev.paywallId,
      if (normalized.isNotEmpty) 'params': normalized,
    });
    log.info('register("$placement") -> ${ev.outcome.name}');
    bool run() {
      try {
        feature?.call();
      } catch (e) {
        log.error('The feature callback threw: $e');
        rethrow;
      }
      return true;
    }

    switch (ev.outcome) {
      case Outcome.allow:
        return RegisterResult(outcome: decision.failedOpen ? RegisterOutcome.error : RegisterOutcome.allowed, placement: placement, featureRan: run());
      case Outcome.holdout:
        track('holdout', userId, {'placement': placement, 'rule_id': ev.ruleId, 'variant_id': ev.variantId});
        return RegisterResult(outcome: RegisterOutcome.holdout, placement: placement, featureRan: run(), variantId: ev.variantId);
      case Outcome.paywall:
        final pw = decision.paywall;
        if (pw == null || !PaywallUrls.isOnHost(pw.url, options.paywallHost)) {
          log.error('Paywall ${ev.paywallId} is not usable: "$placement" is allowed');
          return RegisterResult(outcome: RegisterOutcome.error, placement: placement, featureRan: run());
        }
        if (_session != null) {
          log.info('A paywall is already open: register("$placement") ignored');
          return RegisterResult(outcome: RegisterOutcome.declined, placement: placement, featureRan: false, paywallId: pw.id, variantId: ev.variantId);
        }
        final info = PaywallInfo(placement: placement, paywallId: pw.id, ruleId: ev.ruleId, variantId: ev.variantId, gated: pw.gated);
        final session = PaywallSession._(this, userId, info, pw, PaywallUrls.build(pw.url, apiKey, userId, placement, options.returnUrl));
        _session = session;
        PaywallResult? result;
        Object? error;
        try {
          result = presenter == null ? null : await presenter(session);
        } catch (e) {
          error = e;
          log.error('The paywall could not be shown: $e');
        } finally {
          session._finish(result ?? PaywallResult.dismissed, shown: result != null);
          if (identical(_session, session)) _session = null;
          _flushSoon(Duration.zero);
        }
        if (result == null) {
          // The paywall never reached the screen. Gated paywalls keep the feature closed.
          return RegisterResult(
              outcome: RegisterOutcome.error, placement: placement, featureRan: pw.gated ? false : run(), paywallId: pw.id, variantId: ev.variantId,
              error: error ?? const TollwallException('no_context', 'The paywall could not be shown'));
        }
        final ran = result != PaywallResult.dismissed || !pw.gated;
        return RegisterResult(
          outcome: switch (result) {
            PaywallResult.purchased => RegisterOutcome.purchased,
            PaywallResult.restored => RegisterOutcome.restored,
            PaywallResult.dismissed => RegisterOutcome.declined,
          },
          placement: placement,
          featureRan: ran ? run() : false,
          paywallId: pw.id,
          variantId: ev.variantId,
        );
    }
  }

  Map<String, Object?> _normalizeParams(Map<String, Object?> params) {
    Object? norm(Object? v) {
      if (v == null || v is String || v is bool || v is num) return v;
      if (v is Map) return v.map((k, x) => MapEntry('$k', norm(x)));
      if (v is Iterable) return v.map(norm).toList();
      if (v is DateTime) return v.toUtc().toIso8601String();
      return '$v';
    }

    return params.map((k, v) => MapEntry(k, norm(v)));
  }

  // ------------------------------------------------------------------ purchases

  Map<String, Object?> _fields(PaywallInfo? via, String? productIdentifier) => {
        if (via != null) 'placement': via.placement,
        if (via?.ruleId != null) 'rule_id': via!.ruleId,
        if (via?.variantId != null) 'variant_id': via!.variantId,
        if (via != null) 'paywall_id': via.paywallId,
        if (productIdentifier != null) 'product_identifier': productIdentifier,
      };

  String? storeProductIdFor(ProductDef p) {
    final native = nativeStore;
    if (native == null) return null;
    if (native.store == 'app_store') return p.appStoreProductId;
    return options.storeProductIds[p.identifier] ?? p.playStoreProductId ?? p.identifier;
  }

  Future<bool> _useNative(ProductDef? p) async {
    final native = nativeStore;
    if (native == null || p == null || !options.storePurchases) return false;
    if (!p.stores.contains(native.store) || storeProductIdFor(p) == null) return false;
    try {
      return await native.isAvailable();
    } catch (_) {
      return false;
    }
  }

  /// Buys [productIdentifier] for the current customer. Never throws.
  Future<PurchaseResult> purchase(String productIdentifier, PurchaseUi ui, {PaywallInfo? via, CancelToken? cancel}) async {
    await _loaded.future;
    final userId = _identity.appUserId;
    final fields = _fields(via, productIdentifier);
    track('purchase_start', userId, fields);
    emit(PurchaseStarted(productIdentifier));
    _purchaseInFlight = true;
    try {
      final p = product(productIdentifier);
      if (await _useNative(p)) return await _buyNative(userId, p!, fields, via);
      final body = <String, Object?>{'app_user_id': userId, 'product_identifier': productIdentifier};
      if (via != null) {
        body['paywall_id'] = via.paywallId;
        body['placement'] = via.placement;
        if (via.variantId != null) body['variant_id'] = via.variantId;
      }
      if (options.returnUrl != null) body['return_url'] = options.returnUrl;
      final checkout = await api.checkout(body, await signatureFor(userId));
      switch (checkout['store']) {
        case 'test':
          final token = checkout['token'];
          if (token is! String) throw const ApiError(200, 'internal', 'Checkout without a token');
          final described = ProductDef.fromJson(checkout['product']) ?? p ?? ProductDef(identifier: productIdentifier, name: productIdentifier, type: 'subscription');
          final ok = await ui.confirmTestPurchase(described);
          if (!ok || (cancel?.isCancelled ?? false)) {
            // Spend the token; the outcome does not matter to the customer.
            unawaited(() async {
              try {
                await api.testPurchase(userId, token, 'cancel', await signatureFor(userId));
              } catch (_) {}
            }());
            return _canceled(userId, productIdentifier, fields);
          }
          final info = await applyCustomer(userId, await api.testPurchase(userId, token, 'success', await signatureFor(userId)));
          if (info == null || info.activeEntitlements.isEmpty) throw const ApiError(200, 'internal', 'The test purchase granted nothing');
          return _completed(userId, productIdentifier, fields, info);
        case 'stripe':
          final url = checkout['url'];
          if (url is! String || !PaywallUrls.isHttps(url)) throw const ApiError(200, 'internal', 'Checkout without a URL');
          return await _webCheckout(userId, productIdentifier, url, ui, fields, cancel);
        default:
          throw const ApiError(200, 'store_unavailable', 'This product cannot be bought here');
      }
    } catch (e, st) {
      if (e is! ApiError && e is! NetworkError) log.warn('Unexpected purchase error: $e\n$st');
      return _failed(userId, productIdentifier, fields, e);
    } finally {
      _purchaseInFlight = false;
    }
  }

  Future<PurchaseResult> _webCheckout(String userId, String productIdentifier, String url, PurchaseUi ui, Map<String, Object?> fields, CancelToken? cancel) async {
    _returnHint = null;
    final waiter = _returnWaiter = Completer<void>();
    final opened = await ui.openCheckout(url);
    if (!opened) {
      _returnWaiter = null;
      throw const ApiError(0, 'no_browser', 'No browser to open the checkout');
    }
    await Future.any([waiter.future, if (cancel != null) cancel.whenCancelled]);
    _returnWaiter = null;
    final wanted = product(productIdentifier)?.entitlements ?? const <String>[];
    bool entitled(CustomerInfo c) => wanted.isEmpty ? c.activeEntitlements.isNotEmpty : wanted.any(c.activeEntitlements.contains);
    for (final wait in pollDelaysMillis) {
      if (cancel?.isCancelled ?? false) break;
      if (wait > 0) await Future.any([Future<void>.delayed(Duration(milliseconds: wait)), if (cancel != null) cancel.whenCancelled]);
      final c = await fetchCustomer(userId);
      if (c != null && entitled(c)) return _completed(userId, productIdentifier, fields, c);
      if (_returnHint == 'canceled' || (cancel?.isCancelled ?? false)) break;
    }
    if (_returnHint == 'success') {
      // Paid, but the store has not confirmed yet. The entitlement arrives on a later read.
      return _failed(userId, productIdentifier, fields, const ApiError(0, 'purchase_pending', 'The purchase is still processing'), status: PurchaseStatus.pending);
    }
    return _canceled(userId, productIdentifier, fields);
  }

  Future<PurchaseResult> _buyNative(String userId, ProductDef p, Map<String, Object?> fields, PaywallInfo? via) async {
    final native = nativeStore!;
    final r = await native.buy(storeProductIdFor(p)!, subscription: p.type == 'subscription', appUserId: userId);
    switch (r.status) {
      case NativeBuyStatus.canceled:
        return _canceled(userId, p.identifier, fields);
      case NativeBuyStatus.pending:
        return _failed(userId, p.identifier, fields, const ApiError(0, 'purchase_pending', 'The purchase is waiting for the store'), status: PurchaseStatus.pending);
      case NativeBuyStatus.error:
        throw ApiError(0, 'store_error', r.message ?? 'The store could not complete the purchase');
      case NativeBuyStatus.purchased:
        final info = await _submitReceipt(userId, r.purchase!, p.identifier, via: via);
        await native.finish(r.purchase!);
        if (info == null || info.activeEntitlements.isEmpty) throw const ApiError(200, 'internal', 'The purchase granted nothing');
        return _completed(userId, p.identifier, fields, info);
    }
  }

  /// Sends a store purchase to `POST /v1/sdk/receipts`. [via] is the paywall the purchase started
  /// from; restores and purchases that arrive on their own carry no attribution (SPEC §4).
  Future<CustomerInfo?> _submitReceipt(String userId, NativePurchase purchase, String? productIdentifier, {PaywallInfo? via}) async {
    final native = nativeStore!;
    productIdentifier ??= _config?.products.values.where((p) => storeProductIdFor(p) == purchase.storeProductId).firstOrNull?.identifier;
    final body = <String, Object?>{'app_user_id': userId, 'store': native.store};
    if (native.store == 'play_store') {
      if (productIdentifier == null) throw const ApiError(0, 'product_not_found', 'No TollWall product for this Play product');
      body['product_identifier'] = productIdentifier;
      body['purchase_token'] = purchase.purchaseToken;
    } else {
      if (productIdentifier != null) body['product_identifier'] = productIdentifier;
      final jws = purchase.signedTransaction;
      if (jws != null && jws.split('.').length == 3) {
        body['signed_transaction'] = jws;
      } else {
        body['transaction_id'] = purchase.transactionId;
      }
    }
    if (via != null) {
      body['paywall_id'] = via.paywallId;
      body['placement'] = via.placement;
      if (via.variantId != null) body['variant_id'] = via.variantId;
    }
    return applyCustomer(userId, await api.receipt(body, await signatureFor(userId)));
  }

  Future<void> _onUnsolicitedPurchase(NativePurchase p) async {
    await _loaded.future;
    final userId = _identity.appUserId;
    try {
      await _submitReceipt(userId, p, null);
      await nativeStore!.finish(p);
    } catch (e) {
      final pub = Api.toPublic(e);
      log.warn('A store purchase was not accepted yet: ${pub.code}');
      // App Store transactions that TollWall refuses for good are finished, or StoreKit redelivers them forever.
      if (e is ApiError && e.isFinal && nativeStore!.store == 'app_store') await nativeStore!.finish(p);
    }
  }

  PurchaseResult _completed(String userId, String productIdentifier, Map<String, Object?> fields, CustomerInfo info) {
    track('purchase_complete', userId, fields, entitlements: _entitlementList(info));
    emit(PurchaseCompleted(productIdentifier, info));
    return PurchaseResult(PurchaseStatus.purchased, customerInfo: info);
  }

  PurchaseResult _canceled(String userId, String productIdentifier, Map<String, Object?> fields) {
    track('purchase_cancel', userId, fields);
    emit(PurchaseCanceled(productIdentifier));
    return const PurchaseResult(PurchaseStatus.canceled);
  }

  Future<PurchaseResult> _failed(String userId, String productIdentifier, Map<String, Object?> fields, Object error, {PurchaseStatus status = PurchaseStatus.failed}) async {
    await _noteSignatureError(userId, error);
    final pub = Api.toPublic(error);
    log.warn('Purchase of $productIdentifier failed: ${pub.code} (${pub.message})');
    track('purchase_fail', userId, {...fields, 'params': {'code': pub.code}});
    emit(PurchaseFailed(productIdentifier, pub));
    return PurchaseResult(status, error: pub);
  }

  /// Handles the web checkout return deep link. False when [url] is not the configured return URL.
  bool handleReturnUrl(String? url) {
    final outcome = PaywallUrls.returnOutcome(url, options.returnUrl);
    if (outcome == null) return false;
    if (outcome.isNotEmpty) _returnHint = outcome;
    final w = _returnWaiter;
    if (w != null && !w.isCompleted) {
      w.complete();
    } else if (!_purchaseInFlight) {
      unawaited(refreshCustomer(force: true));
    }
    return true;
  }

  /// The app came back to the foreground (for example from the checkout browser).
  void appResumed() {
    final w = _returnWaiter;
    if (w != null && !w.isCompleted) {
      w.complete();
    } else if (!_purchaseInFlight && _loaded.isCompleted) {
      unawaited(refreshCustomer(force: false));
    }
  }

  // ------------------------------------------------------------------ events

  /// Queues an analytics event, then tells the `onEvent` listeners. Null fields are left out.
  void track(String name, String? userId, Map<String, Object?>? fields, {String? entitlements}) {
    final event = <String, Object?>{'name': name, 'at': DateTime.fromMillisecondsSinceEpoch(_clock(), isUtc: true).toIso8601String()};
    fields?.forEach((k, v) {
      if (v != null) event[k] = v;
    });
    final params = event['params'];
    if (params != null && utf8.encode(jsonEncode(params)).length > maxEventParamsBytes) {
      log.debug('Event "$name": params over 1 kB were left out');
      event.remove('params');
    }
    unawaited(() async {
      await _loaded.future;
      await _events.add(userId ?? _identity.appUserId, event);
      final offline = _clock() - _lastFlushFailureAt < flushBackoffMillis;
      _flushSoon(_events.length >= flushAt && !offline ? Duration.zero : flushDelay);
    }());
    _notify(name, fields, entitlements: entitlements);
  }

  void _flushSoon(Duration delay) {
    if (_closed) return;
    if (_flushTimer?.isActive ?? false) {
      if (delay > Duration.zero) return;
      _flushTimer!.cancel();
    }
    _flushTimer = Timer(delay, () => unawaited(_flushEvents()));
  }

  /// Sends queued events now. Exposed for tests and for `Tollwall.flush`.
  Future<void> flush() => _flushEvents();

  Future<void> _flushEvents() async {
    if (_flushing) return;
    _flushing = true;
    try {
      while (true) {
        final batch = _events.peek();
        if (batch == null) break;
        try {
          // Any 2xx is final, also a 202 that reports dropped events: those are never sent again.
          await api.events(batch.userId, batch.entries.map((e) => e.event).toList(), await signatureFor(batch.userId));
          await _events.remove(batch);
        } on NetworkError {
          _lastFlushFailureAt = _clock();
          await _events.prune();
          break;
        } on ApiError catch (e) {
          if (e.isFinal) {
            log.warn('Events rejected (${e.code}): dropped');
            await _events.remove(batch);
          } else {
            _lastFlushFailureAt = _clock();
            break;
          }
        }
      }
    } finally {
      _flushing = false;
    }
  }
}

/// What the paywall page should show above its button.
enum SessionError { purchaseFailed, purchasePending, restoreNone }

/// One paywall presentation: handles what the page asks for. The screen owns the web view, calls
/// [onReady], [onMessage] and [dismiss], and closes itself when [done] completes.
class PaywallSession {
  PaywallSession._(this._core, this.userId, this.info, this.paywall, this.url);

  final Core _core;
  final String userId;
  final PaywallInfo info;
  final PaywallDef paywall;
  final String url;

  final Completer<PaywallResult> _done = Completer<PaywallResult>();
  bool _presented = false;
  bool _finished = false;
  bool _busy = false;
  CancelToken? _cancel;

  /// Set by the screen: delivers `{ type: "state", purchasing, error? }` to the page.
  void Function(Map<String, Object?> state)? sendState;

  /// Set by the screen: the purchase UI (test sheet, browser).
  PurchaseUi? ui;

  /// Completes when the paywall should close.
  Future<PaywallResult> get done => _done.future;
  bool get busy => _busy;

  Map<String, Object?> _fields() => _core._fields(info, null);

  /// The page loaded and is visible.
  void onPresented() {
    if (_presented || _finished) return;
    _presented = true;
    _core.track('paywall_open', userId, _fields());
    _core.emit(PaywallPresented(info));
  }

  void _state(bool purchasing, [SessionError? error]) {
    sendState?.call({'type': 'state', 'purchasing': purchasing, if (error != null) 'error': errorText(error)});
  }

  static String errorText(SessionError e) => switch (e) {
        SessionError.purchaseFailed => 'Something went wrong. Please try again.',
        SessionError.purchasePending => 'Your purchase is still processing. It will unlock shortly.',
        SessionError.restoreNone => 'No active purchases were found for this account.',
      };

  /// A bridge message from the page. `open_url` is handled by the screen.
  Future<void> onMessage(BridgeMessage m) async {
    switch (m.type) {
      case 'ready':
        onPresented();
      case 'purchase':
        await purchase(m.productIdentifier);
      case 'restore':
        await restore();
      case 'close':
        dismiss();
    }
  }

  Future<void> purchase(String? productIdentifier) async {
    if (productIdentifier == null || productIdentifier.isEmpty || _busy || _finished || ui == null) return;
    _busy = true;
    _state(true);
    final cancel = _cancel = CancelToken();
    final r = await _core.purchase(productIdentifier, ui!, via: info, cancel: cancel);
    _busy = false;
    _cancel = null;
    if (_finished) return;
    switch (r.status) {
      case PurchaseStatus.purchased:
        _complete(PaywallResult.purchased);
      case PurchaseStatus.canceled:
        _state(false);
      case PurchaseStatus.pending:
        _state(false, SessionError.purchasePending);
      case PurchaseStatus.failed:
        _state(false, SessionError.purchaseFailed);
    }
  }

  Future<void> restore() async {
    if (_busy || _finished) return;
    _busy = true;
    _state(true);
    try {
      final c = await _core.restore(via: info);
      _busy = false;
      if (_finished) return;
      if (c.activeEntitlements.isNotEmpty) {
        _complete(PaywallResult.restored);
      } else {
        _state(false, SessionError.restoreNone);
      }
    } catch (e) {
      _busy = false;
      _core.log.warn('Restore failed: ${Api.toPublic(e).code}');
      if (!_finished) _state(false, SessionError.purchaseFailed);
    }
  }

  /// The customer closed the paywall (close button, back, "Not now").
  void dismiss() {
    _cancel?.cancel();
    _complete(PaywallResult.dismissed);
  }

  void _complete(PaywallResult r) {
    if (!_done.isCompleted) _done.complete(r);
  }

  void _finish(PaywallResult result, {required bool shown}) {
    if (_finished) return;
    _finished = true;
    _cancel?.cancel();
    if (_presented) {
      if (result == PaywallResult.dismissed) _core.track('paywall_decline', userId, _fields());
      _core.track('paywall_close', userId, _fields());
    }
    if (shown) _core.emit(PaywallDismissed(info, result));
  }
}
