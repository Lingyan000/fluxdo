// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:full_svg_flutter/src/animation/css_cascade.dart';
import 'package:full_svg_flutter/src/animation/css_variables_calc.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';
import 'package:full_svg_flutter/src/animation/svg_filters.dart';
import 'package:full_svg_flutter/src/animation/svg_render_extension.dart';
import 'package:full_svg_flutter/src/animation/svg_transform.dart';

const Map<String, String> _kEmptyStringMap = <String, String>{};

/// 几何属性集合：发生动画时说明节点局部包围盒会变化，不能缓存 `transform-origin`。
const Set<String> _kGeometryAttributes = <String>{
  'x',
  'y',
  'width',
  'height',
  'rx',
  'ry',
  'cx',
  'cy',
  'r',
  'x1',
  'y1',
  'x2',
  'y2',
  'd',
  'points',
  'viewbox',
  'dx',
  'dy',
  'font-size',
};

/// 仅影响外层画布/图层合成、不向下继承的容器动画属性；
/// 当容器只动画这些属性且全部子节点静态时，可把子节点打包缓存为单个 `ui.Picture`。
const Set<String> _kOuterOnlyContainerAnimatedAttrs = <String>{
  'transform',
  'opacity',
  'offset-distance',
  'offset-rotate',
  'offset-path',
  'display',
};

const Set<String> _kNonRenderedTags = <String>{
  'defs',
  'style',
  'title',
  'desc',
  'metadata',
  'script',
  'animate',
  'animatetransform',
  'animatemotion',
  'animatecolor',
  'set',
  'lineargradient',
  'radialgradient',
  'stop',
  'clippath',
  'mask',
  'pattern',
  'filter',
  'marker',
  'symbol',
  'view',
  'font',
  'font-face',
  'glyph',
  'missing-glyph',
  'hkern',
  'vkern',
};

const Set<String> _kContainerTags = <String>{'g', 'a', 'svg'};

const Set<String> _kDefinitionTags = <String>{
  'defs',
  'lineargradient',
  'radialgradient',
  'conicgradient',
  'stop',
  'pattern',
  'marker',
  'filter',
  'mask',
  'clippath',
  'symbol',
};

bool _isDefinitionTag(String tagLower) =>
    _kDefinitionTags.contains(tagLower) || tagLower.startsWith('fe');

final ui.Paint _kRasterLayerPaint = ui.Paint()
  ..filterQuality = ui.FilterQuality.medium;

final RegExp _kUrlRefPattern = RegExp(
  r'''url\(\s*["']?#([^"')\s]+)["']?\s*\)''',
  caseSensitive: false,
);
final RegExp _kImportantSuffixPattern = RegExp(
  r'\s*!important\s*$',
  caseSensitive: false,
);
final RegExp _kCssPathWrapperPattern = RegExp(
  r'''^path\(\s*["'](.*)["']\s*\)$''',
  caseSensitive: false,
  dotAll: true,
);

/// 后台 isolate 产出的纯 Dart 预分析数据（可安全通过 `SendPort` 复制到 UI isolate）。
///
/// 挂在 `SvgDocument.renderExtensionState` 上，不向 `SvgNode` 注入任何额外字段。
class FluxdoSvgPrepState {
  FluxdoSvgPrepState({
    required this.hasAttributeSelectorCssRules,
    required this.hasAnimatedDefinitions,
    required this.staticCssPrecomputed,
    required this.pseudoRevisionAtPrecompute,
    required this.allPropertiesPossible,
    required this.presentProperties,
    required this.inlineStyleRawByNode,
    required this.inlineStyleMapByNode,
    required this.inlineStyleOverridesVisibilityNodes,
    required this.wrapperRenderChildrenByNode,
    required this.cssRulePropsByNode,
    required this.cssClassNameByNode,
    required this.staticGeometryNodes,
    required this.staticSubtreeCacheableNodes,
    required this.staticChildrenCacheableNodes,
    required this.staticUseTemplateNodes,
    required this.prunableHiddenNodes,
    required this.filterBackedStaticNodes,
    required this.siblingRunsByContainer,
  });

  final bool hasAttributeSelectorCssRules;
  final bool hasAnimatedDefinitions;
  final bool staticCssPrecomputed;
  final int pseudoRevisionAtPrecompute;
  final bool allPropertiesPossible;
  final Set<String> presentProperties;
  final Map<SvgNode, String> inlineStyleRawByNode;
  final Map<SvgNode, Map<String, String>> inlineStyleMapByNode;
  final Set<SvgNode> inlineStyleOverridesVisibilityNodes;
  final Map<SvgNode, List<SvgNode>> wrapperRenderChildrenByNode;
  final Map<SvgNode, Map<String, String>> cssRulePropsByNode;
  final Map<SvgNode, String?> cssClassNameByNode;
  final Set<SvgNode> staticGeometryNodes;
  final Set<SvgNode> staticSubtreeCacheableNodes;
  final Set<SvgNode> staticChildrenCacheableNodes;
  final Set<SvgNode> staticUseTemplateNodes;
  final Set<SvgNode> prunableHiddenNodes;
  final Set<SvgNode> filterBackedStaticNodes;
  final Map<SvgNode, List<({int start, int end})>> siblingRunsByContainer;
}

/// UI isolate 内按 `SvgDocument` 持有的运行时渲染缓存（含原生 `ui.Path` / `ui.Picture` / `ui.Image`）。
class _FluxdoSvgRuntimeCache {
  static const int _maxParsedPaths = 1024;
  static const int _maxPathMetrics = 512;
  static const int _maxCssFilterPasses = 64;
  static const int _maxRasterLayers = 3;

  final Map<String, ({ui.Path path, ui.Rect bounds})> parsedPaths = {};
  final Set<ui.Path> staticPaths = Set<ui.Path>.identity();
  final Map<ui.Path, List<ui.PathMetric>> pathMetrics =
      Map<ui.Path, List<ui.PathMetric>>.identity();
  final Map<SvgNode, _NodePathCache> nodePaths = {};
  final Map<SvgNode, _NodePolygonCache> nodePolygons = {};
  final Map<SvgNode, _NodeStyleCache> nodeInlineStyles = {};
  final Map<SvgNode, _NodeCssRuleCache> nodeCssRules = {};
  final Map<SvgNode, _NodeTransformCache> nodeTransforms = {};
  final Map<SvgNode, _NodePictureCache> nodePictures = {};
  final Map<SvgNode, _NodePictureCache> nodeChildrenPictures = {};
  final Map<SvgNode, List<_NodePictureCache?>> siblingRunPictures = {};
  final LinkedHashMap<SvgNode, _RasterLayerCache> rasterLayers =
      LinkedHashMap<SvgNode, _RasterLayerCache>();
  final Set<SvgNode> rasterBaking = <SvgNode>{};
  final Map<String, List<SvgFilterPaintPass>> cssFilterPasses = {};
  int framePseudoSignature = 0;
  bool disposed = false;

  void putRasterLayer(SvgNode node, _RasterLayerCache layer) {
    if (disposed) {
      layer.dispose();
      return;
    }
    final existing = rasterLayers.remove(node);
    existing?.dispose();
    rasterLayers[node] = layer;
    while (rasterLayers.length > _maxRasterLayers) {
      final oldestKey = rasterLayers.keys.first;
      rasterLayers.remove(oldestKey)?.dispose();
    }
  }

  _RasterLayerCache? touchRasterLayer(SvgNode node) {
    final existing = rasterLayers.remove(node);
    if (existing != null) {
      rasterLayers[node] = existing;
    }
    return existing;
  }

  void clearRasterLayers([SvgNode? node]) {
    if (node == null) {
      for (final entry in rasterLayers.values) {
        entry.dispose();
      }
      rasterLayers.clear();
      rasterBaking.clear();
      return;
    }
    rasterLayers.remove(node)?.dispose();
    rasterBaking.remove(node);
  }

  void enforceLimits() {
    if (parsedPaths.length > _maxParsedPaths) {
      final toRemove = parsedPaths.keys
          .take(parsedPaths.length - _maxParsedPaths ~/ 2)
          .toList();
      for (final k in toRemove) {
        final removed = parsedPaths.remove(k);
        if (removed != null) {
          staticPaths.remove(removed.path);
          pathMetrics.remove(removed.path);
        }
      }
    }
    if (pathMetrics.length > _maxPathMetrics) {
      final toRemove = pathMetrics.keys
          .take(pathMetrics.length - _maxPathMetrics ~/ 2)
          .toList();
      for (final k in toRemove) {
        pathMetrics.remove(k);
      }
    }
    if (cssFilterPasses.length > _maxCssFilterPasses) {
      final toRemove = cssFilterPasses.keys
          .take(cssFilterPasses.length - _maxCssFilterPasses ~/ 2)
          .toList();
      for (final k in toRemove) {
        cssFilterPasses.remove(k);
      }
    }
  }

  void dispose() {
    disposed = true;
    for (final entry in nodePictures.values) {
      entry.picture?.dispose();
      entry.picture = null;
    }
    nodePictures.clear();
    for (final entry in nodeChildrenPictures.values) {
      entry.picture?.dispose();
      entry.picture = null;
    }
    nodeChildrenPictures.clear();
    for (final runs in siblingRunPictures.values) {
      for (final entry in runs) {
        entry?.picture?.dispose();
        entry?.picture = null;
      }
    }
    siblingRunPictures.clear();
    clearRasterLayers();
    parsedPaths.clear();
    staticPaths.clear();
    pathMetrics.clear();
    nodePaths.clear();
    nodePolygons.clear();
    nodeInlineStyles.clear();
    nodeCssRules.clear();
    nodeTransforms.clear();
    cssFilterPasses.clear();
  }
}

class _RasterLayerCache {
  _RasterLayerCache({
    required this.image,
    required this.srcRect,
    required this.dstRect,
    required this.pseudoRevision,
    required this.pixelWidth,
    required this.pixelHeight,
  });

  ui.Image? image;
  final ui.Rect srcRect;
  final ui.Rect dstRect;
  final int pseudoRevision;
  final int pixelWidth;
  final int pixelHeight;

  void dispose() {
    image?.dispose();
    image = null;
  }
}

class _NodePathCache {
  _NodePathCache(this.rawData, this.evenOdd, this.entry);
  String rawData;
  bool evenOdd;
  ({ui.Path path, ui.Rect bounds}) entry;
}

class _NodePolygonCache {
  _NodePolygonCache(this.pointsRaw, this.closePath, this.evenOdd, this.entry);
  String pointsRaw;
  bool closePath;
  bool evenOdd;
  ({ui.Path path, ui.Rect bounds}) entry;
}

class _NodeStyleCache {
  _NodeStyleCache(this.raw, this.map);
  String raw;
  Map<String, String> map;
}

class _NodeCssRuleCache {
  _NodeCssRuleCache(this.className, this.pseudoRevision, this.props);
  String? className;
  int pseudoRevision;
  Map<String, String> props;
}

class _NodeTransformCache {
  bool hasOrigin = false;
  String? originRaw;
  String? boxRaw;
  ui.Offset? origin;
  String? transformStr;
  double originDx = 0.0;
  double originDy = 0.0;
  bool isIdentity = false;
  Float64List? matrix2D;
}

