package sk.fourq.otaupdate;

import android.app.Activity;
import android.app.NotificationManager;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import androidx.core.content.FileProvider;
import io.flutter.plugin.common.EventChannel;
import org.junit.After;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.android.util.concurrent.PausedExecutorService;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;
import org.robolectric.util.ReflectionHelpers;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.robolectric.Shadows.shadowOf;

@RunWith(RobolectricTestRunner.class)
@Config(manifest = Config.NONE, sdk = 34, shadows = OtaUpdateInstallFallbackTest.TestFileProvider.class)
public class OtaUpdateInstallFallbackTest {
    private final Context context = RuntimeEnvironment.getApplication();
    private final OtaUpdatePlugin plugin = new OtaUpdatePlugin();
    private final PausedExecutorService executor = new PausedExecutorService();
    private final List<Object> events = new ArrayList<>();
    private final List<String> errors = new ArrayList<>();
    private Activity activity;
    private File apkFile;
    private int sessionId;

    // 插件单测不加载宿主清单，只替代 FileProvider 对宿主路径配置的查找。
    @Implements(value = FileProvider.class, isInAndroidSdk = false)
    public static class TestFileProvider {
        @Implementation
        protected static Uri getUriForFile(Context context, String authority, File file) {
            return Uri.parse("content://" + authority + "/files/ota_update/" + file.getName());
        }
    }

    public static class NoApkHandlerActivity extends Activity {
        @Override
        public void startActivity(Intent intent) {
            if (Intent.ACTION_VIEW.equals(intent.getAction())) throw new ActivityNotFoundException();
            super.startActivity(intent);
        }
    }

    @After
    public void tearDown() {
        executor.shutdownNow();
        InstallResultReceiver.clearPendingConfirmation(context);
        ReflectionHelpers.setStaticField(OtaUpdatePlugin.class, "instance", null);
    }

    @Test
    public void fallbackDecisionMatchesFailureReasonAndTiming() {
        assertTrue(OtaUpdatePlugin.shouldFallbackToSystemInstaller(
                PackageInstaller.STATUS_FAILURE_BLOCKED, true, 5000L));
        assertTrue(OtaUpdatePlugin.shouldFallbackToSystemInstaller(
                PackageInstaller.STATUS_FAILURE_ABORTED, false, -1L));
        assertTrue(OtaUpdatePlugin.shouldFallbackToSystemInstaller(
                PackageInstaller.STATUS_FAILURE_ABORTED, true, 300L));
        assertFalse(OtaUpdatePlugin.shouldFallbackToSystemInstaller(
                PackageInstaller.STATUS_FAILURE_ABORTED, true, 3000L));
        int[] nonFallbackStatuses = new int[]{
                PackageInstaller.STATUS_FAILURE_CONFLICT,
                PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
                PackageInstaller.STATUS_FAILURE_INVALID,
                PackageInstaller.STATUS_FAILURE_STORAGE,
        };
        for (int status : nonFallbackStatuses) {
            assertFalse(OtaUpdatePlugin.shouldFallbackToSystemInstaller(status, false, -1L));
        }
    }

    private String cacheSelfApk() throws Exception {
        ReflectionHelpers.setField(plugin, "context", context);

        File otaDir = new File(context.getFilesDir(), "ota_update");
        assertTrue(otaDir.exists() || otaDir.mkdirs());
        apkFile = new File(otaDir, "fluxdo-arm64-v8a.apk");
        byte[] content = "fake-apk-payload".getBytes(StandardCharsets.UTF_8);
        try (FileOutputStream out = new FileOutputStream(apkFile)) {
            out.write(content);
        }
        PackageInfo matching = new PackageInfo();
        matching.packageName = context.getPackageName();
        shadowOf(context.getPackageManager()).setPackageArchiveInfo(apkFile.getAbsolutePath(), matching);
        return sha256Hex(content);
    }

