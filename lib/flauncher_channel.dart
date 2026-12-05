/*
 * FLauncher
 * Copyright (C) 2021  Étienne Fesser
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

import 'dart:async';

import 'package:flauncher/camera_config.dart';
import 'package:flutter/services.dart';

class FLauncherChannel {
  static const _methodChannel = MethodChannel('me.efesser.flauncher/method');
  static const _appsEventChannel = EventChannel('me.efesser.flauncher/event_apps');
  static const _networkEventChannel = EventChannel('me.efesser.flauncher/event_network');
  static const _homeChannel = MethodChannel('me.efesser.flauncher/home');

  /// [onHomePressed] runs when Home is pressed while the launcher is already on screen, and
  /// [onOpenTvGuide] when a remote button set to the TV guide is pressed.
  void setHomePressedHandler(VoidCallback? onHomePressed, {VoidCallback? onOpenTvGuide}) =>
      _homeChannel.setMethodCallHandler(
        onHomePressed == null && onOpenTvGuide == null
            ? null
            : (call) async {
                if (call.method == "homePressed") onHomePressed?.call();
                if (call.method == "openTvGuide") onOpenTvGuide?.call();
              },
      );

  /// The TV's own channels: maps with id, name, number, inputId and browsable. Empty without READ_TV_LISTINGS.
  Future<List<Map<String, dynamic>>> getTvChannels() async {
    final list = await _methodChannel.invokeListMethod<Map<dynamic, dynamic>>('getTvChannels');
    return list?.map((e) => e.cast<String, dynamic>()).toList() ?? [];
  }

  /// The broadcast's programmes (usually now and next) per channel id: maps with title, start and end in ms UTC.
  Future<Map<int, List<Map<String, dynamic>>>> getTvPrograms(List<int> channelIds) async {
    final map = await _methodChannel.invokeMapMethod<String, dynamic>('getTvPrograms', channelIds);
    return {
      for (final entry in (map ?? {}).entries)
        int.parse(entry.key): [for (final p in entry.value as List<dynamic>) (p as Map<dynamic, dynamic>).cast<String, dynamic>()],
    };
  }

  /// Opens the TV app on a channel from [getTvChannels].
  Future<bool> tuneToChannel(int id) async => await _methodChannel.invokeMethod<bool>('tuneToChannel', id) ?? false;

  /// Whether the launcher was started by a remote button set to the TV guide. Answers true only once.
  Future<bool> takePendingTvGuide() async => await _methodChannel.invokeMethod<bool>('takePendingTvGuide') ?? false;

  static const _watchNextMaxItems = 50;

  Future<List<Map<dynamic, dynamic>>> getApplications() async {
    List<Map<dynamic, dynamic>>? applications = await _methodChannel.invokeListMethod("getApplications");
    return applications!;
  }

  Future<Uint8List> getApplicationBanner(String packageName) async {
    Uint8List bytes = await _methodChannel.invokeMethod("getApplicationBanner", packageName);
    return bytes;
  }

  Future<Uint8List> getApplicationIcon(String packageName) async {
    Uint8List bytes = await _methodChannel.invokeMethod("getApplicationIcon", packageName);
    return bytes;
  }

  Future<bool> applicationExists(String packageName) async =>
      await _methodChannel.invokeMethod('applicationExists', packageName);

  Future<void> launchActivityFromAction(String action) async => await _methodChannel.invokeMethod('launchActivityFromAction', action);

  Future<void> launchApp(String packageName) async => await _methodChannel.invokeMethod('launchApp', packageName);

  Future<void> openSettings() async => await _methodChannel.invokeMethod('openSettings');

  Future<void> openAppInfo(String packageName) async => await _methodChannel.invokeMethod('openAppInfo', packageName);

  Future<void> uninstallApp(String packageName) async => await _methodChannel.invokeMethod('uninstallApp', packageName);

  Future<bool> isDefaultLauncher() async => await _methodChannel.invokeMethod('isDefaultLauncher');

  Future<bool> checkForGetContentAvailability() async =>
      await _methodChannel.invokeMethod("checkForGetContentAvailability");

  Future<Map<String, dynamic>> getActiveNetworkInformation() async {
    Map<dynamic, dynamic> map = await _methodChannel.invokeMethod("getActiveNetworkInformation");
    return map.cast<String, dynamic>();
  }

  Future<int> getDailyWifiUsage() async {
    try {
      final int usage = await _methodChannel.invokeMethod("getDailyWifiUsage");
      return usage;
    } on PlatformException catch (_) {
      return -1;
    }
  }

  Future<int> getWeeklyWifiUsage() async {
    try {
      final int usage = await _methodChannel.invokeMethod("getWeeklyWifiUsage");
      return usage;
    } on PlatformException catch (_) {
      return -1;
    }
  }

  Future<int> getMonthlyWifiUsage() async {
    try {
      final int usage = await _methodChannel.invokeMethod("getMonthlyWifiUsage");
      return usage;
    } on PlatformException catch (_) {
      return -1;
    }
  }

  Future<bool> checkUsageStatsPermission() async =>
      await _methodChannel.invokeMethod("checkUsageStatsPermission");

  Future<void> requestUsageStatsPermission() async =>
      await _methodChannel.invokeMethod("requestUsageStatsPermission");

  Future<void> openWifiSettings() async =>
      await _methodChannel.invokeMethod("openWifiSettings");

  Future<void> startAmbientMode() async =>
      await _methodChannel.invokeMethod("startAmbientMode");

  Future<bool> checkMediaPermissions() async =>
      await _methodChannel.invokeMethod("checkMediaPermissions");

  Future<bool> areMediaPermissionsAvailable() async {
    try {
      final bool? result =
          await _methodChannel.invokeMethod<bool>("areMediaPermissionsAvailable");
      return result ?? false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestMediaPermissions() async =>
      await _methodChannel.invokeMethod("requestMediaPermissions");

  Future<List<Map<String, dynamic>>> getMediaStoreImages() async {
    List<Map<dynamic, dynamic>>? images = await _methodChannel.invokeListMethod("getMediaStoreImages");
    return images?.map((e) => e.cast<String, dynamic>()).toList() ?? [];
  }

  Future<List<Map<String, dynamic>>> getMediaStoreVideos() async {
    List<Map<dynamic, dynamic>>? videos = await _methodChannel.invokeListMethod("getMediaStoreVideos");
    return videos?.map((e) => e.cast<String, dynamic>()).toList() ?? [];
  }

  Future<Uint8List?> getMediaStoreVideoThumbnail(int id, {String? path}) async {
    try {
      return await _methodChannel.invokeMethod<Uint8List>(
        "getMediaStoreVideoThumbnail",
        {"id": id, "path": path},
      );
    } on PlatformException {
      return null;
    }
  }

  Future<bool> installApk(String apkPath) async =>
      await _methodChannel.invokeMethod("installApk", apkPath);

  Future<void> requestInstallUnknownAppsPermission() async =>
      await _methodChannel.invokeMethod("requestInstallUnknownAppsPermission");

  void addAppsChangedListener(void Function(Map<String, dynamic>) listener) =>
      _appsEventChannel.receiveBroadcastStream().listen((event) {
        Map<dynamic, dynamic> eventMap = event;
        listener(eventMap.cast<String, dynamic>());
      });

  void addNetworkChangedListener(void Function(Map<String, dynamic>) listener) =>
      _networkEventChannel.receiveBroadcastStream().listen((event) {
        Map<dynamic, dynamic> eventMap = event;
        listener(eventMap.cast<String, dynamic>());
      });

  // Remote button overrides (ButtonOverrideService)
  /// Stored in place of a package name for a button that opens the TV guide. Matches TV_GUIDE_TARGET in Java.
  static const String tvGuideTarget = 'forklauncher:tv_guide';

  /// Stored in place of a package name for a button that shows the next of all cameras. Matches CAMERA_TARGET
  /// in Java.
  static const String cameraTarget = 'forklauncher:camera';

  /// Button target that cycles through one camera group's cameras.
  static String cameraGroupTarget(String groupId) => '$cameraTarget:$groupId';

  /// The group id in a [cameraGroupTarget], or null for any other target (including all cameras).
  static String? cameraGroupOf(String target) =>
      target.startsWith('$cameraTarget:') ? target.substring(cameraTarget.length + 1) : null;

  /// Reconnects the on-screen keyboard to the focused text field. See [installTvKeyboardFix].
  Future<void> restartTextInput() async => await _methodChannel.invokeMethod('restartTextInput');

  /// The cameras and camera groups for the camera window.
  Future<CameraConfig> getCameraConfig() async =>
      CameraConfig.fromJson(await _methodChannel.invokeMethod<String>('getCameraConfig') ?? '{}');

  Future<void> setCameraConfig(CameraConfig config) async =>
      await _methodChannel.invokeMethod('setCameraConfig', config.toJson());

  Future<bool> isButtonOverrideServiceEnabled() async =>
      await _methodChannel.invokeMethod<bool>('isButtonOverrideServiceEnabled') ?? false;

  Future<void> openAccessibilitySettings() async => await _methodChannel.invokeMethod('openAccessibilitySettings');

  Future<List<Map<String, dynamic>>> getButtonOverrides() async {
    final list = await _methodChannel.invokeListMethod<Map<dynamic, dynamic>>('getButtonOverrides');
    return list?.map((e) => e.cast<String, dynamic>()).toList() ?? [];
  }

  /// An empty [packageName] makes the button do nothing; [tvGuideTarget] makes it open the TV guide and
  /// [cameraTarget] or a [cameraGroupTarget] show the cameras.
  Future<void> setButtonOverride(int keyCode, String packageName) async =>
      await _methodChannel.invokeMethod('setButtonOverride', {'keyCode': keyCode, 'packageName': packageName});

  Future<void> removeButtonOverride(int keyCode) async => await _methodChannel.invokeMethod('removeButtonOverride', keyCode);

  /// Waits for the next remote button and returns its key code, or null if the capture was cancelled
  /// or the accessibility service isn't running.
  Future<int?> captureButton() async {
    final code = await _methodChannel.invokeMethod<int>('captureButton');
    return code == null || code < 0 ? null : code;
  }

  Future<void> cancelButtonCapture() async => await _methodChannel.invokeMethod('cancelButtonCapture');

  // Watch Next / TV Channels API
  Future<bool> checkWatchNextPermission() async =>
      await _methodChannel.invokeMethod('checkWatchNextPermission') ?? false;

  Future<void> requestWatchNextPermission() async =>
      await _methodChannel.invokeMethod('requestWatchNextPermission');

  Future<List<Map<dynamic, dynamic>>> getWatchNextItems() async {
    try {
      var result = await _methodChannel.invokeMethod('getWatchNextItems', _watchNextMaxItems);
      if (result == null) return [];
      return (result as List).cast<Map<dynamic, dynamic>>();
    } on PlatformException {
      return [];
    } catch (e) {
      return [];
    }
  }

  Future<bool> launchWatchNextItem(String? packageName, String? contentId, String? action) async {
    try {
      var result = await _methodChannel.invokeMethod('launchWatchNextItem', {
        'packageName': packageName,
        'contentId': contentId,
        'action': action,
      });
      return result ?? false;
    } on PlatformException {
      return false;
    } catch (e) {
      return false;
    }
  }

  /// Load image bytes from a content:// URI (for Watch Next posters)
  Future<Uint8List> loadContentUriImage(String contentUri) async {
    try {
      var result = await _methodChannel.invokeMethod('loadContentUriImage', contentUri);
      return result ?? Uint8List(0);
    } on PlatformException {
      return Uint8List(0);
    } catch (e) {
      return Uint8List(0);
    }
  }
}