class _NodePictureCache {
  ui.Picture? picture;
  int pseudoRevision = -1;
  ui.Size viewport = ui.Size.zero;
}

/// FluxDO 侧维护的 `full_svg_flutter` 渲染扩展实现。
///
/// 通过 `tool/package_patches/full_svg_flutter.patch` 开放的 [SvgRenderExtension]
/// 通用钩子注入，不修改上游任何业务算法，所有缓存、子树分析与 CSS Filter 逻辑
/// 均在 FluxDO 本仓独立维护与测试。
class FluxdoSvgRenderExtension extends SvgRenderExtension {
  const FluxdoSvgRenderExtension({
    this.enableStaticSubtreeCache = true,
  });

  /// 默认共享实例（启用全部缓存优化）。
  static const FluxdoSvgRenderExtension instance = FluxdoSvgRenderExtension();

  /// 关闭静态子树 `ui.Picture` 缓存的实例（用于 A/B 对照测试）。
  static const FluxdoSvgRenderExtension withoutSubtreeCache =
      FluxdoSvgRenderExtension(enableStaticSubtreeCache: false);

  final bool enableStaticSubtreeCache;

  static final Expando<_FluxdoSvgRuntimeCache> _runtimeCaches =
      Expando<_FluxdoSvgRuntimeCache>('FluxdoSvgRuntimeCache');

  static _FluxdoSvgRuntimeCache _runtimeOf(SvgDocument document) {
    final existing = _runtimeCaches[document];
    if (existing != null) return existing;
    final created = _FluxdoSvgRuntimeCache();
    _runtimeCaches[document] = created;
    final prevDispose = document.onDisposeRenderExtension;
    document.onDisposeRenderExtension = () {
      prevDispose?.call();
      created.dispose();
    };
    return created;
  }

  /// 查看文档当前的静态预分析数据（若已执行 [prepareDocument]）。
  static FluxdoSvgPrepState? prepOf(SvgDocument document) {
    final state = document.renderExtensionState;
    return state is FluxdoSvgPrepState ? state : null;
  }

  /// 计算伪类状态的轻量签名（常规无交互动画 SVG 三项皆空，直接返回 0）。
  static int pseudoStateSignature(SvgPseudoClassState state) {
    final hovered = state.hoveredIds;
    final active = state.activeIds;
    final focused = state.focusedId;
    if (hovered.isEmpty && active.isEmpty && focused == null) {
      return 0;
    }
    return Object.hash(
      Object.hashAllUnordered(hovered),
      Object.hashAllUnordered(active),
      focused,
    );
  }

  /// 查询指定节点是否命中静态子树缓存图片（供单测核验）。
  static ui.Picture? debugCachedNodePicture(
    SvgDocument document,
    SvgNode node,
  ) => _runtimeCaches[document]?.nodePictures[node]?.picture;

  /// 查询指定容器节点是否命中静子缓存图片（供单测核验）。
  static ui.Picture? debugCachedChildrenPicture(
    SvgDocument document,
    SvgNode node,
  ) => _runtimeCaches[document]?.nodeChildrenPictures[node]?.picture;

  /// 查询节点级缓存的 `ui.Path`（供单测核验复用）。
  static ui.Path? debugCachedNodePath(SvgDocument document, SvgNode node) =>
      _runtimeCaches[document]?.nodePaths[node]?.entry.path;

  /// 查询节点级缓存的合并 2D 变换矩阵（供单测核验）。
  static Float64List? debugCachedTransformMatrix(
    SvgDocument document,
    SvgNode node,
  ) => _runtimeCaches[document]?.nodeTransforms[node]?.matrix2D;

  /// 查询节点级缓存的 `transform-origin`（供单测核验）。
  static ui.Offset? debugCachedTransformOrigin(
    SvgDocument document,
    SvgNode node,
  ) {
    final cache = _runtimeCaches[document]?.nodeTransforms[node];
    if (cache == null || !cache.hasOrigin) return null;
    return cache.origin;
  }

  /// 查询含静态滤镜节点是否命中按需 LRU 位图缓存（供单测核验）。
  static ui.Image? debugCachedRasterImage(
    SvgDocument document,
    SvgNode node,
  ) => _runtimeCaches[document]?.rasterLayers[node]?.image;

  /// 查询容器内连续静态兄弟合批缓存图片（供单测核验）。
  static ui.Picture? debugCachedSiblingRunPicture(
    SvgDocument document,
    SvgNode parent,
    int runIndex,
  ) {
    final runs = _runtimeCaches[document]?.siblingRunPictures[parent];
    if (runs == null || runIndex < 0 || runIndex >= runs.length) return null;
    return runs[runIndex]?.picture;
  }

  /// 失效指定节点及其祖先（或整份文档）的静态子树 / 静子 / 兄弟切片 / 位图缓存。
  static void invalidateSubtreeCache(SvgDocument document, [SvgNode? node]) {
    final runtime = _runtimeCaches[document];
    if (runtime == null) return;
    if (node == null) {
      for (final entry in runtime.nodePictures.values) {
        entry.picture?.dispose();
        entry.picture = null;
      }
      runtime.nodePictures.clear();
      for (final entry in runtime.nodeChildrenPictures.values) {
        entry.picture?.dispose();
        entry.picture = null;
      }
      runtime.nodeChildrenPictures.clear();
      for (final runs in runtime.siblingRunPictures.values) {
        for (final entry in runs) {
          entry?.picture?.dispose();
          entry?.picture = null;
        }
      }
      runtime.siblingRunPictures.clear();
      runtime.clearRasterLayers();
      return;
    }
    SvgNode? cur = node;
    while (cur != null) {
      final picEntry = runtime.nodePictures.remove(cur);
      picEntry?.picture?.dispose();
      final childPicEntry = runtime.nodeChildrenPictures.remove(cur);
      childPicEntry?.picture?.dispose();
      final siblingRuns = runtime.siblingRunPictures.remove(cur);
      if (siblingRuns != null) {
        for (final entry in siblingRuns) {
          entry?.picture?.dispose();
        }
      }
      runtime.clearRasterLayers(cur);
      cur = cur.parent;
    }
  }

  /// 解析内联 `style="..."` 字符串为规范化键值对（支持 `!important` 优先级）。
  static Map<String, String> parseInlineStyleDeclarations(String style) {
    final result = <String, String>{};
    Set<String>? importantKeys;

    for (final declaration in style.split(';')) {
      final colonIndex = declaration.indexOf(':');
      if (colonIndex <= 0) continue;
      final key = declaration.substring(0, colonIndex).trim().toLowerCase();
      if (key.isEmpty) continue;
      var value = declaration.substring(colonIndex + 1).trim();
      if (value.isEmpty) continue;
      final isImportant = _kImportantSuffixPattern.hasMatch(value);
      if (isImportant) {
        value = value.replaceFirst(_kImportantSuffixPattern, '').trim();
        if (value.isEmpty) continue;
        (importantKeys ??= <String>{}).add(key);
        result[key] = value;
      } else if (importantKeys == null || !importantKeys.contains(key)) {
        result[key] = value;
      }
    }

    return result.isEmpty ? _kEmptyStringMap : result;
  }