    @Test
    public void canReuseCachedApkRequiresValidSha256AndMatchingPackageName() throws Exception {
        String sha256 = cacheSelfApk();
        assertTrue(plugin.canReuseCachedApk(apkFile, sha256));
        assertFalse(plugin.canReuseCachedApk(apkFile, "0000000000000000000000000000000000000000000000000000000000000000"));
        assertFalse(plugin.canReuseCachedApk(apkFile, null));

        PackageInfo wrongPkg = new PackageInfo();
        wrongPkg.packageName = "com.example.other";
        shadowOf(context.getPackageManager()).setPackageArchiveInfo(apkFile.getAbsolutePath(), wrongPkg);
        assertFalse(plugin.canReuseCachedApk(apkFile, sha256));
    }

    private void startInstallation(boolean permissionGranted) throws Exception {
        activity = Robolectric.buildActivity(Activity.class).create().resume().get();
        EventChannel.EventSink sink = new EventChannel.EventSink() {
            @Override
            public void success(Object event) {
                events.add(event);
            }

            @Override
            public void error(String errorCode, String errorMessage, Object errorDetails) {
                errors.add(errorCode + ":" + errorMessage);
            }

            @Override
            public void endOfStream() {
            }
        };

        // 走校验通过的缓存命中路径，覆盖从 Flutter 参数解析到创建会话的完整流程。
        String sha256 = cacheSelfApk();
        shadowOf(context.getPackageManager()).setCanRequestPackageInstalls(permissionGranted);

        ReflectionHelpers.setStaticField(OtaUpdatePlugin.class, "instance", plugin);
        ReflectionHelpers.setField(plugin, "activity", activity);
        ReflectionHelpers.setField(plugin, "handler", new Handler(Looper.getMainLooper()));
        ReflectionHelpers.setField(plugin, "ioExecutor", executor);
        ReflectionHelpers.setField(plugin, "installSessionCallback", new InstallSessionCallback());
        plugin.onListen(Map.of(
                "url", "https://example.com/fluxdo.apk",
                "filename", apkFile.getName(),
                "checksum", sha256,
                "usePackageInstaller", "true"
        ), sink);
        executor.runAll();
        shadowOf(Looper.getMainLooper()).idle();
    }

    private void prepareSession() throws Exception {
        startInstallation(true);
        executor.runAll();
        List<PackageInstaller.SessionInfo> sessions = context.getPackageManager()
                .getPackageInstaller().getMySessions();
        assertEquals(1, sessions.size());
        sessionId = sessions.get(0).getSessionId();
        assertTrue(plugin.ownsInstallSession(sessionId));
        assertNull(shadowOf(activity).getNextStartedActivity());
    }

    private void sendResult(int status) {
        Intent result = new Intent()
                .putExtra(InstallResultReceiver.EXTRA_SESSION_ID, sessionId)
                .putExtra(PackageInstaller.EXTRA_STATUS, status)
                .putExtra(Intent.EXTRA_INTENT, new Intent("test.SYSTEM_CONFIRMATION"));
        new InstallResultReceiver().onReceive(context, result);
    }

    private void assertDefaultInstaller(Intent launched) {
        assertNotNull(launched);
        assertEquals(Intent.ACTION_VIEW, launched.getAction());
        assertNull(launched.getComponent());
        assertNull(launched.getPackage());
        assertEquals("application/vnd.android.package-archive", launched.getType());
        assertEquals("content", launched.getScheme());
        assertEquals(context.getPackageName() + ".ota_update_provider", launched.getData().getAuthority());
        assertEquals(apkFile.getName(), launched.getData().getLastPathSegment());
        assertTrue((launched.getFlags() & Intent.FLAG_GRANT_READ_URI_PERMISSION) != 0);
    }

    @Test
    public void pendingUserActionHandsApkToDefaultInstallerOnce() throws Exception {
        prepareSession();
        sendResult(PackageInstaller.STATUS_PENDING_USER_ACTION);
        sendResult(PackageInstaller.STATUS_FAILURE_ABORTED);
        sendResult(PackageInstaller.STATUS_PENDING_USER_ACTION);

        assertDefaultInstaller(shadowOf(activity).getNextStartedActivity());
        assertNull(shadowOf(activity).getNextStartedActivity());
        assertNull(context.getPackageManager().getPackageInstaller().getSessionInfo(sessionId));
        assertFalse(plugin.ownsInstallSession(sessionId));
        assertTrue(errors.isEmpty());
        assertEquals(List.of(List.of("0", "100"), List.of("1", ""), List.of("2", "")), events);
    }

