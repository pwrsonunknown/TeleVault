import 'package:flutter/material.dart';
import '../theme/design_tokens.dart';

/// Smooth animated shimmer skeleton placeholder matching Microsoft PC Manager cards/rows.
class ShimmerBox extends StatefulWidget {
  const ShimmerBox({
    super.key,
    this.width,
    required this.height,
    this.borderRadius = TeleVaultTokens.radiusMd,
  });

  final double? width;
  final double height;
  final double borderRadius;

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: TeleVaultTokens.durationShimmer,
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final slide = (_controller.value * 2) - 1;
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            gradient: LinearGradient(
              begin: Alignment(slide - 0.8, 0),
              end: Alignment(slide + 0.8, 0),
              colors: [
                pal.shimmerBase,
                pal.shimmerHighlight,
                pal.shimmerBase,
              ],
            ),
          ),
        );
      },
    );
  }
}

class SkeletonCardGrid extends StatelessWidget {
  const SkeletonCardGrid({super.key, this.count = 8, this.isList = false});

  final int count;
  final bool isList;

  @override
  Widget build(BuildContext context) {
    if (isList) {
      return ListView.separated(
        padding: const EdgeInsets.all(TeleVaultTokens.space16),
        itemCount: count,
        separatorBuilder: (_, __) =>
            const SizedBox(height: TeleVaultTokens.space8),
        itemBuilder: (_, __) => const ShimmerBox(height: 56),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(TeleVaultTokens.space16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisSpacing: TeleVaultTokens.space12,
        crossAxisSpacing: TeleVaultTokens.space12,
        childAspectRatio: 1.15,
      ),
      itemCount: count,
      itemBuilder: (_, __) => const ShimmerBox(
        height: 160,
        borderRadius: TeleVaultTokens.radiusLg,
      ),
    );
  }
}

/// Staggered entrance wrapper for PC Manager cards and rows.
class FluentReveal extends StatefulWidget {
  const FluentReveal({
    super.key,
    required this.child,
    this.delayMs = 0,
  });

  final Widget child;
  final int delayMs;

  @override
  State<FluentReveal> createState() => _FluentRevealState();
}

class _FluentRevealState extends State<FluentReveal> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: widget.delayMs), () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: _visible ? 1 : 0,
      duration: TeleVaultTokens.durationNormal,
      curve: TeleVaultTokens.curveFluentDecelerate,
      child: AnimatedSlide(
        offset: _visible ? Offset.zero : const Offset(0, 0.03),
        duration: TeleVaultTokens.durationNormal,
        curve: TeleVaultTokens.curveFluentDecelerate,
        child: widget.child,
      ),
    );
  }
}