  /// 纯 Dart 预分析：完成静态 CSS 预求值与任意深度递归静态子树分析。
  ///
  /// 安全运行在后台 isolate，产物全部是纯 Dart 集合，挂载到
  /// `document.renderExtensionState` 后可经 `SendPort` 直接传递到 UI isolate。
  static FluxdoSvgPrepState prepareDocument(
    SvgDocument document,
    List<SmilAnimation> animations,
  ) {
    final rules = document.cssSelectorRules;
    final hasAttrSelectors =
        rules != null && rules.any((r) => r.selector.contains('['));
    final pseudoRevision = pseudoStateSignature(document.pseudoClassState);
    final resolver = (rules != null && rules.isNotEmpty && !hasAttrSelectors)
        ? (CssCascadeResolver(cssRules: rules)
            ..pseudoClassState = document.pseudoClassState)
        : null;

    final inlineRaw = <SvgNode, String>{};
    final inlineMap = <SvgNode, Map<String, String>>{};
    final inlineStyleOverridesVisibilityNodes = <SvgNode>{};
    final cssRuleProps = <SvgNode, Map<String, String>>{};
    final cssClassNames = <SvgNode, String?>{};
    // 始终保留可能被后置文字锚点修正或核心布局写入的基础键。
    final presentProperties = <String>{'x', 'y', 'dx', 'dy', 'text-anchor'};
    var allPropertiesPossible = false;

    void recordPropertyKey(String rawKey) {
      final key = rawKey.trim().toLowerCase();
      if (key.isEmpty) return;
      presentProperties.add(key);
      // CSS 简写属性可能展开为多个长属性，必须一并登记确保零误剪。
      switch (key) {
        case 'font':
          presentProperties.addAll(const [
            'font-family',
            'font-size',
            'font-weight',
            'font-style',
            'font-variant',
            'font-variant-caps',
            'font-variant-numeric',
            'font-variant-ligatures',
            'font-variant-position',
            'font-stretch',
            'line-height',
          ]);
          break;
        case 'font-variant':
          presentProperties.addAll(const [
            'font-variant-caps',
            'font-variant-numeric',
            'font-variant-ligatures',
            'font-variant-position',
          ]);
          break;
        case 'marker':
          presentProperties.addAll(const [
            'marker-start',
            'marker-mid',
            'marker-end',
          ]);
          break;
        case 'text-decoration':
          presentProperties.addAll(const [
            'text-decoration-line',
            'text-decoration-color',
            'text-decoration-style',
            'text-decoration-thickness',
          ]);
          break;
        case 'text-emphasis':
          presentProperties.addAll(const [
            'text-emphasis-style',
            'text-emphasis-color',
            'text-emphasis-position',
          ]);
          break;
        case 'background':
          presentProperties.add('background-color');
          break;
        case 'offset':
          presentProperties.addAll(const [
            'offset-path',
            'offset-distance',
            'offset-rotate',
            'offset-anchor',
          ]);
          break;
        case 'all':
          allPropertiesPossible = true;
          break;
      }
    }

    if (rules != null) {
      for (final rule in rules) {
        for (final key in rule.declarations.keys) {
          recordPropertyKey(key);
        }
      }
    }

    void precomputeCss(SvgNode node) {
      for (final attrKey in node.attributes.keys) {
        recordPropertyKey(attrKey);
      }
      final rawStyle = node.getAttributeValue('style')?.toString();
      if (rawStyle != null && rawStyle.isNotEmpty) {
        inlineRaw[node] = rawStyle;
        final parsed = parseInlineStyleDeclarations(rawStyle);
        inlineMap[node] = parsed;
        for (final key in parsed.keys) {
          recordPropertyKey(key);
        }
        if (parsed.containsKey('opacity') || parsed.containsKey('visibility')) {
          inlineStyleOverridesVisibilityNodes.add(node);
        }
      }

      if (resolver != null) {
        cssRuleProps[node] = resolver.resolveAllStyleRulesOnly(node);
        cssClassNames[node] = node.className;
      } else if (rules == null || rules.isEmpty) {
        cssRuleProps[node] = _kEmptyStringMap;
        cssClassNames[node] = node.className;
      }

      for (final child in node.children) {
        precomputeCss(child);
      }
    }

    precomputeCss(document.root);

    // 2. 收集全部动画目标、向上传播动画标记、动态几何、动态可继承祖先、
    //    动态 <defs> ID 及是否包含受动画影响的定义节点。
    final animatedNodes = <SvgNode>{};
    final dynamicGeometryNodes = <SvgNode>{};
    final animatedAttrsByNode = <SvgNode, Set<String>>{};
    final animatedInheritableExcludingVisibilityNodes = <SvgNode>{};
    final animatedDefIds = <String>{};
    var hasAnimatedDefinitions = false;

    for (final anim in animations) {
      final target = anim.targetNode;
      SvgNode? cur = target;
      while (cur != null) {
        animatedNodes.add(cur);
        cur = cur.parent;
      }

      final attrLower = anim.attributeName.trim().toLowerCase();
      recordPropertyKey(attrLower);
      (animatedAttrsByNode[target] ??= <String>{}).add(attrLower);
      if (attrLower == 'style') {
        inlineStyleOverridesVisibilityNodes.add(target);
        allPropertiesPossible = true;
      }

      if (_kGeometryAttributes.contains(attrLower)) {
        SvgNode? geoCur = target;
        while (geoCur != null) {
          dynamicGeometryNodes.add(geoCur);
          geoCur = geoCur.parent;
        }
      }

      if (cssInheritableProperties.contains(attrLower) &&
          attrLower != 'visibility') {
        animatedInheritableExcludingVisibilityNodes.add(target);
      }

      SvgNode? defCur = target;
      while (defCur != null) {
        final defTag = defCur.tagName.toLowerCase();
        if (_isDefinitionTag(defTag)) {
          hasAnimatedDefinitions = true;
        }
        final id = defCur.id;
        if (id != null && id.isNotEmpty) {
          animatedDefIds.add(id);
        }
        defCur = defCur.parent;
      }
    }

    // 传递闭包：若某 def 引用了动态 def，则该 def 自身也视为动态。
    if (animatedDefIds.isNotEmpty) {
      var changed = true;
      var guard = 0;
      while (changed && guard++ < 6) {
        changed = false;
        void scanDefDeps(SvgNode node, String? nearestDefId) {
          final effectiveDefId = (node.id != null && node.id!.isNotEmpty)
              ? node.id!
              : nearestDefId;
          if (effectiveDefId != null &&
              !animatedDefIds.contains(effectiveDefId) &&
              _nodeReferencesAnyId(
                node,
                animatedDefIds,
                inlineMap[node],
                cssRuleProps[node],
              )) {
            animatedDefIds.add(effectiveDefId);
            if (_isDefinitionTag(node.tagName.toLowerCase())) {
              hasAnimatedDefinitions = true;
            }
            changed = true;
          }
          for (final child in node.children) {
            scanDefDeps(child, effectiveDefId);
          }
        }

        scanDefDeps(document.root, null);
      }
    }

    final staticGeometryNodes = <SvgNode>{};
    final staticSubtreeNodes = <SvgNode>{};
    final staticChildrenNodes = <SvgNode>{};
    final prunableHiddenNodes = <SvgNode>{};
    final filterBackedStaticNodes = <SvgNode>{};
    final siblingRunsByContainer = <SvgNode, List<({int start, int end})>>{};

    void clearSubtreeFlags(SvgNode node) {
      staticSubtreeNodes.remove(node);
      staticChildrenNodes.remove(node);
      filterBackedStaticNodes.remove(node);
      siblingRunsByContainer.remove(node);
      for (final child in node.children) {
        clearSubtreeFlags(child);
      }
    }

    bool nodeDeclaresVisibility(SvgNode node) {
      if (animatedAttrsByNode[node]?.contains('visibility') == true) {
        return true;
      }
      final raw =
          inlineMap[node]?['visibility'] ??
          cssRuleProps[node]?['visibility'] ??
          node.getAttributeValue('visibility')?.toString();
      if (raw == null || raw.isEmpty) return false;
      final lower = raw.trim().toLowerCase();
      return lower == 'visible';
    }

    bool nodeHasNonIdentityTransform(SvgNode node) {
      if (animatedAttrsByNode[node]?.contains('transform') == true ||
          animatedAttrsByNode[node]?.contains('offset-path') == true) {
        return true;
      }
      final raw =
          inlineMap[node]?['transform'] ??
          cssRuleProps[node]?['transform'] ??
          node.getAttributeValue('transform')?.toString();
      return raw != null && raw.trim().isNotEmpty && raw.trim() != 'none';
    }

    ({
      int paintCost,
      bool unsafe,
      bool hasStaticFilter,
      bool hasDescendantVisibilityOverride,
    })
    analyze(
      SvgNode node, {
      required bool isRoot,
      required bool underAnimatedInheritable,
      required bool underTransform,
    }) {
      if (!dynamicGeometryNodes.contains(node)) {
        staticGeometryNodes.add(node);
      }

      final tag = node.tagName.toLowerCase();
      if (_kNonRenderedTags.contains(tag)) {
        return (
          paintCost: 0,
          unsafe: false,
          hasStaticFilter: false,
          hasDescendantVisibilityOverride: false,
        );
      }

      final ownHasFilter = _nodeHasStaticVisualFilter(
        node,
        document,
        inlineMap[node],
        cssRuleProps[node],
      );
      final ownUnsafe =
          tag == 'foreignobject' ||
          tag == 'switch' ||
          _nodeHasExternalImage(node) ||
          _nodeHasDynamicFilter(
            node,
            document,
            inlineMap[node],
            cssRuleProps[node],
          ) ||
          (animatedDefIds.isNotEmpty &&
              _nodeReferencesAnyId(
                node,
                animatedDefIds,
                inlineMap[node],
                cssRuleProps[node],
              ));

      var ownCost = 0;
      if (tag == 'path') {
        final d = node.getAttributeValue('d')?.toString();
        ownCost = (d != null && d.length >= 64) ? 2 : 1;
      } else if (tag == 'text' || tag == 'use') {
        ownCost = 2;
      } else if (tag == 'rect' ||
          tag == 'circle' ||
          tag == 'ellipse' ||
          tag == 'line' ||
          tag == 'polygon' ||
          tag == 'polyline' ||
          tag == 'image') {
        ownCost = 1;
      }

      final ownAnimatesVisibility =
          animatedAttrsByNode[node]?.contains('visibility') == true;
      final childUnderInheritable =
          underAnimatedInheritable ||
          animatedInheritableExcludingVisibilityNodes.contains(node);
      final nextUnderTransform =
          underTransform || (!isRoot && nodeHasNonIdentityTransform(node));

      var childrenCost = 0;
      var childrenUnsafe = false;
      var childrenHaveStaticFilter = false;
      var anyChildAnimated = false;
      var descendantVisOverride = false;

      // 记录每个直接子节点的分析结果，供后续混合容器切分连续静态兄弟区间。
      final childResults =
          List<({int cost, bool unsafe, bool animated})?>.filled(
            node.children.length,
            null,
          );

      for (var i = 0; i < node.children.length; i++) {
        final child = node.children[i];
        final childAnimated = animatedNodes.contains(child);
        if (childAnimated) {
          anyChildAnimated = true;
        }
        final res = analyze(
          child,
          isRoot: false,
          underAnimatedInheritable: childUnderInheritable,
          underTransform: nextUnderTransform,
        );
        childrenCost += res.paintCost;
        if (res.unsafe) {
          childrenUnsafe = true;
        }
        if (res.hasStaticFilter) {
          childrenHaveStaticFilter = true;
        }
        if (res.hasDescendantVisibilityOverride ||
            nodeDeclaresVisibility(child)) {
          descendantVisOverride = true;
        }
        childResults[i] = (
          cost: res.paintCost,
          unsafe: res.unsafe,
          animated: childAnimated,
        );
      }

      if (!descendantVisOverride) {
        prunableHiddenNodes.add(node);
      }

      final totalCost = ownCost + childrenCost;
      final totalUnsafe = ownUnsafe || childrenUnsafe;
      final totalHasFilter = ownHasFilter || childrenHaveStaticFilter;
      final nodeHasAnim = animatedNodes.contains(node);

      if (!isRoot &&
          !nodeHasAnim &&
          !underAnimatedInheritable &&
          !totalUnsafe &&
          totalCost >= 2) {
        for (final child in node.children) {
          clearSubtreeFlags(child);
        }
        staticSubtreeNodes.add(node);
        if (totalHasFilter && !nextUnderTransform) {
          filterBackedStaticNodes.add(node);
        }
      } else if (!isRoot &&
          nodeHasAnim &&
          !anyChildAnimated &&
          !childUnderInheritable &&
          !childrenUnsafe &&
          childrenCost >= 2 &&
          _kContainerTags.contains(tag)) {
        final ownAnimatedAttrs = animatedAttrsByNode[node];
        final onlyOuterAttrs =
            ownAnimatedAttrs != null &&
            ownAnimatedAttrs.isNotEmpty &&
            ownAnimatedAttrs.every(
              (attr) =>
                  _kOuterOnlyContainerAnimatedAttrs.contains(attr) ||
                  (attr == 'visibility' && !descendantVisOverride),
            );
        if (onlyOuterAttrs) {
          for (final child in node.children) {
            clearSubtreeFlags(child);
          }
          staticChildrenNodes.add(node);
          if (childrenHaveStaticFilter && !nextUnderTransform) {
            filterBackedStaticNodes.add(node);
          }
        }
      } else if (!childUnderInheritable &&
          !ownAnimatesVisibility &&
          _kContainerTags.contains(tag) &&
          node.children.length >= 2) {
        // 混合容器：把连续相邻的静态安全兄弟节点打包成切片区间，合批录为单张 Picture。
        final runs = <({int start, int end})>[];
        var runStart = -1;
        var runCost = 0;
        var runRenderCount = 0;

        void flushRun(int end) {
          if (runStart < 0) return;
          final runLen = end - runStart;
          if (runRenderCount >= 2 && runCost >= 2 && runLen >= 2) {
            // 避免与整个容器全部静态重复（全静容器已在上方命中 staticSubtree/staticChildren）。
            final isAllChildren =
                !isRoot && runStart == 0 && end == node.children.length;
            if (!isAllChildren) {
              for (var k = runStart; k < end; k++) {
                clearSubtreeFlags(node.children[k]);
              }
              runs.add((start: runStart, end: end));
            }
          }
          runStart = -1;
          runCost = 0;
          runRenderCount = 0;
        }

        for (var i = 0; i < node.children.length; i++) {
          final child = node.children[i];
          final childTag = child.tagName.toLowerCase();
          if (_kNonRenderedTags.contains(childTag)) {
            continue;
          }
          final info = childResults[i]!;
          final eligible = !info.animated && !info.unsafe;
          if (eligible) {
            if (runStart < 0) runStart = i;
            runCost += info.cost;
            if (info.cost > 0) runRenderCount++;
          } else {
            flushRun(i);
          }
        }
        flushRun(node.children.length);

        if (runs.isNotEmpty) {
          siblingRunsByContainer[node] = runs;
        }
      }

      return (
        paintCost: totalCost,
        unsafe: totalUnsafe,
        hasStaticFilter: totalHasFilter,
        hasDescendantVisibilityOverride:
            descendantVisOverride || nodeDeclaresVisibility(node),
      );
    }

    analyze(
      document.root,
      isRoot: true,
      underAnimatedInheritable: false,
      underTransform: false,
    );

    // 收集「仅包裹少量隐形动画子节点」的纯容器 <g>，每帧全部直接子节点隐形时整壳 O(1) 剪枝。
    final wrapperRenderChildrenByNode = <SvgNode, List<SvgNode>>{};
    bool hasOwnVisualSideEffect(SvgNode node) {
      bool hasAttr(String key) {
        final v =
            inlineMap[node]?[key] ??
            cssRuleProps[node]?[key] ??
            node.getAttributeValue(key)?.toString();
        return v != null && v.trim().isNotEmpty && v.trim() != 'none';
      }

      return hasAttr('filter') ||
          hasAttr('mask') ||
          hasAttr('enable-background');
    }

    void collectWrappers(SvgNode node, {required bool isRoot}) {
      final tag = node.tagName.toLowerCase();
      if (!isRoot &&
          tag == 'g' &&
          !hasOwnVisualSideEffect(node) &&
          node.children.isNotEmpty) {
        final renderKids = <SvgNode>[];
        var anyKidAnimatesVisOrOp = false;
        for (final child in node.children) {
          final cTag = child.tagName.toLowerCase();
          if (_kNonRenderedTags.contains(cTag)) continue;
          renderKids.add(child);
          final attrs = animatedAttrsByNode[child];
          if (attrs != null &&
              (attrs.contains('opacity') || attrs.contains('visibility'))) {
            anyKidAnimatesVisOrOp = true;
          }
        }
        if (anyKidAnimatesVisOrOp &&
            renderKids.isNotEmpty &&
            renderKids.length <= 4) {
          wrapperRenderChildrenByNode[node] = renderKids;
        }
      }
      for (final child in node.children) {
        collectWrappers(child, isRoot: false);
      }
    }

    collectWrappers(document.root, isRoot: true);

    // 收集被多个 `<use>` 复用的自包含静态模板节点，在 `inUseContext == true` 下
    // 复用单张矢量 `ui.Picture`，避免 80+ 粒子反复遍历同一 `<defs>` 子树。
    final staticUseTemplateNodes = <SvgNode>{};
    bool hasContextDependentCssRules() {
      if (rules == null || rules.isEmpty) return false;
      for (final rule in rules) {
        for (final rawPart in rule.selector.split(',')) {
          final sel = rawPart.trim();
          if (sel.isEmpty) continue;
          if (sel.contains(' ') ||
              sel.contains('\t') ||
              sel.contains('\n') ||
              sel.contains('>') ||
              sel.contains('+') ||
              sel.contains('~') ||
              sel.contains('[') ||
              sel.contains(':')) {
            return true;
          }
        }
      }
      return false;
    }

    if (!hasAnimatedDefinitions && !hasContextDependentCssRules()) {
      final useNodesByTargetId = <String, List<SvgNode>>{};
      void collectUseNodes(SvgNode n) {
        if (n.tagName.toLowerCase() == 'use') {
          final rawHref =
              (n.getAttributeValue('href') ??
                      n.getAttributeValue('xlink:href'))
                  ?.toString()
                  .trim();
          if (rawHref != null && rawHref.startsWith('#') && rawHref.length > 1) {
            final targetId = rawHref.substring(1);
            (useNodesByTargetId[targetId] ??= <SvgNode>[]).add(n);
          }
        }
        for (final child in n.children) {
          collectUseNodes(child);
        }
      }

      collectUseNodes(document.root);

      final relativeUnitPattern = RegExp(
        r'(?:\d|\.)\s*(?:%|em|rem|ex|ch|vw|vh|vmin|vmax)\b',
        caseSensitive: false,
      );

      bool valueHasContextDependency(String raw) {
        final lower = raw.toLowerCase();
        if (lower.contains('var(') ||
            lower.contains('currentcolor') ||
            lower.contains('%') ||
            lower.trim() == 'inherit') {
          return true;
        }
        return relativeUnitPattern.hasMatch(lower);
      }

      bool isTemplateSubtreeSafe(SvgNode rootCandidate) {
        if (animatedNodes.contains(rootCandidate)) return false;
        final tag = rootCandidate.tagName.toLowerCase();
        if (tag == 'use' ||
            tag == 'svg' ||
            tag == 'symbol' ||
            tag == 'foreignobject' ||
            tag == 'image' ||
            tag == 'mask' ||
            tag == 'clippath' ||
            tag == 'filter') {
          return false;
        }
        if (_nodeHasStaticVisualFilter(
              rootCandidate,
              document,
              inlineMap[rootCandidate],
              cssRuleProps[rootCandidate],
            ) ||
            _nodeHasDynamicFilter(
              rootCandidate,
              document,
              inlineMap[rootCandidate],
              cssRuleProps[rootCandidate],
            )) {
          return false;
        }
        for (final entry in rootCandidate.attributes.entries) {
          final k = entry.key.toLowerCase();
          if (k == 'mask' || k == 'clip-path' || k == 'filter') return false;
          final rawV = rootCandidate.getRawAttributeValue(entry.key);
          if (rawV != null && valueHasContextDependency(rawV)) return false;
          final v = rootCandidate.getAttributeValue(entry.key)?.toString();
          if (v != null && valueHasContextDependency(v)) return false;
        }
        final inline = inlineMap[rootCandidate];
        if (inline != null) {
          for (final entry in inline.entries) {
            if (entry.key == 'mask' ||
                entry.key == 'clip-path' ||
                entry.key == 'filter') {
              return false;
            }
            if (valueHasContextDependency(entry.value)) return false;
          }
        }
        final css = cssRuleProps[rootCandidate];
        if (css != null) {
          for (final entry in css.entries) {
            if (entry.key == 'mask' ||
                entry.key == 'clip-path' ||
                entry.key == 'filter') {
              return false;
            }
            if (valueHasContextDependency(entry.value)) return false;
          }
        }
        for (final child in rootCandidate.children) {
          if (!isTemplateSubtreeSafe(child)) return false;
        }
        return true;
      }

      Set<String> collectDeclaredInheritable(SvgNode n) {
        final result = <String>{};
        void maybeAdd(String rawKey) {
          final k = rawKey.trim().toLowerCase();
          if (k.startsWith('--') || cssInheritableProperties.contains(k)) {
            result.add(k);
          }
        }

        for (final k in n.attributes.keys) {
          maybeAdd(k);
        }
        final inline = inlineMap[n];
        if (inline != null) {
          for (final k in inline.keys) {
            maybeAdd(k);
          }
        }
        final css = cssRuleProps[n];
        if (css != null) {
          for (final k in css.keys) {
            maybeAdd(k);
          }
        }
        final animAttrs = animatedAttrsByNode[n];
        if (animAttrs != null) {
          for (final k in animAttrs) {
            maybeAdd(k);
          }
        }
        return result;
      }

      bool nodeExplicitlyDeclares(SvgNode n, String prop) {
        if (inlineMap[n]?.containsKey(prop) == true) return true;
        if (cssRuleProps[n]?.containsKey(prop) == true) return true;
        for (final k in n.attributes.keys) {
          if (k.toLowerCase() == prop) return true;
        }
        return false;
      }

      // 沿 DOM 祖先（含 candidate 自身的定义祖先容器，用于覆盖普通 <g> 间接绘制路径）与
      // 嵌套 <use> 引用图传播全部潜在继承属性（带环检测），杜绝任何路径串色。
      Set<String> collectInheritedOverridesForTarget(
        SvgNode candidate,
        List<SvgNode> reachingUses,
      ) {
        final inheritedOverrides = <String>{};
        final visitedNodes = Set<SvgNode>.identity();
        final queue = <SvgNode>[
          ...reachingUses,
          if (candidate.parent != null) candidate.parent!,
        ];
        while (queue.isNotEmpty) {
          SvgNode? cur = queue.removeLast();
          while (cur != null) {
            if (!visitedNodes.add(cur)) break;
            inheritedOverrides.addAll(collectDeclaredInheritable(cur));
            final curId = cur.id;
            if (curId != null && curId.isNotEmpty) {
              final outerUses = useNodesByTargetId[curId];
              if (outerUses != null) {
                for (final outer in outerUses) {
                  if (!visitedNodes.contains(outer)) {
                    queue.add(outer);
                  }
                }
              }
            }
            cur = cur.parent;
          }
        }
        return inheritedOverrides;
      }

      // 只记录直接目标节点对应的 <use> 列表（零子树复制，避免 O(N×M) 内存），
      // 校验每个候选模板时沿其 parent 祖先链 O(depth) 按需汇总所有到达它的 <use> 路径
      // （包含直接引用、经 <symbol> 引用，以及经任意普通 <g> 祖先容器到达该节点的全部上下文）。
      final directTemplateCandidates = Set<SvgNode>.identity();
      final directUsesByNode = Map<SvgNode, List<SvgNode>>.identity();
      final unsafeSymbolRoots = Set<SvgNode>.identity();

      for (final entry in useNodesByTargetId.entries) {
        final useNodes = entry.value;
        final referenced = document.root.findById(entry.key);
        if (referenced == null) continue;

        final refTag = referenced.tagName.toLowerCase();
        if (refTag == 'symbol') {
          final vb =
              (referenced.getRawAttributeValue('viewBox') ??
                      referenced.getAttributeValue('viewBox')?.toString())
                  ?.trim();
          if (vb == null || vb.isEmpty) {
            unsafeSymbolRoots.add(referenced);
            continue;
          }
          directUsesByNode[referenced] = useNodes;
          for (final child in referenced.children) {
            directTemplateCandidates.add(child);
          }
        } else {
          directTemplateCandidates.add(referenced);
          directUsesByNode[referenced] = useNodes;
        }
      }

      for (final candidate in directTemplateCandidates) {
        var unsafe = false;
        var reachingCount = 0;
        List<SvgNode>? singleUseList;
        List<SvgNode>? combinedUses;
        SvgNode? ancestor = candidate;
        while (ancestor != null) {
          if (unsafeSymbolRoots.contains(ancestor)) {
            unsafe = true;
            break;
          }
          final uses = directUsesByNode[ancestor];
          if (uses != null && uses.isNotEmpty) {
            reachingCount += uses.length;
            if (singleUseList == null) {
              singleUseList = uses;
            } else {
              combinedUses ??= <SvgNode>[...singleUseList];
              combinedUses.addAll(uses);
            }
          }
          ancestor = ancestor.parent;
        }
        final allUses = combinedUses ?? singleUseList;
        if (unsafe || allUses == null || reachingCount < 2) {
          continue;
        }
        if (!isTemplateSubtreeSafe(candidate)) continue;
        final inheritedOverrides = collectInheritedOverridesForTarget(
          candidate,
          allUses,
        );
        final allOverridesIsolated = inheritedOverrides.every(
          (prop) =>
              !prop.startsWith('--') && nodeExplicitlyDeclares(candidate, prop),
        );
        if (allOverridesIsolated) {
          staticUseTemplateNodes.add(candidate);
        }
      }
    }

    final state = FluxdoSvgPrepState(
      hasAttributeSelectorCssRules: hasAttrSelectors,
      hasAnimatedDefinitions: hasAnimatedDefinitions,
      staticCssPrecomputed: true,
      pseudoRevisionAtPrecompute: pseudoRevision,
      allPropertiesPossible: allPropertiesPossible,
      presentProperties: presentProperties,
      inlineStyleRawByNode: inlineRaw,
      inlineStyleMapByNode: inlineMap,
      inlineStyleOverridesVisibilityNodes: inlineStyleOverridesVisibilityNodes,
      wrapperRenderChildrenByNode: wrapperRenderChildrenByNode,
      cssRulePropsByNode: cssRuleProps,
      cssClassNameByNode: cssClassNames,
      staticGeometryNodes: staticGeometryNodes,
      staticSubtreeCacheableNodes: staticSubtreeNodes,
      staticChildrenCacheableNodes: staticChildrenNodes,
      staticUseTemplateNodes: staticUseTemplateNodes,
      prunableHiddenNodes: prunableHiddenNodes,
      filterBackedStaticNodes: filterBackedStaticNodes,
      siblingRunsByContainer: siblingRunsByContainer,
    );
    document.renderExtensionState = state;
    return state;
  }

