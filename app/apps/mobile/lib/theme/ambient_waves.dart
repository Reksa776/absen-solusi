import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';

/// Gelombang abstrak tipis hijau ke emas di latar atas dan bawah layar.
/// Warna hijau dan emas membingkai area kosong tanpa mengurangi kontras kartu.
class AmbientWaves extends StatelessWidget {
  const AmbientWaves({super.key});

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 230,
            child: CustomPaint(painter: _TopWavePainter()),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 300,
            child: CustomPaint(painter: _BottomWavePainter()),
          ),
        ],
      ),
    );
  }
}

class _TopWavePainter extends CustomPainter {
  const _TopWavePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final first = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, h * 0.34)
      ..cubicTo(w * 0.78, h * 0.56, w * 0.58, h * 0.14, w * 0.34, h * 0.34)
      ..cubicTo(w * 0.2, h * 0.46, w * 0.08, h * 0.36, 0, h * 0.44)
      ..close();
    canvas.drawPath(
      first,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.green.withValues(alpha: 0.16),
            AppColors.emerald.withValues(alpha: 0.1),
            AppColors.gold.withValues(alpha: 0.12),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );

    final second = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, h * 0.18)
      ..cubicTo(w * 0.82, h * 0.34, w * 0.62, h * 0.04, w * 0.42, h * 0.2)
      ..cubicTo(w * 0.26, h * 0.32, w * 0.1, h * 0.16, 0, h * 0.24)
      ..close();
    canvas.drawPath(
      second,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            AppColors.green.withValues(alpha: 0.11),
            AppColors.gold.withValues(alpha: 0.08),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );
  }

  @override
  bool shouldRepaint(covariant _TopWavePainter oldDelegate) => false;
}

class _BottomWavePainter extends CustomPainter {
  const _BottomWavePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final back = Path()
      ..moveTo(0, h * 0.52)
      ..cubicTo(w * 0.24, h * 0.3, w * 0.46, h * 0.66, w * 0.7, h * 0.46)
      ..cubicTo(w * 0.85, h * 0.34, w * 0.94, h * 0.42, w, h * 0.36)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      back,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.green.withValues(alpha: 0.14),
            AppColors.gold.withValues(alpha: 0.15),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );

    final front = Path()
      ..moveTo(0, h * 0.72)
      ..cubicTo(w * 0.28, h * 0.54, w * 0.52, h * 0.84, w * 0.76, h * 0.62)
      ..cubicTo(w * 0.88, h * 0.52, w * 0.96, h * 0.6, w, h * 0.56)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      front,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            AppColors.emerald.withValues(alpha: 0.16),
            AppColors.gold.withValues(alpha: 0.1),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );
  }

  @override
  bool shouldRepaint(covariant _BottomWavePainter oldDelegate) => false;
}
