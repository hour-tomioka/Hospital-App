import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dotenv/dotenv.dart';
import 'package:http/http.dart' as http;

import 'package:hospital_api/services/password_hasher.dart';

/// An error answer from the CutLuy API, for example `quota_exceeded`.
class CutLuyException implements Exception {
  final int statusCode;
  final String code;
  final String message;

  const CutLuyException(this.statusCode, this.code, this.message);

  @override
  String toString() => 'CutLuy HTTP $statusCode [$code]: $message';
}

/// Client for the CutLuy KHQR payment API (https://cutluy.com/docs).
///
/// CutLuy payments are always in USD. A QR code is valid for about 5 minutes.
class CutLuyService {
  static const String defaultBaseUrl = 'https://cutluy.com/v1';
  static const String currency = 'USD';

  final String _apiKey;
  final String _webhookSecret;
  final String baseUrl;

  CutLuyService({
    required String apiKey,
    String webhookSecret = '',
    this.baseUrl = defaultBaseUrl,
  }) : _apiKey = apiKey,
       _webhookSecret = webhookSecret;

  /// Reads CUTLUY_API_KEY (required), CUTLUY_WEBHOOK_SECRET and
  /// CUTLUY_BASE_URL (both optional) from .env or the environment.
  factory CutLuyService.fromEnv() {
    final env = DotEnv(includePlatformEnvironment: true)..load();

    final apiKey = env['CUTLUY_API_KEY']?.trim() ?? '';

    if (apiKey.isEmpty) {
      throw StateError('CUTLUY_API_KEY is missing from .env');
    }

    var baseUrl = env['CUTLUY_BASE_URL']?.trim() ?? '';

    if (baseUrl.isEmpty) {
      baseUrl = defaultBaseUrl;
    }

    while (baseUrl.endsWith('/')) {
      baseUrl = baseUrl.substring(0, baseUrl.length - 1);
    }

    // Accept "https://cutluy.com" as well as "https://cutluy.com/v1".
    if (!baseUrl.endsWith('/v1')) {
      baseUrl = '$baseUrl/v1';
    }

    final parsed = Uri.tryParse(baseUrl);

    if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) {
      throw StateError(
        'CUTLUY_BASE_URL must be an https address, '
        'for example $defaultBaseUrl',
      );
    }

    return CutLuyService(
      apiKey: apiKey,
      webhookSecret: env['CUTLUY_WEBHOOK_SECRET']?.trim() ?? '',
      baseUrl: baseUrl,
    );
  }

  bool get hasWebhookSecret => _webhookSecret.isNotEmpty;

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_apiKey',
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  Map<String, dynamic> _read(http.Response response) {
    Object? decoded;

    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      decoded = null;
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }

      throw CutLuyException(
        response.statusCode,
        'invalid_response',
        'CutLuy returned an answer that is not a JSON object.',
      );
    }

    if (decoded is Map) {
      throw CutLuyException(
        response.statusCode,
        decoded['error']?.toString() ?? 'unknown_error',
        decoded['message']?.toString() ?? 'CutLuy rejected the request.',
      );
    }

    throw CutLuyException(
      response.statusCode,
      'unknown_error',
      'CutLuy rejected the request.',
    );
  }

  /// Create a payment and its KHQR. [amountUsd] is in US dollars.
  ///
  /// The answer contains `id`, `status`, `amount`, `currency`, `qr_string`,
  /// `checkout_url` and `expires_at`.
  Future<Map<String, dynamic>> createPayment({
    required double amountUsd,
    required String referenceId,
    Map<String, dynamic>? metadata,
  }) async {
    if (!amountUsd.isFinite || amountUsd < 0.01) {
      throw ArgumentError('Amount must be at least 0.01 USD.');
    }

    final body = <String, dynamic>{
      // CutLuy accepts at most 2 decimal places.
      'amount': double.parse(amountUsd.toStringAsFixed(2)),
      'reference_id': referenceId,
    };

    if (metadata != null) {
      body['metadata'] = metadata;
    }

    final response = await http
        .post(
          Uri.parse('$baseUrl/payments'),
          headers: _headers,
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));

    return _read(response);
  }

  /// Fetch a payment's current state straight from CutLuy.
  Future<Map<String, dynamic>> getPayment(String paymentId) async {
    final response = await http
        .get(
          Uri.parse('$baseUrl/payments/${Uri.encodeComponent(paymentId)}'),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 15));

    return _read(response);
  }

  /// A ready-made picture of the QR code that the app can show directly.
  String qrImageUrl(String qrString) {
    final origin = Uri.parse(baseUrl).origin;

    return '$origin/api/render/khqr/${Uri.encodeComponent(qrString)}.svg';
  }

  /// Checks the `X-CutLuy-Signature` header of a webhook.
  ///
  /// The header looks like `t=1720526591,v1=hex`. The signature is
  /// HMAC-SHA256 of "t.rawBody" using the webhook signing secret. It must be
  /// checked against the raw body exactly as it was received.
  bool verifyWebhookSignature({
    required String signatureHeader,
    required String rawBody,
  }) {
    if (_webhookSecret.isEmpty) {
      return false;
    }

    String? timestamp;
    String? signature;

    for (final part in signatureHeader.split(',')) {
      final separator = part.indexOf('=');

      if (separator <= 0) {
        continue;
      }

      final key = part.substring(0, separator).trim();
      final value = part.substring(separator + 1).trim();

      if (key == 't') {
        timestamp = value;
      } else if (key == 'v1') {
        signature = value;
      }
    }

    final seconds = int.tryParse(timestamp ?? '');

    if (seconds == null || signature == null || signature.isEmpty) {
      return false;
    }

    // Reject old deliveries so a captured webhook cannot be replayed later.
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

    if ((now - seconds).abs() > 300) {
      return false;
    }

    final expected = Hmac(
      sha256,
      utf8.encode(_webhookSecret),
    ).convert(utf8.encode('$timestamp.$rawBody')).toString();

    return constantTimeEquals(
      utf8.encode(signature.toLowerCase()),
      utf8.encode(expected),
    );
  }
}