  @override
  bool documentHasProperty(SvgDocument document, String property) {
    final prep = prepOf(document);
    if (prep == null || prep.allPropertiesPossible) return true;
    return prep.presentProperties.contains(property);
  }

  @override
  bool canPruneHiddenSubtree(SvgDocument document, SvgNode node) =>
      prepOf(document)?.prunableHiddenNodes.contains(node) ?? false;

  static bool _isSelfFastHidden(FluxdoSvgPrepState prep, SvgNode node) {
    if (prep.inlineStyleOverridesVisibilityNodes.contains(node)) {
      return false;
    }
    final directOp = node.getAttributeValue('opacity');
    if (directOp is num && directOp <= 0.001) {
      return true;
    }
    final directVis = node.getAttributeValue('visibility');
    if ((directVis == 'hidden' || directVis == 'collapse') &&
        (node.children.isEmpty || prep.prunableHiddenNodes.contains(node))) {
      return true;
    }
    return false;
  }

  @override
  bool isFastPrunableHidden(SvgDocument document, SvgNode node) {
    final prep = prepOf(document);
    if (prep == null) return false;
    if (_isSelfFastHidden(prep, node)) {
      return true;
    }
    final wrappedKids = prep.wrapperRenderChildrenByNode[node];
    if (wrappedKids != null) {
      for (var i = 0; i < wrappedKids.length; i++) {
        if (!_isSelfFastHidden(prep, wrappedKids[i])) {
          return false;
        }
      }
      return true;
    }
    return false;
  }

