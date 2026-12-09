import 'package:flutter/material.dart';

import '../app_model.dart';
import '../color_xy.dart';
import '../models.dart';
import '../widgets/ui.dart';

/// Màn điều khiển đầy đủ của một thiết bị, dựng từ `exposes` của Zigbee2MQTT (không viết riêng cho từng hãng):
/// thanh trượt cho thuộc tính số (độ sáng, nhiệt độ màu…), bảng màu cho `color` {x, y}, nút cho hiệu ứng (enum chỉ ghi),
/// lựa chọn cho cài đặt (enum đọc/ghi), công tắc cho thuộc tính bật/tắt khác. Trạng thái mới về qua WebSocket.
Future<void> showDeviceControlsSheet(BuildContext context, AppModel m, Device d) {
  return showCenterSheet<void>(
    context: context,
    builder: (_) => _ControlsSheet(model: m, deviceId: d.id),
  );
}

/// Tên tiếng Việt cho thuộc tính / giá trị hay gặp; còn lại dùng `label` của Zigbee2MQTT.
const _propNames = {
  'brightness': 'Độ sáng',
  'color_temp': 'Nhiệt độ màu',
  'color': 'Màu',
  'effect': 'Hiệu ứng',
  'do_not_disturb': 'Không làm phiền (giữ tắt khi có điện lại)',
  'color_power_on_behavior': 'Màu khi có điện lại',
  'power_on_behavior': 'Khi có điện lại',
  'color_temp_startup': 'Nhiệt độ màu khi bật',
  'transition': 'Thời gian chuyển',
  'child_lock': 'Khoá trẻ em',
  'backlight_mode': 'Đèn nền',
  'indicator_mode': 'Đèn báo',
};

const _valueNames = {
  'blink': 'Nháy',
  'breathe': 'Thở',
  'okay': 'Xác nhận',
  'channel_change': 'Đổi kênh',
  'finish_effect': 'Kết thúc hiệu ứng',
  'stop_effect': 'Dừng hiệu ứng',
  'colorloop': 'Đổi màu liên tục',
  'stop_colorloop': 'Dừng đổi màu',
  'initial': 'Mặc định',
  'previous': 'Như trước khi mất điện',
  'customized': 'Tuỳ chỉnh',
  'on': 'Bật',
  'off': 'Tắt',
  'toggle': 'Đảo trạng thái',
  'coolest': 'Lạnh nhất',
  'cool': 'Lạnh',
  'neutral': 'Trung tính',
  'warm': 'Ấm',
  'warmest': 'Ấm nhất',
};

String _propName(Map<String, dynamic> n) => _propNames[n['property']] ?? (n['label'] as String?) ?? (n['property'] as String);
String _valueName(Object? v) => _valueNames['$v'] ?? '$v';

/// Bảng màu nhanh (sắc độ; độ sáng chỉnh bằng thanh Độ sáng).
const _swatches = [
  Color(0xFFFF0000),
  Color(0xFFFF7A00),
  Color(0xFFFFD000),
  Color(0xFF7CFF00),
  Color(0xFF00FF40),
  Color(0xFF00FFD5),
  Color(0xFF00A2FF),
  Color(0xFF0033FF),
  Color(0xFF7A00FF),
  Color(0xFFD400FF),
  Color(0xFFFF0090),
  Color(0xFFFF5A5A),
];

class _ControlsSheet extends StatefulWidget {
  final AppModel model;
  final String deviceId;
  const _ControlsSheet({required this.model, required this.deviceId});
  @override
  State<_ControlsSheet> createState() => _ControlsSheetState();
}

class _ControlsSheetState extends State<_ControlsSheet> {
  /// Giá trị đang kéo trên thanh trượt (chưa gửi), theo thuộc tính.
  final Map<String, double> _dragging = {};
  double _hue = 0;

  AppModel get m => widget.model;

  Device? get _device => m.devices.where((x) => x.id == widget.deviceId).firstOrNull;

