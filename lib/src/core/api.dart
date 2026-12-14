// Minimal client for the TollWall SDK API (/v1/sdk/*). Pure Dart over package:http.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models.dart';

const sdkVersion = '0.2.0';

/// A request that got no answer (offline, DNS, timeout).
class NetworkError implements Exception {
  const NetworkError(this.timeout);
  final bool timeout;
  @override
  String toString() => timeout ? 'NetworkError(timeout)' : 'NetworkError';
}

/// A non-2xx answer.
class ApiError implements Exception {
  const ApiError(this.status, this.code, this.message);
  final int status;
  final String code;
  final String message;

  bool get isSignatureError => code == codeSignatureInvalid || code == codeSignatureRequired;

  /// A 4xx that a retry would not fix.
  bool get isFinal => status >= 400 && status < 500 && status != 429;

  static const codeSignatureInvalid = 'invalid_user_signature';
  static const codeSignatureRequired = 'user_signature_required';

  @override
  String toString() => 'ApiError($status, $code)';
}

class ConfigResponse {
  const ConfigResponse(this.notModified, this.body, this.etag);
  final bool notModified;
  final String? body;
  final String? etag;
}

class Api {
  Api(this._http, this.baseUrl, this.apiKey, this.clientHeaders, this.timeout);

  final http.Client _http;
  final String baseUrl;
  final String apiKey;
  final Map<String, String> clientHeaders;
  final Duration timeout;

  Future<http.Response> _send(String method, String path, {Object? body, String? signature, String? etag}) async {
    final headers = <String, String>{
      'Authorization': 'Bearer $apiKey',
      'Accept': 'application/json',
      'X-Tollwall-Sdk-Version': sdkVersion,
      ...clientHeaders,
    };
    if (body != null) headers['Content-Type'] = 'application/json';
    if (signature != null) headers['X-Tollwall-User-Signature'] = signature;
    if (etag != null) headers['If-None-Match'] = etag;
    final req = http.Request(method, Uri.parse('$baseUrl/v1/sdk$path'))..headers.addAll(headers);
    if (body != null) req.body = jsonEncode(body);
    http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(timeout)).timeout(timeout);
    } on TimeoutException {
      throw const NetworkError(true);
    } on ApiError {
      rethrow;
    } catch (_) {
      throw const NetworkError(false);
    }
    if (res.statusCode == 304 || (res.statusCode >= 200 && res.statusCode < 300)) return res;
    var code = 'http_${res.statusCode}';
    var message = 'TollWall request failed (${res.statusCode})';
    try {
      final j = jsonDecode(res.body);
      if (j is Map && j['error'] is Map) {
        final e = j['error'] as Map;
        if (e['code'] is String) code = e['code'] as String;
        if (e['message'] is String) message = e['message'] as String;
      }
    } catch (_) {/* not JSON */}
    throw ApiError(res.statusCode, code, message);
  }

  Map<String, Object?> _json(http.Response res) {
    final j = jsonDecode(res.body);
    if (j is Map) return j.cast<String, Object?>();
    throw ApiError(res.statusCode, 'internal', 'Unexpected response');
  }

  static String _id(String appUserId) => Uri.encodeComponent(appUserId);

  Future<ConfigResponse> config(String? etag) async {
    final res = await _send('GET', '/config', etag: etag);
    if (res.statusCode == 304) return ConfigResponse(true, null, etag);
    return ConfigResponse(false, res.body, res.headers['etag']);
  }

  Future<String> customer(String appUserId, String? signature) async =>
      (await _send('GET', '/customers/${_id(appUserId)}', signature: signature)).body;

  Future<String> identify(String appUserId, String? anonymousId, Map<String, Object?> attributes, String? signature) async {
    final body = <String, Object?>{'app_user_id': appUserId};
    if (anonymousId != null) body['anonymous_id'] = anonymousId;
    if (attributes.isNotEmpty) body['attributes'] = attributes;
    return (await _send('POST', '/identify', body: body, signature: signature)).body;
  }

  Future<String> setAttributes(String appUserId, Map<String, Object?> attributes, String? signature) async =>
      (await _send('POST', '/customers/${_id(appUserId)}/attributes', body: {'attributes': attributes}, signature: signature)).body;

  Future<Map<String, Object?>> checkout(Map<String, Object?> body, String? signature) async =>
      _json(await _send('POST', '/checkout', body: body, signature: signature));

  Future<String> testPurchase(String appUserId, String token, String outcome, String? signature) async =>
      (await _send('POST', '/purchases/test', body: {'app_user_id': appUserId, 'token': token, 'outcome': outcome}, signature: signature)).body;

  Future<String> receipt(Map<String, Object?> body, String? signature) async =>
      (await _send('POST', '/receipts', body: body, signature: signature)).body;

  Future<String> restore(String appUserId, String? signature) async =>
      (await _send('POST', '/restore', body: {'app_user_id': appUserId}, signature: signature)).body;

  Future<Map<String, Object?>> manageSession(String appUserId, String? signature) async =>
      _json(await _send('POST', '/customers/${_id(appUserId)}/manage-session', body: <String, Object?>{}, signature: signature));

  Future<void> events(String appUserId, List<Map<String, Object?>> events, String? signature) async {
    await _send('POST', '/events', body: {'app_user_id': appUserId, 'events': events}, signature: signature);
  }

  static TollwallException toPublic(Object error) {
    if (error is TollwallException) return error;
    if (error is ApiError) {
      if (error.code == ApiError.codeSignatureRequired) {
        return TollwallUserSignatureException(error.code,
            'TollWall needs a user signature for this customer. Pass userSignature to Tollwall.identify() or set TollwallOptions.userSignatureProvider; compute it on your server, never in the app.',
            status: error.status);
      }
      if (error.code == ApiError.codeSignatureInvalid) {
        return TollwallUserSignatureException(error.code,
            'TollWall rejected the user signature of this customer. It must be hex(HMAC-SHA256(signing secret, appUserId)), computed on your server for exactly this id and environment.',
            status: error.status);
      }
      return TollwallException(error.code, error.message, status: error.status);
    }
    if (error is NetworkError) {
      return TollwallException(error.timeout ? 'timeout' : 'network', 'TollWall could not be reached');
    }
    return TollwallException('internal', '$error');
  }
}
