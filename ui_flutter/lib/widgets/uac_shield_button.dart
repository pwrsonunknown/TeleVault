import 'package:flutter/material.dart';
import '../theme/design_tokens.dart';

/// Windows-style 4-quadrant UAC shield badge + action button indicating
/// that triggering this action launches `ElevateWorker.exe` via `ShellExecuteExW("runas")`.
class UacShieldBadge extends StatelessWidget {
  const UacShieldBadge({super.key, this.size = 16});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _UacShieldPainter()),
    );
  }
}

class _UacShieldPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final shieldPath = Path()
      ..moveTo(w * 0.5, 0)
      ..lineTo(w * 0.92, h * 0.16)
      ..lineTo(w * 0.92, h * 0.52)
      ..quadraticBezierTo(w * 0.92, h * 0.84, w * 0.5, h)
      ..quadraticBezierTo(w * 0.08, h * 0.84, w * 0.08, h * 0.52)
      ..lineTo(w * 0.08, h * 0.16)
      ..close();

    canvas.save();
    canvas.clipPath(shieldPath);
    final midX = w * 0.5;
    final midY = h * 0.48;
    // Top-left blue, top-right gold, bottom-left gold, bottom-right blue
    canvas.drawRect(
      Rect.fromLTRB(0, 0, midX, midY),
      Paint()..color = const Color(0xFF0078D4),
    );
    canvas.drawRect(
      Rect.fromLTRB(midX, 0, w, midY),
      Paint()..color = const Color(0xFFF2C811),
    );
    canvas.drawRect(
      Rect.fromLTRB(0, midY, midX, h),
      Paint()..color = const Color(0xFFF2C811),
    );
    canvas.drawRect(
      Rect.fromLTRB(midX, midY, w, h),
      Paint()..color = const Color(0xFF0078D4),
    );
    canvas.restore();

    canvas.drawPath(
      shieldPath,
      Paint()
        ..color = Colors.black26
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class UacActionButton extends StatelessWidget {
  const UacActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return FilledButton.tonal(
      onPressed: busy ? null : onPressed,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(
          horizontal: TeleVaultTokens.space12,
          vertical: TeleVaultTokens.space8,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusSm),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            const UacShieldBadge(size: 15),
          const SizedBox(width: TeleVaultTokens.space8),
          Text(label),
        ],
      ),
    );
  }
}
