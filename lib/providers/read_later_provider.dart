import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_riverpod/legacy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/read_later_item.dart';
import 'preferences_provider.dart';
import 'theme_provider.dart'; // sharedPreferencesProvider

/// 稍后阅读列表最大数量
const int maxReadLaterItems = 10;

/// 撤销时仍排在原来的下一条之前，期间新加入的话题保留在最前面。
typedef ReadLaterRemoval = ({ReadLaterItem item, int? nextTopicId});

/// 稍后阅读状态管理
class ReadLaterNotifier extends StateNotifier<List<ReadLaterItem>> {
  static const String _storageKey = 'read_later_items';

  final SharedPreferences _prefs;

  ReadLaterNotifier(this._prefs) : super(_load(_prefs));

  /// 从 SharedPreferences 加载列表
  static List<ReadLaterItem> _load(SharedPreferences prefs) {
    final jsonStr = prefs.getString(_storageKey);
    if (jsonStr == null) return [];
    try {
      final list = jsonDecode(jsonStr) as List;
      return list
          .map((e) => ReadLaterItem.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// 添加话题到稍后阅读
  /// 已存在则更新位置并移到头部，满 10 个返回 false
  bool add(ReadLaterItem item) {
    final list = [...state];

    // 去重：已存在则更新位置并移到头部
    final existingIndex = list.indexWhere((e) => e.topicId == item.topicId);
    if (existingIndex >= 0) {
      list.removeAt(existingIndex);
      list.insert(0, item);
      state = list;
      _save();
      return true;
    }

    // 满 10 个
    if (list.length >= maxReadLaterItems) return false;

    list.insert(0, item);
    state = list;
    _save();
    return true;
  }

  /// 移除话题，返回可用于撤销的原始记录。
  ReadLaterRemoval? remove(int topicId) {
    final index = state.indexWhere((item) => item.topicId == topicId);
    if (index < 0) return null;

    final items = [...state];
    final item = items.removeAt(index);
    final nextTopicId = items.elementAtOrNull(index)?.topicId;
    state = items;
    _save();
    return (item: item, nextTopicId: nextTopicId);
  }

  /// 保留重新加入时记录的新进度。仅在没有空位时返回 false。
  bool restore(ReadLaterRemoval removal) {
    if (contains(removal.item.topicId)) return true;
    if (state.length >= maxReadLaterItems) return false;

    final index = state.indexWhere((e) => e.topicId == removal.nextTopicId);
    state = [...state]..insert(index < 0 ? state.length : index, removal.item);
    _save();
    return true;
  }

  /// 检查是否已在列表中
  bool contains(int topicId) {
    return state.any((e) => e.topicId == topicId);
  }

  /// 持久化到 SharedPreferences
  void _save() {
    final jsonStr = jsonEncode(state.map((e) => e.toJson()).toList());
    _prefs.setString(_storageKey, jsonStr);
  }
}

/// 应用是否已完成初始化（PreheatGate 之后）
final appReadyProvider = StateProvider<bool>((ref) => false);

/// 浮球和操作提示都能打开清单，同一窗口只展示一次。
final readLaterOverlayOpenProvider = StateProvider<bool>((ref) => false);

/// 话题预览期间为底栏让出点击区域，关闭预览后恢复浮球原位。
final topicPreviewCountProvider = StateProvider<int>((ref) => 0);

final readLaterProvider =
    StateNotifierProvider<ReadLaterNotifier, List<ReadLaterItem>>((ref) {
      final prefs = ref.watch(sharedPreferencesProvider);
      return ReadLaterNotifier(prefs);
    });

/// 只有入口出现或消失时才需要更新首页，清单内容由续读条独立订阅。
final showReadLaterInFeedProvider = Provider<bool>((ref) {
  return ref.watch(preferencesProvider.select((p) => p.readLaterInFeed)) &&
      ref.watch(readLaterProvider.select((items) => items.isNotEmpty));
});
