/*
 * ForkLauncher
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

package com.omeda.arc;

import android.accessibilityservice.AccessibilityService;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Log;
import android.view.KeyEvent;
import android.view.accessibility.AccessibilityEvent;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.IntConsumer;

/**
 * Sees remote buttons before the system acts on them, so a button can open an app of the user's choice
 * or do nothing. Buttons the TV maker handles as soon as they arrive (before any accessibility service)
 * can't be changed this way.
 *
 * Overrides live in the "button_overrides" preferences: key code -> package name, where an empty
 * package name means "do nothing".
 */
public class ButtonOverrideService extends AccessibilityService {
    private static final String TAG = "ButtonOverride";
    private static final String PREFS = "button_overrides";
    /** Stored in place of a package name: the button opens the launcher's TV guide. Matches tvGuideTarget in Dart. */
    static final String TV_GUIDE_TARGET = "forklauncher:tv_guide";
    /**
     * Stored in place of a package name: the button shows the next camera, of all cameras, or of one
     * group when followed by ":<group id>". Matches cameraTarget in Dart.
     */
    static final String CAMERA_TARGET = "forklauncher:camera";

    private static ButtonOverrideService instance;
    private static IntConsumer captureCallback;

    /** Key whose up event belongs to a down event this service already handled. */
    private int swallowUpFor = KeyEvent.KEYCODE_UNKNOWN;
    /** How long a camera button is held before it counts as a long press. */
    private static final long LONG_PRESS_MS = 600;
    private final Handler handler = new Handler(Looper.getMainLooper());
    /**
     * A camera button that is down and not yet a long press: its short press (the next camera) runs
     * when it's released, its long press (full size) when this fires first.
     */
    private Runnable pendingLongPress;
    private String pendingCameraTarget;

    private CameraOverlay cameraOverlay;

