// 按语义集中注册自绘与字体图标。接入边界见 docs/icon-guidelines.md §应用接入。
library;

import 'package:flutter/widgets.dart';
import 'package:material_symbols_icons/symbols.dart';

import 'icon_painters.dart';

/// Material Symbols 全局轴默认：fill=0 走线框，weight/grade/opticalSize
/// 给出与现有视觉匹配的中性值。状态类图标需在使用处显式传 `fill: 1`。
const appIconThemeDefaults = IconThemeData(
  size: 24,
  fill: 0,
  weight: 400,
  grade: 0,
  opticalSize: 24,
);

/// 段落中的 Material Symbols 与 Icon 使用同一组可变字体轴。
List<FontVariation> appIconFontVariations(IconThemeData theme) => [
  if (theme.fill != null) FontVariation('FILL', theme.fill!),
  if (theme.weight != null) FontVariation('wght', theme.weight!),
  if (theme.grade != null) FontVariation('GRAD', theme.grade!),
  if (theme.opticalSize != null) FontVariation('opsz', theme.opticalSize!),
];

/// 自绘和字体图标的共同描述。AppIcon 也接受原始 [IconData]。
sealed class AppIconSpec {
  const AppIconSpec();
}

/// 字体图标（Material Symbols 等）。
class AppFontIcon extends AppIconSpec {
  final IconData data;
  const AppFontIcon(this.data);
}

/// 自绘图标。由 [IconPainterBuilder] 按颜色、填充进度和线宽创建画笔。
///
/// `fill` 由 AppIcon 从调用参数或 IconTheme 取得，单形态图标可忽略。
class AppCustomIcon extends AppIconSpec {
  final IconPainterBuilder painterBuilder;

  /// 设计稿尺寸（painter 用归一化坐标时应基于此 box）。渲染时按 size 缩放。
  final Size designSize;

  /// 前进、后退等与阅读方向有关的操作跟随布局翻转。
  final bool matchTextDirection;
  const AppCustomIcon(
    this.painterBuilder, {
    this.designSize = const Size(24, 24),
    this.matchTextDirection = false,
  });
}

/// 由 AppIcon 在渲染时注入绘制参数。
typedef IconPainterBuilder =
    CustomPainter Function({
      required Color color,
      required double fill,
      required double strokeWidth,
    });

/// 需要统一的 [AppIconSpec] 类型时，显式包装 [IconData]。
extension IconDataToSpec on IconData {
  AppFontIcon get asSpec => AppFontIcon(this);
}

/// 仅暴露图标值。新增图标优先自绘，字体兼容项使用 Material Symbols Rounded。
abstract final class AppIcons {
  // 编辑与附件。
  static final addCommentBubble = AppCustomIcon(
    EditingGlyph.addCommentBubble.painter,
  );
  static final addPhoto = AppCustomIcon(EditingGlyph.addPhoto.painter);
  static final alignCenter = AppCustomIcon(EditingGlyph.alignCenter.painter);
  static final alignRight = AppCustomIcon(EditingGlyph.alignRight.painter);
  static final backspace = AppCustomIcon(
    EditingGlyph.backspace.painter,
    matchTextDirection: true,
  );
  static final boxChecked = AppCustomIcon(EditingGlyph.boxChecked.painter);
  static final boxUnchecked = AppCustomIcon(EditingGlyph.boxUnchecked.painter);
  static final calendarDone = AppCustomIcon(EditingGlyph.calendarDone.painter);
  static final carousel = AppCustomIcon(EditingGlyph.carousel.painter);
  static final clipboardGo = AppCustomIcon(EditingGlyph.clipboardGo.painter);
  static final colorPicker = AppCustomIcon(EditingGlyph.colorPicker.painter);
  static final columns = AppCustomIcon(EditingGlyph.columns.painter);
  static final cursor = AppCustomIcon(EditingGlyph.cursor.painter);
  static final deselect = AppCustomIcon(EditingGlyph.deselect.painter);
  static final dragHandle = AppCustomIcon(EditingGlyph.dragHandle.painter);
  static final droplet = AppCustomIcon(EditingGlyph.droplet.painter);
  static final editNote = AppCustomIcon(EditingGlyph.editNote.painter);
  static final enter = AppCustomIcon(
    EditingGlyph.enter.painter,
    matchTextDirection: true,
  );
  static final file = AppCustomIcon(EditingGlyph.file.painter);
  static final film = AppCustomIcon(EditingGlyph.film.painter);
  static final grabBar = AppCustomIcon(EditingGlyph.grabBar.painter);
  static final hand = AppCustomIcon(EditingGlyph.hand.painter);
  static final hash = AppCustomIcon(EditingGlyph.hash.painter);
  static final imageSize = AppCustomIcon(EditingGlyph.imageSize.painter);
  static final magicWand = AppCustomIcon(EditingGlyph.magicWand.painter);
  static final paintBrush = AppCustomIcon(EditingGlyph.paintBrush.painter);
  static final crop = AppCustomIcon(PhotoGlyph.crop.painter);
  static final photoFilter = AppCustomIcon(PhotoGlyph.photoFilter.painter);
  static final aspectRatio = AppCustomIcon(PhotoGlyph.aspectRatio.painter);
  static final straighten = AppCustomIcon(PhotoGlyph.straighten.painter);
  static final flipHorizontal = AppCustomIcon(
    PhotoGlyph.flipHorizontal.painter,
  );
  static final perspective = AppCustomIcon(PhotoGlyph.perspective.painter);
  static final distortion = AppCustomIcon(PhotoGlyph.distortion.painter);
  static final freeTransform = AppCustomIcon(PhotoGlyph.freeTransform.painter);
  static final exposure = AppCustomIcon(PhotoGlyph.exposure.painter);
  static final brightness = AppCustomIcon(PhotoGlyph.brightness.painter);
  static final hue = AppCustomIcon(PhotoGlyph.hue.painter);
  static final temperature = AppCustomIcon(PhotoGlyph.temperature.painter);
  static final fade = AppCustomIcon(PhotoGlyph.fade.painter);
  static final markRectangle = AppCustomIcon(PhotoGlyph.markRectangle.painter);
  static final markCircle = AppCustomIcon(PhotoGlyph.markCircle.painter);
  static final markLine = AppCustomIcon(PhotoGlyph.markLine.painter);
  static final markDash = AppCustomIcon(PhotoGlyph.markDash.painter);
  static final markDashDot = AppCustomIcon(PhotoGlyph.markDashDot.painter);
  static final markHexagon = AppCustomIcon(PhotoGlyph.markHexagon.painter);
  static final markPolygon = AppCustomIcon(PhotoGlyph.markPolygon.painter);
  static final eraser = AppCustomIcon(PhotoGlyph.eraser.painter);
  static final password = AppCustomIcon(EditingGlyph.password.painter);
  static final pen = AppCustomIcon(EditingGlyph.pen.painter);
  static final pointRight = AppCustomIcon(EditingGlyph.pointRight.painter);
  static final saveFile = AppCustomIcon(EditingGlyph.saveFile.painter);
  static final scissors = AppCustomIcon(EditingGlyph.scissors.painter);
  static final space = AppCustomIcon(EditingGlyph.space.painter);
  static final textLines = AppCustomIcon(EditingGlyph.textLines.painter);
  static final wrapText = AppCustomIcon(
    EditingGlyph.wrapText.painter,
    matchTextDirection: true,
  );

