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

import 'package:flauncher/camera_config.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/l10n/app_localizations.dart';
import 'package:flauncher/widgets/settings/focusable_settings_tile.dart';
import 'package:flauncher/widgets/settings/settings_panel.dart';
import 'package:flauncher/widgets/settings/settings_theme.dart';
import 'package:flutter/material.dart';

/// Cameras for the camera window, and the groups a remote button cycles through (set in Remote buttons).
/// The configuration is kept natively, where ButtonOverrideService's camera window reads it.
class CamerasPage extends StatefulWidget {
  static const String routeName = "cameras_panel";

  final FLauncherChannel channel;

  CamerasPage({super.key, FLauncherChannel? channel}) : channel = channel ?? FLauncherChannel();

  @override
  State<CamerasPage> createState() => _CamerasPageState();
}

class _CamerasPageState extends State<CamerasPage> {
  CameraConfig _config = const CameraConfig();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final config = await widget.channel.getCameraConfig();
    if (mounted) setState(() => _config = config);
  }

  Future<void> _save(CameraConfig config) async {
    await widget.channel.setCameraConfig(config);
    if (mounted) setState(() => _config = config);
  }

  /// Asks for a name, then an address. Null if the user backed out.
  Future<Camera?> _askCamera(Camera? camera) async {
    final localizations = AppLocalizations.of(context)!;
    final name = await askSettingsText(context, localizations.cameraName, camera?.name ?? '');
    if (name == null || !mounted) return null;
    final url = await askSettingsText(context, localizations.cameraUrl, camera?.url ?? 'rtsp://',
        help: localizations.cameraUrlHelp);
    if (url == null || url.trim().isEmpty || url.trim() == 'rtsp://') return null;
    return Camera(
        id: camera?.id ?? newCameraConfigId(), name: name.trim(), url: url.trim(), sound: camera?.sound ?? false);
  }

  Future<void> _addCamera() async {
    final camera = await _askCamera(null);
    if (camera != null) await _save(_config.withCamera(camera));
  }

  Future<void> _editCamera(Camera camera) async {
    final localizations = AppLocalizations.of(context)!;
    final action = await chooseSettingsAction(context, camera.name.isEmpty ? localizations.cameras : camera.name, [
      (Icons.edit_outlined, localizations.editCamera, 'edit'),
      camera.sound
          ? (Icons.volume_off_outlined, localizations.cameraMute, 'sound')
          : (Icons.volume_up_outlined, localizations.cameraUnmute, 'sound'),
      (Icons.delete_outline, localizations.removeCamera, 'remove'),
    ]);
    if (action == 'sound') {
      await _save(_config.withCamera(camera.copyWith(sound: !camera.sound)));
    } else if (action == 'remove') {
      await _save(_config.withoutCamera(camera.id));
    } else if (action == 'edit') {
      final edited = await _askCamera(camera);
      if (edited != null) await _save(_config.withCamera(edited));
    }
  }

  Future<void> _addGroup() async {
    final localizations = AppLocalizations.of(context)!;
    final name = await askSettingsText(context, localizations.cameraGroupName, '');
    if (name == null || name.trim().isEmpty) return;
    final group = CameraGroup(id: newCameraConfigId(), name: name.trim(), cameraIds: const []);
    await _save(_config.withGroup(group));
    if (mounted) await _openGroup(group.id);
  }

  Future<void> _openGroup(String groupId) async {
    await Navigator.of(context).push(
      FastPageRoute(builder: (_) => _CameraGroupPage(channel: widget.channel, groupId: groupId)),
    );
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final textStyle = Theme.of(context).textTheme.bodyMedium;

    return Column(
      children: [
        SettingsPageHeader(title: localizations.cameras),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              FocusableSettingsTile(
                autofocus: true,
                leading: const Icon(Icons.add),
                title: Text(localizations.addCamera, style: textStyle),
                onPressed: _addCamera,
              ),
              for (final (index, camera) in _config.cameras.indexed)
                FocusableSettingsTile(
                  showChevron: true,
                  leading: const Icon(Icons.videocam_outlined),
                  title: Row(
                    children: [
                      Flexible(child: Text(camera.name.isEmpty ? '${index + 1}' : camera.name, style: textStyle)),
                      const SizedBox(width: 8),
                      Icon(camera.sound ? Icons.volume_up_outlined : Icons.volume_off_outlined, size: 16),
                    ],
                  ),
                  subtitle: Text(hideCameraPassword(camera.url)),
                  onPressed: () => _editCamera(camera),
                ),
              const SettingsSectionDivider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Text(localizations.cameraGroups, style: Theme.of(context).textTheme.titleSmall),
              ),
              FocusableSettingsTile(
                leading: const Icon(Icons.add),
                title: Text(localizations.addCameraGroup, style: textStyle),
                onPressed: _addGroup,
              ),
              for (final group in _config.groups)
                FocusableSettingsTile(
                  showChevron: true,
                  leading: const Icon(Icons.video_library_outlined),
                  title: Text(group.name, style: textStyle),
                  subtitle: Text(_groupSummary(localizations, _config, group)),
                  onPressed: () => _openGroup(group.id),
                ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(localizations.camerasHelp, style: Theme.of(context).textTheme.bodySmall),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _groupSummary(AppLocalizations localizations, CameraConfig config, CameraGroup group) {
  final cameras = config.camerasIn(group);
  if (cameras.isEmpty) return localizations.cameraGroupEmpty;
  return cameras.map((c) => c.name.isEmpty ? '${config.cameras.indexOf(c) + 1}' : c.name).join(', ');
}

/// One group: rename it, tick its cameras, or remove it. Each change is saved at once.
class _CameraGroupPage extends StatefulWidget {
  final FLauncherChannel channel;
  final String groupId;

  const _CameraGroupPage({required this.channel, required this.groupId});

  @override
  State<_CameraGroupPage> createState() => _CameraGroupPageState();
}

class _CameraGroupPageState extends State<_CameraGroupPage> {
  CameraConfig? _config;

  @override
  void initState() {
    super.initState();
    widget.channel.getCameraConfig().then((config) {
      if (mounted) setState(() => _config = config);
    });
  }

  Future<void> _save(CameraConfig config) async {
    await widget.channel.setCameraConfig(config);
    if (mounted) setState(() => _config = config);
  }

  Future<void> _rename(CameraGroup group) async {
    final localizations = AppLocalizations.of(context)!;
    final name = await askSettingsText(context, localizations.cameraGroupName, group.name);
    if (name != null && name.trim().isNotEmpty) await _save(_config!.withGroup(group.copyWith(name: name.trim())));
  }

  Future<void> _toggle(CameraGroup group, String cameraId) async {
    final ids = group.cameraIds.contains(cameraId)
        ? group.cameraIds.where((id) => id != cameraId).toList()
        : [...group.cameraIds, cameraId];
    await _save(_config!.withGroup(group.copyWith(cameraIds: ids)));
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final textStyle = Theme.of(context).textTheme.bodyMedium;
    final group = _config?.group(widget.groupId);

    return Column(
      children: [
        SettingsPageHeader(title: group?.name ?? localizations.cameraGroups),
        Expanded(
          child: group == null
              ? const SizedBox()
              : ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                      child: Text(localizations.camerasInGroup, style: Theme.of(context).textTheme.titleSmall),
                    ),
                    for (final (index, camera) in _config!.cameras.indexed)
                      FocusableSettingsTile(
                        autofocus: index == 0,
                        leading: Icon(group.cameraIds.contains(camera.id)
                            ? Icons.check_box_outlined
                            : Icons.check_box_outline_blank),
                        title: Text(camera.name.isEmpty ? '${index + 1}' : camera.name, style: textStyle),
                        onPressed: () => _toggle(group, camera.id),
                      ),
                    const SettingsSectionDivider(),
                    FocusableSettingsTile(
                      autofocus: _config!.cameras.isEmpty,
                      leading: const Icon(Icons.edit_outlined),
                      title: Text(localizations.renameCameraGroup, style: textStyle),
                      onPressed: () => _rename(group),
                    ),
                    FocusableSettingsTile(
                      leading: const Icon(Icons.delete_outline),
                      title: Text(localizations.removeCameraGroup, style: textStyle),
                      onPressed: () async {
                        await widget.channel.setCameraConfig(_config!.withoutGroup(group.id));
                        if (context.mounted) Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// A one-line text dialog. Null if the user backed out.
Future<String?> askSettingsText(BuildContext context, String title, String initialValue, {String? help}) =>
    showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        insetPadding: const EdgeInsets.only(bottom: 120),
        contentPadding: const EdgeInsets.all(24),
        title: Text(title),
        children: [
          if (help != null) Padding(padding: const EdgeInsets.only(bottom: 16), child: Text(help)),
          TextFormField(
            autofocus: true,
            initialValue: initialValue,
            keyboardType: TextInputType.url,
            autocorrect: false,
            onFieldSubmitted: (value) => Navigator.of(context).pop(value),
          ),
        ],
      ),
    );

/// A page listing [actions] as (icon, label, value); returns the chosen value, or null on Back.
Future<String?> chooseSettingsAction(
        BuildContext context, String title, List<(IconData, String, String)> actions) =>
    Navigator.of(context).push<String>(
      FastPageRoute(
        builder: (context) => Column(
          children: [
            SettingsPageHeader(title: title),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  for (final (index, (icon, label, value)) in actions.indexed)
                    FocusableSettingsTile(
                      autofocus: index == 0,
                      leading: Icon(icon),
                      title: Text(label),
                      onPressed: () => Navigator.of(context).pop(value),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

/// rtsp://admin:secret@host/... becomes rtsp://admin:•••@host/..., and ...&password=secret becomes
/// ...&password=•••, so the password isn't shown on screen.
String hideCameraPassword(String url) => url
    .replaceFirstMapped(
      RegExp(r'^([a-z]+://[^:/@]*):[^@/]*@', caseSensitive: false),
      (m) => '${m[1]}:•••@',
    )
    .replaceAllMapped(
      RegExp(r'([?&](?:password|pwd|pass)=)[^&]*', caseSensitive: false),
      (m) => '${m[1]}•••',
    );
