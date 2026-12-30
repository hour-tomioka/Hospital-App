import 'package:flutter/material.dart';

import 'config/api_config.dart';
import 'services/api_client.dart';

void main() {
  runApp(const HospitalApp());
}

class HospitalApp extends StatelessWidget {
  const HospitalApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Hospital App',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      home: const ConnectionTestScreen(),
    );
  }
}

/// Temporary: proves the app can talk to the Dart API.
class ConnectionTestScreen extends StatefulWidget {
  const ConnectionTestScreen({super.key});

  @override
  State<ConnectionTestScreen> createState() => _ConnectionTestScreenState();
}

class _ConnectionTestScreenState extends State<ConnectionTestScreen> {
  String _result = 'Press the button to test the connection.';
  bool _loading = false;

  Future<void> _test() async {
    setState(() => _loading = true);

    try {
      final body = await ApiClient.instance.get('/api/test');
      _result = 'Connected!\n${body['message']}';
    } on ApiException catch (e) {
      _result = 'Error: ${e.message}';
    } finally {
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('API connection test')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('API: ${ApiConfig.baseUrl}'),
              const SizedBox(height: 16),
              Text(_result, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _loading ? null : _test,
                child: _loading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Test connection'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