  @override
  bool shouldPreserveDefinitionCaches(SvgDocument document) {
    final prep = prepOf(document);
    return prep != null && !prep.hasAnimatedDefinitions;
  }

  @override
  void onBeforePaint(
    SvgDocument document,
    ui.Size size, {
    required bool hasAnimations,
    double? animationTime,
    int? frameRevision,
  }) {
    final runtime = _runtimeOf(document);
    runtime.framePseudoSignature = pseudoStateSignature(
      document.pseudoClassState,
    );
    runtime.enforceLimits();
  }

  ({ui.Rect vb, int pw, int ph})? _resolveRasterLayerSpec(
    SvgDocument document,
    ui.Canvas canvas,
  ) {
    final vb = document.activeViewBox;
    if (vb == null || vb.width <= 0 || vb.height <= 0) {
      return null;
    }

    final totalMatrix = canvas.getTransform();
    // 仅在纯平移/缩放视图空间下按 activeViewBox 缓存位图，含旋转/斜切时回退 Picture。
    if (totalMatrix[1].abs() > 1e-3 || totalMatrix[4].abs() > 1e-3) {
      return null;
    }
    final scaleX = totalMatrix[0].abs();
    final scaleY = totalMatrix[5].abs();
    if (scaleX <= 0.01 || scaleY <= 0.01) {
      return null;
    }

    final maxScale = math.max(scaleX, scaleY).clamp(1.0, 3.0);
    final rawW = vb.width * maxScale;
    final rawH = vb.height * maxScale;
    const maxDim = 1600.0;
    final shrink = math.min(
      1.0,
      math.min(maxDim / math.max(1.0, rawW), maxDim / math.max(1.0, rawH)),
    );
    final pw = (rawW * shrink).ceil().clamp(1, 1600);
    final ph = (rawH * shrink).ceil().clamp(1, 1600);
    return (vb: vb, pw: pw, ph: ph);
  }

  bool _tryDrawCachedRasterLayer(
    SvgDocument document,
    ui.Canvas canvas,
    SvgNode node,
    _FluxdoSvgRuntimeCache runtime,
  ) {
    final spec = _resolveRasterLayerSpec(document, canvas);
    if (spec == null) return false;

    final pseudoRev = runtime.framePseudoSignature;
    final existing = runtime.touchRasterLayer(node);
    if (existing != null &&
        existing.image != null &&
        existing.pseudoRevision == pseudoRev &&
        existing.pixelWidth == spec.pw &&
        existing.pixelHeight == spec.ph) {
      canvas.drawImageRect(
        existing.image!,
        existing.srcRect,
        existing.dstRect,
        _kRasterLayerPaint,
      );
      return true;
    }
    return false;
  }

