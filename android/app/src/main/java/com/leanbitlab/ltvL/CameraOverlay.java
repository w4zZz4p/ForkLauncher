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
import android.content.Context;
import android.content.SharedPreferences;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.util.DisplayMetrics;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.TextureView;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.media3.common.MediaItem;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.common.VideoSize;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.datasource.TransferListener;
import androidx.media3.exoplayer.hls.HlsMediaSource;
import androidx.media3.exoplayer.rtsp.RtspMediaSource;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.source.ProgressiveMediaSource;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.IOException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * A camera window in the bottom right corner, drawn over whatever app is on screen. While the camera
 * connects only a small loader shows there; the window opens, shaped like the stream, once the first
 * frame arrives. It's an accessibility overlay, so it needs no "display over other apps" permission
 * and never takes focus.
 *
 * A camera button belongs to a group of cameras (or to all of them). Each press shows the group's
 * next camera, and after the last one the window closes, so a group of one camera simply turns the
 * window on and off. A button of another group switches straight to that group. Holding the button
 * switches the window between the corner and the largest size the screen fits, keeping the
 * stream's shape; the larger size stays while the group's cameras are switched.
 *
 * The configuration lives in the "camera_overlay" preferences as JSON:
 * {"cameras": [{id, name, url}], "groups": [{id, name, cameras: [camera ids]}]}.
 */
class CameraOverlay {
    private static final String TAG = "CameraOverlay";
    private static final String PREFS = "camera_overlay";
    private static final String KEY_CONFIG = "config";
    private static final int CORNER_RADIUS_DP = 16;
    /** Space between the window and the screen's edges. */
    private static final int WINDOW_MARGIN_DP = 32;
    /** The first version's plain list of {name, url}, moved into KEY_CONFIG when first read. */
    private static final String KEY_LEGACY_CAMERAS = "cameras";

    private final AccessibilityService service;
    private final WindowManager windowManager;

    private FrameLayout window;
    /**
     * A TextureView rather than a SurfaceView: it's drawn as part of the window, so the window's
     * rounded outline clips it. On Android 12 a SurfaceView ignores the outline and stays square.
     */
    private TextureView surface;
    /** Spinner and camera name while connecting, or the error if it fails. */
    private LinearLayout loader;
    private ProgressBar spinner;
    private TextView loaderText;
    private ExoPlayer player;
    /** Index of the camera on screen within its group, or -1 when the window is closed. */
    private int current = -1;
    /** Group the camera on screen came from; null for all cameras. */
    private String currentGroup;
    /** Width / height of the current stream, known once the player reports the video size. */
    private float videoRatio;
    /** Whether the window fills as much of the screen as the stream's shape allows. */
    private boolean fullSize;

    CameraOverlay(AccessibilityService service) {
        this.service = service;
        this.windowManager = (WindowManager) service.getSystemService(Context.WINDOW_SERVICE);
    }

    boolean isShowing() {
        return current >= 0;
    }

    /**
     * Shows the next camera of [groupId] (null: all cameras), or closes the window after its last one.
     * When another group is on screen, starts at this group's first camera.
     */
    void next(String groupId) {
        List<String[]> cameras = getCameras(service, groupId);
        if (cameras.isEmpty()) {
            Log.w(TAG, "No cameras in group " + groupId);
            return;
        }
        boolean sameGroup = isShowing() && Objects.equals(groupId, currentGroup);
        int next = sameGroup ? current + 1 : 0;
        if (next >= cameras.size()) {
            hide();
            return;
        }
        currentGroup = groupId;
        show(next, cameras.get(next));
    }

    /**
     * The long press: switches the window between the corner and full size. With the window closed,
     * opens the group's first camera at full size.
     */
    void toggleFullSize(String groupId) {
        if (!isShowing() || !Objects.equals(groupId, currentGroup)) {
            fullSize = true;
            current = -1; // start at the group's first camera
            next(groupId);
            return;
        }
        fullSize = !fullSize;
        if (loader.getVisibility() != View.VISIBLE) showVideo(); // otherwise once the video arrives
    }

