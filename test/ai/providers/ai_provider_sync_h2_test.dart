import 'dart:convert';

import 'package:beecount/ai/providers/ai_provider_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// H-2：AI API Key 不得明文同步上云；云端旧明文 Key 不回写本地。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('H-2：snapshotForSync 剔除 apiKey', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await AIProviderManager.addProvider(
      name: '我的DeepSeek',
      apiKey: 'sk-secret-123',
      baseUrl: 'https://api.deepseek.com',
      textModel: 'deepseek-chat',
    );
    final snapshot = await AIProviderManager.snapshotForSync();
    final providers = (snapshot['providers'] as List).cast<Map>();
    expect(providers.any((m) => m.containsKey('apiKey')), isFalse);
    expect(jsonEncode(snapshot).contains('sk-secret-123'), isFalse);
    expect(providers.any((m) => m['id'] == p.id), isTrue);
  });

  test('H-2：applyFromServer 丢弃云端 apiKey，保留本机 key 与其它配置', () async {
    SharedPreferences.setMockInitialValues({});
    final local = await AIProviderManager.addProvider(
      name: '本地',
      apiKey: 'sk-local-keep',
      baseUrl: 'https://api.deepseek.com',
    );
    await AIProviderManager.applyFromServer({
      'providers': [
        {
          'id': local.id,
          'name': '云端改名',
          'isBuiltIn': false,
          'apiKey': 'sk-cloud-leak',
          'baseUrl': 'https://api.deepseek.com',
          'textModel': 'm',
          'visionModel': '',
          'audioModel': '',
          'createdAt': DateTime(2026, 1, 1).toIso8601String(),
        },
        {
          'id': 'other_provider',
          'name': '另一台机器的',
          'isBuiltIn': false,
          'apiKey': 'sk-cloud-other-leak',
          'baseUrl': 'https://x.example',
          'textModel': '',
          'visionModel': '',
          'audioModel': '',
          'createdAt': DateTime(2026, 1, 1).toIso8601String(),
        },
      ],
    });
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ai_providers_v2')!;
    expect(raw.contains('sk-cloud-leak'), isFalse);
    expect(raw.contains('sk-cloud-other-leak'), isFalse);
    final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    final mine = list.firstWhere((m) => m['id'] == local.id);
    expect(mine['apiKey'], 'sk-local-keep');
    expect(mine['name'], '云端改名');
    final other = list.firstWhere((m) => m['id'] == 'other_provider');
    expect((other['apiKey'] as String?) ?? '', isEmpty);
  });
}