  // 话题与用户。
  static final applause = AppCustomIcon(CommunityGlyph.applause.painter);
  static final assignUser = AppCustomIcon(CommunityGlyph.assignUser.painter);
  static final bookmarkAdd = AppCustomIcon(CommunityGlyph.bookmarkAdd.painter);
  static final bookmarkRemove = AppCustomIcon(
    CommunityGlyph.bookmarkRemove.painter,
  );
  static final cake = AppCustomIcon(CommunityGlyph.cake.painter);
  static final categories = AppCustomIcon(CommunityGlyph.categories.painter);
  static final chatRead = AppCustomIcon(CommunityGlyph.chatRead.painter);
  static final discussion = AppCustomIcon(CommunityGlyph.discussion.painter);
  static final feed = AppCustomIcon(CommunityGlyph.feed.painter);
  static final groupAdd = AppCustomIcon(CommunityGlyph.groupAdd.painter);
  static final groupRemove = AppCustomIcon(CommunityGlyph.groupRemove.painter);
  static final hot = AppCustomIcon(CommunityGlyph.hot.painter);
  static final idCard = AppCustomIcon(CommunityGlyph.idCard.painter);
  static final idea = AppCustomIcon(CommunityGlyph.idea.painter);
  static final like = AppCustomIcon(CommunityGlyph.like.painter);
  static final location = AppCustomIcon(CommunityGlyph.location.painter);
  static final map = AppCustomIcon(CommunityGlyph.map.painter);
  static final nestedReply = AppCustomIcon(
    CommunityGlyph.nestedReply.painter,
    matchTextDirection: true,
  );
  static final readLater = AppCustomIcon(CommunityGlyph.readLater.painter);
  static final removeUser = AppCustomIcon(CommunityGlyph.removeUser.painter);
  static final searchList = AppCustomIcon(CommunityGlyph.searchList.painter);
  static final searchUser = AppCustomIcon(CommunityGlyph.searchUser.painter);
  static final thinking = AppCustomIcon(CommunityGlyph.thinking.painter);
  static final tip = AppCustomIcon(CommunityGlyph.tip.painter);
  static final trophy = AppCustomIcon(CommunityGlyph.trophy.painter);
  static final unassignUser = AppCustomIcon(
    CommunityGlyph.unassignUser.painter,
  );
  static final unpin = AppCustomIcon(CommunityGlyph.unpin.painter);
  static final unreadMail = AppCustomIcon(CommunityGlyph.unreadMail.painter);
  static final votes = AppCustomIcon(CommunityGlyph.votes.painter);
  static final wave = AppCustomIcon(CommunityGlyph.wave.painter);

  // 服务与工具。
  static final balanceLocked = AppCustomIcon(
    IntegrationGlyph.balanceLocked.painter,
  );
  static final chip = AppCustomIcon(IntegrationGlyph.chip.painter);
  static final cloudDone = AppCustomIcon(IntegrationGlyph.cloudDone.painter);
  static final cloudError = AppCustomIcon(IntegrationGlyph.cloudError.painter);

