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

import 'dart:convert';

/// A camera the camera window can show. [id] stays the same when the camera is renamed or moved.
/// The window plays the camera's sound only when [sound] is on; otherwise it stays muted.
class Camera {
  final String id;
  final String name;
  final String url;
  final bool sound;

  const Camera({required this.id, required this.name, required this.url, this.sound = false});

  Camera copyWith({String? name, String? url, bool? sound}) =>
      Camera(id: id, name: name ?? this.name, url: url ?? this.url, sound: sound ?? this.sound);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'url': url, 'sound': sound};
}

/// Cameras a remote button cycles through. The window shows them in the camera list's order.
class CameraGroup {
  final String id;
  final String name;
  final List<String> cameraIds;

  const CameraGroup({required this.id, required this.name, required this.cameraIds});

  CameraGroup copyWith({String? name, List<String>? cameraIds}) =>
      CameraGroup(id: id, name: name ?? this.name, cameraIds: cameraIds ?? this.cameraIds);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'cameras': cameraIds};
}

/// Everything the camera window needs, stored natively as JSON (see CameraOverlay in Java).
class CameraConfig {
  final List<Camera> cameras;
  final List<CameraGroup> groups;

  const CameraConfig({this.cameras = const [], this.groups = const []});

  factory CameraConfig.fromJson(String json) {
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      return CameraConfig(
        cameras: [
          for (final c in (map['cameras'] as List<dynamic>? ?? []))
            Camera(
              id: '${c['id'] ?? ''}',
              name: '${c['name'] ?? ''}',
              url: '${c['url'] ?? ''}',
              sound: c['sound'] == true,
            ),
        ],
        groups: [
          for (final g in (map['groups'] as List<dynamic>? ?? []))
            CameraGroup(
              id: '${g['id'] ?? ''}',
              name: '${g['name'] ?? ''}',
              cameraIds: [for (final id in (g['cameras'] as List<dynamic>? ?? [])) '$id'],
            ),
        ],
      );
    } on Object {
      return const CameraConfig();
    }
  }

  String toJson() => jsonEncode({
        'cameras': [for (final c in cameras) c.toJson()],
        'groups': [for (final g in groups) g.toJson()],
      });

  CameraGroup? group(String id) => groups.where((g) => g.id == id).firstOrNull;

  /// The cameras in [group], in the camera list's order.
  List<Camera> camerasIn(CameraGroup group) => cameras.where((c) => group.cameraIds.contains(c.id)).toList();

  CameraConfig withCamera(Camera camera) {
    final index = cameras.indexWhere((c) => c.id == camera.id);
    return CameraConfig(
      cameras: index < 0 ? [...cameras, camera] : ([...cameras]..[index] = camera),
      groups: groups,
    );
  }

  /// Removes the camera from the list and from every group.
  CameraConfig withoutCamera(String id) => CameraConfig(
        cameras: cameras.where((c) => c.id != id).toList(),
        groups: [for (final g in groups) g.copyWith(cameraIds: g.cameraIds.where((c) => c != id).toList())],
      );

  CameraConfig withGroup(CameraGroup group) {
    final index = groups.indexWhere((g) => g.id == group.id);
    return CameraConfig(
      cameras: cameras,
      groups: index < 0 ? [...groups, group] : ([...groups]..[index] = group),
    );
  }

  CameraConfig withoutGroup(String id) =>
      CameraConfig(cameras: cameras, groups: groups.where((g) => g.id != id).toList());
}

/// A new id for a camera or group, unique on this TV.
String newCameraConfigId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36);