    /** Closes the camera when the TV goes to standby, so the stream doesn't keep running. */
    private final BroadcastReceiver screenOffReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (cameraOverlay != null) {
                cameraOverlay.hide();
            }
        }
    };

    @Override
    protected void onServiceConnected() {
        instance = this;
        cameraOverlay = new CameraOverlay(this);
        registerReceiver(screenOffReceiver, new IntentFilter(Intent.ACTION_SCREEN_OFF));
    }

    @Override
    public boolean onUnbind(Intent intent) {
        instance = null;
        if (cameraOverlay != null) {
            cameraOverlay.hide();
            cameraOverlay = null;
            unregisterReceiver(screenOffReceiver);
        }
        return super.onUnbind(intent);
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
    }

    @Override
    public void onInterrupt() {
    }

    @Override
    protected boolean onKeyEvent(KeyEvent event) {
        int code = event.getKeyCode();

        if (event.getAction() == KeyEvent.ACTION_UP && code == swallowUpFor) {
            swallowUpFor = KeyEvent.KEYCODE_UNKNOWN;
            if (pendingLongPress != null) {
                // Released before the long press: a short press.
                handler.removeCallbacks(pendingLongPress);
                pendingLongPress = null;
                launch(pendingCameraTarget);
            }
            return true;
        }
        if (event.getAction() != KeyEvent.ACTION_DOWN) {
            return false;
        }

        if (captureCallback != null) {
            if (isNavigationKey(code)) {
                return false; // Back still cancels, and the settings stay usable
            }
            IntConsumer callback = captureCallback;
            captureCallback = null;
            swallowUpFor = code;
            callback.accept(code);
            return true;
        }

        // Back closes the camera window instead of reaching the app underneath.
        if (code == KeyEvent.KEYCODE_BACK && cameraOverlay != null && cameraOverlay.isShowing()) {
            swallowUpFor = code;
            cameraOverlay.hide();
            return true;
        }

        SharedPreferences prefs = prefs(this);
        String key = String.valueOf(code);
        if (!prefs.contains(key)) {
            return false;
        }
        swallowUpFor = code;
        if (event.getRepeatCount() == 0) {
            String packageName = prefs.getString(key, "");
            if (isCameraTarget(packageName)) {
                // Wait for the release to tell a short press from a long one.
                if (pendingLongPress != null) handler.removeCallbacks(pendingLongPress);
                pendingCameraTarget = packageName;
                pendingLongPress = () -> {
                    pendingLongPress = null;
                    if (cameraOverlay != null) cameraOverlay.toggleFullSize(cameraGroup(packageName));
                };
                handler.postDelayed(pendingLongPress, LONG_PRESS_MS);
            } else if (!packageName.isEmpty()) {
                launch(packageName);
            }
        }
        return true;
    }

    private void launch(String packageName) {
        if (isCameraTarget(packageName)) {
            if (cameraOverlay != null) cameraOverlay.next(cameraGroup(packageName));
            return;
        }
        if (TV_GUIDE_TARGET.equals(packageName)) {
            Intent intent = new Intent(this, MainActivity.class)
                    .setAction(MainActivity.ACTION_OPEN_TV_GUIDE)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            try {
                startActivity(intent);
            } catch (Exception e) {
                Log.w(TAG, "Could not open the TV guide", e);
            }
            return;
        }
        PackageManager pm = getPackageManager();
        Intent intent = pm.getLeanbackLaunchIntentForPackage(packageName);
        if (intent == null) {
            intent = pm.getLaunchIntentForPackage(packageName);
        }
        if (intent == null) {
            Log.w(TAG, "No launch intent for " + packageName);
            return;
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        try {
            startActivity(intent);
        } catch (Exception e) {
            Log.w(TAG, "Could not open " + packageName, e);
        }
    }

    private static boolean isCameraTarget(String packageName) {
        return CAMERA_TARGET.equals(packageName) || packageName.startsWith(CAMERA_TARGET + ":");
    }

    /** The camera group a camera button shows, or null for all cameras. */
    private static String cameraGroup(String packageName) {
        return packageName.length() > CAMERA_TARGET.length()
                ? packageName.substring(CAMERA_TARGET.length() + 1) : null;
    }

    private static boolean isNavigationKey(int code) {
        switch (code) {
            case KeyEvent.KEYCODE_BACK:
            case KeyEvent.KEYCODE_DPAD_UP:
            case KeyEvent.KEYCODE_DPAD_DOWN:
            case KeyEvent.KEYCODE_DPAD_LEFT:
            case KeyEvent.KEYCODE_DPAD_RIGHT:
            case KeyEvent.KEYCODE_DPAD_CENTER:
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_HOME:
                return true;
            default:
                return false;
        }
    }

    private static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    // Called from MainActivity's method channel, on the main thread.

    /** Whether the user has turned the service on in the accessibility settings. */
    static boolean isEnabled(Context context) {
        String enabled = Settings.Secure.getString(context.getContentResolver(),
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        if (enabled == null) {
            return false;
        }
        ComponentName self = new ComponentName(context, ButtonOverrideService.class);
        for (String entry : enabled.split(":")) {
            ComponentName name = ComponentName.unflattenFromString(entry);
            if (self.equals(name)) {
                return true;
            }
        }
        return false;
    }

    static List<Map<String, Object>> getOverrides(Context context) {
        List<Map<String, Object>> list = new ArrayList<>();
        for (Map.Entry<String, ?> entry : prefs(context).getAll().entrySet()) {
            try {
                int code = Integer.parseInt(entry.getKey());
                Map<String, Object> item = new HashMap<>();
                item.put("keyCode", code);
                item.put("keyName", KeyEvent.keyCodeToString(code));
                item.put("packageName", String.valueOf(entry.getValue()));
                list.add(item);
            } catch (NumberFormatException ignored) {
            }
        }
        return list;
    }

    static void setOverride(Context context, int keyCode, String packageName) {
        prefs(context).edit().putString(String.valueOf(keyCode), packageName == null ? "" : packageName).apply();
    }

    static void removeOverride(Context context, int keyCode) {
        prefs(context).edit().remove(String.valueOf(keyCode)).apply();
    }

    /** Reports the next button pressed. Returns false if the service isn't running. */
    static boolean captureNextButton(IntConsumer callback) {
        if (instance == null) {
            return false;
        }
        cancelCapture();
        captureCallback = callback;
        return true;
    }

    /** Ends a pending capture, reporting -1 to its caller. */
    static void cancelCapture() {
        IntConsumer callback = captureCallback;
        captureCallback = null;
        if (callback != null) {
            callback.accept(-1);
        }
    }
}