  void _send(Device d, Map<String, dynamic> payload) => m.send(d, payload);

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        final d = _device;
        if (d == null) return const SizedBox.shrink();
        final enabled = d.online && m.gatewayOnline;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const IconBadge(Icons.tune_rounded, colors: [Color(0xFFFBBF24), Color(0xFFF97316)], size: 40),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(d.name, style: tt.titleLarge, overflow: TextOverflow.ellipsis),
                    ),
                    for (final k in d.switchKeys.take(1)) Switch(value: d.isOn(k), onChanged: enabled ? (on) => _send(d, {k: on ? 'ON' : 'OFF'}) : null),
                  ],
                ),
                if (!enabled)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Thiết bị hoặc bộ điều khiển trung tâm đang offline', style: tt.bodySmall),
                  ),
                for (final n in d.controls) ...[const SizedBox(height: 18), _control(d, n, enabled)],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _control(Device d, Map<String, dynamic> n, bool enabled) {
    final prop = n['property'] as String;
    final access = (n['access'] as num?)?.toInt() ?? 0;
    switch (n['type']) {
      case 'numeric':
        return _numeric(d, n, prop, enabled);
      case 'composite':
        return prop == 'color' ? _color(d, n, prop, enabled) : const SizedBox.shrink();
      case 'enum':
        final values = (n['values'] as List? ?? []).cast<Object>();
        final readable = (access & 1) != 0;
        return _section(
          _propName(n),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final v in values)
                readable
                    ? ChoiceChip(label: Text(_valueName(v)), selected: d.state[prop] == v, onSelected: enabled ? (_) => _send(d, {prop: v}) : null)
                    : ActionChip(label: Text(_valueName(v)), onPressed: enabled ? () => _send(d, {prop: v}) : null),
            ],
          ),
        );
      case 'binary':
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(_propName(n)),
          value: d.state[prop] == n['value_on'],
          onChanged: enabled ? (on) => _send(d, {prop: on ? n['value_on'] : n['value_off']}) : null,
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _section(String title, Widget child, {String? trailing, Widget? trailingWidget}) {
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(title, style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            ),
            if (trailing != null) Text(trailing, style: tt.bodyMedium),
            ?trailingWidget,
          ],
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }

  Widget _numeric(Device d, Map<String, dynamic> n, String prop, bool enabled) {
    final min = ((n['value_min'] as num?) ?? 0).toDouble();
    final max = ((n['value_max'] as num?) ?? 100).toDouble();
    if (max <= min) return const SizedBox.shrink();
    final current = ((_dragging[prop] ?? (d.state[prop] as num?)?.toDouble()) ?? min).clamp(min, max).toDouble();
    final isTemp = prop.startsWith('color_temp');
    final isBrightness = prop.startsWith('brightness');
    final unit = n['unit'] as String?;
    final label = isBrightness
        ? '${(current / max * 100).round()}%'
        : isTemp
        ? '${miredToKelvin(current)} K'
        : '${current.round()}${unit == null ? '' : ' $unit'}';
    final presets = (n['presets'] as List? ?? []).whereType<Map>().toList();
    return _section(
      _propName(n),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isTemp)
            // Mired nhỏ = lạnh (xanh), lớn = ấm (vàng cam).
            Container(
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 24),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                gradient: const LinearGradient(colors: [Color(0xFFCFE8FF), Color(0xFFFFF4E0), Color(0xFFFFB347)]),
              ),
            ),
          Slider(
            min: min,
            max: max,
            value: current,
            onChanged: enabled ? (v) => setState(() => _dragging[prop] = v) : null,
            onChangeEnd: enabled
                ? (v) {
                    _send(d, {prop: v.round()});
                    // Giữ giá trị vừa kéo tới khi thiết bị báo lại trạng thái.
                    Future.delayed(const Duration(seconds: 3), () {
                      if (mounted) setState(() => _dragging.remove(prop));
                    });
                  }
                : null,
          ),
          if (presets.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in presets)
                  if (p['value'] is num && (p['value'] as num) >= min && (p['value'] as num) <= max)
                    ActionChip(label: Text(_valueName(p['name'])), onPressed: enabled ? () => _send(d, {prop: (p['value'] as num).round()}) : null),
              ],
            ),
        ],
      ),
      trailing: label,
    );
  }

  Widget _color(Device d, Map<String, dynamic> n, String prop, bool enabled) {
    final cur = d.state[prop];
    Color? current;
    if (cur is Map && cur['x'] is num && cur['y'] is num) {
      current = xyToColor((cur['x'] as num).toDouble(), (cur['y'] as num).toDouble());
    }
    final inColorMode = d.state['color_mode'] == null || d.state['color_mode'] == 'xy' || d.state['color_mode'] == 'hs';
    void pick(Color c) {
      final (x, y) = colorToXy(c);
      _send(d, {
        prop: {'x': x, 'y': y},
      });
    }

    final hueColor = HSVColor.fromAHSV(1, _hue, 1, 1).toColor();
    return _section(
      _propName(n),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final c in _swatches)
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: enabled ? () => pick(c) : null,
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(color: hueColor, shape: BoxShape.circle),
              ),
              Expanded(
                child: Slider(
                  min: 0,
                  max: 360,
                  value: _hue,
                  onChanged: enabled ? (v) => setState(() => _hue = v) : null,
                  onChangeEnd: enabled ? (v) => pick(HSVColor.fromAHSV(1, v, 1, 1).toColor()) : null,
                ),
              ),
            ],
          ),
        ],
      ),
      // Màu đèn đang dùng (khi đèn ở chế độ màu, không phải chế độ nhiệt độ màu trắng).
      trailingWidget: current != null && inColorMode
          ? Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: current,
                shape: BoxShape.circle,
                border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
              ),
            )
          : null,
    );
  }
}

