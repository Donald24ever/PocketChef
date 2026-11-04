import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketchef_ai/app/app.dart';

void main() {
  Future<void> boot(
    WidgetTester tester, {
    Map<String, Object> seed = const {'onboarded': true, 'authed': true},
  }) async {
    SharedPreferences.setMockInitialValues(seed);
    await tester.pumpWidget(const ProviderScope(child: PocketChefApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> openProfile(WidgetTester tester) async {
    await tester.tap(find.text('Profile').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('home shows the heading and scan CTA above the fold',
      (tester) async {
    await boot(tester);

    expect(find.text('What’s in your kitchen today?'), findsOneWidget);
    expect(
      find.textContaining('Take a photo of your ingredients'),
      findsOneWidget,
    );
    expect(find.text('Scan ingredients'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('authed profile shows account info, counts and actions',
      (tester) async {
    await boot(
      tester,
      seed: {
        'onboarded': true,
        'authed': true,
        'name': 'Ada Obi',
        'email': 'ada@example.com',
        'provider': 'google',
      },
    );
    await openProfile(tester);

    expect(find.text('Ada Obi'), findsOneWidget);
    expect(find.text('ada@example.com'), findsOneWidget);
    expect(find.text('Saved recipes'), findsOneWidget);
    expect(find.text('Favourite meals'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('Switch account'),
      find.byType(ListView),
      const Offset(0, -240),
    );
    await tester.pump();
    expect(find.text('Switch account'), findsOneWidget);
    expect(find.text('Delete account'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('Sign out'),
      find.byType(ListView),
      const Offset(0, -240),
    );
    await tester.pump();
    expect(find.text('Sign out'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('guest profile keeps guest-only actions', (tester) async {
    await boot(
      tester,
      seed: {
        'onboarded': true,
        'authed': true,
        'name': 'Guest chef',
        'provider': 'guest',
      },
    );
    await openProfile(tester);

    expect(find.text('Saved recipes'), findsOneWidget);
    expect(find.text('Switch account'), findsNothing);
    expect(find.text('Delete account'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}