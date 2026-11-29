/// 宿主调用及其无界面任务策略。权限和参数范围仍由具体处理器检查。
/// 新增方法必须显式选择任务策略，宿主 switch 由编译器检查是否完整实现。
enum PluginMethod {
  captchaRequest('captcha.request', taskAllowed: false),
  filesPick('files.pick', taskAllowed: false),
  filesUpload('files.upload', taskAllowed: false),
  filesPreview('files.preview', taskAllowed: false),
  filesCancel('files.cancel', taskAllowed: false),
  filesRelease('files.release', taskAllowed: false),
  streamsOpen('streams.open', taskAllowed: false),
  streamsClose('streams.close', taskAllowed: false),
  navigationDismiss('navigation.dismiss', taskAllowed: false),
  permissionsStatus('permissions.status', taskAllowed: true),
  permissionsRequest('permissions.request', taskAllowed: false),
  tasksSchedule('tasks.schedule', taskAllowed: false),
  tasksCancel('tasks.cancel', taskAllowed: false),
  tasksList('tasks.list', taskAllowed: true),
  notificationsRequestPermission(
    'notifications.requestPermission',
    taskAllowed: false,
  ),
  notificationsStatus('notifications.status', taskAllowed: true),
  notificationsOpenSettings('notifications.openSettings', taskAllowed: false),
  notificationsShow('notifications.show', taskAllowed: true),
  notificationsCancel('notifications.cancel', taskAllowed: true),
  notificationsIsAllowed('notifications.isAllowed', taskAllowed: true),
  notificationsRevoke('notifications.revoke', taskAllowed: false),
  navigationSetBadge('navigation.setBadge', taskAllowed: true),
  forumRead('forum.read', taskAllowed: true),
  forumOpen('forum.open', taskAllowed: false),
  fetch('fetch', taskAllowed: true),
  storageGet('storage.get', taskAllowed: true),
  storageSet('storage.set', taskAllowed: true),
  storageCompareAndSet('storage.compareAndSet', taskAllowed: true),
  storageRemove('storage.remove', taskAllowed: true),
  storageSetMany('storage.setMany', taskAllowed: true),
  credentialsStatus('credentials.status', taskAllowed: true),
  credentialsCapture('credentials.capture', taskAllowed: false),
  credentialsRemove('credentials.remove', taskAllowed: false),
  credentialsRequest('credentials.request', taskAllowed: false),
  cryptoPkce('crypto.pkce', taskAllowed: false),
  cryptoUuid('crypto.uuid', taskAllowed: true),
  cryptoSha256('crypto.sha256', taskAllowed: true),
  hostFeatures('host.features', taskAllowed: true),
  hostEnvironment('host.environment', taskAllowed: true),
  preferencesGet('preferences.get', taskAllowed: true),
  dialogsConfirm('dialogs.confirm', taskAllowed: false),
  connectAuthorize('connect.authorize', taskAllowed: false),
  paymentsRequest('payments.request', taskAllowed: false),
  authStatus('auth.status', taskAllowed: false),
  authRequest('auth.request', taskAllowed: false),
  authSignOut('auth.signOut', taskAllowed: false),
  userGet('user.get', taskAllowed: true),
  navigationPrepare('navigation.prepare', taskAllowed: false),
  navigate('navigate', taskAllowed: false),
  sessionLogin('session.login', taskAllowed: false),
  sessionOpen('session.open', taskAllowed: false),
  openUrl('openUrl', taskAllowed: false),
  browserOpen('browser.open', taskAllowed: false),
  toast('toast', taskAllowed: false);

  const PluginMethod(this.wireName, {required this.taskAllowed});
  final String wireName;
  final bool taskAllowed;

  static final _byName = {for (final method in values) method.wireName: method};
  static PluginMethod? parse(String name) => _byName[name];
}