/// Hàng điều khiển nhanh ngay trên thẻ đèn: thanh độ sáng và chấm tròn màu hiện tại (chạm để chọn màu / ánh sáng trắng).
/// Chỉ hiện các phần đèn thật sự có trong exposes (`brightness`, `color` {x,y}, `color_temp`).
class LightQuickControls extends StatefulWidget {
  final AppModel model;
  final Device device;
  final bool enabled;
  const LightQuickControls({super.key, required this.model, required this.device, required this.enabled});

  /// Thiết bị có gì để hiện hàng điều khiển nhanh không.
  static bool supports(Device d) => d.controls.any((c) => _isBrightness(c) || _isColor(c) || _isTemp(c));

  @override
  State<LightQuickControls> createState() => _LightQuickControlsState();
}

bool _isBrightness(Map<String, dynamic> c) => c['property'] == 'brightness' && c['type'] == 'numeric';
bool _isColor(Map<String, dynamic> c) => c['property'] == 'color' && c['type'] == 'composite';
bool _isTemp(Map<String, dynamic> c) => c['property'] == 'color_temp' && c['type'] == 'numeric';

/// Màu hiển thị của đèn: theo màu {x,y} khi ở chế độ màu, theo nhiệt độ màu khi ở chế độ trắng.
Color? _lightColor(Device d) {
  final s = d.state;
  final t = d.controls.where(_isTemp).firstOrNull;
  if (s['color_mode'] == 'color_temp' && s['color_temp'] is num && t != null) {
    final min = ((t['value_min'] as num?) ?? 153).toDouble();
    final max = ((t['value_max'] as num?) ?? 500).toDouble();
    final f = max > min ? (((s['color_temp'] as num).toDouble() - min) / (max - min)).clamp(0.0, 1.0) : .5;
    // mired thấp = trắng lạnh, cao = vàng ấm
    return f < .5
        ? Color.lerp(const Color(0xFFDDEEFF), const Color(0xFFFFF4E0), f * 2)
        : Color.lerp(const Color(0xFFFFF4E0), const Color(0xFFFFB347), (f - .5) * 2);
  }
  final c = s['color'];
  if (c is Map && c['x'] is num && c['y'] is num) return xyToColor((c['x'] as num).toDouble(), (c['y'] as num).toDouble());
  return null;
}

