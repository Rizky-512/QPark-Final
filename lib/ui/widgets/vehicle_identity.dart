import 'package:flutter/material.dart';
import '../common.dart';

/// Local vector artwork keeps the card sharp on desktop without image downloads.
class VehicleIdentity extends StatelessWidget {
  const VehicleIdentity({
    super.key,
    required this.plate,
    this.vehicleType,
    this.isEv = false,
  });
  final String plate;
  final String? vehicleType;
  final bool isEv;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final accent = isEv ? const Color(0xFF1D4ED8) : primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 112,
            width: double.infinity,
            child: ExcludeSemantics(
              child: CustomPaint(
                painter: _VehiclePainter(vehicleType, accent, isDark),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 5),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1F2937) : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isEv
                    ? const Color(0xFF1D4ED8)
                    : (isDark ? const Color(0xFF4B5563) : AppColors.text),
                width: 1.6,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  plate,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.4,
                  ),
                ),
                if (isEv) ...[
                  const SizedBox(height: 4),
                  Container(
                    height: 5,
                    width: 92,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1D4ED8),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${vehicleType == 'MOTOR'
                ? 'Motor'
                : vehicleType == 'MOBIL'
                ? 'Mobil'
                : 'Kendaraan tersimpan'}${isEv ? ' · Listrik (Plat Biru)' : ''}',
            style: const TextStyle(color: AppColors.muted, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _VehiclePainter extends CustomPainter {
  _VehiclePainter(this.type, this.accent, this.isDark);
  final String? type;
  final Color accent;
  final bool isDark;
  @override
  void paint(Canvas canvas, Size size) {
    final scale = (size.width / 300).clamp(.1, 1.0);
    canvas.translate((size.width - 300 * scale) / 2, 0);
    canvas.scale(scale, size.height / 112);
    final paint = Paint()
      ..color = isDark
          ? accent.withValues(alpha: 0.22)
          : accent.withValues(alpha: 0.16);
    canvas.drawOval(const Rect.fromLTWH(38, 5, 225, 103), paint);
    paint.color = accent.withValues(alpha: 0.14);
    canvas.drawOval(const Rect.fromLTWH(30, 91, 244, 14), paint);
    if (type == null) {
      paint.color = accent;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(112, 13, 76, 76),
          const Radius.circular(18),
        ),
        paint,
      );
      final text = TextPainter(
        text: const TextSpan(
          text: 'P',
          style: TextStyle(
            color: Colors.white,
            fontFamily: 'Roboto',
            fontWeight: FontWeight.w800,
            fontSize: 54,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, Offset(150 - text.width / 2, 14));
      return;
    }
    if (type == 'MOTOR') {
      paint.color = isDark ? const Color(0xFFE5E7EB) : AppColors.text;
      for (final x in [75.0, 229.0]) {
        canvas.drawCircle(Offset(x, 80), 23, paint);
      }
      paint
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round;
      final frame = Path()
        ..moveTo(75, 80)
        ..lineTo(121, 48)
        ..lineTo(161, 79)
        ..lineTo(75, 80)
        ..moveTo(161, 79)
        ..lineTo(201, 42)
        ..lineTo(229, 80)
        ..moveTo(201, 42)
        ..lineTo(191, 22)
        ..lineTo(174, 22);
      canvas.drawPath(frame, paint);
      paint
        ..style = PaintingStyle.fill
        ..color = Color.lerp(accent, Colors.black, 0.35)!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(106, 35, 58, 13),
          const Radius.circular(6),
        ),
        paint,
      );
    } else {
      paint.color = accent;
      final roof = Path()
        ..moveTo(73, 57)
        ..lineTo(103, 23)
        ..quadraticBezierTo(110, 17, 124, 17)
        ..lineTo(183, 17)
        ..lineTo(221, 57)
        ..close();
      canvas.drawPath(roof, paint);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(37, 51, 228, 40),
          const Radius.circular(15),
        ),
        paint,
      );
      paint.color = Color.lerp(accent, Colors.white, 0.72)!;
      canvas.drawPath(
        Path()
          ..moveTo(94, 49)
          ..lineTo(116, 26)
          ..lineTo(146, 26)
          ..lineTo(146, 49)
          ..close(),
        paint,
      );
      canvas.drawPath(
        Path()
          ..moveTo(155, 26)
          ..lineTo(179, 26)
          ..lineTo(204, 49)
          ..lineTo(155, 49)
          ..close(),
        paint,
      );
      paint.color = const Color(0xFFF8E7AC);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(246, 58, 14, 8),
          const Radius.circular(3),
        ),
        paint,
      );
      paint.color = AppColors.text;
      for (final x in [87.0, 217.0]) {
        canvas.drawCircle(Offset(x, 87), 18, paint);
      }
    }
    paint.color = const Color(0xFFB8C9BF);
    for (final x in type == 'MOTOR' ? [75.0, 229.0] : [87.0, 217.0]) {
      canvas.drawCircle(Offset(x, type == 'MOTOR' ? 80 : 87), 8, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _VehiclePainter oldDelegate) =>
      oldDelegate.type != type ||
      oldDelegate.accent != accent ||
      oldDelegate.isDark != isDark;
}