  /// 异步将已录制的含静态滤镜 `ui.Picture` 烤制为光栅位图，避免在 UI 线程调用 `toImageSync` 卡顿切页。
  void _scheduleAsyncRasterBake(
    SvgDocument document,
    ui.Canvas canvas,
    SvgNode node,
    _FluxdoSvgRuntimeCache runtime,
    ui.Picture sourcePicture,
  ) {
    if (runtime.disposed || runtime.rasterBaking.contains(node)) return;
    final spec = _resolveRasterLayerSpec(document, canvas);
    if (spec == null) return;

    final pseudoRev = runtime.framePseudoSignature;
    final vb = spec.vb;
    final pw = spec.pw;
    final ph = spec.ph;
    final sx = pw / vb.width;
    final sy = ph / vb.height;

    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..scale(sx, sy)
      ..translate(-vb.left, -vb.top)
      ..drawPicture(sourcePicture);
    final bakePicture = recorder.endRecording();

    runtime.rasterBaking.add(node);
    unawaited(
      bakePicture.toImage(pw, ph).then(
        (image) {
          bakePicture.dispose();
          runtime.rasterBaking.remove(node);
          if (runtime.disposed) {
            image.dispose();
            return;
          }
          final srcRect = ui.Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble());
          runtime.putRasterLayer(
            node,
            _RasterLayerCache(
              image: image,
              srcRect: srcRect,
              dstRect: vb,
              pseudoRevision: pseudoRev,
              pixelWidth: pw,
              pixelHeight: ph,
            ),
          );
        },
        onError: (_) {
          bakePicture.dispose();
          runtime.rasterBaking.remove(node);
        },
      ),
    );
  }

  @override
  bool paintNode(
    SvgDocument document,
    ui.Canvas canvas,
    SvgNode node, {
    required ui.Size viewportSize,
    required bool inUseContext,
    required bool hasDebugHighlight,
    required void Function(ui.Canvas targetCanvas) defaultPaint,
  }) {
    if (!enableStaticSubtreeCache || hasDebugHighlight) {
      return false;
    }
    final prep = prepOf(document);
    if (prep == null) {
      return false;
    }
    if (inUseContext) {
      if (!prep.staticUseTemplateNodes.contains(node)) {
        return false;
      }
    } else if (!prep.staticSubtreeCacheableNodes.contains(node)) {
      return false;
    }

    final runtime = _runtimeOf(document);
    final wantsRaster =
        !inUseContext && prep.filterBackedStaticNodes.contains(node);
    if (wantsRaster &&
        _tryDrawCachedRasterLayer(document, canvas, node, runtime)) {
      return true;
    }

    final pseudoRev = runtime.framePseudoSignature;
    final cache = runtime.nodePictures[node] ??= _NodePictureCache();
    var picture = cache.picture;
    if (picture != null &&
        (cache.pseudoRevision != pseudoRev || cache.viewport != viewportSize)) {
      picture.dispose();
      cache.picture = null;
      picture = null;
    }
    if (picture == null) {
      final recorder = ui.PictureRecorder();
      defaultPaint(ui.Canvas(recorder));
      picture = recorder.endRecording();
      cache
        ..picture = picture
        ..pseudoRevision = pseudoRev
        ..viewport = viewportSize;
    }
    canvas.drawPicture(picture);
    if (wantsRaster) {
      _scheduleAsyncRasterBake(document, canvas, node, runtime, picture);
    }
    return true;
  }

  @override
  bool paintNodeChildren(
    SvgDocument document,
    ui.Canvas canvas,
    SvgNode node, {
    required ui.Size viewportSize,
    required bool inUseContext,
    required bool hasDebugHighlight,
    required void Function(ui.Canvas targetCanvas) defaultPaintChildren,
  }) {
    if (!enableStaticSubtreeCache || inUseContext || hasDebugHighlight) {
      return false;
    }
    final prep = prepOf(document);
    if (prep == null || !prep.staticChildrenCacheableNodes.contains(node)) {
      return false;
    }

    final runtime = _runtimeOf(document);
    final wantsRaster = prep.filterBackedStaticNodes.contains(node);
    if (wantsRaster &&
        _tryDrawCachedRasterLayer(document, canvas, node, runtime)) {
      return true;
    }

    final pseudoRev = runtime.framePseudoSignature;
    final cache = runtime.nodeChildrenPictures[node] ??= _NodePictureCache();
    var picture = cache.picture;
    if (picture != null &&
        (cache.pseudoRevision != pseudoRev || cache.viewport != viewportSize)) {
      picture.dispose();
      cache.picture = null;
      picture = null;
    }
    if (picture == null) {
      final recorder = ui.PictureRecorder();
      defaultPaintChildren(ui.Canvas(recorder));
      picture = recorder.endRecording();
      cache
        ..picture = picture
        ..pseudoRevision = pseudoRev
        ..viewport = viewportSize;
    }
    canvas.drawPicture(picture);
    if (wantsRaster) {
      _scheduleAsyncRasterBake(document, canvas, node, runtime, picture);
    }
    return true;
  }

  @override
  bool paintSiblingChildren(
    SvgDocument document,
    ui.Canvas canvas,
    SvgNode parent,
    List<SvgNode> children, {
    required ui.Size viewportSize,
    required bool inUseContext,
    required bool hasDebugHighlight,
    required void Function(ui.Canvas targetCanvas, SvgNode child) paintChild,
  }) {
    if (!enableStaticSubtreeCache || inUseContext || hasDebugHighlight) {
      return false;
    }
    final prep = prepOf(document);
    final runs = prep?.siblingRunsByContainer[parent];
    if (runs == null || runs.isEmpty) {
      return false;
    }

    final runtime = _runtimeOf(document);
    final pseudoRev = runtime.framePseudoSignature;
    var caches = runtime.siblingRunPictures[parent];
    if (caches == null || caches.length != runs.length) {
      if (caches != null) {
        for (final entry in caches) {
          entry?.picture?.dispose();
        }
      }
      caches = List<_NodePictureCache?>.filled(runs.length, null);
      runtime.siblingRunPictures[parent] = caches;
    }

    var childIdx = 0;
    for (var r = 0; r < runs.length; r++) {
      final run = runs[r];
      while (childIdx < run.start && childIdx < children.length) {
        paintChild(canvas, children[childIdx++]);
      }

      var cache = caches[r];
      if (cache == null) {
        cache = _NodePictureCache();
        caches[r] = cache;
      }
      var picture = cache.picture;
      if (picture != null &&
          (cache.pseudoRevision != pseudoRev ||
              cache.viewport != viewportSize)) {
        picture.dispose();
        cache.picture = null;
        picture = null;
      }
      if (picture == null) {
        final recorder = ui.PictureRecorder();
        final recCanvas = ui.Canvas(recorder);
        final end = math.min(run.end, children.length);
        for (var k = run.start; k < end; k++) {
          paintChild(recCanvas, children[k]);
        }
        picture = recorder.endRecording();
        cache
          ..picture = picture
          ..pseudoRevision = pseudoRev
          ..viewport = viewportSize;
      }
      canvas.drawPicture(picture);
      childIdx = math.min(run.end, children.length);
    }

    while (childIdx < children.length) {
      paintChild(canvas, children[childIdx++]);
    }
    return true;
  }

  @override
  ({ui.Path path, ui.Rect bounds})? resolvePath(
    SvgDocument document,
    SvgNode node,
    String pathData, {
    required bool evenOdd,
    required ui.Path? Function(String normalizedPathData) buildPath,
  }) {
    final runtime = _runtimeOf(document);
    final nodeCache = runtime.nodePaths[node];
    if (nodeCache != null &&
        nodeCache.evenOdd == evenOdd &&
        (identical(nodeCache.rawData, pathData) ||
            nodeCache.rawData == pathData)) {
      return nodeCache.entry;
    }

    // 解包 CSS `d: path("...")` 语法。
    var normalized = pathData.trim();
    if (normalized.length > 7 &&
        normalized.toLowerCase().startsWith('path(')) {
      final match = _kCssPathWrapperPattern.firstMatch(normalized);
      if (match != null) {
        normalized = match.group(1)!;
      }
    }
    if (normalized.isEmpty) return null;

    final bucketKey = '${evenOdd ? 'e' : 'n'}:$normalized';
    var entry = runtime.parsedPaths[bucketKey];
    if (entry == null) {
      final path = buildPath(normalized);
      if (path == null) return null;
      path.fillType = evenOdd
          ? ui.PathFillType.evenOdd
          : ui.PathFillType.nonZero;
      entry = (path: path, bounds: path.getBounds());
      runtime.parsedPaths[bucketKey] = entry;
    }

    runtime.nodePaths[node] = _NodePathCache(pathData, evenOdd, entry);
    if (prepOf(document)?.staticGeometryNodes.contains(node) == true) {
      runtime.staticPaths.add(entry.path);
    }
    return entry;
  }

  @override
  ({ui.Path path, ui.Rect bounds})? resolvePolygonPath(
    SvgDocument document,
    SvgNode node,
    String pointsRaw, {
    required bool closePath,
    required bool evenOdd,
    required ui.Path? Function() buildPath,
  }) {
    final runtime = _runtimeOf(document);
    final existing = runtime.nodePolygons[node];
    if (existing != null &&
        existing.closePath == closePath &&
        existing.evenOdd == evenOdd &&
        (identical(existing.pointsRaw, pointsRaw) ||
            existing.pointsRaw == pointsRaw)) {
      return existing.entry;
    }
    final built = buildPath();
    if (built == null) return null;
    built.fillType = evenOdd
        ? ui.PathFillType.evenOdd
        : ui.PathFillType.nonZero;
    final entry = (path: built, bounds: built.getBounds());
    if (existing != null && !identical(existing.entry.path, entry.path)) {
      runtime.staticPaths.remove(existing.entry.path);
      runtime.pathMetrics.remove(existing.entry.path);
    }
    runtime.nodePolygons[node] = _NodePolygonCache(
      pointsRaw,
      closePath,
      evenOdd,
      entry,
    );
    if (prepOf(document)?.staticGeometryNodes.contains(node) == true) {
      runtime.staticPaths.add(entry.path);
    }
    return entry;
  }

  @override
  List<ui.PathMetric>? getPathMetrics(SvgDocument document, ui.Path path) {
    final runtime = _runtimeOf(document);
    if (!runtime.staticPaths.contains(path)) {
      return null;
    }
    return runtime.pathMetrics.putIfAbsent(
      path,
      () => path.computeMetrics().toList(growable: false),
    );
  }

  @override
  ({bool handled, String? value}) resolveInlineStyle(
    SvgDocument document,
    SvgNode node,
    String styleAttr,
    String property,
  ) {
    final runtime = _runtimeOf(document);
    var cache = runtime.nodeInlineStyles[node];
    if (cache == null || !identical(cache.raw, styleAttr)) {
      final prep = prepOf(document);
      final preRaw = prep?.inlineStyleRawByNode[node];
      Map<String, String> parsed;
      if (preRaw != null &&
          (identical(preRaw, styleAttr) || preRaw == styleAttr)) {
        parsed = prep!.inlineStyleMapByNode[node] ?? _kEmptyStringMap;
        if (styleAttr.contains('--')) {
          node.parseAndSetCustomProperties(styleAttr);
        }
      } else {
        if (styleAttr.contains('--')) {
          node.parseAndSetCustomProperties(styleAttr);
        }
        parsed = parseInlineStyleDeclarations(styleAttr);
      }
      cache = _NodeStyleCache(styleAttr, parsed);
      runtime.nodeInlineStyles[node] = cache;
    }
    if (cache.map.isEmpty) {
      return const (handled: true, value: null);
    }
    return (handled: true, value: cache.map[property]);
  }

  @override
  ({bool handled, String? value}) resolveCssRule(
    SvgDocument document,
    SvgNode node,
    String property,
    CssCascadeResolver resolver,
  ) {
    final prep = prepOf(document);
    final rules = document.cssSelectorRules;
    if (prep != null && prep.hasAttributeSelectorCssRules) {
      return const (handled: false, value: null);
    }
    if (prep == null &&
        rules != null &&
        rules.any((r) => r.selector.contains('['))) {
      return const (handled: false, value: null);
    }

    final runtime = _runtimeOf(document);
    final pseudoRev = runtime.framePseudoSignature;
    final currentClass = node.className;

    var cache = runtime.nodeCssRules[node];
    if (cache != null &&
        cache.pseudoRevision == pseudoRev &&
        cache.className == currentClass) {
      return (handled: true, value: cache.props[property]);
    }

    // 优先命中后台 isolate 预求值结果。
    if (prep != null &&
        prep.staticCssPrecomputed &&
        prep.pseudoRevisionAtPrecompute == pseudoRev &&
        prep.cssRulePropsByNode.containsKey(node) &&
        prep.cssClassNameByNode[node] == currentClass) {
      final preProps = prep.cssRulePropsByNode[node]!;
      cache = _NodeCssRuleCache(currentClass, pseudoRev, preProps);
      runtime.nodeCssRules[node] = cache;
      return (handled: true, value: preProps[property]);
    }

    final resolved = resolver.resolveAllStyleRulesOnly(node);
    cache = _NodeCssRuleCache(currentClass, pseudoRev, resolved);
    runtime.nodeCssRules[node] = cache;
    return (handled: true, value: resolved[property]);
  }

  @override
  bool tryApply2DTransform(
    SvgDocument document,
    ui.Canvas canvas,
    SvgNode node,
    String transformStr, {
    required String? originRaw,
    required String? transformBoxRaw,
    required bool inUseContext,
    required ui.Offset? Function() resolveOrigin,
  }) {
    if (inUseContext) return false;
    final runtime = _runtimeOf(document);
    final cache = runtime.nodeTransforms[node] ??= _NodeTransformCache();
    final prep = prepOf(document);
    final isStaticGeo = prep == null || prep.staticGeometryNodes.contains(node);

    ui.Offset? origin;
    if (originRaw != null && originRaw.isNotEmpty) {
      if (isStaticGeo &&
          cache.hasOrigin &&
          cache.originRaw == originRaw &&
          cache.boxRaw == transformBoxRaw) {
        origin = cache.origin;
      } else {
        origin = resolveOrigin();
        cache
          ..hasOrigin = true
          ..originRaw = originRaw
          ..boxRaw = transformBoxRaw
          ..origin = origin;
      }
    }

    final ox = origin?.dx ?? 0.0;
    final oy = origin?.dy ?? 0.0;

    if ((identical(cache.transformStr, transformStr) ||
            cache.transformStr == transformStr) &&
        cache.originDx == ox &&
        cache.originDy == oy) {
      if (cache.isIdentity) return true;
      final m = cache.matrix2D;
      if (m != null) {
        canvas.transform(m);
        return true;
      }
    }

    final transforms = SvgTransform.parse(transformStr);
    if (transforms.isEmpty) return true;
    if (transforms.any((t) => _is3DTransform(t.type))) {
      return false;
    }

    final matrix = _compose2DTransformMatrix(transforms, ox, oy);
    final isIdentity = _isIdentityMatrix2D(matrix);
    cache
      ..transformStr = transformStr
      ..originDx = ox
      ..originDy = oy
      ..isIdentity = isIdentity
      ..matrix2D = isIdentity ? null : matrix.storage;

    if (!isIdentity) {
      canvas.transform(matrix.storage);
    }
    return true;
  }

  @override
  ({
    List<SvgFilterPaintPass> passes,
    bool hasRegisteredSvgFilter,
  })? resolveFilter(
    SvgDocument document,
    SvgNode node,
    String rawFilter, {
    required String? singleUrlFilterId,
    required ui.Color? Function(String colorStr) parseColor,
    required ui.Color Function() resolveFallbackColor,
    required String? Function(Object? value) extractPaintServerId,
    required List<SvgFilterPaintPass> Function(String filterId)
    resolveRegisteredSvgFilter,
  }) {
    final filters = document.filters;

    // 1. 单一 SVG `<filter>` ID 引用。
    if (singleUrlFilterId != null) {
      if (filters != null && filters.hasFilter(singleUrlFilterId)) {
        return (
          passes: resolveRegisteredSvgFilter(singleUrlFilterId),
          hasRegisteredSvgFilter: true,
        );
      }
      // 未定义 `url(#missing)` 或空 `<filter>` 安全透传，绝不吞掉整个子树。
      return const (
        passes: <SvgFilterPaintPass>[SvgFilterPaintPass.identity],
        hasRegisteredSvgFilter: false,
      );
    }

    // 2. CSS Filter 函数链（drop-shadow / blur / grayscale 等，含混合 url(#id)）。
    final runtime = _runtimeOf(document);
    final lower = rawFilter.toLowerCase();
    final hasUrlRef = lower.contains('url(');
    final mayUseCurrentColor =
        lower.contains('drop-shadow(') || lower.contains('currentcolor');

    String? cacheKey;
    ui.Color? fallbackColor;
    if (!hasUrlRef) {
      if (mayUseCurrentColor) {
        fallbackColor = resolveFallbackColor();
        cacheKey = '$rawFilter|c:${fallbackColor.toARGB32()}';
      } else {
        cacheKey = rawFilter;
      }
      final cached = runtime.cssFilterPasses[cacheKey];
      if (cached != null) {
        return (passes: cached, hasRegisteredSvgFilter: false);
      }
    }

    final functions = _parseCssFilterFunctions(rawFilter);
    if (functions.isEmpty) {
      const identity = <SvgFilterPaintPass>[SvgFilterPaintPass.identity];
      if (cacheKey != null) runtime.cssFilterPasses[cacheKey] = identity;
      return const (passes: identity, hasRegisteredSvgFilter: false);
    }

    var passes = const <SvgFilterPaintPass>[SvgFilterPaintPass.identity];
    for (final fn in functions) {
      switch (fn.name) {
        case 'url':
          final urlId = extractPaintServerId('url(${fn.args})');
          if (urlId != null &&
              urlId.isNotEmpty &&
              filters != null &&
              filters.hasFilter(urlId)) {
            final svgPasses = resolveRegisteredSvgFilter(urlId);
            if (svgPasses.isNotEmpty) {
              passes = svgPasses;
            }
          }
        case 'drop-shadow':
          fallbackColor ??= resolveFallbackColor();
          passes = _applyCssDropShadow(
            passes,
            fn.args,
            parseColor: parseColor,
            fallbackColor: fallbackColor,
          );
        case 'blur':
          final radius = _parseCssFilterLength(fn.args.trim());
          if (radius != null && radius > 0.0) {
            final sigma = radius.clamp(0.0, _kMaxCssFilterBlurSigma).toDouble();
            final blur = ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: ui.TileMode.decal,
            );
            passes = passes
                .map((p) => _appendCssImageFilter(p, blur))
                .toList(growable: false);
          }
        case 'opacity':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 1.0).toDouble();
          if (amount != null && amount < 0.999) {
            final cf = ui.ColorFilter.matrix(<double>[
              1, 0, 0, 0, 0,
              0, 1, 0, 0, 0,
              0, 0, 1, 0, 0,
              0, 0, 0, amount, 0,
            ]);
            passes = passes
                .map((p) => _appendCssColorFilter(p, cf))
                .toList(growable: false);
          }
        case 'brightness':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 100.0).toDouble();
          if (amount != null && (amount - 1.0).abs() > 0.001) {
            final cf = ui.ColorFilter.matrix(<double>[
              amount, 0, 0, 0, 0,
              0, amount, 0, 0, 0,
              0, 0, amount, 0, 0,
              0, 0, 0, 1, 0,
            ]);
            passes = passes
                .map((p) => _appendCssColorFilter(p, cf))
                .toList(growable: false);
          }
        case 'contrast':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 100.0).toDouble();
          if (amount != null && (amount - 1.0).abs() > 0.001) {
            final bias = 0.5 * (1.0 - amount) * 255.0;
            final cf = ui.ColorFilter.matrix(<double>[
              amount, 0, 0, 0, bias,
              0, amount, 0, 0, bias,
              0, 0, amount, 0, bias,
              0, 0, 0, 1, 0,
            ]);
            passes = passes
                .map((p) => _appendCssColorFilter(p, cf))
                .toList(growable: false);
          }
        case 'grayscale':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 1.0).toDouble();
          if (amount != null && amount > 0.001) {
            final cf = SvgColorMatrixFilter(
              id: '',
              matrixType: SvgColorMatrixType.saturate,
              values: <double>[1.0 - amount],
            ).colorFilter();
            if (cf != null) {
              passes = passes
                  .map((p) => _appendCssColorFilter(p, cf))
                  .toList(growable: false);
            }
          }
        case 'saturate':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 100.0).toDouble();
          if (amount != null && (amount - 1.0).abs() > 0.001) {
            final cf = SvgColorMatrixFilter(
              id: '',
              matrixType: SvgColorMatrixType.saturate,
              values: <double>[amount],
            ).colorFilter();
            if (cf != null) {
              passes = passes
                  .map((p) => _appendCssColorFilter(p, cf))
                  .toList(growable: false);
            }
          }
        case 'hue-rotate':
          final deg = _parseCssFilterAngleDeg(fn.args);
          if (deg != null && (deg % 360.0).abs() > 0.001) {
            final cf = SvgColorMatrixFilter(
              id: '',
              matrixType: SvgColorMatrixType.hueRotate,
              values: <double>[deg],
            ).colorFilter();
            if (cf != null) {
              passes = passes
                  .map((p) => _appendCssColorFilter(p, cf))
                  .toList(growable: false);
            }
          }
        case 'sepia':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 1.0).toDouble();
          if (amount != null && amount > 0.001) {
            final inv = 1.0 - amount;
            final cf = ui.ColorFilter.matrix(<double>[
              0.393 + 0.607 * inv, 0.769 - 0.769 * inv, 0.189 - 0.189 * inv, 0, 0,
              0.349 - 0.349 * inv, 0.686 + 0.314 * inv, 0.168 - 0.168 * inv, 0, 0,
              0.272 - 0.272 * inv, 0.534 - 0.534 * inv, 0.131 + 0.869 * inv, 0, 0,
              0, 0, 0, 1, 0,
            ]);
            passes = passes
                .map((p) => _appendCssColorFilter(p, cf))
                .toList(growable: false);
          }
        case 'invert':
          final amount = _parseCssFilterNumberOrPercent(
            fn.args,
            1.0,
          )?.clamp(0.0, 1.0).toDouble();
          if (amount != null && amount > 0.001) {
            final scale = 1.0 - 2.0 * amount;
            final bias = amount * 255.0;
            final cf = ui.ColorFilter.matrix(<double>[
              scale, 0, 0, 0, bias,
              0, scale, 0, 0, bias,
              0, 0, scale, 0, bias,
              0, 0, 0, 1, 0,
            ]);
            passes = passes
                .map((p) => _appendCssColorFilter(p, cf))
                .toList(growable: false);
          }
        default:
          // 未知 CSS 滤镜函数安全透传，绝不吞图。
          break;
      }
    }

    final result = passes.isEmpty
        ? const <SvgFilterPaintPass>[SvgFilterPaintPass.identity]
        : passes;
    if (cacheKey != null) {
      runtime.cssFilterPasses[cacheKey] = result;
    }
    return (passes: result, hasRegisteredSvgFilter: false);
  }
}