    @Test
    public void pendingInBackgroundUsesDefaultInstallerForNotificationAndResume() throws Exception {
        prepareSession();
        long operationId = plugin.getActiveOperationId();
        ReflectionHelpers.setField(plugin, "activity", null);
        sendResult(PackageInstaller.STATUS_PENDING_USER_ACTION);

        assertNull(shadowOf(activity).getNextStartedActivity());
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        assertEquals(1, manager.getActiveNotifications().length);
        assertDefaultInstaller(shadowOf(manager.getActiveNotifications()[0]
                .getNotification().contentIntent).getSavedIntent());
        sendResult(PackageInstaller.STATUS_FAILURE_ABORTED);
        assertTrue(plugin.ownsOperation(operationId));
        InstallResultReceiver.resumePendingConfirmation(activity);
        InstallResultReceiver.resumePendingConfirmation(activity);
        assertDefaultInstaller(shadowOf(activity).getNextStartedActivity());
        assertNull(shadowOf(activity).getNextStartedActivity());
        assertEquals(0, manager.getActiveNotifications().length);
        assertTrue(errors.isEmpty());
        assertEquals(List.of("2", ""), events.get(events.size() - 1));
    }

    @Test
    public void missingApkHandlerKeepsSessionConfirmationAvailable() throws Exception {
        prepareSession();
        activity = Robolectric.buildActivity(NoApkHandlerActivity.class).create().resume().get();
        ReflectionHelpers.setField(plugin, "activity", activity);
        sendResult(PackageInstaller.STATUS_PENDING_USER_ACTION);
        assertEquals("test.SYSTEM_CONFIRMATION", shadowOf(activity).getNextStartedActivity().getAction());
        assertTrue(plugin.ownsInstallSession(sessionId));
        assertTrue(errors.isEmpty());
    }

    @Test
    public void missingInstallPermissionOpensDefaultInstallerDirectly() throws Exception {
        startInstallation(false);
        assertFalse(executor.hasQueuedTasks());
        assertDefaultInstaller(shadowOf(activity).getNextStartedActivity());
        assertTrue(errors.isEmpty());
    }

    @Test
    @Config(sdk = 30)
    public void beforeAndroid12OpensDefaultInstallerEvenWithPermission() throws Exception {
        startInstallation(true);
        assertFalse(executor.hasQueuedTasks());
        assertDefaultInstaller(shadowOf(activity).getNextStartedActivity());
        assertTrue(errors.isEmpty());
    }

    @Test
    public void successfulSilentInstallDoesNotOpenInstaller() throws Exception {
        prepareSession();
        sendResult(PackageInstaller.STATUS_SUCCESS);
        assertNull(shadowOf(activity).getNextStartedActivity());
        assertTrue(errors.isEmpty());
        assertEquals(List.of(List.of("0", "100"), List.of("1", ""), List.of("2", "")), events);
    }

    @Test
    public void installAbortedWithoutConfirmationFallsBackToActionView() throws Exception {
        prepareSession();
        plugin.onInstallResult(sessionId, PackageInstaller.STATUS_FAILURE_ABORTED,
                "INSTALL_FAILED_ABORTED: User rejected permissions");
        assertDefaultInstaller(shadowOf(activity).getNextStartedActivity());
        assertTrue(errors.isEmpty());
        assertEquals(List.of("2", ""), events.get(events.size() - 1));
    }

    @Test
    public void installConflictDoesNotFallbackAndReportsSystemError() throws Exception {
        prepareSession();
        plugin.onInstallResult(
                sessionId,
                PackageInstaller.STATUS_FAILURE_CONFLICT,
                "INSTALL_FAILED_UPDATE_INCOMPATIBLE"
        );

        assertEquals(1, errors.size());
        assertEquals("4:INSTALL_FAILED_UPDATE_INCOMPATIBLE", errors.get(0));
        assertNull(shadowOf(activity).getNextStartedActivity());
    }

    private static String sha256Hex(byte[] bytes) throws Exception {
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(bytes);
        StringBuilder sb = new StringBuilder(digest.length * 2);
        for (byte b : digest) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }
}
