import 'package:flutter_test/flutter_test.dart';

import 'package:hospital_app/main.dart';

void main() {
  testWidgets('App opens on the connection test screen', (tester) async {
    await tester.pumpWidget(const HospitalApp());

    expect(find.text('API connection test'), findsOneWidget);
    expect(find.text('Test connection'), findsOneWidget);
  });
}
