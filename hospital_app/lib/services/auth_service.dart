import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_user.dart';
import 'api_client.dart';

/// Login, register, logout, and remembering the session on the phone.
class AuthService {
  AuthService._();

  static final AuthService instance = AuthService._();

  static const _tokenKey = 'auth_token';
  static const _userKey = 'auth_user';

  final ApiClient _api = ApiClient.instance;

  AppUser? currentUser;

  bool get isLoggedIn => currentUser != null;

  /// At app start: restores the saved login and checks it with the server.
  /// Returns null when the patient has to log in again.
  Future<AppUser?> restoreSession() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_tokenKey);
    final savedUser = prefs.getString(_userKey);

    if (token == null || savedUser == null) {
      return null;
    }

    _api.setToken(token);
    currentUser = AppUser.fromJson(jsonDecode(savedUser));

    try {
      final body = await _api.get('/api/auth/me');
      currentUser = AppUser.fromJson(body['patient']);
      await prefs.setString(_userKey, jsonEncode(currentUser!.toJson()));
    } on ApiException catch (e) {
      // 401/403: logged out, password changed or account disabled.
      // 0: server not reachable, so keep the saved login for now.
      if (e.statusCode == 401 || e.statusCode == 403) {
        await _clear();
      }
    }

    return currentUser;
  }

  Future<AppUser> login(String email, String password) async {
    final body = await _api.post('/api/auth/login', {
      'email': email.trim(),
      'password': password,
    });

    return _saveSession(body);
  }

  Future<AppUser> register({
    required String fullName,
    required String email,
    required String phone,
    required String password,
  }) async {
    final body = await _api.post('/api/patients/register', {
      'fullName': fullName.trim(),
      'email': email.trim(),
      'phone': phone.trim(),
      'password': password,
    });

    return _saveSession(body);
  }

  Future<void> logout() async {
    try {
      await _api.post('/api/auth/logout');
    } on ApiException {
      // Already logged out on the server, or offline: clear locally anyway.
    }

    await _clear();
  }

  Future<AppUser> _saveSession(Map<String, dynamic> body) async {
    final token = body['token'] as String;
    final user = AppUser.fromJson(body['patient']);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, token);
    await prefs.setString(_userKey, jsonEncode(user.toJson()));

    _api.setToken(token);
    currentUser = user;

    return user;
  }

  Future<void> _clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_userKey);

    _api.setToken(null);
    currentUser = null;
  }
}
