package com.popowk.simai.companion;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.provider.Settings;
import android.net.Uri;
import android.view.View;
import android.text.InputType;
import android.widget.EditText;
import android.widget.Toast;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.ArrayList;

/**
 * SIM AI Companion - Streamlined, unified control panel.
 */
public final class MainActivity extends Activity {
    private static final int ALL_PERMISSIONS_REQUEST = 1020;
    private static final String ONBOARDING_PREFS = "simai_initial_setup";
    private static final String KEY_SETUP_VERSION = "phone_setup_requested_version";
    private static final int CURRENT_SETUP_VERSION = 14;
    private static final String KEY_MONITOR_DESIRED = "phone_state_monitor_desired";

    private TextView statusHeader;
    private TextView wifiStatus;
    private TextView shizukuStatus;
    private Button startOrRestartButton;
    private Button shizukuGrant;
    private boolean returningFromShizukuManager;
    private Button secureWifi;
    private Button directPair;
    private String displayedPairCode;
    private Button stopWhilePermissionMissing;
    private Button smsSendPermission;
    private TextView smsStatus;
    private TextView log;

    private rikka.shizuku.Shizuku.OnRequestPermissionResultListener shizukuPermissionListener;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private long nextMonitorStartAttempt;
    private final Runnable update = new Runnable() {
        @Override public void run() {
            refresh();
            handler.postDelayed(this, 1000);
        }
    };

    @Override public void onCreate(Bundle stateBundle) {
        super.onCreate(stateBundle);
        AndroidDiagnostics.init(this);
        AndroidDiagnostics.event(this, "ACTIVITY_CREATE", "");
        ScrollView scroller = new ScrollView(this);
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        int pad = (int)(18 * getResources().getDisplayMetrics().density);
        column.setPadding(pad, pad, pad, pad);
        scroller.addView(column);

        // 1. Title
        String packageVersion = "未知版本";
        try {
            android.content.pm.PackageInfo info = getPackageManager().getPackageInfo(getPackageName(), 0);
            packageVersion = "v" + info.versionName + " (Build " + info.versionCode + ")";
        } catch (PackageManager.NameNotFoundException ignored) {}

        TextView title = new TextView(this);
        title.setText("SIM AI Companion · " + packageVersion);
        title.setTextSize(20f);
        title.setTypeface(null, android.graphics.Typeface.BOLD);
        column.addView(title);

        // 2. Status Overview
        statusHeader = new TextView(this);
        statusHeader.setTextSize(15f);
        statusHeader.setPadding(0, 16, 0, 8);
        column.addView(statusHeader);

        wifiStatus = new TextView(this);
        wifiStatus.setTextSize(15f);
        wifiStatus.setTypeface(android.graphics.Typeface.MONOSPACE);
        wifiStatus.setPadding(0, 4, 0, 8);
        column.addView(wifiStatus);

        shizukuStatus = new TextView(this);
        shizukuStatus.setTextSize(14f);
        shizukuStatus.setPadding(0, 4, 0, 12);
        column.addView(shizukuStatus);

        // 3. Primary Actions
        startOrRestartButton = new Button(this);
        startOrRestartButton.setText("一键全部授权并启动服务");
        startOrRestartButton.setOnClickListener(v -> {
            if (CallMonitorService.running && hasAllPhonePermissions()) {
                stopMonitor();
            } else {
                setMonitorDesired(true);
                requestAllPermissionsAndAutoStart();
            }
            refresh();
        });
        column.addView(startOrRestartButton);
        stopWhilePermissionMissing = new Button(this);
        stopWhilePermissionMissing.setText("停止监听");
        stopWhilePermissionMissing.setOnClickListener(v -> stopMonitor());
        column.addView(stopWhilePermissionMissing);
        smsSendPermission = new Button(this);
        smsSendPermission.setText("授权发送短信");
        smsSendPermission.setOnClickListener(v -> requestPermissions(
                new String[]{Manifest.permission.SEND_SMS}, 1021));
        column.addView(smsSendPermission);

        shizukuGrant = new Button(this);
        shizukuGrant.setText("授权 Shizuku 特权（免 Root 极速接听／挂断）");
        shizukuGrant.setOnClickListener(v -> {
            if (ShizukuTelephonyBridge.isShizukuAvailable() && !ShizukuTelephonyBridge.hasPermission()) {
                ShizukuTelephonyBridge.requestPermission(1030);
            } else {
                Intent launch = getPackageManager().getLaunchIntentForPackage("moe.shizuku.privileged.api");
                if (launch != null) {
                    returningFromShizukuManager = true;
                    try { startActivity(launch); }
                    catch (Exception unavailable) {
                        returningFromShizukuManager = false;
                        android.widget.Toast.makeText(this, "请手动打开官方 Shizuku", android.widget.Toast.LENGTH_SHORT).show();
                    }
                } else {
                    android.widget.Toast.makeText(this, "请安装或手动打开官方 Shizuku", android.widget.Toast.LENGTH_SHORT).show();
                }
            }
        });
        column.addView(shizukuGrant);

        secureWifi = new Button(this);
        secureWifi.setOnClickListener(v -> {
            if (SecurePhoneBridge.isEnabled(this)) {
                new android.app.AlertDialog.Builder(this)
                    .setTitle("关闭 Wi-Fi 并撤销信任？")
                    .setMessage("USB ADB 不受影响。")
                    .setNegativeButton("取消", null)
                    .setPositiveButton("关闭", (dialog, which) -> {
                        SecurePhoneBridge.disable(this);
                        refresh();
                    }).show();
            } else {
                SecurePhoneBridge.enable(this);
                setMonitorDesired(true);
                requestAllPermissionsAndAutoStart();
                refresh();
            }
        });
        column.addView(secureWifi);
        directPair = new Button(this);
        directPair.setOnClickListener(v -> {
            if (displayedPairCode != null) {
                DirectWiFiPairing.approve(this, displayedPairCode);
            } else if (DirectWiFiPairing.armed(this)) {
                DirectWiFiPairing.cancel();
            } else {
                DirectWiFiPairing.arm(this);
            }
            refresh();
        });
        column.addView(directPair);

        LinearLayout maintenance = collapsible(column, "后台设置");
        Button batterySettings = new Button(this);
        batterySettings.setText("电池无限制/自启动");
        batterySettings.setOnClickListener(v -> {
            try {
                PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
                if (pm != null && !pm.isIgnoringBatteryOptimizations(getPackageName())) {
                    Intent ignore = new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            Uri.parse("package:" + getPackageName()));
                    startActivity(ignore);
                    return;
                }
            } catch (Throwable ignored) {}
            Intent settings = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:" + getPackageName()));
            startActivity(settings);
        });
        maintenance.addView(batterySettings);