    void hide() {
        current = -1;
        fullSize = false;
        currentGroup = null;
        releasePlayer();
        if (window != null) {
            try {
                windowManager.removeView(window);
            } catch (Exception e) {
                Log.w(TAG, "Could not remove the camera window", e);
            }
            window = null;
        }
    }

    /** Starts the camera behind a small loader; the video window opens once the first frame arrives. */
    private void show(int index, String[] camera) {
        current = index;
        if (window == null) {
            createWindow();
        }
        String name = camera[0];
        loaderText.setText(name.isEmpty() ? service.getString(R.string.camera_connecting) : name);
        spinner.setVisibility(View.VISIBLE);
        showLoader();
        play(camera[1], name, "1".equals(camera[2]), false, isHlsAddress(camera[1]));
    }

    private void createWindow() {
        window = new FrameLayout(service);
        window.setClipToOutline(true);

        // The decoder needs a surface from the start, so it stays in the window at 1×1 while loading.
        surface = new TextureView(service);
        window.addView(surface, new FrameLayout.LayoutParams(1, 1));

        loader = new LinearLayout(service);
        loader.setOrientation(LinearLayout.HORIZONTAL);
        loader.setGravity(Gravity.CENTER_VERTICAL);
        loader.setPadding(dp(14), dp(10), dp(18), dp(10));
        loader.setBackground(rounded(0xE6202124, 24));
        spinner = new ProgressBar(service);
        spinner.setIndeterminate(true);
        spinner.setIndeterminateTintList(ColorStateList.valueOf(Color.WHITE));
        LinearLayout.LayoutParams spinnerParams = new LinearLayout.LayoutParams(dp(22), dp(22));
        spinnerParams.setMarginEnd(dp(10));
        loader.addView(spinner, spinnerParams);
        loaderText = new TextView(service);
        loaderText.setTextColor(Color.WHITE);
        loaderText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        loaderText.setMaxWidth(service.getResources().getDisplayMetrics().widthPixels / 2);
        loader.addView(loaderText);
        window.addView(loader, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM | Gravity.END));