  /// 与云状态图标轮廓一致的底层，避免叠放时后面的图案透过镂空。
  static final cloudLayer = AppCustomIcon(SettingsGlyph.cloud.painter);
  static final cloudDownload = AppCustomIcon(
    IntegrationGlyph.cloudDownload.painter,
  );
  static final coin = AppCustomIcon(IntegrationGlyph.coin.painter);
  static final cube = AppCustomIcon(IntegrationGlyph.cube.painter);
  static final developer = AppCustomIcon(IntegrationGlyph.developer.painter);
  static final devices = AppCustomIcon(IntegrationGlyph.devices.painter);
  static final hierarchy = AppCustomIcon(IntegrationGlyph.hierarchy.painter);
  static final install = AppCustomIcon(IntegrationGlyph.install.painter);
  static final joinBranches = AppCustomIcon(
    IntegrationGlyph.joinBranches.painter,
  );
  static final lab = AppCustomIcon(IntegrationGlyph.lab.painter);
  static final lightning = AppCustomIcon(IntegrationGlyph.lightning.painter);
  static final payment = AppCustomIcon(IntegrationGlyph.payment.painter);
  static final plug = AppCustomIcon(IntegrationGlyph.plug.painter);
  static final power = AppCustomIcon(IntegrationGlyph.power.painter);
  static final pulse = AppCustomIcon(IntegrationGlyph.pulse.painter);
  static final receipt = AppCustomIcon(IntegrationGlyph.receipt.painter);
  static final robot = AppCustomIcon(IntegrationGlyph.robot.painter);
  static final screenLock = AppCustomIcon(IntegrationGlyph.screenLock.painter);
  static final secureLock = AppCustomIcon(IntegrationGlyph.secureLock.painter);
  static final shoppingBag = AppCustomIcon(
    IntegrationGlyph.shoppingBag.painter,
  );
  static final stats = AppCustomIcon(IntegrationGlyph.stats.painter);
  static final store = AppCustomIcon(IntegrationGlyph.store.painter);
  static final syncError = AppCustomIcon(IntegrationGlyph.syncError.painter);
  static final trend = AppCustomIcon(IntegrationGlyph.trend.painter);
  static final update = AppCustomIcon(IntegrationGlyph.update.painter);
  static final walletBalance = AppCustomIcon(
    IntegrationGlyph.walletBalance.painter,
  );
  static final wrench = AppCustomIcon(IntegrationGlyph.wrench.painter);

  // 方向与操作。
  static final arrowOut = AppCustomIcon(ControlGlyph.arrowOut.painter);
  static final cameraOff = AppCustomIcon(ControlGlyph.cameraOff.painter);
  static final dot = AppCustomIcon(ControlGlyph.dot.painter);
  static final doubleDown = AppCustomIcon(ControlGlyph.doubleDown.painter);
  static final doubleRight = AppCustomIcon(
    ControlGlyph.doubleRight.painter,
    matchTextDirection: true,
  );
  static final doubleUp = AppCustomIcon(ControlGlyph.doubleUp.painter);
  static final firstPage = AppCustomIcon(
    ControlGlyph.firstPage.painter,
    matchTextDirection: true,
  );
  static final fold = AppCustomIcon(ControlGlyph.fold.painter);
  static final folderOff = AppCustomIcon(ControlGlyph.folderOff.painter);
  static final folderOpen = AppCustomIcon(ControlGlyph.folderOpen.painter);
  static final gridOff = AppCustomIcon(ControlGlyph.gridOff.painter);
  static final hourglass = AppCustomIcon(ControlGlyph.hourglass.painter);
  static final infinity = AppCustomIcon(ControlGlyph.infinity.painter);
  static final lastPage = AppCustomIcon(
    ControlGlyph.lastPage.painter,
    matchTextDirection: true,
  );
  static final layersOff = AppCustomIcon(ControlGlyph.layersOff.painter);
  static final microphoneOff = AppCustomIcon(
    ControlGlyph.microphoneOff.painter,
  );
  static final minusCircle = AppCustomIcon(ControlGlyph.minusCircle.painter);
  static final newFolder = AppCustomIcon(ControlGlyph.newFolder.painter);
  static final repeat = AppCustomIcon(ControlGlyph.repeat.painter);
  static final reset = AppCustomIcon(ControlGlyph.reset.painter);
  static final restoreTrash = AppCustomIcon(ControlGlyph.restoreTrash.painter);
  static final rotateScreen = AppCustomIcon(ControlGlyph.rotateScreen.painter);
  static final skipNext = AppCustomIcon(ControlGlyph.skipNext.painter);
  static final steps = AppCustomIcon(ControlGlyph.steps.painter);
  static final stop = AppCustomIcon(ControlGlyph.stop.painter);
  static final swipeDown = AppCustomIcon(ControlGlyph.swipeDown.painter);
  static final swipeLeft = AppCustomIcon(ControlGlyph.swipeLeft.painter);
  static final tab = AppCustomIcon(ControlGlyph.tab.painter);
  static final tabs = AppCustomIcon(ControlGlyph.tabs.painter);
  static final toBottom = AppCustomIcon(ControlGlyph.toBottom.painter);
  static final toTop = AppCustomIcon(ControlGlyph.toTop.painter);
  static final unfold = AppCustomIcon(ControlGlyph.unfold.painter);
  static final videoOff = AppCustomIcon(ControlGlyph.videoOff.painter);

