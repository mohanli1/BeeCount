import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:beecount/models/feature_highlight.dart';
import 'package:beecount/providers/feature_highlight_providers.dart';

/// 新功能红点的判定逻辑。
///
/// 这套东西错了不会崩、也不会报错,只会「该亮的没亮」或者更糟 ——
/// 「所有人满屏红点」。所以判定规则全部在这里钉死。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const catalog = [
    FeatureHighlight(id: 'a', anchors: ['tab', 'x', 'leaf_a']),
    FeatureHighlight(id: 'b', anchors: ['tab', 'leaf_b']),
  ];

  group('亮不亮只看点没点过', () {
    test('没点过的都算未读', () {
      expect(unreadFrom(const {}, catalog: catalog), {'a', 'b'});
    });

    test('点过的不再算', () {
      expect(unreadFrom({'a'}, catalog: catalog), {'b'});
    });

    test('全点过就空了', () {
      expect(unreadFrom({'a', 'b'}, catalog: catalog), isEmpty);
    });

    test('已读里有清单外的陈年 id,不影响判定', () {
      // 功能过气后会从清单里删掉,但已读记录留在 prefs 里 —— 属于无害垃圾
      expect(unreadFrom({'a', 'removed_long_ago'}, catalog: catalog), {'b'});
    });
  });

  group('红点显示在路径的每一级', () {
    test('路径上任意一级都亮,不只是叶子', () {
      expect(anchorHasUnread('tab', {'a'}, catalog: catalog), isTrue);
      expect(anchorHasUnread('x', {'a'}, catalog: catalog), isTrue);
      expect(anchorHasUnread('leaf_a', {'a'}, catalog: catalog), isTrue);
    });

    test('不在路径上的锚点不亮', () {
      expect(anchorHasUnread('leaf_b', {'a'}, catalog: catalog), isFalse);
    });

    test('已读的不亮', () {
      expect(anchorHasUnread('tab', const {}, catalog: catalog), isFalse);
    });

    test('共享的上级锚点:只要还有一个没读就继续亮', () {
      // tab 同时是 a 和 b 的入口,读完 a 之后 tab 仍要为 b 亮着
      expect(anchorHasUnread('tab', {'b'}, catalog: catalog), isTrue);
    });
  });

  group('只有叶子锚点消费红点', () {
    test('走到叶子才算看到', () {
      expect(featuresConsumedBy('leaf_a', catalog: catalog), {'a'});
    });

    test('路过中间层级不消费 —— 否则红点还没把人指到位就熄了', () {
      expect(featuresConsumedBy('x', catalog: catalog), isEmpty);
      expect(featuresConsumedBy('tab', catalog: catalog), isEmpty);
    });

    test('一个叶子挂多个功能时一起消费', () {
      const shared = [
        FeatureHighlight(id: 'p', anchors: ['t', 'same']),
        FeatureHighlight(id: 'q', anchors: ['t', 'same']),
      ];
      expect(featuresConsumedBy('same', catalog: shared), {'p', 'q'});
    });
  });

  group('首次启动的两种人', () {
    // 逻辑在 featureHighlightInitProvider 里,这里守住它依赖的那条语义:
    // 预标记 = 把清单全量塞进已读 → 未读为空 → 一个红点都不亮。
    test('全新安装:清单预置为已读 → 不亮', () {
      final seed = {for (final f in catalog) f.id};
      expect(unreadFrom(seed, catalog: catalog), isEmpty);
    });

    test('老用户升级:什么都不预置 → 全亮', () {
      expect(unreadFrom(const {}, catalog: catalog), {'a', 'b'});
    });
  });

  group('真实清单的自检', () {
    test('id 唯一', () {
      final ids = kFeatureHighlights.map((f) => f.id).toList();
      expect(ids.toSet().length, ids.length, reason: 'id 重复会导致已读状态互相覆盖');
    });

    test('每条都有非空路径', () {
      for (final f in kFeatureHighlights) {
        expect(f.anchors, isNotEmpty, reason: '${f.id} 没有入口路径,红点无处可挂');
      }
    });

    test('清单别攒成历史档案', () {
      // 从很老版本升上来的用户会一次性看到清单里所有条目,超过几条就是噪音。
      // 触发这条时该做的是把过气的功能摘掉,而不是改大这个数。
      expect(kFeatureHighlights.length, lessThanOrEqualTo(5),
          reason: '清单只放最近在推的功能,发布几个版本后就该删');
    });
  });

  group('皮肤功能开关:关闭时皮肤专属红点不算未读', () {
    const skinIds = {'anniversary_skins', 'skin_animation_toggle'};
    const anchors = ['tab_mine', 'personalize', 'header_skin'];

    test('关闭:真实清单剔除两个皮肤条目', () {
      final active = activeFeatureHighlights(skinsEnabled: false);
      expect(active.map((f) => f.id).toSet().intersection(skinIds), isEmpty);
    });

    test('开启:真实清单原样保留两个皮肤条目', () {
      final active = activeFeatureHighlights(skinsEnabled: true);
      expect(active, kFeatureHighlights);
      expect(active.map((f) => f.id).toSet(), containsAll(skinIds));
    });

    test('关闭:老用户已读里没有皮肤 id 也不算未读', () {
      // 老用户从带红点的版本升上来,prefs 里可能一条皮肤已读都没有。
      final active = activeFeatureHighlights(skinsEnabled: false);
      expect(unreadFrom(const {}, catalog: active), isEmpty);
      expect(unreadFrom({'legacy_id'}, catalog: active), isEmpty);
      expect(unreadFrom({'legacy_id', ...skinIds}, catalog: active), isEmpty);
    });

    test('关闭:我的页/外观设置页/我的 tab 都不亮', () {
      final active = activeFeatureHighlights(skinsEnabled: false);
      final unread = unreadFrom(const {}, catalog: active);
      for (final anchor in anchors) {
        expect(anchorHasUnread(anchor, unread, catalog: active), isFalse,
            reason: '关闭皮肤时 $anchor 不应亮红点');
      }
    });

    test('开启:未读与三级路径照旧,走到叶子才熄灭', () {
      final active = activeFeatureHighlights(skinsEnabled: true);
      var unread = unreadFrom(const {}, catalog: active);
      expect(unread, skinIds);
      for (final anchor in anchors) {
        expect(anchorHasUnread(anchor, unread, catalog: active), isTrue);
      }

      // 走进外观设置页:skin_animation_toggle 的叶子到了,但 anniversary_skins
      // 还要继续指到皮肤页,所以路径上的红点仍亮着。
      unread =
          unread.difference(featuresConsumedBy('personalize', catalog: active));
      expect(unread, {'anniversary_skins'});
      expect(anchorHasUnread('tab_mine', unread, catalog: active), isTrue);
      expect(anchorHasUnread('personalize', unread, catalog: active), isTrue);
      expect(anchorHasUnread('header_skin', unread, catalog: active), isTrue);

      // 走进皮肤页:整条链熄灭。
      unread =
          unread.difference(featuresConsumedBy('header_skin', catalog: active));
      expect(unread, isEmpty);
      for (final anchor in anchors) {
        expect(anchorHasUnread(anchor, unread, catalog: active), isFalse);
      }
    });

    test('关闭:非皮肤条目照常保留并亮红点', () {
      const mixed = [
        FeatureHighlight(
            id: 'anniversary_skins',
            anchors: ['tab_mine', 'personalize', 'header_skin'],
            skinsOnly: true),
        FeatureHighlight(
            id: 'ordinary', anchors: ['tab_mine', 'ordinary_leaf']),
      ];
      final active =
          activeFeatureHighlights(skinsEnabled: false, catalog: mixed);
      expect(active.map((f) => f.id), ['ordinary']);
      final unread = unreadFrom(const {}, catalog: active);
      expect(unread, {'ordinary'});
      expect(anchorHasUnread('tab_mine', unread, catalog: active), isTrue);
      expect(anchorHasUnread('header_skin', unread, catalog: active), isFalse);
      expect(
          featuresConsumedBy('ordinary_leaf', catalog: active), {'ordinary'});
    });

    test('默认开关跟随构建期 BEECOUNT_SKINS_ENABLED', () {
      final ids = activeFeatureHighlights().map((f) => f.id).toSet();
      expect(ids.contains('anniversary_skins'), kHeaderSkinsFeatureAvailable);
      expect(
          ids.contains('skin_animation_toggle'), kHeaderSkinsFeatureAvailable);
      // 判定函数不显式传 catalog 时也遵守同一个开关。
      expect(unreadFrom(const {}).contains('anniversary_skins'),
          kHeaderSkinsFeatureAvailable);
      expect(anchorHasUnread('header_skin', {'anniversary_skins'}),
          kHeaderSkinsFeatureAvailable);
      expect(featuresConsumedBy('header_skin').contains('anniversary_skins'),
          kHeaderSkinsFeatureAvailable);
    });

    test('真实清单里两个皮肤条目都标了 skinsOnly', () {
      for (final id in skinIds) {
        final f = kFeatureHighlights.singleWhere((f) => f.id == id);
        expect(f.skinsOnly, isTrue, reason: '$id 必须标 skinsOnly,否则关闭皮肤时还会亮');
      }
    });
  });

  group('启动初始化:未读集合只包含当前可用的功能', () {
    test('老用户(prefs 无皮肤已读记录):关闭皮肤不亮,开启照旧亮', () async {
      SharedPreferences.setMockInitialValues({
        'welcome_shown': true,
        'featureHighlight.seen': <String>['legacy_id'],
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await container.read(featureHighlightInitProvider.future);

      final unread = container.read(unreadFeaturesProvider);
      expect(
          unread.contains('anniversary_skins'), kHeaderSkinsFeatureAvailable);
      expect(unread.contains('skin_animation_toggle'),
          kHeaderSkinsFeatureAvailable);
      for (final anchor in ['tab_mine', 'personalize', 'header_skin']) {
        expect(container.read(anchorHasUnreadProvider(anchor)),
            kHeaderSkinsFeatureAvailable,
            reason: '$anchor 是否亮红点应与皮肤开关一致');
      }
    });

    test('全新安装:任何构建下都不亮', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await container.read(featureHighlightInitProvider.future);

      expect(container.read(unreadFeaturesProvider), isEmpty);
      for (final anchor in ['tab_mine', 'personalize', 'header_skin']) {
        expect(container.read(anchorHasUnreadProvider(anchor)), isFalse);
      }
    });

    test('老用户升级(无 seen 记录):开启皮肤全亮,关闭皮肤不亮', () async {
      SharedPreferences.setMockInitialValues({'welcome_shown': true});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await container.read(featureHighlightInitProvider.future);

      final unread = container.read(unreadFeaturesProvider);
      if (kHeaderSkinsFeatureAvailable) {
        expect(unread, {'anniversary_skins', 'skin_animation_toggle'});
        expect(container.read(anchorHasUnreadProvider('tab_mine')), isTrue);
        expect(container.read(anchorHasUnreadProvider('personalize')), isTrue);
        expect(container.read(anchorHasUnreadProvider('header_skin')), isTrue);
      } else {
        expect(unread, isEmpty);
        expect(container.read(anchorHasUnreadProvider('tab_mine')), isFalse);
        expect(container.read(anchorHasUnreadProvider('personalize')), isFalse);
        expect(container.read(anchorHasUnreadProvider('header_skin')), isFalse);
      }
    });
  });
}