        CheckBox stayAwake = new CheckBox(this);
        stayAwake.setText("锁屏保活");
        stayAwake.setChecked(getSharedPreferences(CallMonitorService.PREFS, MODE_PRIVATE)
                .getBoolean(CallMonitorService.KEEP_AWAKE, true));
        stayAwake.setOnCheckedChangeListener((buttonView, enabled) -> {
            getSharedPreferences(CallMonitorService.PREFS, MODE_PRIVATE).edit()
                    .putBoolean(CallMonitorService.KEEP_AWAKE, enabled).apply();
            if (CallMonitorService.running) {
                try {
                    startService(new Intent(this, CallMonitorService.class));
                } catch (Exception ignored) {}
            }
            refresh();
        });
        maintenance.addView(stayAwake);

        // 4. SMS Forwarding Section
        LinearLayout smsPanel = collapsible(column, "Webhook 短信");
        CheckBox smsEnabled = new CheckBox(this);
        smsEnabled.setText("转发新短信");
        smsEnabled.setChecked(SmsWebhookForwarder.isEnabled(this));
        smsEnabled.setOnCheckedChangeListener((buttonView, value) -> {
            SmsWebhookForwarder.setEnabled(this, value);
            refresh();
        });
        smsPanel.addView(smsEnabled);

        EditText webhookInput = new EditText(this);
        webhookInput.setHint("飞书或企业微信 Webhook 地址");
        webhookInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        webhookInput.setSingleLine(true);
        smsPanel.addView(webhookInput);