  // 主导航共用轮廓，选中进度由宿主传入。
  static final home = AppCustomIcon(NavigationGlyph.home.painter);
  static final miniApps = AppCustomIcon(NavigationGlyph.miniApps.painter);
  static final metaverse = AppCustomIcon(NavigationGlyph.metaverse.painter);
  static final profile = AppCustomIcon(NavigationGlyph.profile.painter);
  static final bookmark = AppCustomIcon(NavigationGlyph.bookmark.painter);
  static final history = AppCustomIcon(NavigationGlyph.history.painter);
  static final draft = AppCustomIcon(NavigationGlyph.draft.painter);
  static final mail = AppCustomIcon(NavigationGlyph.mail.painter);
  static final chat = AppCustomIcon(NavigationGlyph.chat.painter);
  static final followingFeed = feed;
  static final notification = AppCustomIcon(
    NavigationGlyph.notification.painter,
  );
  static final notificationTracking = AppCustomIcon(
    NavigationGlyph.notificationTracking.painter,
  );
  static final notificationWatching = AppCustomIcon(
    NavigationGlyph.notificationWatching.painter,
  );
  static final notificationNewTopic = AppCustomIcon(
    InterfaceGlyph.notificationNewTopic.painter,
  );
  static final plugin = AppCustomIcon(IntegrationGlyph.plugin.painter);

  // 个人中心与设置。与导航入口语义相同的图标直接复用上面的定义。
  static final privacy = AppCustomIcon(SettingsGlyph.privacy.painter);
  static final anonymousShare = AppCustomIcon(
    SettingsGlyph.anonymousShare.painter,
  );
  static final settings = AppCustomIcon(SettingsGlyph.settings.painter);
  static final magnifier = AppCustomIcon(SettingsGlyph.magnifier.painter);
  static final reading = AppCustomIcon(SettingsGlyph.reading.painter);
  static final tune = AppCustomIcon(SettingsGlyph.tune.painter);
  static final speed = AppCustomIcon(SettingsGlyph.speed.painter);
  static final layers = AppCustomIcon(SettingsGlyph.layers.painter);
  static final nodes = AppCustomIcon(SettingsGlyph.nodes.painter);

  // 跨页面的同一操作共用语义入口，菜单、手势与设置不各自挑选图形。
  static final nestedView = nodes;
  static final topLevelOnly = hierarchy;
  static final readerMode = reading;
  static final readingSettings = tune;
  static final preferences = settings;
  static final mixOptimize = magicWand;

