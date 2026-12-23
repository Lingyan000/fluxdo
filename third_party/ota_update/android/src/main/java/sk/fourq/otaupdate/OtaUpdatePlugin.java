package sk.fourq.otaupdate;

import android.app.Activity;
import android.app.Application;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import androidx.core.content.FileProvider;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import okhttp3.Call;
import okhttp3.Callback;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;
import org.jetbrains.annotations.NotNull;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * OtaUpdatePlugin
 */
public class OtaUpdatePlugin implements
        FlutterPlugin,
        ActivityAware,
        EventChannel.StreamHandler,
        MethodCallHandler {

    // CONSTANTS
    private static final String ARG_URL = "url";
    private static final String ARG_USE_PACKAGE_INSTALLER = "usePackageInstaller";
    private static final String ARG_CONFIRMATION_NOTIFICATION_TEXT = "confirmationNotificationText";
    private static final String ARG_HEADERS = "headers";
    private static final String ARG_FILENAME = "filename";
    private static final String ARG_CHECKSUM = "checksum";
    private static final String ARG_ANDROID_PROVIDER_AUTHORITY = "androidProviderAuthority";
    public static final String TAG = "FLUTTER OTA";
    private static final String DEFAULT_APK_NAME = "ota_update.apk";
    private static final String PART_SUFFIX = ".part";
    private static final String STREAM_CHANNEL = "sk.fourq.ota_update/stream";
    private static final String METHOD_CHANNEL = "sk.fourq.ota_update/method";
    private static final long FAST_ABORT_FALLBACK_WINDOW_MS = 1500L;
    private static final int FALLBACK_NOTIFICATION_ID = 0x4F544101;

    // THIS IS TEMPORARY ACCESSOR, THAT IS CLEARED WHEN PLUGIN IS DETACHED FROM ENGINE
    private static OtaUpdatePlugin instance;

    public static OtaUpdatePlugin getInstance() {
        return instance;
    }

    // BASIC PLUGIN STATE
    private Context context;
    private Application application;
    private Activity activity;
    private boolean lifecycleTracked = false;
    private boolean activityResumed = false;
    private Application.ActivityLifecycleCallbacks activityLifecycleCallbacks;
    private EventChannel.EventSink progressSink;
    private Handler handler;
    private String androidProviderAuthority;
    private BinaryMessenger messanger;
    private OkHttpClient client;
    private ExecutorService ioExecutor;
    private InstallSessionCallback installSessionCallback;

    // DOWNLOAD & INSTALL STATE. PLUGIN SUPPORTS ONLY ONE UPDATE AT A TIME.
    private volatile long activeOperationId = 0L;
    private volatile Call currentCall;
    private String downloadUrl;
    private JSONObject headers;
    private String filename;
    private String checksum;
    private boolean usePackageInstaller = false;
    private String confirmationNotificationText;
    private volatile int installSessionId = -1;
    private File activeInstallFile;
    private boolean activeConfirmationLaunched = false;
    private long activeConfirmationShownAtMs = 0L;
    private boolean activeFallbackAttempted = false;

    // FLUTTER EMBEDDING V2 - PLUGIN BINDING
    @Override
    public void onAttachedToEngine(FlutterPluginBinding binding) {
        Log.d(TAG, "onAttachedToEngine");
        initialize(binding.getApplicationContext(), binding.getBinaryMessenger());
    }

    @Override
    public void onDetachedFromEngine(FlutterPluginBinding binding) {
        Log.d(TAG, "onDetachedFromEngine");
        closeSink();
        unregisterActivityLifecycleCallbacks();
        if (ioExecutor != null) {
            ioExecutor.shutdownNow();
            ioExecutor = null;
        }
        context = null;
        application = null;
        messanger = null;
        OtaUpdatePlugin.instance = null;
    }

    // FLUTTER EMBEDDING V2 - ACTIVITY BINDING
    @Override
    public void onAttachedToActivity(ActivityPluginBinding activityPluginBinding) {
        Log.d(TAG, "onAttachedToActivity");
        attachActivity(activityPluginBinding.getActivity());
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        Log.d(TAG, "onDetachedFromActivityForConfigChanges");
        detachActivity();
    }

    @Override
    public void onReattachedToActivityForConfigChanges(ActivityPluginBinding activityPluginBinding) {
        Log.d(TAG, "onReattachedToActivityForConfigChanges");
        attachActivity(activityPluginBinding.getActivity());
    }

    @Override
    public void onDetachedFromActivity() {
        Log.d(TAG, "onDetachedFromActivity");
        detachActivity();
    }

    private void attachActivity(Activity target) {
        activity = target;
        lifecycleTracked = false;
        activityResumed = target != null && !target.isFinishing() && !target.isDestroyed();
    }

    private void detachActivity() {
        activity = null;
        lifecycleTracked = false;
        activityResumed = false;
    }

    private void registerActivityLifecycleCallbacks(Context appContext) {
        if (!(appContext instanceof Application)) return;
        application = (Application) appContext;
        activityLifecycleCallbacks = new Application.ActivityLifecycleCallbacks() {
            @Override
            public void onActivityCreated(@NotNull Activity a, Bundle savedInstanceState) {
            }

            @Override
            public void onActivityStarted(@NotNull Activity a) {
            }

            @Override
            public void onActivityResumed(@NotNull Activity a) {
                if (a == activity) {
                    lifecycleTracked = true;
                    activityResumed = true;
                }
            }

            @Override
            public void onActivityPaused(@NotNull Activity a) {
                if (a == activity) {
                    lifecycleTracked = true;
                    activityResumed = false;
                }
            }

            @Override
            public void onActivityStopped(@NotNull Activity a) {
                if (a == activity) {
                    lifecycleTracked = true;
                    activityResumed = false;
                }
            }

            @Override
            public void onActivitySaveInstanceState(@NotNull Activity a, @NotNull Bundle outState) {
            }

            @Override
            public void onActivityDestroyed(@NotNull Activity a) {
                if (a == activity) {
                    detachActivity();
                }
            }
        };
        application.registerActivityLifecycleCallbacks(activityLifecycleCallbacks);
    }

    private void unregisterActivityLifecycleCallbacks() {
        if (application != null && activityLifecycleCallbacks != null) {
            application.unregisterActivityLifecycleCallbacks(activityLifecycleCallbacks);
        }
        activityLifecycleCallbacks = null;
    }

    // METHOD LISTENER
    @Override
    public void onMethodCall(MethodCall call, Result result) {
        Log.d(TAG, "onMethodCall " + call.method);
        if (call.method.equals("getAbi")) {
            result.success(Build.SUPPORTED_ABIS[0]);
        } else if (call.method.equals("cancel")) {
            boolean hadActive = currentCall != null || installSessionId != -1 || progressSink != null;
            if (hadActive) {
                abandonActiveInstallSession();
                if (currentCall != null) {
                    currentCall.cancel();
                    currentCall = null;
                }
                reportStatus(true, OtaStatus.CANCELED, "Call was canceled using cancel()", null, null);
            }
            result.success(null);
        } else {
            result.notImplemented();
        }
    }

    // STREAM LISTENER
    @Override
    public void onListen(Object arguments, EventChannel.EventSink events) {
        if (progressSink != null) {
            events.error("" + OtaStatus.ALREADY_RUNNING_ERROR.ordinal(), "已有更新正在执行", null);
            events.endOfStream();
            return;
        }
        Log.d(TAG, "STREAM OPENED");
        progressSink = events;
        final long operationId = ++activeOperationId;

        Map<String, String> argumentsMap;
        try {
            argumentsMap = parseArgumentsMap(arguments);
        } catch (RuntimeException ex) {
            reportStatus(true, OtaStatus.INTERNAL_ERROR, "Invalid arguments passed to onListen()", ex, null);
            return;
        }
        downloadUrl = argumentsMap.get(ARG_URL);
        confirmationNotificationText = argumentsMap.get(ARG_CONFIRMATION_NOTIFICATION_TEXT);
        checksum = normalizeChecksum(argumentsMap.get(ARG_CHECKSUM));
        headers = null;
        usePackageInstaller = "true".equals(argumentsMap.get(ARG_USE_PACKAGE_INSTALLER));
        try {
            String headersJson = argumentsMap.get(ARG_HEADERS);
            if (headersJson != null && !headersJson.isEmpty()) {
                headers = new JSONObject(headersJson);
            }
        } catch (JSONException e) {
            Log.e(TAG, "ERROR: " + e.getMessage(), e);
        }
        String rawFilename = argumentsMap.get(ARG_FILENAME);
        if (rawFilename != null && !rawFilename.isEmpty()) {
            filename = rawFilename;
        } else {
            filename = DEFAULT_APK_NAME;
        }
        String authority = argumentsMap.get(ARG_ANDROID_PROVIDER_AUTHORITY);
        androidProviderAuthority = Objects.requireNonNullElseGet(
                authority,
                () -> context.getPackageName() + ".ota_update_provider"
        );
        executeDownload(operationId);
    }

    @SuppressWarnings("unchecked")
    private Map<String, String> parseArgumentsMap(Object arguments) {
        if (arguments instanceof Map) {
            return ((Map<String, String>) arguments);
        }
        throw new IllegalArgumentException();
    }

    @Override
    public void onCancel(Object o) {
        Log.d(TAG, "STREAM CLOSED");
        closeSink();
    }

    private File getOtaDir() {
        return new File(context.getFilesDir(), "ota_update");
    }

    private static String normalizeChecksum(String raw) {
        if (raw == null) return null;
        String trimmed = raw.trim();
        return trimmed.isEmpty() ? null : trimmed;
    }

    /**
     * 先在后台检查本地是否已有完整且校验通过的同版本 APK；命中则跳过下载直接安装。
     */
    private void executeDownload(final long operationId) {
        try {
            if (currentCall != null) {
                reportStatus(true, OtaStatus.ALREADY_RUNNING_ERROR, "Another download (call) is already running", null, null);
                return;
            }
            if (downloadUrl == null || downloadUrl.isEmpty()) {
                reportStatus(true, OtaStatus.INTERNAL_ERROR, "Download URL is empty", null, null);
                return;
            }
            if (filename == null || filename.contains("/") || filename.contains("..")) {
                reportStatus(true, OtaStatus.INTERNAL_ERROR, "Invalid filename: " + filename, null, null);
                return;
            }

            final String targetUrl = downloadUrl;
            final JSONObject requestHeaders = headers;
            final String targetFilename = filename;
            final String expectedChecksum = checksum;

            ioExecutor.execute(() -> {
                if (!ownsOperation(operationId)) return;
                File otaDir = getOtaDir();
                if (!otaDir.exists() && !otaDir.mkdirs()) {
                    reportStatus(true, OtaStatus.INTERNAL_ERROR,
                            "unable to create ota_update folder in internal storage", null, null);
                    return;
                }

                File targetFile = new File(otaDir, targetFilename);
                File partFile = new File(otaDir, targetFilename + PART_SUFFIX);

                // 清理其他旧文件名残留，避免空间堆积；保留当前目标文件供校验复用。
                cleanupOtherFiles(otaDir, targetFile.getName());
                deleteQuietly(partFile);

                if (canReuseCachedApk(targetFile, expectedChecksum)) {
                    Log.d(TAG, "命中已校验的本地更新包，跳过重复下载: " + targetFile.getName());
                    handler.post(() -> {
                        if (!ownsOperation(operationId)) return;
                        reportStatus(false, OtaStatus.DOWNLOADING, "", null, "100");
                        executeInstallation(operationId, targetFile);
                    });
                    return;
                }

                // 未命中有效缓存时清理旧目标文件，随后写入临时 .part 文件。
                deleteQuietly(targetFile);

                handler.post(() -> startNetworkDownload(
                        operationId, targetUrl, requestHeaders, targetFile, partFile, expectedChecksum));
            });
        } catch (Exception e) {
            reportStatus(true, OtaStatus.INTERNAL_ERROR, e.getMessage(), e, null);
            currentCall = null;
        }
    }

    private void startNetworkDownload(
            final long operationId,
            final String targetUrl,
            final JSONObject requestHeaders,
            final File targetFile,
            final File partFile,
            final String expectedChecksum
    ) {
        if (!ownsOperation(operationId)) return;
        try {
            Log.d(TAG, "DOWNLOAD STARTING");
            Request.Builder request = new Request.Builder().url(targetUrl);
            if (requestHeaders != null) {
                Iterator<String> jsonKeys = requestHeaders.keys();
                while (jsonKeys.hasNext()) {
                    String headerName = jsonKeys.next();
                    String headerValue = requestHeaders.getString(headerName);
                    request.addHeader(headerName, headerValue);
                }
            }

            final Call call = client.newCall(request.build());
            currentCall = call;
            call.enqueue(new Callback() {
                @Override
                public void onFailure(@NotNull Call c, @NotNull IOException e) {
                    deleteQuietly(partFile);
                    reportDownloadFailure(operationId, c, OtaStatus.DOWNLOAD_ERROR, e.getMessage(), e);
                }

                @Override
                public void onResponse(@NotNull Call c, @NotNull Response response) {
                    int lastPercent = -1;
                    try (Response ignored = response) {
                        if (c.isCanceled() || !ownsOperation(operationId)) {
                            deleteQuietly(partFile);
                            return;
                        }
                        ResponseBody body = response.body();
                        if (!response.isSuccessful() || body == null) {
                            deleteQuietly(partFile);
                            reportDownloadFailure(operationId, c, OtaStatus.DOWNLOAD_ERROR,
                                    "下载响应不可用，HTTP " + response.code(), null);
                            return;
                        }
                        long totalBytes = body.contentLength();
                        long bytesReadTotal = 0L;
                        byte[] buffer = new byte[65536];
                        try (InputStream in = body.byteStream();
                             OutputStream out = new FileOutputStream(partFile)) {
                            int count;
                            while ((count = in.read(buffer)) != -1) {
                                if (c.isCanceled() || !ownsOperation(operationId)) {
                                    deleteQuietly(partFile);
                                    return;
                                }
                                out.write(buffer, 0, count);
                                bytesReadTotal += count;
                                if (totalBytes > 0) {
                                    int percent = (int) Math.min(100L, (bytesReadTotal * 100L) / totalBytes);
                                    if (percent != lastPercent) {
                                        lastPercent = percent;
                                        final int reportedPercent = percent;
                                        handler.post(() -> {
                                            if (ownsOperation(operationId) && currentCall == c && !c.isCanceled()) {
                                                reportStatus(false, OtaStatus.DOWNLOADING, "", null,
                                                        String.valueOf(reportedPercent));
                                            }
                                        });
                                    }
                                }
                            }
                            out.flush();
                        }
                    } catch (IOException | RuntimeException ex) {
                        deleteQuietly(partFile);
                        reportDownloadFailure(operationId, c, OtaStatus.DOWNLOAD_ERROR, ex.getMessage(), ex);
                        return;
                    }
                    if (!c.isCanceled() && ownsOperation(operationId)) {
                        onDownloadComplete(operationId, targetFile, partFile, c, expectedChecksum, lastPercent);
                    } else {
                        deleteQuietly(partFile);
                    }
                }
            });
        } catch (Exception e) {
            deleteQuietly(partFile);
            reportStatus(true, OtaStatus.INTERNAL_ERROR, e.getMessage(), e, null);
            currentCall = null;
        }
    }

    /**
     * 校验临时文件并原子落盘为正式目标 APK，随后触发安装。
     */
    private void onDownloadComplete(
            final long operationId,
            final File targetFile,
            final File partFile,
            final Call call,
            final String expectedChecksum,
            final int lastPercent
    ) {
        if (!partFile.exists()) {
            reportDownloadFailure(operationId, call, OtaStatus.DOWNLOAD_ERROR, "File was not downloaded", null);
            return;
        }
        if (expectedChecksum != null) {
            try {
                if (!Sha256ChecksumValidator.validateChecksum(expectedChecksum, partFile)) {
                    deleteQuietly(partFile);
                    reportDownloadFailure(operationId, call, OtaStatus.CHECKSUM_ERROR, "Checksum verification failed", null);
                    return;
                }
            } catch (RuntimeException ex) {
                deleteQuietly(partFile);
                reportDownloadFailure(operationId, call, OtaStatus.CHECKSUM_ERROR, ex.getMessage(), ex);
                return;
            }
        }
        if (!isValidSelfApk(partFile)) {
            deleteQuietly(partFile);
            reportDownloadFailure(operationId, call, OtaStatus.INSTALLATION_ERROR, "更新 APK 的包名与当前应用不一致", null);
            return;
        }
        if (!promotePartFile(partFile, targetFile)) {
            deleteQuietly(partFile);
            reportDownloadFailure(operationId, call, OtaStatus.INTERNAL_ERROR, "无法保存已下载的安装包", null);
            return;
        }

        handler.post(() -> {
            if (!ownsOperation(operationId) || currentCall != call || call.isCanceled()) return;
            currentCall = null;
            if (lastPercent < 100) {
                reportStatus(false, OtaStatus.DOWNLOADING, "", null, "100");
            }
            executeInstallation(operationId, targetFile);
        });
    }

    boolean canReuseCachedApk(File targetFile, String expectedChecksum) {
        if (expectedChecksum == null || expectedChecksum.isEmpty()) return false;
        if (targetFile == null || !targetFile.exists() || !targetFile.isFile()) return false;
        try {
            if (!Sha256ChecksumValidator.validateChecksum(expectedChecksum, targetFile)) {
                return false;
            }
            return isValidSelfApk(targetFile);
        } catch (RuntimeException e) {
            Log.w(TAG, "校验本地缓存 APK 失败，改为重新下载", e);
            return false;
        }
    }

    private boolean isValidSelfApk(File apkFile) {
        if (context == null || apkFile == null || !apkFile.exists()) return false;
        try {
            PackageInfo archive = context.getPackageManager()
                    .getPackageArchiveInfo(apkFile.getAbsolutePath(), 0);
            return archive != null && context.getPackageName().equals(archive.packageName);
        } catch (RuntimeException e) {
            Log.w(TAG, "解析更新 APK 包信息失败", e);
            return false;
        }
    }

    private boolean promotePartFile(File partFile, File targetFile) {
        deleteQuietly(targetFile);
        if (partFile.renameTo(targetFile)) {
            return true;
        }
        try (InputStream in = new FileInputStream(partFile);
             OutputStream out = new FileOutputStream(targetFile)) {
            byte[] buffer = new byte[65536];
            int count;
            while ((count = in.read(buffer)) != -1) {
                out.write(buffer, 0, count);
            }
            out.flush();
            deleteQuietly(partFile);
            return true;
        } catch (IOException e) {
            Log.w(TAG, "保存安装包失败", e);
            deleteQuietly(targetFile);
            return false;
        }
    }

    private void cleanupOtherFiles(File otaDir, String keepName) {
        File[] files = otaDir.listFiles();
        if (files == null) return;
        for (File child : files) {
            if (child.isFile() && !keepName.equals(child.getName())) {
                deleteQuietly(child);
            }
        }
    }

    private void cleanupStaleFilesAsync() {
        if (ioExecutor == null || context == null) return;
        final Context appContext = context;
        ioExecutor.execute(() -> {
            if (activeOperationId != 0L) return;
            File otaDir = new File(appContext.getFilesDir(), "ota_update");
            File[] files = otaDir.listFiles();
            if (files == null || files.length == 0) return;

            long currentVersionCode = getInstalledVersionCode(appContext);
            for (File file : files) {
                if (!file.isFile()) continue;
                String name = file.getName();
                if (name.endsWith(PART_SUFFIX)) {
                    deleteQuietly(file);
                    continue;
                }
                if (!name.endsWith(".apk")) continue;
                try {
                    PackageInfo archive = appContext.getPackageManager()
                            .getPackageArchiveInfo(file.getAbsolutePath(), 0);
                    if (archive == null || !appContext.getPackageName().equals(archive.packageName)) {
                        deleteQuietly(file);
                        continue;
                    }
                    if (currentVersionCode > 0 && getVersionCode(archive) <= currentVersionCode) {
                        deleteQuietly(file);
                    }
                } catch (RuntimeException e) {
                    Log.w(TAG, "清理旧更新包失败: " + name, e);
                }
            }
        });
    }

    @SuppressWarnings("deprecation")
    private static long getVersionCode(PackageInfo info) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return info.getLongVersionCode();
        }
        return info.versionCode;
    }

    private static long getInstalledVersionCode(Context appContext) {
        try {
            PackageInfo current = appContext.getPackageManager()
                    .getPackageInfo(appContext.getPackageName(), 0);
            return getVersionCode(current);
        } catch (Exception e) {
            return -1L;
        }
    }

    private static void deleteQuietly(File file) {
        if (file != null && file.exists() && !file.delete()) {
            Log.w(TAG, "删除临时或过期安装包失败: " + file.getName());
        }
    }

    private void reportDownloadFailure(long operationId, Call call, OtaStatus status, String message, Exception error) {
        handler.post(() -> {
            // 旧下载取消后的迟到回调不能覆盖重试中的状态。
            if (!ownsOperation(operationId) || currentCall != call || call.isCanceled()) return;
            currentCall = null;
            reportStatus(true, status, message, error, null);
        });
    }

    /**
     * Check if app has INSTALL_PACKAGES permission (system app privilege)
     */
    private boolean hasInstallPackagesPermission() {
        try {
            boolean hasInstallPackages = context.checkCallingOrSelfPermission("android.permission.INSTALL_PACKAGES")
                    == PackageManager.PERMISSION_GRANTED;
            Log.d(TAG, "INSTALL_PACKAGES permission: " + hasInstallPackages);
            return hasInstallPackages;
        } catch (Exception e) {
            Log.w(TAG, "Error checking INSTALL_PACKAGES permission", e);
            return false;
        }
    }

    private boolean canUseSilentSelfUpdate() {
        if (hasInstallPackagesPermission()) return true;
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return false;
        try {
            return context.getPackageManager().canRequestPackageInstalls();
        } catch (RuntimeException e) {
            Log.w(TAG, "检查安装未知应用权限失败", e);
            return false;
        }
    }

    /** 只有可能免确认更新时才创建安装会话，其余直接交给用户的默认 APK 安装器。 */
    private void executeInstallation(long operationId, File downloadedFile) {
        if (!ownsOperation(operationId)) return;
        activeInstallFile = downloadedFile;
        activeConfirmationLaunched = false;
        activeConfirmationShownAtMs = 0L;
        activeFallbackAttempted = false;

        if (usePackageInstaller && canUseSilentSelfUpdate()) {
            installUsingPackageInstaller(operationId, downloadedFile);
            return;
        }
        installUsingSystemInstaller(operationId, downloadedFile);
    }

    /** 使用标准安装会话更新自身，写入与提交在后台线程执行，失败时按策略回退到系统安装器。 */
    private void installUsingPackageInstaller(final long operationId, final File downloadedFile) {
        if (!ownsOperation(operationId)) return;
        final PackageInstaller installer = context.getPackageManager().getPackageInstaller();
        installer.registerSessionCallback(installSessionCallback);
        reportStatus(false, OtaStatus.INSTALLING, "", null, null);

        final String notificationText = confirmationNotificationText;

        ioExecutor.execute(() -> {
            int sessionId = -1;
            boolean committed = false;
            try {
                if (!ownsOperation(operationId)) return;
                if (!isValidSelfApk(downloadedFile)) {
                    throw new PackageMismatchException("更新 APK 的包名与当前应用不一致");
                }
                PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(
                        PackageInstaller.SessionParams.MODE_FULL_INSTALL);
                params.setAppPackageName(context.getPackageName());
                params.setSize(downloadedFile.length());
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    params.setInstallReason(PackageManager.INSTALL_REASON_USER);
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    // Android 12+ 在具备未知来源许可时尝试免确认自更新，其余仍由系统校验。
                    params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED);
                }
                sessionId = installer.createSession(params);
                if (!ownsOperation(operationId)) return;
                installSessionId = sessionId;

                try (PackageInstaller.Session session = installer.openSession(sessionId)) {
                    try (OutputStream out = session.openWrite("base.apk", 0, downloadedFile.length());
                         InputStream in = new FileInputStream(downloadedFile)) {
                        byte[] buffer = new byte[65536];
                        int count;
                        while ((count = in.read(buffer)) != -1) {
                            if (!ownsOperation(operationId)) return;
                            out.write(buffer, 0, count);
                        }
                        session.fsync(out);
                    }
                    if (!ownsOperation(operationId)) return;
                    Intent resultIntent = new Intent(context, InstallResultReceiver.class)
                            .setAction(context.getPackageName() + "." + InstallResultReceiver.ACTION_INSTALL_COMPLETE)
                            .putExtra(InstallResultReceiver.EXTRA_SESSION_ID, sessionId)
                            .putExtra(InstallResultReceiver.EXTRA_NOTIFICATION_TEXT, notificationText);
                    int flags = PendingIntent.FLAG_UPDATE_CURRENT;
                    // 系统需要往回调 Intent 中写入安装结果；Android 15+ 也要求可变回调。
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags |= PendingIntent.FLAG_MUTABLE;
                    PendingIntent result = PendingIntent.getBroadcast(context, sessionId, resultIntent, flags);
                    session.commit(result.getIntentSender());
                    committed = true;
                }
            } catch (Exception e) {
                final boolean canFallback = !(e instanceof PackageMismatchException);
                handler.post(() -> {
                    if (!ownsOperation(operationId)) return;
                    if (canFallback && tryFallbackToSystemInstaller(operationId, "PackageInstaller 提交失败: " + e.getMessage())) {
                        return;
                    }
                    reportStatus(true, OtaStatus.INSTALLATION_ERROR, e.getMessage(), e, null);
                });
            } finally {
                // 写入、取消或提交失败时释放系统会话，防止重试积累半成品。
                if (!committed && sessionId != -1) {
                    if (installSessionId == sessionId) {
                        installSessionId = -1;
                    }
                    try {
                        installer.abandonSession(sessionId);
                    } catch (RuntimeException e) {
                        Log.w(TAG, "清理更新安装会话失败", e);
                    }
                }
            }
        });
    }

    /** 会话要求确认时先交给默认安装器，交接失败则保留原会话的确认入口。 */
    boolean tryDefaultInstallerForPendingSession(int sessionId) {
        if (!ownsInstallSession(sessionId) || !canFallbackToSystemInstaller()) return false;
        activeFallbackAttempted = true;
        try {
            launchDefaultInstaller(activeOperationId, activeInstallFile);
        } catch (RuntimeException e) {
            Log.w(TAG, "无法打开默认 APK 安装器，继续使用会话确认页", e);
            return false;
        }
        // 前台交接后事件流已关闭，后台仍在等用户点击通知。两者都要忽略废弃会话的回调。
        installSessionId = -1;
        abandonInstallSession(sessionId);
        return true;
    }

    private void installUsingSystemInstaller(long operationId, File downloadedFile) {
        if (!ownsOperation(operationId)) return;
        try {
            launchDefaultInstaller(operationId, downloadedFile);
        } catch (RuntimeException e) {
            onSystemInstallerLaunchFailure(operationId, e);
        }
    }

    /** 通过隐式 ACTION_VIEW 让 Android 按用户的默认设置选择 APK 安装器。 */
    private void launchDefaultInstaller(long operationId, File downloadedFile) {
        Intent intent = createSystemInstallerIntent(downloadedFile);
        if (isActivityForeground()) {
            activity.startActivity(intent);
            onSystemInstallerLaunched(operationId);
        } else {
            reportStatus(false, OtaStatus.INSTALLING, "", null, null);
            InstallResultReceiver.postSystemInstallerFallback(
                    context,
                    intent,
                    FALLBACK_NOTIFICATION_ID,
                    operationId,
                    confirmationNotificationText
            );
        }
    }

    private Intent createSystemInstallerIntent(File downloadedFile) {
        Intent intent = new Intent(Intent.ACTION_VIEW);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            Uri apkUri = FileProvider.getUriForFile(context, androidProviderAuthority, downloadedFile);
            intent.setDataAndType(apkUri, "application/vnd.android.package-archive");
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        } else {
            intent.setDataAndType(Uri.fromFile(downloadedFile), "application/vnd.android.package-archive");
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        return intent;
    }

    private boolean canFallbackToSystemInstaller() {
        return !activeFallbackAttempted && activeInstallFile != null && activeInstallFile.isFile();
    }

    private boolean tryFallbackToSystemInstaller(long operationId, String reason) {
        if (!canFallbackToSystemInstaller()) return false;
        Log.w(TAG, reason + "，自动回退到标准系统安装器");
        activeFallbackAttempted = true;
        installSessionId = -1;
        installUsingSystemInstaller(operationId, activeInstallFile);
        return true;
    }

    /**
     * 判断 PackageInstaller 失败是否适合自动回退到标准系统安装器。
     * 签名/版本冲突、不兼容、文件无效、空间不足等明确问题不回退；
     * 系统拦截、未展示确认页即中止、或拉起确认页瞬间被 ROM 拦截中止时自动回退。
     */
    static boolean shouldFallbackToSystemInstaller(
            int status,
            boolean confirmationLaunched,
            long elapsedSinceConfirmationMs
    ) {
        if (status == PackageInstaller.STATUS_FAILURE_CONFLICT
                || status == PackageInstaller.STATUS_FAILURE_INCOMPATIBLE
                || status == PackageInstaller.STATUS_FAILURE_INVALID
                || status == PackageInstaller.STATUS_FAILURE_STORAGE) {
            return false;
        }
        if (status == PackageInstaller.STATUS_FAILURE_BLOCKED) {
            return true;
        }
        if (status == PackageInstaller.STATUS_FAILURE_ABORTED
                || status == PackageInstaller.STATUS_FAILURE) {
            if (!confirmationLaunched) {
                return true;
            }
            return elapsedSinceConfirmationMs >= 0
                    && elapsedSinceConfirmationMs < FAST_ABORT_FALLBACK_WINDOW_MS;
        }
        return false;
    }

    /**
     * Report status or error to Dart code on the main thread.
     */
    private void reportStatus(final boolean closeSink, final OtaStatus otaStatus, final String s, final Exception e, Object arg) {
        if (Looper.getMainLooper().isCurrentThread()) {
            if (otaStatus.isError()) {
                Log.e(TAG, "ERROR: " + s, e);
            }
            if (progressSink != null) {
                if (otaStatus.isError()) {
                    progressSink.error("" + otaStatus.ordinal(), s, null);
                } else {
                    List<String> responseArgs = new ArrayList<>(2);
                    responseArgs.add("" + otaStatus.ordinal());
                    if (arg != null) {
                        responseArgs.add(arg.toString());
                    } else {
                        responseArgs.add("");
                    }
                    progressSink.success(responseArgs);
                }
                if (closeSink) {
                    closeSink();
                }
            }
        } else {
            handler.post(() -> reportStatus(closeSink, otaStatus, s, e, arg));
        }
    }

    private void initialize(Context context, BinaryMessenger messanger) {
        this.context = context;
        this.messanger = messanger;
        OtaUpdatePlugin.instance = this;
        handler = new Handler(context.getMainLooper());
        ioExecutor = Executors.newSingleThreadExecutor(r -> {
            Thread thread = new Thread(r, "fluxdo-ota-io");
            thread.setDaemon(true);
            return thread;
        });
        installSessionCallback = new InstallSessionCallback();
        registerActivityLifecycleCallbacks(context);

        final EventChannel progressChannel = new EventChannel(messanger, STREAM_CHANNEL);
        progressChannel.setStreamHandler(this);

        final MethodChannel methodChannel = new MethodChannel(messanger, METHOD_CHANNEL);
        methodChannel.setMethodCallHandler(this);

        client = new OkHttpClient.Builder().build();
        cleanupStaleFilesAsync();
    }

    public long getActiveOperationId() {
        return activeOperationId;
    }

    public boolean ownsOperation(long operationId) {
        return operationId > 0L && activeOperationId == operationId && progressSink != null;
    }

    public boolean ownsInstallSession(int sessionId) {
        return installSessionId != -1 && installSessionId == sessionId;
    }

    public boolean isActivityForeground() {
        if (activity == null || activity.isFinishing() || activity.isDestroyed()) {
            return false;
        }
        return !lifecycleTracked || activityResumed;
    }

    public boolean showInstallConfirmation(Intent intent, int sessionId) {
        if (!isActivityForeground()) return false;
        activity.startActivity(intent);
        markConfirmationLaunched(sessionId);
        return true;
    }

    public void markConfirmationLaunched(int sessionId) {
        if (!ownsInstallSession(sessionId)) return;
        activeConfirmationLaunched = true;
        activeConfirmationShownAtMs = SystemClock.elapsedRealtime();
    }

    public void onConfirmationLaunchFailure(int sessionId, Exception e) {
        if (!ownsInstallSession(sessionId)) return;
        abandonActiveInstallSession();
        if (!tryFallbackToSystemInstaller(activeOperationId, "打开安装确认页失败: " + e.getMessage())) {
            reportStatus(true, OtaStatus.INSTALLATION_ERROR, e.getMessage(), e, null);
        }
    }

    public void onSystemInstallerLaunched(long operationId) {
        if (!ownsOperation(operationId)) return;
        reportStatus(true, OtaStatus.INSTALLATION_DONE, "Installation started", null, null);
    }

    public void onSystemInstallerLaunchFailure(long operationId, Exception e) {
        if (!ownsOperation(operationId)) return;
        reportStatus(true, OtaStatus.INSTALLATION_ERROR, e.getMessage(), e, null);
    }

    public void onInstallResult(int sessionId, int status, String message) {
        if (!ownsInstallSession(sessionId)) return;
        if (status == PackageInstaller.STATUS_SUCCESS) {
            reportStatus(true, OtaStatus.INSTALLATION_DONE, message, null, null);
            return;
        }
        long elapsed = activeConfirmationLaunched
                ? (SystemClock.elapsedRealtime() - activeConfirmationShownAtMs)
                : -1L;
        if (shouldFallbackToSystemInstaller(status, activeConfirmationLaunched, elapsed)
                && tryFallbackToSystemInstaller(
                        activeOperationId,
                        "PackageInstaller 返回失败(status=" + status + ", message=" + message + ")"
                )) {
            return;
        }
        String errorText = (message != null && !message.isEmpty())
                ? message
                : ("系统未能完成安装，状态码：" + status);
        reportStatus(true, OtaStatus.INSTALLATION_ERROR, errorText, null, null);
    }

    public void onInstallProgress(int sessionId, float progress) {
        if (!ownsInstallSession(sessionId)) return;
        reportStatus(false, OtaStatus.INSTALLING, "", null, (int) Math.floor(progress * 100));
    }

    private void abandonActiveInstallSession() {
        int sessionId = installSessionId;
        installSessionId = -1;
        abandonInstallSession(sessionId);
    }

    private void abandonInstallSession(int sessionId) {
        if (sessionId == -1 || context == null) return;
        try {
            PackageInstaller installer = context.getPackageManager().getPackageInstaller();
            installer.abandonSession(sessionId);
        } catch (RuntimeException e) {
            Log.w(TAG, "取消安装会话失败", e);
        }
    }

    private void closeSink() {
        activeOperationId++;
        if (currentCall != null) {
            currentCall.cancel();
            currentCall = null;
        }
        if (progressSink != null) {
            progressSink.endOfStream();
        }
        progressSink = null;
        installSessionId = -1;
        activeInstallFile = null;
        activeConfirmationLaunched = false;
        activeConfirmationShownAtMs = 0L;
        activeFallbackAttempted = false;
        if (context != null) {
            InstallResultReceiver.clearPendingConfirmation(context);
            try {
                PackageInstaller packageInstaller = context.getPackageManager().getPackageInstaller();
                packageInstaller.unregisterSessionCallback(installSessionCallback);
            } catch (RuntimeException e) {
                Log.e(TAG, "Error unregistering session callback", e);
            }
        }
    }

    private static final class PackageMismatchException extends IOException {
        PackageMismatchException(String message) {
            super(message);
        }
    }

    /**
     * All statuses reported by the plugin
     */
    private enum OtaStatus {
        DOWNLOADING(false),
        INSTALLING(false),
        INSTALLATION_DONE(false),
        ALREADY_RUNNING_ERROR(true),
        INSTALLATION_ERROR(true),
        PERMISSION_NOT_GRANTED_ERROR(true),
        INTERNAL_ERROR(true),
        DOWNLOAD_ERROR(true),
        CHECKSUM_ERROR(true),
        CANCELED(false);

        private final boolean error;

        OtaStatus(boolean error) {
            this.error = error;
        }

        public boolean isError() {
            return error;
        }
    }
}