        WindowManager.LayoutParams params = new WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                        | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                        | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT);
        params.gravity = Gravity.BOTTOM | Gravity.END;
        params.x = dp(WINDOW_MARGIN_DP);
        params.y = dp(WINDOW_MARGIN_DP);
        params.setTitle("ForkLauncher camera");
        windowManager.addView(window, params);
    }

    /** The small pill in the corner, with the video hidden. */
    private void showLoader() {
        videoRatio = 0;
        window.setBackground(null);
        window.setForeground(null);
        surface.setLayoutParams(new FrameLayout.LayoutParams(1, 1));
        loader.setVisibility(View.VISIBLE);
        resizeWindow(WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT);
    }

    /**
     * The video window, shaped like the stream and as large as fits in a quarter of the screen (half
     * the width and half the height): 960×540 for 16:9 on a 1080p screen, 720×540 for 4:3. At full
     * size it fits the whole screen less the corner window's margin on every side, centred, and
     * still looks like the corner window.
     */
    private void showVideo() {
        DisplayMetrics metrics = service.getResources().getDisplayMetrics();
        float ratio = videoRatio > 0 ? videoRatio : 16f / 9f;
        float maxWidth = fullSize ? metrics.widthPixels - 2 * dp(WINDOW_MARGIN_DP) : metrics.widthPixels / 2f;
        float maxHeight = fullSize ? metrics.heightPixels - 2 * dp(WINDOW_MARGIN_DP) : metrics.heightPixels / 2f;
        int width;
        int height;
        if (maxWidth / ratio <= maxHeight) {
            width = Math.round(maxWidth);
            height = Math.round(maxWidth / ratio);
        } else {
            width = Math.round(maxHeight * ratio);
            height = Math.round(maxHeight);
        }
        // The background gives the window its rounded outline, which clips the video; the border
        // is drawn over the video, so it follows the rounded corners too.
        window.setBackground(rounded(Color.BLACK, CORNER_RADIUS_DP));
        GradientDrawable border = rounded(Color.TRANSPARENT, CORNER_RADIUS_DP);
        border.setStroke(dp(2), 0x66FFFFFF);
        window.setForeground(border);
        surface.setLayoutParams(new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
        loader.setVisibility(View.GONE);
        resizeWindow(width, height);
    }

    private void resizeWindow(int width, int height) {
        WindowManager.LayoutParams params = (WindowManager.LayoutParams) window.getLayoutParams();
        params.width = width;
        params.height = height;
        // Full size sits in the middle of the screen; the corner window and the loader keep a margin.
        boolean centred = fullSize && loader.getVisibility() != View.VISIBLE;
        params.gravity = centred ? Gravity.CENTER : Gravity.BOTTOM | Gravity.END;
        params.x = centred ? 0 : dp(WINDOW_MARGIN_DP);
        params.y = centred ? 0 : dp(WINDOW_MARGIN_DP);
        windowManager.updateViewLayout(window, params);
    }

    /**
     * The TV's hardware decoder is busy while live TV plays (it then fails with ERROR 0x80001000, even
     * on a 640×480 stream), so a decoding error retries once with Android's software decoder. That one
     * copes with sub streams, not with a camera's full-resolution main stream.
     */
    private void play(String url, String name, boolean sound, boolean softwareDecoder, boolean hls) {
        releasePlayer();
        // Keep only a short buffer: this is a live view, and the TV has little memory. HLS arrives in
        // whole segments of 2 to 10 seconds, so it needs room for at least one more.
        DefaultLoadControl loadControl = new DefaultLoadControl.Builder()
                .setBufferDurationsMs(hls ? 2000 : 500, hls ? 15000 : 2000, hls ? 1000 : 250, hls ? 2000 : 500)
                .build();
        DefaultRenderersFactory renderers = new DefaultRenderersFactory(service).setEnableDecoderFallback(true);
        if (softwareDecoder) renderers.setMediaCodecSelector(SOFTWARE_DECODERS);
        ExoPlayer started = new ExoPlayer.Builder(service, renderers).setLoadControl(loadControl).build();
        player = started;
        started.setVolume(sound ? 1f : 0f); // most cameras stay quiet over the TV programme
        started.setVideoTextureView(surface);
        started.addListener(new Player.Listener() {
            @Override
            public void onVideoSizeChanged(@NonNull VideoSize size) {
                if (started != player || size.width == 0 || size.height == 0) return;
                videoRatio = size.width * size.pixelWidthHeightRatio / size.height;
                if (loader.getVisibility() != View.VISIBLE) showVideo(); // the stream changed shape
            }

            @Override
            public void onRenderedFirstFrame() {
                if (started == player && loader.getVisibility() == View.VISIBLE) showVideo();
            }

            @Override
            public void onPlayerError(@NonNull PlaybackException error) {
                if (started != player) return;
                boolean decoderError = error.errorCode == PlaybackException.ERROR_CODE_DECODER_INIT_FAILED
                        || error.errorCode == PlaybackException.ERROR_CODE_DECODING_FAILED
                        || error.errorCode == PlaybackException.ERROR_CODE_DECODER_QUERY_FAILED;
                if (decoderError && !softwareDecoder) {
                    Log.i(TAG, "Hardware decoder failed, retrying with the software decoder", error);
                    new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> {
                        if (started == player) play(url, name, sound, true, hls);
                    });
                    return;
                }
                // An HLS playlist whose address doesn't end in .m3u8 (such as a website's proxy.php)
                // reaches the progressive reader first, which recognises no container in it.
                if (!hls && error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED
                        && !url.regionMatches(true, 0, "rtsp:", 0, 5)) {
                    Log.i(TAG, "Not a progressive stream, retrying as HLS", error);
                    new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> {
                        if (started == player) play(url, name, sound, softwareDecoder, true);
                    });
                    return;
                }
                Log.w(TAG, "Camera stream failed", error);
                String message = service.getString(R.string.camera_failed, error.getErrorCodeName());
                showLoader();
                spinner.setVisibility(View.GONE);
                loaderText.setText(name.isEmpty() ? message : name + " · " + message);
            }
        });
        started.setMediaSource(mediaSource(url, hls));
        started.setPlayWhenReady(true);
        started.prepare();
    }

    /** Whether the address names an HLS playlist (.m3u8), like most public webcams on websites. */
    static boolean isHlsAddress(String url) {
        String path = Uri.parse(url).getPath();
        return path != null && path.toLowerCase(java.util.Locale.ROOT).endsWith(".m3u8");
    }

    /**
     * RTSP for rtsp:// addresses and HLS for playlists; anything else (http://) is read as a live
     * progressive stream, which covers Reolink's HTTP-FLV stream
     * (http://camera/flv?port=1935&app=bcs&stream=channel0_sub.bcs&...). Some Reolink cameras leave
     * the H.264 parameters out of their RTSP sub stream, which this player then refuses, while their
     * FLV stream carries them.
     */
    private MediaSource mediaSource(String url, boolean hls) {
        MediaItem item = MediaItem.fromUri(Uri.parse(url));
        if (url.regionMatches(true, 0, "rtsp:", 0, 5)) {
            // Reolink cameras drop RTSP over UDP behind some routers; TCP is reliable on a home network.
            return new RtspMediaSource.Factory()
                    .setForceUseRtpTcp(true)
                    .setTimeoutMs(8000)
                    .createMediaSource(item);
        }
        DefaultHttpDataSource.Factory http = new DefaultHttpDataSource.Factory()
                .setConnectTimeoutMs(8000)
                .setReadTimeoutMs(8000);
        if (hls) return new HlsMediaSource.Factory(http).createMediaSource(item);
        DataSource.Factory flv = () -> new FlvHeaderFixDataSource(http.createDataSource());
        return new ProgressiveMediaSource.Factory(flv).createMediaSource(item);
    }

    /**
     * Reolink's FLV header says the stream has neither audio nor video (its flags byte is 0), and the
     * player's FLV reader skips every tag of a kind the header doesn't announce, so it would wait
     * forever. This marks both as present in the header; it changes nothing else.
     */
    static final class FlvHeaderFixDataSource implements DataSource {
        private static final int FLAGS_OFFSET = 4;
        private static final byte HAS_AUDIO_AND_VIDEO = 0x05;

        private final DataSource upstream;
        private final byte[] head = new byte[FLAGS_OFFSET];
        private long position;

        FlvHeaderFixDataSource(DataSource upstream) {
            this.upstream = upstream;
        }

        @Override
        public void addTransferListener(@NonNull TransferListener listener) {
            upstream.addTransferListener(listener);
        }

        @Override
        public long open(@NonNull DataSpec dataSpec) throws IOException {
            position = dataSpec.position;
            return upstream.open(dataSpec);
        }

        @Override
        public int read(@NonNull byte[] buffer, int offset, int length) throws IOException {
            int read = upstream.read(buffer, offset, length);
            if (read > 0 && position <= FLAGS_OFFSET) {
                for (int i = 0; i < read && position + i <= FLAGS_OFFSET; i++) {
                    int at = (int) (position + i);
                    if (at < FLAGS_OFFSET) {
                        head[at] = buffer[offset + i];
                    } else if (head[0] == 'F' && head[1] == 'L' && head[2] == 'V' && buffer[offset + i] == 0) {
                        buffer[offset + i] = HAS_AUDIO_AND_VIDEO;
                    }
                }
            }
            if (read > 0) {
                position += read;
            }
            return read;
        }

        @Override
        public Uri getUri() {
            return upstream.getUri();
        }

        @NonNull
        @Override
        public Map<String, List<String>> getResponseHeaders() {
            return upstream.getResponseHeaders();
        }

        @Override
        public void close() throws IOException {
            upstream.close();
        }
    }

    private static final MediaCodecSelector SOFTWARE_DECODERS = (mimeType, secure, tunneling) -> {
        List<MediaCodecInfo> software = new ArrayList<>();
        for (MediaCodecInfo info : MediaCodecSelector.DEFAULT.getDecoderInfos(mimeType, secure, tunneling)) {
            if (info.softwareOnly) software.add(info);
        }
        return software;
    };

    private void releasePlayer() {
        if (player != null) {
            ExoPlayer old = player;
            player = null;
            old.release();
        }
    }

    private GradientDrawable rounded(int color, int radiusDp) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(dp(radiusDp));
        return drawable;
    }

    private int dp(int value) {
        return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, value,
                service.getResources().getDisplayMetrics()));
    }

    // Camera list, also read and written from MainActivity's method channel.

    private static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    /** The cameras of [groupId] (null: all cameras) as {name, url, sound "1"/"0"}, in the camera list's order. */
    static List<String[]> getCameras(Context context, String groupId) {
        List<String[]> cameras = new ArrayList<>();
        try {
            JSONObject config = new JSONObject(getConfigJson(context));
            Set<String> members = null;
            if (groupId != null) {
                members = new HashSet<>();
                JSONArray groups = config.optJSONArray("groups");
                boolean found = false;
                for (int i = 0; groups != null && i < groups.length(); i++) {
                    JSONObject group = groups.getJSONObject(i);
                    if (groupId.equals(group.optString("id"))) {
                        found = true;
                        JSONArray ids = group.optJSONArray("cameras");
                        for (int j = 0; ids != null && j < ids.length(); j++) {
                            members.add(ids.getString(j));
                        }
                    }
                }
                if (!found) {
                    Log.w(TAG, "Camera group " + groupId + " no longer exists");
                }
            }
            JSONArray array = config.optJSONArray("cameras");
            for (int i = 0; array != null && i < array.length(); i++) {
                JSONObject item = array.getJSONObject(i);
                String url = item.optString("url", "").trim();
                if (url.isEmpty() || (members != null && !members.contains(item.optString("id")))) {
                    continue;
                }
                cameras.add(new String[]{item.optString("name", "").trim(), url,
                        item.optBoolean("sound", false) ? "1" : "0"});
            }
        } catch (Exception e) {
            Log.w(TAG, "Could not read the cameras", e);
        }
        return cameras;
    }

    /** The configuration as JSON, moving the first version's plain list into it if needed. */
    static String getConfigJson(Context context) {
        SharedPreferences prefs = prefs(context);
        String config = prefs.getString(KEY_CONFIG, null);
        if (config != null) {
            return config;
        }
        JSONObject migrated = new JSONObject();
        try {
            JSONArray legacy = new JSONArray(prefs.getString(KEY_LEGACY_CAMERAS, "[]"));
            JSONArray cameras = new JSONArray();
            for (int i = 0; i < legacy.length(); i++) {
                JSONObject camera = legacy.getJSONObject(i);
                camera.put("id", "c" + i);
                cameras.put(camera);
            }
            migrated.put("cameras", cameras);
            migrated.put("groups", new JSONArray());
        } catch (Exception e) {
            Log.w(TAG, "Could not read the old camera list", e);
        }
        prefs.edit().putString(KEY_CONFIG, migrated.toString()).remove(KEY_LEGACY_CAMERAS).apply();
        return migrated.toString();
    }

    static void setConfigJson(Context context, String json) {
        if (json != null) {
            prefs(context).edit().putString(KEY_CONFIG, json).apply();
        }
    }
}