  static final network = AppCustomIcon(SettingsGlyph.network.painter);
  static final traffic = AppCustomIcon(SettingsGlyph.traffic.painter);
  static final darkMode = AppCustomIcon(SettingsGlyph.darkMode.painter);
  static final palette = AppCustomIcon(SettingsGlyph.palette.painter);
  static final bottomBar = AppCustomIcon(SettingsGlyph.bottomBar.painter);
  static final storage = AppCustomIcon(SettingsGlyph.storage.painter);
  static final bookmarkSync = AppCustomIcon(SettingsGlyph.bookmarkSync.painter);
  static final keyboard = AppCustomIcon(SettingsGlyph.keyboard.painter);
  static final about = AppCustomIcon(SettingsGlyph.about.painter);
  static final article = AppCustomIcon(SettingsGlyph.article.painter);
  static final manageAccount = AppCustomIcon(
    SettingsGlyph.manageAccount.painter,
  );
  static final people = AppCustomIcon(SettingsGlyph.people.painter);
  static final pending = AppCustomIcon(SettingsGlyph.pending.painter);
  static final medal = AppCustomIcon(SettingsGlyph.medal.painter);
  static final verifiedUser = AppCustomIcon(SettingsGlyph.verifiedUser.painter);
  static final link = AppCustomIcon(SettingsGlyph.link.painter);
  static final exportHistory = AppCustomIcon(
    SettingsGlyph.exportHistory.painter,
  );
  static final download = AppCustomIcon(SettingsGlyph.download.painter);
  static final assistant = AppCustomIcon(SettingsGlyph.assistant.painter);
  static final logout = AppCustomIcon(SettingsGlyph.logout.painter);
  static final listView = AppCustomIcon(SettingsGlyph.listView.painter);
  static final detailedList = AppCustomIcon(SettingsGlyph.detailedList.painter);
  static final mouse = AppCustomIcon(SettingsGlyph.mouse.painter);
  static final fingerTap = AppCustomIcon(SettingsGlyph.fingerTap.painter);
  static final gesture = AppCustomIcon(SettingsGlyph.gesture.painter);
  static final themeMode = AppCustomIcon(SettingsGlyph.themeMode.painter);
  static final corner = AppCustomIcon(SettingsGlyph.corner.painter);
  static final contrast = AppCustomIcon(SettingsGlyph.contrast.painter);
  static final photo = AppCustomIcon(SettingsGlyph.photo.painter);
  static final appBadge = AppCustomIcon(SettingsGlyph.appBadge.painter);
  static final textSize = AppCustomIcon(SettingsGlyph.textSize.painter);
  static final smile = AppCustomIcon(SmileyPainter.new);
  static final display = AppCustomIcon(SettingsGlyph.display.painter);
  static final cards = AppCustomIcon(SettingsGlyph.cards.painter);
  static final swipe = AppCustomIcon(SettingsGlyph.swipe.painter);
  static final motion = AppCustomIcon(SettingsGlyph.motion.painter);
  static final blur = AppCustomIcon(SettingsGlyph.blur.painter);
  static final preview = AppCustomIcon(SettingsGlyph.preview.painter);
  static final filter = AppCustomIcon(SettingsGlyph.filter.painter);
  static final keywordFilter = AppCustomIcon(
    SettingsGlyph.keywordFilter.painter,
  );
  static final key = AppCustomIcon(SettingsGlyph.key.painter);
  static final compass = AppCustomIcon(SettingsGlyph.compass.painter);
  static final folder = AppCustomIcon(SettingsGlyph.folder.painter);
  static final calendar = AppCustomIcon(SettingsGlyph.calendar.painter);
  static final checklist = AppCustomIcon(SettingsGlyph.checklist.painter);
  static final reload = AppCustomIcon(SettingsGlyph.reload.painter);
  static final webView = AppCustomIcon(SettingsGlyph.webView.painter);
  static final fingerprint = AppCustomIcon(SettingsGlyph.fingerprint.painter);
  static final swap = AppCustomIcon(SettingsGlyph.swap.painter);
  static final timer = AppCustomIcon(SettingsGlyph.timer.painter);
  static final cloudUpload = AppCustomIcon(SettingsGlyph.cloudUpload.painter);
  static final diagnose = AppCustomIcon(SettingsGlyph.diagnose.painter);
  static final debug = AppCustomIcon(SettingsGlyph.debug.painter);
  static final clean = AppCustomIcon(SettingsGlyph.clean.painter);
  static final database = AppCustomIcon(SettingsGlyph.database.painter);
  static final sourceCode = AppCustomIcon(SettingsGlyph.sourceCode.painter);
  static final cookie = AppCustomIcon(SettingsGlyph.cookie.painter);
  static final scan = AppCustomIcon(SettingsGlyph.scan.painter);
  static final login = AppCustomIcon(SettingsGlyph.login.painter);
  static final qrCode = AppCustomIcon(SettingsGlyph.qrCode.painter);
  static final account = AppCustomIcon(SettingsGlyph.account.painter);
  static final sync = AppCustomIcon(SettingsGlyph.sync.painter);
  static final backup = AppCustomIcon(SettingsGlyph.backup.painter);
  static final festival = AppCustomIcon(SettingsGlyph.festival.painter);
  static final lightMode = AppCustomIcon(SettingsGlyph.lightMode.painter);
  static final routeSplit = AppCustomIcon(SettingsGlyph.routeSplit.painter);
  static final phone = AppCustomIcon(SettingsGlyph.phone.painter);

  // 话题和帖子操作
  static final heart = AppCustomIcon(ContentGlyph.heart.painter);
  static final reply = AppCustomIcon(ContentGlyph.reply.painter);
  static final share = AppCustomIcon(ContentGlyph.share.painter);
  static final compose = AppCustomIcon(ContentGlyph.compose.painter);
  static final boost = AppCustomIcon(ContentGlyph.boost.painter);
  static final moreHoriz = AppCustomIcon(ContentGlyph.moreHoriz.painter);
  static final comment = AppCustomIcon(ContentGlyph.comment.painter);
  static final whisper = AppCustomIcon(ContentGlyph.whisper.painter);
  static final topicClosed = AppCustomIcon(ContentGlyph.topicClosed.painter);
  static final solved = AppCustomIcon(ContentGlyph.solved.painter);
  static final unanswered = AppCustomIcon(ContentGlyph.unanswered.painter);
  static final indeterminateCheckBox = AppCustomIcon(
    ContentGlyph.indeterminateCheckBox.painter,
  );
  static final archive = AppCustomIcon(ContentGlyph.archive.painter);
  static final pin = AppCustomIcon(ContentGlyph.pin.painter);
  static final clock = AppCustomIcon(ContentGlyph.clock.painter);
  static final reminder = AppCustomIcon(ContentGlyph.reminder.painter);
  static final chevronDown = AppCustomIcon(ContentGlyph.chevronDown.painter);
  static final report = AppCustomIcon(ContentGlyph.report.painter);
  static final trash = AppCustomIcon(ContentGlyph.trash.painter);