// ============================================================================
// 私有辅助：静态子树分析、2D 变换合成与 CSS Filter 解析
// ============================================================================

bool _nodeHasExternalImage(SvgNode node) {
  if (node.tagName.toLowerCase() != 'image') return false;
  final href =
      (node.getAttributeValue('href') ?? node.getAttributeValue('xlink:href'))
          ?.toString()
          .trim();
  if (href == null || href.isEmpty) return true;
  return !href.startsWith('data:');
}

bool _nodeHasStaticVisualFilter(
  SvgNode node,
  SvgDocument document,
  Map<String, String>? inlineMap,
  Map<String, String>? cssMap,
) {
  final filterVal =
      inlineMap?['filter'] ??
      cssMap?['filter'] ??
      node.getAttributeValue('filter')?.toString();
  if (filterVal == null) return false;
  final trimmed = filterVal.trim();
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'none') return false;
  final match = _kUrlRefPattern.firstMatch(trimmed);
  if (match != null) {
    final filterId = match.group(1);
    return filterId != null &&
        (document.filters?.hasFilter(filterId) ?? false);
  }
  return trimmed.contains('(');
}

bool _nodeHasDynamicFilter(
  SvgNode node,
  SvgDocument document,
  Map<String, String>? inlineMap,
  Map<String, String>? cssMap,
) {
  final filters = document.filters;
  if (filters == null) return false;
  final filterVal =
      inlineMap?['filter'] ??
      cssMap?['filter'] ??
      node.getAttributeValue('filter')?.toString();
  if (filterVal == null || filterVal.isEmpty || filterVal == 'none') {
    return false;
  }
  final match = _kUrlRefPattern.firstMatch(filterVal);
  final filterId = match?.group(1) ?? filterVal.trim();
  if (!filters.hasFilter(filterId)) return false;
  for (final primitive in filters.getAllById(filterId)) {
    final typeName = primitive.runtimeType.toString();
    if (typeName.contains('Lighting') ||
        typeName.contains('Displacement') ||
        typeName.contains('Convolve')) {
      return true;
    }
  }
  return false;
}

bool _nodeReferencesAnyId(
  SvgNode node,
  Set<String> ids,
  Map<String, String>? inlineMap,
  Map<String, String>? cssMap,
) {
  bool checkString(String? value) {
    if (value == null || value.isEmpty) return false;
    if (value.startsWith('#')) {
      return ids.contains(value.substring(1).trim());
    }
    if (value.contains('url(')) {
      for (final m in _kUrlRefPattern.allMatches(value)) {
        final ref = m.group(1);
        if (ref != null && ids.contains(ref)) return true;
      }
    }
    return false;
  }

  for (final attr in node.attributes.values) {
    final v = attr.effectiveValue;
    if (v is String && checkString(v)) return true;
  }
  if (inlineMap != null) {
    for (final v in inlineMap.values) {
      if (checkString(v)) return true;
    }
  }
  if (cssMap != null) {
    for (final v in cssMap.values) {
      if (checkString(v)) return true;
    }
  }
  return false;
}

bool _is3DTransform(SvgTransformType type) {
  switch (type) {
    case SvgTransformType.translateZ:
    case SvgTransformType.translate3d:
    case SvgTransformType.rotateX:
    case SvgTransformType.rotateY:
    case SvgTransformType.rotateZ:
    case SvgTransformType.rotate3d:
    case SvgTransformType.scaleZ:
    case SvgTransformType.scale3d:
    case SvgTransformType.perspective:
    case SvgTransformType.matrix3d:
      return true;
    default:
      return false;
  }
}

