/// Where the app finds your Dart API.
///
/// - Android emulator: http://10.0.2.2:8080  (10.0.2.2 means "the Mac")
/// - Real phone:       http://<your Mac's Wi-Fi IP>:8080
/// - Chrome:           http://localhost:8080  (needs CORS on the API)
///
/// Change it without editing code:
///   flutter run --dart-define=API_URL=http://192.168.1.20:8080
class ApiConfig {
  static const String baseUrl = String.fromEnvironment(
    'API_URL',
    defaultValue: 'http://10.0.2.2:8080',
  );

  static const Duration timeout = Duration(seconds: 20);
}