  // 编辑器工具
  static final richText = AppCustomIcon(EditorGlyph.richText.painter);
  static final markdownMode = AppCustomIcon(EditorGlyph.markdownMode.painter);
  static final bold = AppCustomIcon(EditorGlyph.bold.painter);
  static final italic = AppCustomIcon(EditorGlyph.italic.painter);
  static final underline = AppCustomIcon(EditorGlyph.underline.painter);
  static final strikethrough = AppCustomIcon(EditorGlyph.strikethrough.painter);
  static final heading = AppCustomIcon(EditorGlyph.heading.painter);
  static final quote = AppCustomIcon(EditorGlyph.quote.painter);
  static final quoteCard = AppCustomIcon(EditorGlyph.quoteCard.painter);
  static final codeBlock = AppCustomIcon(EditorGlyph.codeBlock.painter);
  static final clearFormat = AppCustomIcon(EditorGlyph.clearFormat.painter);
  static final inlineSpoiler = AppCustomIcon(EditorGlyph.inlineSpoiler.painter);
  static final blockSpoiler = AppCustomIcon(EditorGlyph.blockSpoiler.painter);
  static final highlight = AppCustomIcon(EditorGlyph.highlight.painter);
  static final attachment = AppCustomIcon(EditorGlyph.attachment.painter);
  static final video = AppCustomIcon(EditorGlyph.video.painter);
  static final audio = AppCustomIcon(EditorGlyph.audio.painter);
  static final microphone = AppCustomIcon(EditorGlyph.microphone.painter);
  static final numberedList = AppCustomIcon(EditorGlyph.numberedList.painter);
  static final indent = AppCustomIcon(EditorGlyph.indent.painter);
  static final outdent = AppCustomIcon(EditorGlyph.outdent.painter);
  static final superscript = AppCustomIcon(EditorGlyph.superscript.painter);
  static final subscript = AppCustomIcon(EditorGlyph.subscript.painter);
  static final footnote = AppCustomIcon(EditorGlyph.footnote.painter);
  static final textSmall = AppCustomIcon(EditorGlyph.textSmall.painter);
  static final textLarge = AppCustomIcon(EditorGlyph.textLarge.painter);
  static final note = AppCustomIcon(EditorGlyph.note.painter);
  static final clipboard = AppCustomIcon(EditorGlyph.clipboard.painter);
  static final poll = AppCustomIcon(EditorGlyph.poll.painter);
  static final insertBlock = AppCustomIcon(EditorGlyph.insertBlock.painter);
  static final table = AppCustomIcon(EditorGlyph.table.painter);
  static final tableRows = AppCustomIcon(EditorGlyph.tableRows.painter);
  static final tableOfContents = AppCustomIcon(
    EditorGlyph.tableOfContents.painter,
  );
  static final dateTime = AppCustomIcon(EditorGlyph.dateTime.painter);
  static final formula = AppCustomIcon(EditorGlyph.formula.painter);
  static final formulaBlock = AppCustomIcon(EditorGlyph.formulaBlock.painter);
  static final braces = AppCustomIcon(EditorGlyph.braces.painter);
  static final markdownSnippet = AppCustomIcon(
    EditorGlyph.markdownSnippet.painter,
  );
  static final horizontalRule = AppCustomIcon(
    EditorGlyph.horizontalRule.painter,
  );
  static final details = AppCustomIcon(EditorGlyph.details.painter);
  static final flowchart = AppCustomIcon(EditorGlyph.flowchart.painter);
  static final graphviz = AppCustomIcon(EditorGlyph.graphviz.painter);
  static final undoAction = AppCustomIcon(EditorGlyph.undoAction.painter);
  static final redoAction = AppCustomIcon(EditorGlyph.redoAction.painter);

  // 通用操作、状态提示和媒体工具
  static final close = AppCustomIcon(InterfaceGlyph.close.painter);
  static final add = AppCustomIcon(InterfaceGlyph.add.painter);
  static final remove = AppCustomIcon(InterfaceGlyph.remove.painter);
  static final check = AppCustomIcon(InterfaceGlyph.check.painter);
  static final checkAll = AppCustomIcon(InterfaceGlyph.checkAll.painter);
  static final moreVert = AppCustomIcon(InterfaceGlyph.moreVert.painter);
  static final menu = AppCustomIcon(InterfaceGlyph.menu.painter);
  static final sort = AppCustomIcon(InterfaceGlyph.sort.painter);
  static final returnToSource = AppCustomIcon(
    ControlGlyph.returnToSource.painter,
    matchTextDirection: true,
  );
  static final back = AppCustomIcon(
    InterfaceGlyph.back.painter,
    matchTextDirection: true,
  );
  static final forward = AppCustomIcon(
    InterfaceGlyph.forward.painter,
    matchTextDirection: true,
  );
  static final up = AppCustomIcon(InterfaceGlyph.up.painter);
  static final down = AppCustomIcon(InterfaceGlyph.down.painter);
  static final useSearchTerm = AppCustomIcon(
    InterfaceGlyph.useSearchTerm.painter,
  );
  static final chevronLeft = AppCustomIcon(InterfaceGlyph.chevronLeft.painter);
  static final chevronRight = AppCustomIcon(
    InterfaceGlyph.chevronRight.painter,
  );
  static final chevronUp = AppCustomIcon(InterfaceGlyph.chevronUp.painter);
  static final expand = AppCustomIcon(InterfaceGlyph.expand.painter);
  static final collapse = AppCustomIcon(InterfaceGlyph.collapse.painter);
  static final openInNew = AppCustomIcon(InterfaceGlyph.openInNew.painter);
  static final copy = AppCustomIcon(InterfaceGlyph.copy.painter);
  static final copyQuote = AppCustomIcon(InterfaceGlyph.copyQuote.painter);
  static final closeAll = AppCustomIcon(InterfaceGlyph.closeAll.painter);
  static final reopenTab = AppCustomIcon(InterfaceGlyph.reopenTab.painter);
  static final star = AppCustomIcon(InterfaceGlyph.star.painter);
  static final bookmarks = AppCustomIcon(InterfaceGlyph.bookmarks.painter);
  static final tag = AppCustomIcon(InterfaceGlyph.tag.painter);
  static final tagUnset = AppCustomIcon(InterfaceGlyph.tagUnset.painter);
  static final plusCircle = AppCustomIcon(InterfaceGlyph.plusCircle.painter);
  static final checkCircle = AppCustomIcon(InterfaceGlyph.checkCircle.painter);
  static final cancelCircle = AppCustomIcon(
    InterfaceGlyph.cancelCircle.painter,
  );
  static final block = AppCustomIcon(InterfaceGlyph.block.painter);
  static final radioButtonOff = AppCustomIcon(
    InterfaceGlyph.radioButtonOff.painter,
  );
  static final radioButton = AppCustomIcon(InterfaceGlyph.radioButton.painter);
  static final error = AppCustomIcon(InterfaceGlyph.error.painter);
  static final warning = AppCustomIcon(InterfaceGlyph.warning.painter);
  static final help = AppCustomIcon(InterfaceGlyph.help.painter);