Matrix4 _compose2DTransformMatrix(
  List<SvgTransform> transforms,
  double ox,
  double oy,
) {
  final matrix = Matrix4.identity();
  final hasOrigin = ox != 0.0 || oy != 0.0;
  if (hasOrigin) {
    matrix.translateByDouble(ox, oy, 0.0, 1.0);
  }

  for (final transform in transforms) {
    switch (transform.type) {
      case SvgTransformType.translate:
        final tx = transform.values.isNotEmpty ? transform.values[0] : 0.0;
        final ty = transform.values.length > 1 ? transform.values[1] : 0.0;
        if (tx != 0.0 || ty != 0.0) {
          matrix.translateByDouble(tx, ty, 0.0, 1.0);
        }
      case SvgTransformType.rotate:
        final angle = transform.values.isNotEmpty ? transform.values[0] : 0.0;
        final cx = transform.values.length > 1 ? transform.values[1] : 0.0;
        final cy = transform.values.length > 2 ? transform.values[2] : 0.0;
        final radians = angle * math.pi / 180.0;
        if (cx != 0.0 || cy != 0.0) {
          matrix.translateByDouble(cx, cy, 0.0, 1.0);
          matrix.rotateZ(radians);
          matrix.translateByDouble(-cx, -cy, 0.0, 1.0);
        } else if (radians != 0.0) {
          matrix.rotateZ(radians);
        }
      case SvgTransformType.scale:
        final sx = transform.values.isNotEmpty ? transform.values[0] : 1.0;
        final sy = transform.values.length > 1 ? transform.values[1] : sx;
        if (sx != 1.0 || sy != 1.0) {
          matrix.scaleByDouble(sx, sy, 1.0, 1.0);
        }
      case SvgTransformType.skewX:
        final angle = transform.values.isNotEmpty ? transform.values[0] : 0.0;
        final radians = angle * math.pi / 180.0;
        final tanValue = radians.isFinite ? math.tan(radians) : 0.0;
        if (tanValue != 0.0) {
          matrix.multiply(Matrix4.identity()..setEntry(0, 1, tanValue));
        }
      case SvgTransformType.skewY:
        final angle = transform.values.isNotEmpty ? transform.values[0] : 0.0;
        final radians = angle * math.pi / 180.0;
        final tanValue = radians.isFinite ? math.tan(radians) : 0.0;
        if (tanValue != 0.0) {
          matrix.multiply(Matrix4.identity()..setEntry(1, 0, tanValue));
        }
      case SvgTransformType.matrix:
        if (transform.values.length >= 6) {
          final custom = Matrix4.identity()
            ..setEntry(0, 0, transform.values[0])
            ..setEntry(1, 0, transform.values[1])
            ..setEntry(0, 1, transform.values[2])
            ..setEntry(1, 1, transform.values[3])
            ..setEntry(0, 3, transform.values[4])
            ..setEntry(1, 3, transform.values[5]);
          matrix.multiply(custom);
        }
      default:
        break;
    }
  }

  if (hasOrigin) {
    matrix.translateByDouble(-ox, -oy, 0.0, 1.0);
  }
  return matrix;
}

bool _isIdentityMatrix2D(Matrix4 matrix) {
  final s = matrix.storage;
  return (s[0] - 1.0).abs() < 1e-9 &&
      s[1].abs() < 1e-9 &&
      s[4].abs() < 1e-9 &&
      (s[5] - 1.0).abs() < 1e-9 &&
      s[12].abs() < 1e-9 &&
      s[13].abs() < 1e-9;
}

const double _kMaxCssFilterBlurSigma = 50.0;

List<({String name, String args})> _parseCssFilterFunctions(String raw) {
  final result = <({String name, String args})>[];
  final len = raw.length;
  var i = 0;

  while (i < len) {
    while (i < len && raw.codeUnitAt(i) <= 32) {
      i++;
    }
    if (i >= len) break;

    final nameStart = i;
    while (i < len) {
      final c = raw.codeUnitAt(i);
      if (c == 0x28 /* ( */ || c <= 32) break;
      i++;
    }
    final name = raw.substring(nameStart, i).trim().toLowerCase();
    while (i < len && raw.codeUnitAt(i) <= 32) {
      i++;
    }
    if (name.isEmpty || i >= len || raw.codeUnitAt(i) != 0x28 /* ( */) {
      while (i < len && raw.codeUnitAt(i) > 32) {
        i++;
      }
      continue;
    }

    i++;
    final argsStart = i;
    var depth = 1;
    while (i < len && depth > 0) {
      final c = raw.codeUnitAt(i);
      if (c == 0x28 /* ( */) {
        depth++;
      } else if (c == 0x29 /* ) */) {
        depth--;
      }
      i++;
    }
    if (depth != 0) break;
    final args = raw.substring(argsStart, i - 1).trim();
    result.add((name: name, args: args));
  }

  return result;
}

List<String> _splitCssTopLevelTokens(String input) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  var depth = 0;
  for (var i = 0; i < input.length; i++) {
    final c = input.codeUnitAt(i);
    if (c == 0x28 /* ( */) {
      depth++;
      buffer.writeCharCode(c);
    } else if (c == 0x29 /* ) */) {
      if (depth > 0) depth--;
      buffer.writeCharCode(c);
    } else if (depth == 0 && c <= 32) {
      if (buffer.isNotEmpty) {
        tokens.add(buffer.toString());
        buffer.clear();
      }
    } else {
      buffer.writeCharCode(c);
    }
  }
  if (buffer.isNotEmpty) {
    tokens.add(buffer.toString());
  }
  return tokens;
}

double? _parseCssFilterLength(String token) {
  final trimmed = token.trim().toLowerCase();
  if (trimmed.isEmpty) return null;
  final match = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+))(px|em|rem|pt|pc|in|cm|mm)?$',
  ).firstMatch(trimmed);
  if (match == null) return null;
  final value = double.tryParse(match.group(1)!);
  if (value == null || !value.isFinite) return null;
  switch (match.group(2)) {
    case 'em':
    case 'rem':
    case 'pc':
      return value * 16.0;
    case 'pt':
      return value * (96.0 / 72.0);
    case 'in':
      return value * 96.0;
    case 'cm':
      return value * (96.0 / 2.54);
    case 'mm':
      return value * (96.0 / 25.4);
    case 'px':
    case null:
    default:
      return value;
  }
}

double? _parseCssFilterNumberOrPercent(String raw, double defaultValue) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return defaultValue;
  if (trimmed.endsWith('%')) {
    final v = double.tryParse(trimmed.substring(0, trimmed.length - 1).trim());
    return (v != null && v.isFinite) ? v / 100.0 : null;
  }
  final v = double.tryParse(trimmed);
  return (v != null && v.isFinite) ? v : null;
}

double? _parseCssFilterAngleDeg(String raw) {
  final trimmed = raw.trim().toLowerCase();
  if (trimmed.isEmpty) return 0.0;
  final match = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+))(deg|rad|grad|turn)?$',
  ).firstMatch(trimmed);
  if (match == null) return null;
  final value = double.tryParse(match.group(1)!);
  if (value == null || !value.isFinite) return null;
  switch (match.group(2)) {
    case 'rad':
      return value * (180.0 / math.pi);
    case 'grad':
      return value * 0.9;
    case 'turn':
      return value * 360.0;
    case 'deg':
    case null:
    default:
      return value;
  }
}

List<SvgFilterPaintPass> _applyCssDropShadow(
  List<SvgFilterPaintPass> input,
  String args, {
  required ui.Color? Function(String colorStr) parseColor,
  required ui.Color fallbackColor,
}) {
  final tokens = _splitCssTopLevelTokens(args);
  if (tokens.length < 2) return input;

  final lengths = <double>[];
  ui.Color? shadowColor;
  for (final token in tokens) {
    final length = _parseCssFilterLength(token);
    if (length != null) {
      lengths.add(length);
      continue;
    }
    if (token.toLowerCase() == 'currentcolor') {
      shadowColor = fallbackColor;
      continue;
    }
    final parsedColor = parseColor(token);
    if (parsedColor != null) {
      shadowColor = parsedColor;
    }
  }

  if (lengths.length < 2) return input;

  final dx = lengths[0];
  final dy = lengths[1];
  final blurRadius = lengths.length >= 3 ? math.max(0.0, lengths[2]) : 0.0;
  final sigma = (blurRadius / 2.0)
      .clamp(0.0, _kMaxCssFilterBlurSigma)
      .toDouble();
  final effectiveColor = shadowColor ?? fallbackColor;
  if (effectiveColor.a <= 0.001) return input;

  final blurFilter = sigma > 0.0
      ? ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: ui.TileMode.decal,
        )
      : null;
  final tintColorFilter = ui.ColorFilter.mode(
    effectiveColor,
    ui.BlendMode.srcIn,
  );

  final shadowPasses = input.map((pass) {
    if (pass.colorFilter == null) {
      return pass.copyWith(
        imageFilter: blurFilter != null
            ? _composeCssImageFilters(blurFilter, pass.imageFilter)
            : pass.imageFilter,
        colorFilter: tintColorFilter,
        blendMode: ui.BlendMode.srcOver,
        offset: pass.offset + ui.Offset(dx, dy),
      );
    }

    ui.ImageFilter chain = pass.colorFilter!;
    if (pass.imageFilter != null) {
      chain = ui.ImageFilter.compose(outer: chain, inner: pass.imageFilter!);
    }
    chain = ui.ImageFilter.compose(outer: tintColorFilter, inner: chain);
    if (blurFilter != null) {
      chain = ui.ImageFilter.compose(outer: blurFilter, inner: chain);
    }
    return SvgFilterPaintPass(
      imageFilter: chain,
      blendMode: ui.BlendMode.srcOver,
      offset: pass.offset + ui.Offset(dx, dy),
      paintFill: pass.paintFill,
      paintStroke: pass.paintStroke,
      fillColorOverride: pass.fillColorOverride,
      strokeColorOverride: pass.strokeColorOverride,
    );
  }).toList(growable: false);

  return <SvgFilterPaintPass>[...shadowPasses, ...input];
}

ui.ImageFilter _composeCssImageFilters(
  ui.ImageFilter outer,
  ui.ImageFilter? inner,
) => inner == null ? outer : ui.ImageFilter.compose(outer: outer, inner: inner);

SvgFilterPaintPass _appendCssImageFilter(
  SvgFilterPaintPass pass,
  ui.ImageFilter outer,
) {
  if (pass.colorFilter == null) {
    return pass.copyWith(
      imageFilter: _composeCssImageFilters(outer, pass.imageFilter),
    );
  }
  ui.ImageFilter chain = pass.colorFilter!;
  if (pass.imageFilter != null) {
    chain = ui.ImageFilter.compose(outer: chain, inner: pass.imageFilter!);
  }
  return SvgFilterPaintPass(
    imageFilter: ui.ImageFilter.compose(outer: outer, inner: chain),
    blendMode: pass.blendMode,
    offset: pass.offset,
    paintFill: pass.paintFill,
    paintStroke: pass.paintStroke,
    fillColorOverride: pass.fillColorOverride,
    strokeColorOverride: pass.strokeColorOverride,
  );
}

SvgFilterPaintPass _appendCssColorFilter(
  SvgFilterPaintPass pass,
  ui.ColorFilter outer,
) {
  if (pass.imageFilter == null && pass.colorFilter == null) {
    return pass.copyWith(colorFilter: outer);
  }
  ui.ImageFilter chain = outer;
  if (pass.colorFilter != null) {
    chain = ui.ImageFilter.compose(outer: chain, inner: pass.colorFilter!);
  }
  if (pass.imageFilter != null) {
    chain = ui.ImageFilter.compose(outer: chain, inner: pass.imageFilter!);
  }
  return SvgFilterPaintPass(
    imageFilter: chain,
    blendMode: pass.blendMode,
    offset: pass.offset,
    paintFill: pass.paintFill,
    paintStroke: pass.paintStroke,
    fillColorOverride: pass.fillColorOverride,
    strokeColorOverride: pass.strokeColorOverride,
  );
}
