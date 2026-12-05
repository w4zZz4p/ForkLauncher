import 'package:flauncher/widgets/settings/cameras_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('hideCameraPassword hides only the password', () {
    expect(hideCameraPassword('rtsp://admin:s3cr:et@192.168.1.172:554/h264Preview_01_sub'),
        'rtsp://admin:•••@192.168.1.172:554/h264Preview_01_sub');
    expect(hideCameraPassword('rtsp://192.168.1.172:554/h264Preview_01_sub'),
        'rtsp://192.168.1.172:554/h264Preview_01_sub');
    expect(hideCameraPassword('rtsp://admin@192.168.1.172/x'), 'rtsp://admin@192.168.1.172/x');
    expect(hideCameraPassword('http://192.168.1.172/flv?port=1935&user=admin&password=secret&x=1'),
        'http://192.168.1.172/flv?port=1935&user=admin&password=•••&x=1');
  });
}