  static final mention = AppCustomIcon(InterfaceGlyph.mention.painter);
  static final addUser = AppCustomIcon(InterfaceGlyph.addUser.painter);
  static final ignoreUser = AppCustomIcon(InterfaceGlyph.ignoreUser.painter);
  static final followedUser = AppCustomIcon(
    InterfaceGlyph.followedUser.painter,
  );
  static final followedUserTopic = AppCustomIcon(
    InterfaceGlyph.followedUserTopic.painter,
  );
  static final followedUserReply = AppCustomIcon(
    InterfaceGlyph.followedUserReply.painter,
  );
  static final react = AppCustomIcon(InterfaceGlyph.react.painter);
  static final unread = AppCustomIcon(InterfaceGlyph.unread.painter);
  static final inbox = AppCustomIcon(InterfaceGlyph.inbox.painter);
  static final searchEmpty = AppCustomIcon(InterfaceGlyph.searchEmpty.painter);
  static final zoomIn = AppCustomIcon(InterfaceGlyph.zoomIn.painter);
  static final visibilityOff = AppCustomIcon(
    InterfaceGlyph.visibilityOff.painter,
  );
  static final notificationOff = AppCustomIcon(
    InterfaceGlyph.notificationOff.painter,
  );
  static final linkOff = AppCustomIcon(InterfaceGlyph.linkOff.painter);
  static final filterOff = AppCustomIcon(InterfaceGlyph.filterOff.painter);
  static final shield = AppCustomIcon(InterfaceGlyph.shield.painter);
  static final securityAlert = AppCustomIcon(
    InterfaceGlyph.securityAlert.painter,
  );
  static final lockOpen = AppCustomIcon(InterfaceGlyph.lockOpen.painter);
  static final networkOff = AppCustomIcon(InterfaceGlyph.networkOff.painter);
  static final wifiOff = AppCustomIcon(InterfaceGlyph.wifiOff.painter);
  static final cloudOff = AppCustomIcon(InterfaceGlyph.cloudOff.painter);
  static final timeout = AppCustomIcon(InterfaceGlyph.timeout.painter);
  static final upload = AppCustomIcon(InterfaceGlyph.upload.painter);
  static final downloading = AppCustomIcon(InterfaceGlyph.downloading.painter);
  static final downloadDone = checkCircle;
  static final clearList = AppCustomIcon(InterfaceGlyph.clearList.painter);
  static final fileOpen = AppCustomIcon(InterfaceGlyph.fileOpen.painter);
  static final newFile = AppCustomIcon(InterfaceGlyph.newFile.painter);
  static final moveFile = AppCustomIcon(InterfaceGlyph.moveFile.painter);
  static final gallery = AppCustomIcon(InterfaceGlyph.gallery.painter);
  static final imageBroken = AppCustomIcon(InterfaceGlyph.imageBroken.painter);
  static final camera = AppCustomIcon(InterfaceGlyph.camera.painter);
  static final play = AppCustomIcon(InterfaceGlyph.play.painter);
  static final pause = AppCustomIcon(InterfaceGlyph.pause.painter);
  static final playCircle = AppCustomIcon(InterfaceGlyph.playCircle.painter);
  static final pauseCircle = AppCustomIcon(InterfaceGlyph.pauseCircle.painter);
  static final grid = AppCustomIcon(InterfaceGlyph.grid.painter);
  static final translate = AppCustomIcon(InterfaceGlyph.translate.painter);

