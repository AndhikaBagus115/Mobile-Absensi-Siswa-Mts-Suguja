import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A widget that shrinks slightly when pressed and bounces back on release.
/// Provides satisfying tactile and haptic feedback to make interactions fun.
class BouncingWidget extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scaleFactor;
  final Duration duration;
  final bool enableHaptic;
  final BorderRadius? borderRadius;
  final bool? selected;
  final String? semanticLabel;

  const BouncingWidget({
    super.key,
    required this.child,
    this.onTap,
    this.scaleFactor = 0.95,
    this.duration = const Duration(milliseconds: 120),
    this.enableHaptic = true,
    this.borderRadius,
    this.selected,
    this.semanticLabel,
  });

  @override
  State<BouncingWidget> createState() => _BouncingWidgetState();
}

class _BouncingWidgetState extends State<BouncingWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scaleAnimation;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      reverseDuration: widget.duration,
    );
    _scaleAnimation = Tween<double>(begin: 1.0, end: widget.scaleFactor)
        .animate(
          CurvedAnimation(
            parent: _controller,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeOutBack,
          ),
        );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _activate() {
    if (widget.enableHaptic) HapticFeedback.lightImpact();
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.borderRadius ?? BorderRadius.circular(12);
    final enabled = widget.onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.semanticLabel,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: enabled ? _activate : null,
          onFocusChange: (focused) => setState(() => _focused = focused),
          onHighlightChanged: (pressed) {
            if (pressed && !MediaQuery.disableAnimationsOf(context)) {
              _controller.forward();
            } else {
              _controller.reverse();
            }
          },
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: radius,
              border: _focused && enabled
                  ? Border.all(color: const Color(0xFF1D4ED8), width: 2)
                  : null,
            ),
            child: AnimatedBuilder(
              animation: _scaleAnimation,
              builder: (context, child) =>
                  Transform.scale(scale: _scaleAnimation.value, child: child),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
