package com.ios27.ai;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraManager;
import android.media.AudioManager;
import android.net.Uri;
import android.os.BatteryManager;
import android.os.Build;
import android.provider.AlarmClock;
import android.provider.Settings;

import androidx.annotation.NonNull;

import java.util.HashMap;
import java.util.Map;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Нативный Android-мост (Java) для режима Use Device.
 * Обрабатывает реальные команды на устройстве, переданные из Dart через MethodChannel.
 */
public class MainActivity extends FlutterActivity {
    private static final String CHANNEL = "com.ios27.ai/device";
    private boolean isTorchOn = false;

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        super.configureFlutterEngine(flutterEngine);

        new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), CHANNEL)
                .setMethodCallHandler(this::handleDeviceCommand);
    }

    private void handleDeviceCommand(MethodCall call, MethodChannel.Result result) {
        try {
            switch (call.method) {
                case "getBattery":
                    result.success(getBatteryInfo());
                    break;

                case "toggleTorch":
                    Boolean enabled = call.argument("enabled");
                    boolean target = enabled != null ? enabled : !isTorchOn;
                    toggleFlashlight(target);
                    result.success("Фонарик " + (target ? "включён" : "выключен"));
                    break;

                case "openSettings":
                    String section = call.argument("section");
                    openSystemSettings(section != null ? section : "general");
                    result.success("Открыты настройки: " + (section != null ? section : "общие"));
                    break;

                case "openApp":
                    String appPackage = call.argument("packageName");
                    String url = call.argument("url");
                    String msg = openAppOrUrl(appPackage, url);
                    result.success(msg);
                    break;

                case "setAlarm":
                    Integer hour = call.argument("hour");
                    Integer minute = call.argument("minute");
                    String label = call.argument("label");
                    if (hour == null || minute == null) {
                        result.error("INVALID_ARGS", "Не указаны hour или minute", null);
                        return;
                    }
                    setAlarm(hour, minute, label != null ? label : "Glass AI");
                    result.success(String.format("Будильник установлен на %02d:%02d", hour, minute));
                    break;

                case "dialNumber":
                    String phone = call.argument("phone");
                    if (phone == null || phone.isEmpty()) {
                        result.error("INVALID_ARGS", "Не указан номер телефона", null);
                        return;
                    }
                    dialPhone(phone);
                    result.success("Открыт набор номера: " + phone);
                    break;

                case "composeSms":
                    String smsPhone = call.argument("phone");
                    String smsBody = call.argument("message");
                    composeSms(smsPhone != null ? smsPhone : "", smsBody != null ? smsBody : "");
                    result.success("Открыт черновик SMS");
                    break;

                case "getVolume":
                    result.success(getMediaVolume());
                    break;

                case "setVolume":
                    Integer percent = call.argument("percent");
                    if (percent == null) {
                        result.error("INVALID_ARGS", "Не указан percent (0-100)", null);
                        return;
                    }
                    int applied = setMediaVolume(percent);
                    result.success("Громкость медиа установлена на " + applied + "%");
                    break;

                case "copyClipboard":
                    String text = call.argument("text");
                    ClipboardManager clipboard = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
                    if (clipboard != null) {
                        clipboard.setPrimaryClip(ClipData.newPlainText("Glass AI", text != null ? text : ""));
                    }
                    result.success("Текст скопирован в буфер обмена");
                    break;

                default:
                    result.notImplemented();
                    break;
            }
        } catch (Exception e) {
            result.error("DEVICE_ERROR", e.getMessage(), null);
        }
    }

    private Map<String, Object> getBatteryInfo() {
        IntentFilter filter = new IntentFilter(Intent.ACTION_BATTERY_CHANGED);
        Intent batteryStatus = registerReceiver(null, filter);
        Map<String, Object> info = new HashMap<>();
        if (batteryStatus != null) {
            int level = batteryStatus.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
            int scale = batteryStatus.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
            int status = batteryStatus.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
            int pct = (scale > 0) ? Math.round((level * 100f) / scale) : -1;
            boolean charging = status == BatteryManager.BATTERY_STATUS_CHARGING
                    || status == BatteryManager.BATTERY_STATUS_FULL;
            info.put("level", pct);
            info.put("charging", charging);
        } else {
            info.put("level", -1);
            info.put("charging", false);
        }
        return info;
    }

    private void toggleFlashlight(boolean enabled) throws CameraAccessException {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            CameraManager cameraManager = (CameraManager) getSystemService(Context.CAMERA_SERVICE);
            if (cameraManager != null && cameraManager.getCameraIdList().length > 0) {
                String cameraId = cameraManager.getCameraIdList()[0];
                cameraManager.setTorchMode(cameraId, enabled);
                isTorchOn = enabled;
            }
        }
    }

    private void openSystemSettings(String section) {
        String action;
        switch (section.toLowerCase()) {
            case "wifi":
                action = Settings.ACTION_WIFI_SETTINGS;
                break;
            case "bluetooth":
                action = Settings.ACTION_BLUETOOTH_SETTINGS;
                break;
            case "display":
                action = Settings.ACTION_DISPLAY_SETTINGS;
                break;
            case "sound":
                action = Settings.ACTION_SOUND_SETTINGS;
                break;
            case "battery":
                action = Settings.ACTION_BATTERY_SAVER_SETTINGS;
                break;
            case "location":
                action = Settings.ACTION_LOCATION_SOURCE_SETTINGS;
                break;
            default:
                action = Settings.ACTION_SETTINGS;
                break;
        }
        Intent intent = new Intent(action);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        startActivity(intent);
    }

    private String openAppOrUrl(String packageName, String url) {
        if (packageName != null && !packageName.isEmpty()) {
            PackageManager pm = getPackageManager();
            Intent launchIntent = pm.getLaunchIntentForPackage(packageName);
            if (launchIntent != null) {
                launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                startActivity(launchIntent);
                return "Запущено приложение: " + packageName;
            }
        }
        if (url != null && !url.isEmpty()) {
            Intent browserIntent = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            browserIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivity(browserIntent);
            return "Открыта ссылка: " + url;
        }
        return "Приложение не найдено: " + packageName;
    }

    private void setAlarm(int hour, int minute, String label) {
        Intent intent = new Intent(AlarmClock.ACTION_SET_ALARM)
                .putExtra(AlarmClock.EXTRA_HOUR, hour)
                .putExtra(AlarmClock.EXTRA_MINUTES, minute)
                .putExtra(AlarmClock.EXTRA_MESSAGE, label)
                .putExtra(AlarmClock.EXTRA_SKIP_UI, false);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        startActivity(intent);
    }

    private void dialPhone(String phone) {
        Intent intent = new Intent(Intent.ACTION_DIAL, Uri.parse("tel:" + phone));
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        startActivity(intent);
    }

    private void composeSms(String phone, String body) {
        Intent intent = new Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:" + phone));
        intent.putExtra("sms_body", body);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        startActivity(intent);
    }

    private Map<String, Object> getMediaVolume() {
        AudioManager audioManager = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        Map<String, Object> map = new HashMap<>();
        if (audioManager != null) {
            int current = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC);
            int max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
            int pct = max > 0 ? Math.round((current * 100f) / max) : 0;
            map.put("percent", pct);
            map.put("current", current);
            map.put("max", max);
        }
        return map;
    }

    private int setMediaVolume(int percent) {
        int clamped = Math.max(0, Math.min(100, percent));
        AudioManager audioManager = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        if (audioManager != null) {
            int max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
            int target = Math.round((clamped / 100f) * max);
            audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, target, AudioManager.FLAG_SHOW_UI);
            return max > 0 ? Math.round((target * 100f) / max) : 0;
        }
        return clamped;
    }
}
