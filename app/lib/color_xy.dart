import 'dart:math' as math;
import 'dart:ui' show Color;

/// Đổi màu giữa sRGB và không gian CIE 1931 x/y mà đèn Zigbee dùng (Zigbee2MQTT: `color: {x, y}`).
/// Độ sáng do `brightness` riêng quyết định nên chỉ dùng sắc độ (chromaticity), bỏ thành phần Y.

/// Màu sRGB → (x, y), làm tròn 4 chữ số.
(double, double) colorToXy(Color c) {
  double lin(double v) => v > 0.04045 ? math.pow((v + 0.055) / 1.055, 2.4).toDouble() : v / 12.92;
  final r = lin(c.r), g = lin(c.g), b = lin(c.b);
  final x = r * 0.4124 + g * 0.3576 + b * 0.1805;
  final y = r * 0.2126 + g * 0.7152 + b * 0.0722;
  final z = r * 0.0193 + g * 0.1192 + b * 0.9505;
  final sum = x + y + z;
  if (sum <= 0) return (0.3127, 0.3290); // đen → điểm trắng D65
  double round4(double v) => (v * 10000).round() / 10000;
  return (round4(x / sum), round4(y / sum));
}

/// (x, y) → màu sRGB sáng nhất có sắc độ đó (để hiển thị).
Color xyToColor(double x, double y) {
  if (y <= 0) return const Color(0xFFFFFFFF);
  final cx = x / y, cz = (1 - x - y) / y;
  var r = cx * 3.2406 - 1.5372 - cz * 0.4986;
  var g = -cx * 0.9689 + 1.8758 + cz * 0.0415;
  var b = cx * 0.0557 - 0.2040 + cz * 1.0570;
  r = math.max(r, 0);
  g = math.max(g, 0);
  b = math.max(b, 0);
  final m = math.max(r, math.max(g, b));
  if (m <= 0) return const Color(0xFFFFFFFF);
  double enc(double v) {
    v /= m;
    final s = v <= 0.0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
    return s.clamp(0.0, 1.0);
  }

  return Color.from(alpha: 1, red: enc(r), green: enc(g), blue: enc(b));
}

/// Nhiệt độ màu: Zigbee dùng mired (1 000 000 / Kelvin).
int miredToKelvin(num mired) => mired <= 0 ? 0 : (1000000 / mired / 50).round() * 50;
