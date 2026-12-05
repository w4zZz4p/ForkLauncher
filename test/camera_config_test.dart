import 'package:flauncher/camera_config.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const yard = Camera(id: 'a', name: 'Kiemas', url: 'rtsp://a');
  const door = Camera(id: 'b', name: 'Durys', url: 'rtsp://b');
  const front = CameraGroup(id: 'g', name: 'Lauke', cameraIds: ['b', 'a']);

  test('round-trips through JSON', () {
    final config = CameraConfig.fromJson(const CameraConfig(cameras: [yard, door], groups: [front]).toJson());
    expect(config.cameras.map((c) => c.name), ['Kiemas', 'Durys']);
    expect(config.group('g')!.cameraIds, ['b', 'a']);
  });

  test('sound is off unless turned on, and survives JSON', () {
    expect(CameraConfig.fromJson('{"cameras":[{"id":"a","url":"rtsp://a"}]}').cameras.single.sound, isFalse);
    final loud = CameraConfig.fromJson(CameraConfig(cameras: [yard.copyWith(sound: true), door]).toJson());
    expect(loud.cameras.map((c) => c.sound), [true, false]);
  });

  test('broken or empty JSON gives an empty configuration', () {
    expect(CameraConfig.fromJson('').cameras, isEmpty);
    expect(CameraConfig.fromJson('{}').groups, isEmpty);
  });

  test('a group shows its cameras in the camera list order', () {
    const config = CameraConfig(cameras: [yard, door], groups: [front]);
    expect(config.camerasIn(front).map((c) => c.id), ['a', 'b']);
  });

  test('removing a camera also takes it out of groups', () {
    final config = const CameraConfig(cameras: [yard, door], groups: [front]).withoutCamera('a');
    expect(config.cameras.map((c) => c.id), ['b']);
    expect(config.group('g')!.cameraIds, ['b']);
  });

  test('editing keeps the camera in place', () {
    final config = const CameraConfig(cameras: [yard, door]).withCamera(yard.copyWith(url: 'rtsp://new'));
    expect(config.cameras.map((c) => c.url), ['rtsp://new', 'rtsp://b']);
  });

  test('group targets', () {
    expect(FLauncherChannel.cameraGroupTarget('g'), 'forklauncher:camera:g');
    expect(FLauncherChannel.cameraGroupOf('forklauncher:camera:g'), 'g');
    expect(FLauncherChannel.cameraGroupOf(FLauncherChannel.cameraTarget), isNull);
    expect(FLauncherChannel.cameraGroupOf('com.netflix.ninja'), isNull);
  });
}
