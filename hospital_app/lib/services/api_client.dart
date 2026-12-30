import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config/api_config.dart';

/// An error answer from the API, or no answer at all.
/// [statusCode] is 0 when the server could not be reached.
class ApiException implements Exception {
  final int statusCode;
  final String message;
  final Map<String, dynamic> body;

  ApiException(this.statusCode, this.message, [this.body = const {}]);

  @override
  String toString() => message;
}

/// Sends every request to the API, adds the login token, and turns
/// error answers into [ApiException] with the server's message.
class ApiClient {
  ApiClient._();

  static final ApiClient instance = ApiClient._();

  String? _token;

  /// Called when a logged-in request gets 401 (token expired or logged out),
  /// so the app can go back to the login screen.
  void Function()? onUnauthorized;

  void setToken(String? token) => _token = token;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    if (_token != null) 'Authorization': 'Bearer $_token',
  };

  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('${ApiConfig.baseUrl}$path');

    return query == null || query.isEmpty
        ? uri
        : uri.replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> get(String path, {Map<String, String>? query}) {
    return _send(() => http.get(_uri(path, query), headers: _headers));
  }

  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) {
    return _send(
      () => http.post(
        _uri(path),
        headers: _headers,
        body: jsonEncode(body ?? {}),
      ),
    );
  }

  Future<Map<String, dynamic>> patch(
    String path, [
    Map<String, dynamic>? body,
  ]) {
    return _send(
      () => http.patch(
        _uri(path),
        headers: _headers,
        body: jsonEncode(body ?? {}),
      ),
    );
  }

  Future<Map<String, dynamic>> delete(String path) {
    return _send(() => http.delete(_uri(path), headers: _headers));
  }

  Future<Map<String, dynamic>> _send(
    Future<http.Response> Function() request,
  ) async {
    final http.Response response;

    try {
      response = await request().timeout(ApiConfig.timeout);
    } on TimeoutException {
      throw ApiException(
        0,
        'The server took too long to answer. Check that the API is running.',
      );
    } on http.ClientException {
      throw ApiException(
        0,
        'Cannot reach the server at ${ApiConfig.baseUrl}. Is the API running?',
      );
    }

    var body = <String, dynamic>{};

    if (response.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        body = decoded is Map<String, dynamic> ? decoded : {'data': decoded};
      } on FormatException {
        body = {'message': response.body};
      }
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return body;
    }

    if (response.statusCode == 401 && _token != null) {
      onUnauthorized?.call();
    }

    throw ApiException(
      response.statusCode,
      body['message']?.toString() ?? 'Request failed (${response.statusCode}).',
      body,
    );
  }
}
