import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pocketchef_ai/data/models/plan_preferences.dart';
import 'package:pocketchef_ai/data/services/auto_plan_service.dart';
import 'package:pocketchef_ai/data/services/gemini_service.dart';

class _ScriptedGemini extends GeminiService {
  _ScriptedGemini(this._reply)
    : super(
        configured: true,
        client: MockClient((_) async => http.Response('unused', 500)),
      );

  final String _reply;

  @override
  Future<String> generateMealPlan({required String prompt}) async => _reply;
}

void main() {
  String aiReply({required int minutes, required String name}) => jsonEncode({
    'recipes': [
      {
        'title': name,
        'blurb': 'A quick family meal',
        'cuisine': 'International',
        'region': '',
        'category': 'Dinner',
        'minutes': minutes,
        'prepMinutes': 5,
        'calories': 500,
        'servings': 4,
        'difficulty': 'easy',
        'rating': 4.6,
        'ratingCount': 120,
        'diets': [],
        'costPerServing': 3.0,
        'ingredients': [
          {'name': 'rice', 'aisle': 'Pantry', 'amount': 200, 'unit': 'g'},
          {'name': 'egg', 'aisle': 'Dairy & eggs', 'amount': 2, 'unit': ''},
          {'name': 'onion', 'aisle': 'Produce', 'amount': 1, 'unit': ''},
          {'name': 'oil', 'aisle': 'Condiments', 'amount': 1, 'unit': 'tbsp'},
        ],
        'steps': [
          {'text': 'Prep', 'minutes': 5},
          {'text': 'Cook', 'minutes': 10},
          {'text': 'Serve', 'minutes': 2},
        ],
        'chefNote': '',
      },
    ],
  });

  test('an AI recipe that breaks the time limit is rejected', () async {
    final service = AutoPlanService(
      gemini: _ScriptedGemini(aiReply(minutes: 90, name: 'Too slow')),
    );
    final prefs = const PlanPreferences(maxMinutes: 20);

    final result = await service.generate(
      prefs: prefs,
      pool: const [],
      freeDays: const [0],
    );

    expect(result.source, 'local');
    expect(result.recipes, isEmpty);
    expect(result.picks, isEmpty);
  });

  test('an AI recipe within the limit is scheduled', () async {
    final service = AutoPlanService(
      gemini: _ScriptedGemini(aiReply(minutes: 18, name: 'Quick egg rice')),
    );
    final prefs = const PlanPreferences(maxMinutes: 20, people: 3);

    final result = await service.generate(
      prefs: prefs,
      pool: const [],
      freeDays: const [0],
    );

    expect(result.source, 'ai');
    expect(result.recipes.single.title, 'Quick egg rice');
    expect(result.recipes.single.servings, 3);
    expect(result.picks.single.day, 0);
  });
}
