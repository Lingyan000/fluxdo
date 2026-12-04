package sk.fourq.otaupdate;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.net.Uri;
import android.os.Build;
import io.flutter.plugin.common.EventChannel;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.annotation.Config;
import org.robolectric.util.ReflectionHelpers;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;
import static org.robolectric.Shadows.shadowOf;

@RunWith(RobolectricTestRunner.class)
@Config(manifest = Config.NONE, sdk = {34})
public class OtaUpdateInstallFallbackTest {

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

    @Test
    public void canReuseCachedApkRequiresValidSha256AndMatchingPackageName() throws Exception {
        Context context = RuntimeEnvironment.getApplication();
        OtaUpdatePlugin plugin = new OtaUpdatePlugin();
        ReflectionHelpers.setField(plugin, "context", context);

        File otaDir = new File(context.getFilesDir(), "ota_update");
        assertTrue(otaDir.exists() || otaDir.mkdirs());
        File apkFile = new File(otaDir, "fluxdo-arm64-v8a.apk");
        byte[] content = "fake-apk-payload".getBytes(StandardCharsets.UTF_8);
        try (FileOutputStream out = new FileOutputStream(apkFile)) {
            out.write(content);
        }
        String sha256 = sha256Hex(content);

        PackageInfo matching = new PackageInfo();
        matching.packageName = context.getPackageName();
        shadowOf(context.getPackageManager()).setPackageArchiveInfo(apkFile.getAbsolutePath(), matching);

        assertTrue(plugin.canReuseCachedApk(apkFile, sha256));
        assertFalse(plugin.canReuseCachedApk(apkFile, "0000000000000000000000000000000000000000000000000000000000000000"));
        assertFalse(plugin.canReuseCachedApk(apkFile, null));

        PackageInfo wrongPkg = new PackageInfo();
        wrongPkg.packageName = "com.example.other";
        shadowOf(context.getPackageManager()).setPackageArchiveInfo(apkFile.getAbsolutePath(), wrongPkg);
        assertFalse(plugin.canReuseCachedApk(apkFile, sha256));
    }

    @Test
    public void installAbortedWithoutConfirmationFallsBackToActionView() throws Exception {
        Context context = RuntimeEnvironment.getApplication();
        Activity activity = Robolectric.buildActivity(Activity.class).create().resume().get();
        OtaUpdatePlugin plugin = new OtaUpdatePlugin();
        List<Object> events = new ArrayList<>();
        List<String> errors = new ArrayList<>();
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

        File otaDir = new File(context.getFilesDir(), "ota_update");
        assertTrue(otaDir.exists() || otaDir.mkdirs());
        File apkFile = new File(otaDir, "fluxdo-arm64-v8a.apk");
        try (FileOutputStream out = new FileOutputStream(apkFile)) {
            out.write("apk".getBytes(StandardCharsets.UTF_8));
        }

        ReflectionHelpers.setField(plugin, "context", context);
        ReflectionHelpers.setField(plugin, "activity", activity);
        ReflectionHelpers.setField(plugin, "progressSink", sink);
        ReflectionHelpers.setField(plugin, "activeOperationId", 7L);
        ReflectionHelpers.setField(plugin, "installSessionId", 42);
        ReflectionHelpers.setField(plugin, "activeInstallFile", apkFile);
        ReflectionHelpers.setField(plugin, "activeConfirmationLaunched", false);
        ReflectionHelpers.setField(plugin, "activeFallbackAttempted", false);
        ReflectionHelpers.setField(plugin, "androidProviderAuthority",
                context.getPackageName() + ".ota_update_provider");

        // 使用 API 23 分支绕过 manifest=NONE 缺少 FileProvider 声明，验证完整回退意图和状态流完结。
        ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", Build.VERSION_CODES.M);
        try {
            plugin.onInstallResult(
                    42,
                    PackageInstaller.STATUS_FAILURE_ABORTED,
                    "INSTALL_FAILED_ABORTED: User rejected permissions"
            );
        } finally {
            ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", 34);
        }

        Intent launched = shadowOf(activity).getNextStartedActivity();
        assertNotNull(launched);
        assertEquals(Intent.ACTION_VIEW, launched.getAction());
        assertEquals("application/vnd.android.package-archive", launched.getType());
        assertEquals(Uri.fromFile(apkFile), launched.getData());
        assertTrue(errors.isEmpty());
        assertEquals(Arrays.asList("2", ""), events.get(events.size() - 1));
    }

    @Test
    public void installConflictDoesNotFallbackAndReportsSystemError() throws Exception {
        Context context = RuntimeEnvironment.getApplication();
        Activity activity = Robolectric.buildActivity(Activity.class).create().resume().get();
        OtaUpdatePlugin plugin = new OtaUpdatePlugin();
        List<String> errors = new ArrayList<>();
        EventChannel.EventSink sink = new EventChannel.EventSink() {
            @Override
            public void success(Object event) {
            }

            @Override
            public void error(String errorCode, String errorMessage, Object errorDetails) {
                errors.add(errorCode + ":" + errorMessage);
            }

            @Override
            public void endOfStream() {
            }
        };

        File otaDir = new File(context.getFilesDir(), "ota_update");
        assertTrue(otaDir.exists() || otaDir.mkdirs());
        File apkFile = new File(otaDir, "fluxdo-arm64-v8a.apk");
        try (FileOutputStream out = new FileOutputStream(apkFile)) {
            out.write("apk".getBytes(StandardCharsets.UTF_8));
        }

        ReflectionHelpers.setField(plugin, "context", context);
        ReflectionHelpers.setField(plugin, "activity", activity);
        ReflectionHelpers.setField(plugin, "progressSink", sink);
        ReflectionHelpers.setField(plugin, "activeOperationId", 8L);
        ReflectionHelpers.setField(plugin, "installSessionId", 43);
        ReflectionHelpers.setField(plugin, "activeInstallFile", apkFile);
        ReflectionHelpers.setField(plugin, "activeConfirmationLaunched", false);
        ReflectionHelpers.setField(plugin, "activeFallbackAttempted", false);

        plugin.onInstallResult(
                43,
                PackageInstaller.STATUS_FAILURE_CONFLICT,
                "INSTALL_FAILED_UPDATE_INCOMPATIBLE"
        );

        assertEquals(1, errors.size());
        assertEquals("4:INSTALL_FAILED_UPDATE_INCOMPATIBLE", errors.get(0));
        assertEquals(null, shadowOf(activity).getNextStartedActivity());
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
