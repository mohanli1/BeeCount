import '../../data/db.dart';

/// 智能分类匹配服务 - 根据商家名称或文本内容匹配分类
class CategoryMatcher {
  static final _han = RegExp(r'\p{Script=Han}+', unicode: true);
  static final _words =
      RegExp(r'(?:(?!\p{Script=Han})[\p{L}\p{M}\p{N}])+', unicode: true);
  static final _spaces = RegExp(r'\s+');
  static final _separators = RegExp(r'[\s\p{P}]+', unicode: true);
  static const _neutral = {
    '其他',
    '其它',
    '杂项',
    '雜項',
    'other',
    'others',
    'misc',
    'miscellaneous',
    'その他',
    '기타',
    'другое',
  };
  static const _genericClues = {
    '支出',
    '收入',
    '金额',
    '金額',
    '费用',
    '費用',
    '消费',
    '消費',
    '账单',
    '帳單',
    'the',
    'and',
    'for',
    'bill',
    'paid',
    'payment',
    'expense',
    'income',
    'cost',
  };

  /// Refine a parent match when the text identifies one of its children.
  static Category? matchChild({
    required String parent,
    required List<Category> children,
    required String note,
    String? sourceText,
  }) {
    if (children.isEmpty) return null;
    final parentKey = parent.toLowerCase().replaceAll(_separators, '');
    bool isNeutral(Category child) {
      final key = child.name.toLowerCase().replaceAll(_separators, '');
      return _neutral.any(
          (n) => key == n || key == '$parentKey$n' || key == '$n$parentKey');
    }

    final specific = children.where((c) => !isNeutral(c)).toList();
    // Pad whole alphabetic words so "tea" cannot match "steak" or "teapot".
    String phrase(String value) => value
        .toLowerCase()
        .replaceAllMapped(_words, (m) => ' ${m[0]} ')
        .replaceAll(_spaces, ' ');
    final text = [note, if (sourceText != null) sourceText]
        .where((s) => s.trim().isNotEmpty)
        .map((s) => phrase(s.trim()))
        .toList();
    bool named(Category c) {
      final name = phrase(c.name.trim());
      if (name.trim().runes.length < 2) {
        return text.any((s) => s.trim() == name.trim());
      }
      return text.any((s) => s.contains(name));
    }

    final namedChildren = specific.where(named).toList();
    if (namedChildren.length == 1) return namedChildren.single;
    if (namedChildren.length > 1) {
      // When one complete name contains another (e.g. 咖啡 / 手冲咖啡),
      // prefer the explicitly named subtype. Distinct named siblings remain
      // ambiguous, regardless of which name happens to be longer.
      final mostSpecific = namedChildren.where((child) {
        final label = phrase(child.name.trim());
        return namedChildren.where((other) => other != child).every((other) {
          final shorter = phrase(other.name.trim());
          return label.contains(shorter) &&
              text.every((s) => !s.replaceAll(label, ' ').contains(shorter));
        });
      }).toList();
      if (mostSpecific.length == 1) return mostSpecific.single;
    }
    if (namedChildren.isEmpty) {
      // A whole word or a compound's final Han characters can describe the
      // purchase. Shared clues, e.g. 午餐 in two lunch categories, do not pick
      // either sibling. A longer, distinguishing clue can resolve the tie.
      final owners = <String, Set<Category>>{};
      for (final child in specific) {
        final name = child.name.toLowerCase();
        void consider(String clue, String needle) {
          if (parentKey.contains(clue) || _genericClues.contains(clue)) return;
          if (text.any((s) => s.contains(needle))) {
            (owners[clue] ??= {}).add(child);
          }
        }

        for (final word in _words.allMatches(name)) {
          final clue = word[0]!;
          if (clue.runes.length >= 3) consider(clue, ' $clue ');
        }
        for (final clue in _categoryKeywords[parent] ?? const <String>[]) {
          if (_han.hasMatch(clue) &&
              clue.runes.length >= 2 &&
              name.contains(clue)) {
            consider(clue, clue);
          }
        }
        for (final part in _han.allMatches(name)) {
          final chars = part[0]!.runes.toList();
          for (var length = 2;
              length <= chars.length && length <= 8;
              length++) {
            final clue =
                String.fromCharCodes(chars.skip(chars.length - length));
            consider(clue, clue);
          }
        }
      }
      final candidates = {
        for (final group in owners.values)
          if (group.length == 1) group.single
      };
      if (candidates.length == 1) return candidates.single;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 餐饮时段（纯本地分类，不依赖提示词）
  // ---------------------------------------------------------------------------

  /// 餐饮时段关键词：早餐 / 午餐 / 晚餐 / 夜宵。
  static const Map<String, List<String>> _mealAliases = {
    'breakfast': ['早餐', '早饭', '早飯', '早点', '早點', 'breakfast'],
    'lunch': ['午餐', '午饭', '午飯', 'lunch'],
    'dinner': ['晚餐', '晚饭', '晚飯', 'dinner'],
    'lateNight': ['夜宵', '宵夜', '夜餐', 'late night', 'midnight snack'],
  };

  /// 餐饮下不按时间重分的具体子类（饮品、买菜、外卖平台等）。
  static const List<String> _mealExcludedKeywords = [
    '咖啡', '奶茶', '饮品', '飲品', '饮料', '飲料', '买菜', '買菜',
    '生鲜', '生鮮', '水果', '零食', '外卖', '外賣', '美团', '美團',
    '饿了么', '餓了麼', '京东', '京東', '超市', '便利店', '酒水', '烟酒',
  ];

  /// 纯本地餐饮时段分类。
  ///
  /// 仅当 [resolved] 属于「餐饮」分类族，且账本在该大类下有二级子类时生效：
  /// - 一级餐饮（如「餐饮」）或餐饮下的通用子类（美食/餐厅/正餐等）；
  /// - 餐饮下已有的早餐/午餐/晚餐/夜宵一律按 [occurredAt] 重算；
  /// - 咖啡/奶茶/饮品/买菜/外卖平台等具体子类保持原样，返回 null。
  ///
  /// 时段（24 小时制，与产品口径一致）：
  /// 05:00-08:29 早餐｜08:30-15:59 午餐｜16:00-21:29 晚餐｜21:30-04:59 夜宵。
  /// 账本没有对应餐次子类：21:30 之后兜底到晚餐，凌晨 00:00-04:59 不猜；
  /// 同一餐次在账本里有多个候选（工作午餐/周末午餐）时不猜。
  static Category? matchDiningMealByTime({
    required List<Category> categories,
    required Category? resolved,
    required DateTime? occurredAt,
  }) {
    if (resolved == null || occurredAt == null) return null;

    Category? parent;
    if (resolved.level == 1) {
      parent = resolved;
    } else {
      for (final c in categories) {
        if (c.id == resolved.parentId) {
          parent = c;
          break;
        }
      }
    }
    if (parent == null) return null;
    final parentKey = parent.name.trim().toLowerCase();
    if (!parentKey.contains('餐') &&
        !parentKey.contains('dining') &&
        !parentKey.contains('food')) {
      return null;
    }

    // 餐饮下明确指向具体品类的子类（咖啡/奶茶/外卖等）不改。
    if (resolved.level != 1) {
      final rn = resolved.name.trim().toLowerCase();
      if (_mealExcludedKeywords.any(rn.contains)) return null;
    }

    final children =
        categories.where((c) => c.parentId == parent!.id).toList();
    if (children.isEmpty) return null;

    final minutes = occurredAt.hour * 60 + occurredAt.minute;
    final String slot;
    if (minutes >= 300 && minutes < 510) {
      slot = 'breakfast';
    } else if (minutes >= 510 && minutes < 960) {
      slot = 'lunch';
    } else if (minutes >= 960 && minutes < 1290) {
      slot = 'dinner';
    } else {
      slot = 'lateNight';
    }

    Category? pick(String key) {
      final aliases = _mealAliases[key]!;
      final matches = children.where((c) {
        final name = c.name.trim().toLowerCase().replaceAll(_separators, '');
        return aliases.any((alias) {
          final needle = alias.toLowerCase().replaceAll(_separators, '');
          return name == needle || name.contains(needle);
        });
      }).toList();
      return matches.length == 1 ? matches.single : null;
    }

    final direct = pick(slot);
    if (direct != null) return direct;
    if (slot == 'lateNight' && minutes >= 1290) return pick('dinner');
    return null;
  }

  // 分类关键词映射
  static const Map<String, List<String>> _categoryKeywords = {
    // 餐饮
    '餐饮': [
      '餐厅', '饭店', '美食', '火锅', '烧烤', '小吃', '快餐', '外卖',
      '麦当劳', '肯德基', '星巴克', '瑞幸', '喜茶', '奈雪',
      '海底捞', '西贝', '必胜客', '汉堡王', '德克士',
      '饿了么', '美团外卖', '餐饮',
    ],

    // 游戏充值（v0.9.46：AI 返回列表外分类词时，本地关键词兜底能接住手游充值）
    '游戏充值': [
      '游戏充值', '游戏', '手游', '点券', '点卷', '战令', '点卡', '氪金',
      '王者荣耀', '和平精英', '原神', '崩坏', '星穹铁道', '蛋仔派对',
      '腾讯游戏', '腾讯天游', '天美', '米哈游', '网易游戏',
      'Steam', 'Switch', 'PSN', 'Xbox', 'App Store',
    ],

    // 交通
    '交通': [
      '地铁', '公交', '出租', '打车', '滴滴', '高德', '曹操',
      '加油', '停车', '过路费', '高速', 'ETC',
      '火车票', '机票', '飞机票',
    ],

    // 购物
    '购物': [
      '淘宝', '天猫', '京东', '拼多多', '苏宁', '唯品会',
      '超市', '便利店', '7-11', '全家', '罗森',
      '商场', '百货',
    ],

    // 日用
    '日用': [
      '洗发水', '沐浴露', '牙膏', '毛巾', '纸巾',
      '日用品', '生活用品',
    ],

    // 娱乐
    '娱乐': [
      '电影', '影院', '万达', 'KTV', '酒吧',
      '游戏', '网吧', '桌游', '剧本杀',
      '腾讯视频', '爱奇艺', '优酷', 'Netflix',
    ],

    // 运动
    '运动': [
      '健身', '瑜伽', '游泳', '羽毛球', '篮球', '足球',
      '跑步', '健身房', '运动',
    ],

    // 医疗
    '医疗': [
      '医院', '药店', '诊所', '体检', '挂号',
      '药房', '医疗', '看病',
    ],

    // 教育
    '教育': [
      '学费', '培训', '课程', '书店', '教材',
      '教育', '学习', '考试',
    ],

    // 住房
    '住房': [
      '房租', '水费', '电费', '燃气费', '物业费',
      '维修', '装修',
    ],

    // 通讯
    '通讯': [
      '话费', '流量', '宽带', '中国移动', '中国联通', '中国电信',
      '手机费', '通讯',
    ],

    // 服饰
    '服饰': [
      '衣服', '鞋子', '裤子', '裙子', '外套',
      '优衣库', 'ZARA', 'H&M', '耐克', '阿迪达斯',
      '服装', '服饰',
    ],

    // 美容
    '美容': [
      '美容', '美发', '理发', '化妆品', '护肤品',
      '美甲', '按摩', 'SPA',
    ],

    // 数码
    '数码': [
      '手机', '电脑', '平板', '相机', '耳机',
      '苹果', '华为', '小米', 'OPPO', 'vivo',
      '数码', '电子产品',
    ],
  };

  /// 根据文本匹配最合适的分类
  /// 返回匹配的分类ID,如果没有匹配则返回null
  static int? matchCategory(String text, List<Category> categories) {
    if (text.isEmpty || categories.isEmpty) return null;

    final textLower = text.toLowerCase();

    // 记录每个分类的匹配分数
    final scores = <int, int>{};

    for (final category in categories) {
      final categoryName = category.name;
      int score = 0;

      // 查找该分类的关键词列表
      final keywords = _categoryKeywords[categoryName] ?? [];

      // 遍历关键词,计算匹配分数
      for (final keyword in keywords) {
        if (textLower.contains(keyword.toLowerCase())) {
          // 完全匹配得2分,部分匹配得1分
          score += textLower == keyword.toLowerCase() ? 2 : 1;
        }
      }

      // 如果分类名称本身出现在文本中,额外加分
      if (textLower.contains(categoryName.toLowerCase())) {
        score += 3;
      }

      if (score > 0) {
        scores[category.id] = score;
      }
    }

    // 找出得分最高的分类
    if (scores.isEmpty) return null;

    final bestMatch = scores.entries.reduce((a, b) => a.value > b.value ? a : b);
    return bestMatch.key;
  }

  /// 根据商家名称匹配分类
  static int? matchByMerchant(String? merchant, List<Category> categories) {
    if (merchant == null || merchant.isEmpty) return null;
    return matchCategory(merchant, categories);
  }

  /// 根据完整的OCR文本匹配分类
  static int? matchByFullText(String fullText, List<Category> categories) {
    if (fullText.isEmpty) return null;
    return matchCategory(fullText, categories);
  }

  /// 综合匹配:先尝试商家名称,再尝试完整文本
  static int? smartMatch({
    String? merchant,
    required String fullText,
    required List<Category> categories,
  }) {
    // 优先使用商家名称匹配
    if (merchant != null && merchant.isNotEmpty) {
      final merchantMatch = matchByMerchant(merchant, categories);
      if (merchantMatch != null) return merchantMatch;
    }

    // 如果商家名称没有匹配到,使用完整文本
    return matchByFullText(fullText, categories);
  }
}