class _LightQuickControlsState extends State<LightQuickControls> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final d = widget.device;
    final cs = Theme.of(context).colorScheme;
    final b = d.controls.where(_isBrightness).firstOrNull;
    final hasColor = d.controls.any((c) => _isColor(c) || _isTemp(c));
    final on = d.switchKeys.isEmpty || d.switchKeys.any(d.isOn);
    final dot = _lightColor(d);
    return Row(
      children: [
        if (b != null) ...[Icon(Icons.brightness_6_rounded, size: 18, color: cs.onSurfaceVariant), Expanded(child: _slider(d, b))] else const Spacer(),
        if (hasColor)
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4),
            child: Tooltip(
              message: 'Chọn màu',
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: widget.enabled ? () => showQuickColorPicker(context, widget.model, d) : null,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    // Chưa biết màu: vòng màu cầu vồng gợi ý "chạm để chọn màu".
                    color: on ? dot : null,
                    gradient: on && dot != null
                        ? null
                        : const SweepGradient(colors: [Colors.red, Colors.yellow, Colors.green, Colors.cyan, Colors.blue, Colors.purple, Colors.red]),
                    border: Border.all(color: cs.outlineVariant, width: 2),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _slider(Device d, Map<String, dynamic> b) {
    final min = ((b['value_min'] as num?) ?? 0).toDouble();
    final max = ((b['value_max'] as num?) ?? 254).toDouble();
    if (max <= min) return const SizedBox.shrink();
    final value = (_drag ?? (d.state['brightness'] as num?)?.toDouble() ?? min).clamp(min, max).toDouble();
    return Row(
      children: [
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 4, overlayShape: const RoundSliderOverlayShape(overlayRadius: 14)),
            child: Slider(
              min: min,
              max: max,
              value: value,
              onChanged: widget.enabled ? (v) => setState(() => _drag = v) : null,
              onChangeEnd: widget.enabled
                  ? (v) {
                      // Kéo độ sáng khi đèn đang tắt thì bật luôn.
                      widget.model.send(d, {'brightness': v.round(), if (d.switchKeys.isNotEmpty && !d.switchKeys.any(d.isOn)) d.switchKeys.first: 'ON'});
                      Future.delayed(const Duration(seconds: 3), () {
                        if (mounted) setState(() => _drag = null);
                      });
                    }
                  : null,
            ),
          ),
        ),
        SizedBox(
          width: 38,
          child: Text('${(value / max * 100).round()}%', textAlign: TextAlign.end, style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
    );
  }
}

/// Hộp chọn màu nhanh: ánh sáng trắng (các mức nhiệt độ màu của đèn) và bảng màu. "Thêm" mở màn Điều khiển đầy đủ.
Future<void> showQuickColorPicker(BuildContext context, AppModel m, Device d) {
  final temp = d.controls.where(_isTemp).firstOrNull;
  final hasColor = d.controls.any(_isColor);
  final presets = [
    for (final p in (temp?['presets'] as List? ?? []).whereType<Map>())
      if (p['value'] is num && const {'cool', 'neutral', 'warm', 'coolest', 'warmest'}.contains(p['name'])) p,
  ];
  void send(Map<String, dynamic> payload) {
    m.send(d, {...payload, if (d.switchKeys.isNotEmpty && !d.switchKeys.any(d.isOn)) d.switchKeys.first: 'ON'});
    Navigator.pop(context);
  }

  return showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(d.name),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (presets.isNotEmpty) ...[
            const Text('Ánh sáng trắng'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in presets) ActionChip(label: Text(_valueName(p['name'])), onPressed: () => send({'color_temp': (p['value'] as num).round()})),
              ],
            ),
            const SizedBox(height: 16),
          ],
          if (hasColor) ...[
            const Text('Màu'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final col in _swatches)
                  InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      final (x, y) = colorToXy(col);
                      send({
                        'color': {'x': x, 'y': y},
                      });
                    },
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(c);
            showDeviceControlsSheet(context, m, d);
          },
          child: const Text('Thêm tuỳ chỉnh'),
        ),
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Đóng')),
      ],
    ),
  );
}
