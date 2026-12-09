import 'package:flutter_test/flutter_test.dart';
import 'package:smart_home/color_xy.dart';
import 'package:flutter/material.dart';
import 'package:smart_home/app_model.dart';
import 'package:smart_home/models.dart';
import 'package:smart_home/screens/device_controls_sheet.dart';

/// Bóng đèn Tuya TS0505B "Zigbee 3.0 18W led light bulb E27 RGBCW": exposes thật từ Zigbee2MQTT (rút gọn mô tả).
final _rgbcw = {
  'id': 'd1',
  'name': 'Đèn ngủ',
  'room_id': null,
  'kind': 'light',
  'online': true,
  'state': {
    'state': 'ON',
    'brightness': 14,
    'color_temp': 500,
    'color_mode': 'color_temp',
    'color': {'x': 0.5267, 'y': 0.4133},
  },
  'exposes': [
    {
      'type': 'light',
      'features': [
        {'type': 'binary', 'property': 'state', 'access': 7, 'value_on': 'ON', 'value_off': 'OFF'},
        {'type': 'numeric', 'property': 'brightness', 'access': 7, 'value_min': 0, 'value_max': 254},
        {
          'type': 'numeric',
          'property': 'color_temp',
          'access': 7,
          'value_min': 153,
          'value_max': 500,
          'presets': [
            {'name': 'warm', 'value': 454},
          ],
        },
        {
          'type': 'composite',
          'property': 'color',
          'access': 7,
          'features': [
            {'type': 'numeric', 'property': 'x', 'access': 7},
            {'type': 'numeric', 'property': 'y', 'access': 7},
          ],
        },
      ],
    },
    {
      'type': 'enum',
      'property': 'effect',
      'access': 2,
      'values': ['blink', 'breathe', 'colorloop'],
    },
    {'type': 'binary', 'property': 'do_not_disturb', 'access': 3, 'value_on': true, 'value_off': false},
    {
      'type': 'enum',
      'property': 'color_power_on_behavior',
      'access': 3,
      'values': ['initial', 'previous', 'customized'],
    },
    {'type': 'numeric', 'property': 'linkquality', 'access': 1},
  ],
};

void main() {
  testWidgets('thẻ đèn: thanh độ sáng và chấm màu; chạm chấm màu mở hộp chọn màu', (t) async {
    final d = Device.fromJson(_rgbcw);
    expect(LightQuickControls.supports(d), isTrue);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LightQuickControls(model: AppModel(), device: d, enabled: true),
        ),
      ),
    );
    expect(find.byType(Slider), findsOneWidget);
    expect(find.text('6%'), findsOneWidget); // brightness 14 / 254
    await t.tap(find.byTooltip('Chọn màu'));
    await t.pumpAndSettle();
    expect(find.text('Ánh sáng trắng'), findsOneWidget);
    expect(find.text('Ấm'), findsOneWidget);
    expect(find.text('Màu'), findsOneWidget);
    expect(find.text('Thêm tuỳ chỉnh'), findsOneWidget);
  });

  test('đèn RGBCW: bật/tắt là gang, các expose ghi được còn lại thành điều khiển', () {
    final d = Device.fromJson(_rgbcw);
    expect(d.switchKeys, ['state']);
    expect(d.controls.map((c) => c['property']), ['brightness', 'color_temp', 'color', 'effect', 'do_not_disturb', 'color_power_on_behavior']);
    expect(d.controls.firstWhere((c) => c['property'] == 'color')['type'], 'composite');
  });

  test('công tắc thường, rèm, cảm biến: không có điều khiển thêm', () {
    final sw = Device.fromJson({
      'id': 's',
      'name': 'sw',
      'kind': 'switch',
      'state': {},
      'exposes': [
        {
          'type': 'switch',
          'features': [
            {'type': 'binary', 'property': 'state_1', 'access': 7, 'value_on': 'ON', 'value_off': 'OFF'},
          ],
        },
      ],
    });
    expect(sw.controls, isEmpty);
    final cover = Device.fromJson({
      'id': 'c',
      'name': 'rèm',
      'kind': 'cover',
      'state': {},
      'exposes': [
        {
          'type': 'cover',
          'features': [
            {'type': 'numeric', 'property': 'position', 'access': 7},
          ],
        },
      ],
    });
    expect(cover.controls, isEmpty);
  });

  test('màu sRGB ↔ CIE x/y', () {
    final (rx, ry) = colorToXy(const Color(0xFFFF0000));
    expect(rx, closeTo(0.64, 0.01)); // đỉnh đỏ của sRGB
    expect(ry, closeTo(0.33, 0.01));
    final (wx, wy) = colorToXy(const Color(0xFFFFFFFF));
    expect(wx, closeTo(0.3127, 0.002)); // điểm trắng D65
    expect(wy, closeTo(0.3290, 0.002));
    // Đổi đi rồi đổi lại giữ được sắc độ
    for (final c in const [Color(0xFF00FF00), Color(0xFF0000FF), Color(0xFFFF7A00)]) {
      final (x, y) = colorToXy(c);
      final back = xyToColor(x, y);
      final (x2, y2) = colorToXy(back);
      expect(x2, closeTo(x, 0.005));
      expect(y2, closeTo(y, 0.005));
    }
    expect(miredToKelvin(500), 2000);
    expect(miredToKelvin(153), 6550);
  });
}