  // 图片识别、查看与播放控制。
  static final scanText = AppCustomIcon(MediaGlyph.scanText.painter);
  static final selectText = AppCustomIcon(MediaGlyph.selectText.painter);
  static final rotateLeft = AppCustomIcon(MediaGlyph.rotateLeft.painter);
  static final rotateRight = AppCustomIcon(MediaGlyph.rotateRight.painter);
  static final fitWidth = AppCustomIcon(MediaGlyph.fitWidth.painter);
  static final compare = AppCustomIcon(MediaGlyph.compare.painter);
  static final selectAll = AppCustomIcon(MediaGlyph.selectAll.painter);
  static final alignLeft = AppCustomIcon(MediaGlyph.alignLeft.painter);
  static final volumeLow = AppCustomIcon(MediaGlyph.volumeLow.painter);
  static final volumeHigh = AppCustomIcon(MediaGlyph.volumeHigh.painter);
  static final volumeOff = AppCustomIcon(MediaGlyph.volumeOff.painter);
  static final fastForward = AppCustomIcon(MediaGlyph.fastForward.painter);
  static final fastRewind = AppCustomIcon(MediaGlyph.fastRewind.painter);
  static final replay = AppCustomIcon(MediaGlyph.replay.painter);

  // ─── 导航 / 通用操作 ────────────────────────────────────────────────
  static const expandMore = Symbols.expand_more_rounded;
  static const expandLess = Symbols.expand_less_rounded;
  static const dropdown = Symbols.arrow_drop_down_rounded;
  static const dropup = Symbols.arrow_drop_up_rounded;
  static const search = Symbols.search_rounded;
  static const refresh = Symbols.refresh_rounded;
  static const undo = Symbols.undo_rounded;
  static const redo = Symbols.redo_rounded;

  // ─── 文件 / 内容操作 ───────────────────────────────────────────────
  static const cut = Symbols.content_cut_rounded;
  static const paste = Symbols.content_paste_rounded;
  static const delete = Symbols.delete_rounded;
  static const edit = Symbols.edit_rounded;
  static const save = Symbols.save_rounded;
  static const saveAlt = Symbols.save_alt_rounded;
  static const replyAll = Symbols.reply_all_rounded;
  static const forwardMsg = Symbols.forward_rounded;
  static const send = Symbols.send_rounded;
  static const code = Symbols.code_rounded;
  static const formatQuote = Symbols.format_quote_rounded;

  // ─── 媒体 / 视图 ───────────────────────────────────────────────────
  static const image = Symbols.image_rounded;
  static const videoLibrary = Symbols.video_library_rounded;
  static const brush = Symbols.brush_rounded;
  static final AppCustomIcon livePhoto = AppCustomIcon(
    ({required color, required fill, required strokeWidth}) =>
        LivePhotoPainter(color: color, fill: fill, strokeWidth: strokeWidth),
  );

  // ─── 状态类（同一 IconData，fill 切实/空） ────────────────────────
  static const favorite = Symbols.favorite_rounded;
  static const visibility = Symbols.visibility_rounded;
  static const pushPin = Symbols.push_pin_rounded;
  static const chatBubble = Symbols.chat_bubble_rounded;
  static const thumbUp = Symbols.thumb_up_rounded;
  static const thumbDown = Symbols.thumb_down_rounded;
  static const checkBox = Symbols.check_box_rounded;

  // ─── 用户 / 账户 ───────────────────────────────────────────────────
  static const person = Symbols.person_rounded;
  static const lock = Symbols.lock_rounded;
  static const security = Symbols.security_rounded;

  // ─── 通讯 / 通知 ───────────────────────────────────────────────────
  static const forum = Symbols.forum_rounded;
  static const message = Symbols.message_rounded;
  static const announcement = Symbols.campaign_rounded;

  // ─── 状态反馈 ─────────────────────────────────────────────────────
  static const info = Symbols.info_rounded;
  static const doNotDisturb = Symbols.do_not_disturb_on_rounded;
  static const loading = Symbols.hourglass_top_rounded;

  // ─── 结构 / 布局 ───────────────────────────────────────────────────
  static const book = Symbols.menu_book_rounded;
  static const autoStories = Symbols.auto_stories_rounded;
  static const accountTree = Symbols.account_tree_rounded;
  static const category = Symbols.category_rounded;
  static const lockClock = Symbols.lock_clock_rounded;
  static const cloud = Symbols.cloud_rounded;
  static const hub = Symbols.hub_rounded;
  static const language = Symbols.language_rounded;
  static const colorLens = Symbols.color_lens_rounded;
  static const rocket = Symbols.rocket_launch_rounded;
  static const touchApp = Symbols.touch_app_rounded;
  static const wallet = Symbols.account_balance_wallet_rounded;
  static const token = Symbols.token_rounded;
  static const description = Symbols.description_rounded;
  static const military = Symbols.military_tech_rounded;
  static const addComment = Symbols.add_comment_rounded;
  static const emoji = Symbols.emoji_emotions_rounded;
  static const autoAwesome = Symbols.auto_awesome_rounded;
  static const autoFixHigh = Symbols.auto_fix_high_rounded;
  static const callSplit = Symbols.call_split_rounded;

  // ─── 自绘图标 ───────────────────────────────────────────────────
  static final AppCustomIcon openBook = AppCustomIcon(OpenBookPainter.new);

  static final AppCustomIcon paperPlane = AppCustomIcon(PaperPlanePainter.new);

  static final AppCustomIcon contentActions = AppCustomIcon(
    ContentActionsPainter.new,
  );

  // 保留旧版表情标签的导出名，和聊天工具栏共用填充轮廓。
  static final smileyOutline = smile;
  static final stickerOutline = AppCustomIcon(StickerPainter.new);
}
