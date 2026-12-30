import 'dart:convert';

// Material moved to package:material_ui after Flutter 3.47, which does not exist in the
// older versions this package still supports.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:getpayin_checkout_example/main.dart';
import 'package:getpayin_checkout_example/store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app is told a card by an id and its last four digits, and asks for it by that id.
void main() {
  testWidgets('asks the server to remove a card by its id', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.view.physicalSize = const Size(1080, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final revoked = <Map<String, Object?>>[];
    final client = MockClient((request) async {
      if (request.url.path == '/revoke') {
        revoked.add(jsonDecode(request.body) as Map<String, Object?>);

        return http.Response(
            jsonEncode(<String, Object?>{'success': true}), 200);
      }

      return http.Response(
        jsonEncode(<String, Object?>{
          'cards': <Object?>[
            <String, Object?>{
              'id': 'card-id-1',
              'brand': 'visa',
              'last4': '4242',
              'expiry_month': 12,
              'expiry_year': 2030,
            },
          ],
        }),
        200,
      );
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(ExampleApp(store: await DemoStore.open()));
      await tester.pump(const Duration(seconds: 1));

      await tester.ensureVisible(find.text('Remove'));
      await tester.tap(find.text('Remove'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Remove').last);
      await tester.pump(const Duration(seconds: 1));
    }, () => client);

    expect(revoked, hasLength(1));
    expect(revoked.single, <String, Object?>{'card_id': 'card-id-1'});
  });
}