        EditText signatureInput = new EditText(this);
        signatureInput.setHint("飞书签名密钥（可选）");
        signatureInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        signatureInput.setSingleLine(true);
        smsPanel.addView(signatureInput);
        TextView providerHint = new TextView(this);
        smsPanel.addView(providerHint);
        webhookInput.addTextChangedListener(new android.text.TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {
                WebhookProvider provider = WebhookProvider.detect(s.toString());
                providerHint.setText(provider == null ? (s.length() == 0 ? "" : "请输入官方机器人地址") :
                        "已识别：" + provider.label());
                signatureInput.setVisibility(provider == WebhookProvider.WECOM
                        ? android.view.View.GONE : android.view.View.VISIBLE);
                if (provider == WebhookProvider.WECOM) signatureInput.setText("");
            }
            @Override public void afterTextChanged(android.text.Editable s) {}
        });

        LinearLayout smsButtonRow = new LinearLayout(this);
        smsButtonRow.setOrientation(LinearLayout.HORIZONTAL);
        smsButtonRow.setPadding(0, 6, 0, 6);

        Button saveWebhook = new Button(this);
        saveWebhook.setText("保存配置");
        saveWebhook.setLayoutParams(new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1.0f));
        saveWebhook.setOnClickListener(v -> {
            String url = webhookInput.getText().toString().trim();
            String secret = signatureInput.getText().toString();
            if (!SmsWebhookForwarder.configure(this, url, secret, !secret.isEmpty())) {
                Toast.makeText(this, "地址格式无效：必须是官方飞书或企业微信 HTTPS Webhook", Toast.LENGTH_LONG).show();
                return;
            }
            webhookInput.setText("");
            signatureInput.setText("");
            Toast.makeText(this, "Webhook 配置已安全保存", Toast.LENGTH_SHORT).show();
            refresh();
        });
        smsButtonRow.addView(saveWebhook);

        Button testWebhook = new Button(this);
        testWebhook.setText("测试发送");
        testWebhook.setLayoutParams(new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1.0f));
        testWebhook.setOnClickListener(v -> {
            testWebhook.setEnabled(false);
            SmsWebhookForwarder.sendTest(this, () ->
                    handler.post(() -> {
                        testWebhook.setEnabled(true);
                        refresh();
                    }));
        });
        smsButtonRow.addView(testWebhook);

        Button clearWebhook = new Button(this);
        clearWebhook.setText("清除");
        clearWebhook.setLayoutParams(new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.7f));
        clearWebhook.setOnClickListener(v -> {
            SmsWebhookForwarder.clearConfiguration(this);
            webhookInput.setText("");
            signatureInput.setText("");
            Toast.makeText(this, "已清除配置", Toast.LENGTH_SHORT).show();
            refresh();
        });
        smsButtonRow.addView(clearWebhook);
        smsPanel.addView(smsButtonRow);

        smsStatus = new TextView(this);
        smsStatus.setTextSize(13f);
        smsStatus.setPadding(0, 4, 0, 8);
        smsPanel.addView(smsStatus);

        // 5. Recent Events
        LinearLayout logsPanel = collapsible(column, "日志与诊断");

        Button diagnostics = new Button(this);
        diagnostics.setText("查看日志");
        diagnostics.setOnClickListener(v -> new android.app.AlertDialog.Builder(this)
                .setTitle("手机诊断（最近100条）")
                .setMessage(AndroidDiagnostics.recent(this))
                .setPositiveButton("关闭", null).show());
        logsPanel.addView(diagnostics);
        Button clearLogs = new Button(this);
        clearLogs.setText("清空日志");
        clearLogs.setOnClickListener(v -> new android.app.AlertDialog.Builder(this)
                .setTitle("清空全部应用日志？")
                .setMessage("不会删除录音、短信设置或 Android 系统日志。")
                .setNegativeButton("取消", null)
                .setPositiveButton("清空", (dialog, which) -> {
                    boolean ok = CallMonitorService.clearDiagnosticHistory(this);
                    android.widget.Toast.makeText(this, ok ? "全部应用日志已清空" : "清理失败",
                            android.widget.Toast.LENGTH_SHORT).show();
                    refresh();
                }).show());
        logsPanel.addView(clearLogs);
        log = new TextView(this);
        log.setTextIsSelectable(true);
        log.setTextSize(13f);
        log.setTypeface(android.graphics.Typeface.MONOSPACE);
        logsPanel.addView(log);

        setContentView(scroller);

        try {
            shizukuPermissionListener = (req, grantResult) -> handler.post(this::refresh);
            rikka.shizuku.Shizuku.addRequestPermissionResultListener(shizukuPermissionListener);
        } catch (Throwable ignored) {}

        handler.post(() -> {
            if (monitorDesired() && hasCorePermissions()) {
                startPhoneMonitorIfAllowed();
            }
            offerFirstRunSetup();
        });
    }

    private LinearLayout collapsible(LinearLayout parent, String label) {
        Button heading = new Button(this);
        heading.setText(label + " ▸");
        parent.addView(heading);
        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setVisibility(View.GONE);
        parent.addView(content);
        heading.setOnClickListener(v -> {
            boolean open = content.getVisibility() == View.VISIBLE;
            content.setVisibility(open ? View.GONE : View.VISIBLE);
            heading.setText(label + (open ? " ▸" : " ▾"));
        });
        return content;
    }

    private boolean hasAllPhonePermissions() {
        return hasCorePermissions() &&
            checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED;
    }

    private void stopMonitor() {
        setMonitorDesired(false);
        AndroidDiagnostics.event(this, "USER_STOP_MONITOR", "");
        stopService(new Intent(this, CallMonitorService.class));
        refresh();
    }

    private boolean hasCorePermissions() {
        // Read-only phone state monitoring never requires answering or SMS permissions.
        return checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
    }

    private boolean monitorDesired() {
        return getSharedPreferences(ONBOARDING_PREFS, MODE_PRIVATE).getBoolean(KEY_MONITOR_DESIRED, true);
    }

    private void setMonitorDesired(boolean desired) {
        getSharedPreferences(ONBOARDING_PREFS, MODE_PRIVATE).edit().putBoolean(KEY_MONITOR_DESIRED, desired).apply();
    }

    private void startPhoneMonitorIfAllowed() {
        if (!monitorDesired() || CallMonitorService.running || !hasCorePermissions()) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now < nextMonitorStartAttempt) return;
        nextMonitorStartAttempt = now + 5000;
        try {
            Intent service = new Intent(this, CallMonitorService.class);
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(service);
            else startService(service);
        } catch (Exception exception) {
            CallMonitorService.note("自动启动监听失败：" + exception.getClass().getSimpleName());
            AndroidDiagnostics.event(this, "MONITOR_START_REQUEST_FAILED", "error=" + exception.getClass().getSimpleName());
        }
        // Do not call refresh() here: it may request start again before the
        // main looper can deliver onStartCommand, causing recursive startup.
    }

    private void requestAllPermissionsAndAutoStart() {
        ArrayList<String> missing = new ArrayList<>();
        if (checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            missing.add(Manifest.permission.READ_CALL_LOG);
        }
        if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) {
            missing.add(Manifest.permission.READ_PHONE_STATE);
        }
        if (checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) != PackageManager.PERMISSION_GRANTED) {
            missing.add(Manifest.permission.ANSWER_PHONE_CALLS);
        }
        if (checkSelfPermission(Manifest.permission.RECEIVE_SMS) != PackageManager.PERMISSION_GRANTED) {
            missing.add(Manifest.permission.RECEIVE_SMS);
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) {
            missing.add("android.permission.POST_NOTIFICATIONS");
        }

        if (missing.isEmpty()) {
            startPhoneMonitorIfAllowed();
            refresh();
        } else {
            requestPermissions(missing.toArray(new String[0]), ALL_PERMISSIONS_REQUEST);
        }
    }

    private void offerFirstRunSetup() {
        android.content.SharedPreferences setup = getSharedPreferences(ONBOARDING_PREFS, MODE_PRIVATE);
        if (!monitorDesired()) return;
        if (setup.getInt(KEY_SETUP_VERSION, 0) >= CURRENT_SETUP_VERSION) return;
        int previousSetup = setup.getInt(KEY_SETUP_VERSION, 0);
        setup.edit().putInt(KEY_SETUP_VERSION, CURRENT_SETUP_VERSION).apply();
        // Upgrading an already configured Wi-Fi phone uses the authorized
        // Shizuku migration rather than racing a new runtime permission dialog.
        if (previousSetup > 0 && hasCorePermissions() &&
                SecurePhoneBridge.isEnabled(this) && ShizukuTelephonyBridge.isReady()) {
            ShizukuTelephonyBridge.autoGrantAppPermissions(this);
            startPhoneMonitorIfAllowed();
            return;
        }
        requestAllPermissionsAndAutoStart();
    }

    private void refresh() {
        startPhoneMonitorIfAllowed();
        if (smsSendPermission != null) smsSendPermission.setVisibility(
                checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
                        ? View.GONE : View.VISIBLE);
        boolean hasPhone = checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
        boolean hasAnswer = checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED;
        boolean hasSms = checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED;
        boolean hasCallerID = checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED;

        String serviceState = CallMonitorService.running ? "🟢 服务运行中" : "⚪ 服务已停止";
        statusHeader.setText(serviceState + " · 通话状态: " + CallMonitorService.lastState +
                "\n来电识别权限: " + (hasPhone ? "已授权" : "未授权") +
                " · 接听权限: " + (hasAnswer ? "已授权" : "未授权") +
                " · 短信权限: " + (hasSms ? "已授权" : "未授权") +
                " · 来电号码: " + (hasCallerID ? "已授权" : "未授权"));

        if (!hasPhone || !hasAnswer || !hasSms || !hasCallerID) {
            startOrRestartButton.setText("授权并启动");
        } else if (CallMonitorService.running) {
            startOrRestartButton.setText("停止监听");
        } else {
            startOrRestartButton.setText("启动监听");
        }
        stopWhilePermissionMissing.setVisibility(CallMonitorService.running && !hasAllPhonePermissions() ? View.VISIBLE : View.GONE);
        secureWifi.setText(SecurePhoneBridge.isEnabled(this) ? "关闭 Wi-Fi" : "启用 Wi-Fi");
        if (directPair != null) {
            displayedPairCode = DirectWiFiPairing.comparison(this);
            directPair.setVisibility(SecurePhoneBridge.isEnabled(this) ? View.VISIBLE : View.GONE);
            directPair.setEnabled(DirectWiFiPairing.eligible(this));
            directPair.setText(displayedPairCode != null
                    ? "与 Mac 核对一致后确认 · " + displayedPairCode
                    : DirectWiFiPairing.armed(this) ? "等待 Mac 配对（点击取消）" : "配对 Mac");
        }

        if (wifiStatus != null) {
            String value = !SecurePhoneBridge.isEnabled(this) ? "Wi-Fi 已关闭；可重新启用" :
                ShizukuTelephonyBridge.isReady() ?
                "Wi-Fi 已启用 · " + getLocalIpAddress() :
                "Wi-Fi 等待 Shizuku";
            if (!android.text.TextUtils.equals(wifiStatus.getText(), value)) wifiStatus.setText(value);
        }

        if (shizukuStatus != null) {
            if (ShizukuTelephonyBridge.isReady()) {
                ShizukuTelephonyBridge.autoGrantAppPermissions(this);
                boolean needsAudio = SecurePhoneBridge.isEnabled(this) && !CallMonitorService.isWirelessAudioReady();
                boolean managerNeeded = "MANAGER_REQUIRED".equals(CallMonitorService.wirelessAudioStartupStage());
                shizukuStatus.setText(!needsAudio ? "Shizuku：已授权" :
                    managerNeeded ? "Shizuku：已授权，音频服务启动失败。打开 Shizuku 后返回；仍失败可手动重新授权。" :
                    "Shizuku：已授权，音频服务准备中");
                if (shizukuGrant != null) {
                    shizukuGrant.setVisibility(needsAudio ? View.VISIBLE : View.GONE);
                    shizukuGrant.setText("打开 Shizuku 恢复音频");
                    shizukuGrant.setEnabled(!"RINGING".equals(CallMonitorService.lastState) &&
                        !"OFFHOOK".equals(CallMonitorService.lastState));
                }
            } else if (ShizukuTelephonyBridge.isShizukuAvailable()) {
                if (shizukuGrant != null) shizukuGrant.setEnabled(true);
                shizukuStatus.setText("Shizuku：待授权");
                if (shizukuGrant != null) {
                    shizukuGrant.setVisibility(View.VISIBLE);
                    shizukuGrant.setText("授权 Shizuku 特权");
                }
            } else {
                if (shizukuGrant != null) shizukuGrant.setEnabled(true);
                shizukuStatus.setText("Shizuku：未运行");
                if (shizukuGrant != null) {
                    shizukuGrant.setVisibility(View.VISIBLE);
                    shizukuGrant.setText("打开 Shizuku");
                }
            }
        }

        if (smsStatus != null) {
            smsStatus.setText("转发状态: " + (SmsWebhookForwarder.isEnabled(this) ? "开启" : "关闭") +
                    " · 地址: " + SmsWebhookForwarder.configuredProvider(this) +
                    " · 累计接收: " + SmsWebhookForwarder.receivedBroadcastCount(this) + " 条\n" +
                    "最近结果: " + SmsWebhookForwarder.status(this));
        }

        if (log != null && log.isShown()) {
            String value = String.join("\n", CallMonitorService.eventSnapshot());
            if (!android.text.TextUtils.equals(log.getText(), value)) log.setText(value);
        }
    }

    private String getLocalIpAddress() {
        try {
            android.net.wifi.WifiManager wm = (android.net.wifi.WifiManager)
                    getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if (wm != null) {
                int ipInt = wm.getConnectionInfo().getIpAddress();
                if (ipInt != 0) {
                    return android.text.format.Formatter.formatIpAddress(ipInt);
                }
            }
        } catch (Throwable ignored) {}

        try {
            java.util.List<java.net.NetworkInterface> interfaces =
                    java.util.Collections.list(java.net.NetworkInterface.getNetworkInterfaces());
            for (java.net.NetworkInterface intf : interfaces) {
                if (!intf.isUp() || intf.isLoopback()) continue;
                String name = intf.getName().toLowerCase();
                if (name.contains("wlan") || name.contains("wifi") || name.contains("eth")) {
                    for (java.net.InetAddress addr : java.util.Collections.list(intf.getInetAddresses())) {
                        if (!addr.isLoopbackAddress() && addr instanceof java.net.Inet4Address) {
                            String host = addr.getHostAddress();
                            if (!host.startsWith("127.")) return host;
                        }
                    }
                }
            }
        } catch (Throwable ignored) {}
        return "未连接 Wi-Fi";
    }

    @Override public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (hasCorePermissions()) {
            startPhoneMonitorIfAllowed();
        }
        refresh();
    }

    @Override protected void onResume() {
        super.onResume();
        // Also handle the user opening the official manager from the Mac
        // or independently, then bringing this Activity to the foreground.
        if (returningFromShizukuManager ||
                "MANAGER_REQUIRED".equals(CallMonitorService.wirelessAudioStartupStage())) {
            returningFromShizukuManager = false;
            CallMonitorService.retryAudioAfterManager();
        }
        AndroidDiagnostics.event(this, "ACTIVITY_RESUME", "");
        handler.removeCallbacks(update);
        handler.post(update);
        if (monitorDesired() && !CallMonitorService.running && hasCorePermissions()) {
            startPhoneMonitorIfAllowed();
        }
    }

    @Override protected void onPause() {
        AndroidDiagnostics.event(this, "ACTIVITY_PAUSE", "");
        handler.removeCallbacks(update);
        DirectWiFiPairing.cancel();
        super.onPause();
    }

    @Override protected void onDestroy() {
        super.onDestroy();
        try {
            if (shizukuPermissionListener != null) {
                rikka.shizuku.Shizuku.removeRequestPermissionResultListener(shizukuPermissionListener);
            }
        } catch (Throwable ignored) {}
    }
}
