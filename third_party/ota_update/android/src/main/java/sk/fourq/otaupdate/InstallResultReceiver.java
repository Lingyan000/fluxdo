package sk.fourq.otaupdate;

import android.app.Activity;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;
import android.os.Build;
import android.service.notification.StatusBarNotification;
import android.util.Log;
import androidx.core.app.NotificationCompat;

public class InstallResultReceiver extends BroadcastReceiver {
    public static final String ACTION_INSTALL_COMPLETE = "ACTION_INSTALL_COMPLETE";
    public static final String EXTRA_SESSION_ID = "ota_session_id";
    public static final String EXTRA_NOTIFICATION_TEXT = "ota_confirmation_text";
    private static final String CHANNEL = "ota_install_confirmation";
    private static Intent pendingConfirmation;
    private static int pendingSessionId = -1;
    private static long pendingOperationId = -1L;
    private static boolean pendingIsSystemInstallerFallback = false;
    private static boolean pendingPostedNotification = false;

    @Override
    public void onReceive(Context context, Intent intent) {
        int sessionId = intent.getIntExtra(EXTRA_SESSION_ID, -1);
        if (sessionId == -1) return;
        OtaUpdatePlugin plugin = OtaUpdatePlugin.getInstance();
        int status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            // EXTRA_INTENT 只能确认原安装会话，无法交给用户选定的 APK 安装器。
            if (plugin != null) {
                if (!plugin.ownsInstallSession(sessionId)) return;
                if (plugin.tryDefaultInstallerForPendingSession(sessionId)) return;
            }
            Intent confirmation = getConfirmationIntent(intent);
            if (confirmation != null) {
                pendingConfirmation = confirmation;
                pendingSessionId = sessionId;
                pendingOperationId = plugin != null ? plugin.getActiveOperationId() : -1L;
                pendingIsSystemInstallerFallback = false;
                pendingPostedNotification = false;
                if (plugin != null && plugin.isActivityForeground()) {
                    try {
                        if (plugin.showInstallConfirmation(confirmation, sessionId)) {
                            clearPendingConfirmation(context, sessionId);
                            return;
                        }
                    } catch (RuntimeException e) {
                        Log.w(OtaUpdatePlugin.TAG, "打开安装确认界面失败，尝试回退系统安装器", e);
                        clearPendingConfirmation(context, sessionId);
                        plugin.onConfirmationLaunchFailure(sessionId, e);
                        return;
                    }
                }
                pendingPostedNotification = showConfirmationNotification(
                        context,
                        confirmation,
                        sessionId,
                        intent.getStringExtra(EXTRA_NOTIFICATION_TEXT)
                );
                return;
            }
        }
        clearPendingConfirmation(context, sessionId);
        if (plugin == null || !plugin.ownsInstallSession(sessionId)) return;
        plugin.onInstallResult(
                sessionId,
                status,
                intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        );
    }

    /** 后台需要改用标准系统安装器时，写入待处理意图并尽量提供通知入口。 */
    public static void postSystemInstallerFallback(
            Context context,
            Intent installIntent,
            int notificationId,
            long operationId,
            String text
    ) {
        pendingConfirmation = new Intent(installIntent);
        pendingSessionId = notificationId;
        pendingOperationId = operationId;
        pendingIsSystemInstallerFallback = true;
        pendingPostedNotification = showConfirmationNotification(
                context,
                installIntent,
                notificationId,
                text
        );
    }

    /** 通知被禁用或用户直接切回应用时，继续完成系统要求的确认或系统安装器拉起。 */
    public static void resumePendingConfirmation(Activity activity) {
        if (pendingConfirmation == null) return;
        Intent confirmation = pendingConfirmation;
        int sessionId = pendingSessionId;
        long operationId = pendingOperationId;
        boolean isFallback = pendingIsSystemInstallerFallback;
        boolean postedNotification = pendingPostedNotification;

        // 通知已发且当前通知栏已不存在该通知，说明用户大概率已通过通知处理过，避免回到应用重复拉起。
        if (postedNotification && !isNotificationActive(activity, sessionId)) {
            clearPendingConfirmation(activity, sessionId);
            if (isFallback) {
                OtaUpdatePlugin plugin = OtaUpdatePlugin.getInstance();
                if (plugin != null) {
                    plugin.onSystemInstallerLaunched(operationId);
                }
            }
            return;
        }

        clearPendingConfirmation(activity, sessionId);
        OtaUpdatePlugin plugin = OtaUpdatePlugin.getInstance();
        try {
            activity.startActivity(confirmation);
            if (plugin != null) {
                if (isFallback) {
                    plugin.onSystemInstallerLaunched(operationId);
                } else {
                    plugin.markConfirmationLaunched(sessionId);
                }
            }
        } catch (RuntimeException e) {
            Log.w(OtaUpdatePlugin.TAG, "恢复安装界面失败", e);
            if (plugin != null) {
                if (isFallback) {
                    plugin.onSystemInstallerLaunchFailure(operationId, e);
                } else {
                    plugin.onConfirmationLaunchFailure(sessionId, e);
                }
            }
        }
    }

    public static void clearPendingConfirmation(Context context) {
        if (pendingSessionId != -1) {
            clearPendingConfirmation(context, pendingSessionId);
        } else {
            pendingConfirmation = null;
            pendingOperationId = -1L;
            pendingIsSystemInstallerFallback = false;
            pendingPostedNotification = false;
        }
    }

    private static void clearPendingConfirmation(Context context, int sessionId) {
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (manager != null) {
            manager.cancel(CHANNEL, sessionId);
        }
        if (pendingSessionId == sessionId) {
            pendingConfirmation = null;
            pendingSessionId = -1;
            pendingOperationId = -1L;
            pendingIsSystemInstallerFallback = false;
            pendingPostedNotification = false;
        }
    }

    private static boolean isNotificationActive(Context context, int sessionId) {
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (manager == null) return false;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && !manager.areNotificationsEnabled()) {
            return false;
        }
        try {
            StatusBarNotification[] active = manager.getActiveNotifications();
            if (active == null) return false;
            for (StatusBarNotification notification : active) {
                if (CHANNEL.equals(notification.getTag()) && notification.getId() == sessionId) {
                    return true;
                }
            }
        } catch (RuntimeException e) {
            Log.w(OtaUpdatePlugin.TAG, "查询活跃安装通知失败", e);
        }
        return false;
    }

    private static boolean showConfirmationNotification(
            Context context,
            Intent confirmation,
            int sessionId,
            String text
    ) {
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (manager == null) return false;
        CharSequence appName = context.getApplicationInfo().loadLabel(context.getPackageManager());
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(new NotificationChannel(
                    CHANNEL, appName, NotificationManager.IMPORTANCE_HIGH));
            NotificationChannel channel = manager.getNotificationChannel(CHANNEL);
            if (channel != null && channel.getImportance() == NotificationManager.IMPORTANCE_NONE) {
                Log.w(OtaUpdatePlugin.TAG, "安装确认通知渠道已禁用，等待回到应用继续安装");
                return false;
            }
        }
        PendingIntent action = PendingIntent.getActivity(
                context,
                sessionId,
                new Intent(confirmation).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE
        );
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && !manager.areNotificationsEnabled()) {
                Log.w(OtaUpdatePlugin.TAG, "通知权限未开启，等待回到应用继续安装");
                return false;
            }
            manager.notify(CHANNEL, sessionId, new NotificationCompat.Builder(context, CHANNEL)
                    .setSmallIcon(android.R.drawable.stat_sys_download_done)
                    .setContentTitle(appName)
                    .setContentText(text != null ? text : appName)
                    .setContentIntent(action)
                    .setAutoCancel(true)
                    .setPriority(NotificationCompat.PRIORITY_HIGH)
                    .build());
            return true;
        } catch (SecurityException e) {
            // 不为更新额外索取通知权限；保留待确认状态，回到应用时继续。
            Log.w(OtaUpdatePlugin.TAG, "通知权限不可用，等待回到应用确认安装", e);
            return false;
        }
    }

    @SuppressWarnings("deprecation")
    private static Intent getConfirmationIntent(Intent intent) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class);
        }
        return intent.getParcelableExtra(Intent.EXTRA_INTENT);
    }
}
