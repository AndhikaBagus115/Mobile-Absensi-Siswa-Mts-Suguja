import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../../core/ui/bouncing_widget.dart';
import '../../../core/ui/adaptive_tile_wrap.dart';
import '../../../data/models/wali_murid_models.dart';

/// Interactive bar allowing parents to switch between children profiles or add a new child
class ChildSwitcherBar extends StatelessWidget {
  final List<ChildProfile> children;
  final ChildProfile? activeChild;
  final ValueChanged<ChildProfile> onChildSelected;
  final VoidCallback onAddChild;
  final ValueChanged<ChildProfile>? onRemoveChild;

  const ChildSwitcherBar({
    super.key,
    required this.children,
    required this.activeChild,
    required this.onChildSelected,
    required this.onAddChild,
    this.onRemoveChild,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Profil Ananda',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1E293B),
                ),
              ),
              TextButton.icon(
                onPressed: onAddChild,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Tambah Anak'),
              ),
            ],
          ),
          if (children.length > 1)
            Text(
              '${children.length} anak terhubung',
              style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
            ),
          const SizedBox(height: 6),
          AdaptiveTileWrap(
            minTileWidth: 200,
            maxColumns: 2,
            spacing: 10,
            children: [
              for (var index = 0; index < children.length; index++)
                _buildChildCard(
                  context,
                  children[index],
                  activeChild?.id == children[index].id,
                  index,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildChildCard(
    BuildContext context,
    ChildProfile child,
    bool isActive,
    int index,
  ) {
    return BouncingWidget(
          onTap: () => onChildSelected(child),
          selected: isActive,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: isActive ? const Color(0xFF2563EB) : Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isActive
                    ? const Color(0xFF1D4ED8)
                    : const Color(0xFFE2E8F0),
                width: isActive ? 2 : 1,
              ),
              boxShadow: [
                if (isActive)
                  BoxShadow(
                    color: const Color(0xFF2563EB).withValues(alpha: 0.35),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  )
                else
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Student Avatar Initials
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: isActive
                          ? [const Color(0xFF60A5FA), const Color(0xFF1D4ED8)]
                          : [const Color(0xFFE0E7FF), const Color(0xFFC7D2FE)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: Center(
                    child: ExcludeSemantics(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          child.initials,
                          style: TextStyle(
                            color: isActive
                                ? Colors.white
                                : const Color(0xFF3730A3),
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),

                // Name & Class
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        child.nama,
                        style: TextStyle(
                          color: isActive
                              ? Colors.white
                              : const Color(0xFF1E293B),
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: isActive
                              ? Colors.black.withValues(alpha: 0.18)
                              : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          child.namaKelas,
                          style: TextStyle(
                            color: isActive
                                ? Colors.white
                                : const Color(0xFF64748B),
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                if (isActive) ...[
                  const SizedBox(width: 8),
                  const Icon(
                    Icons.check_circle_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ],
              ],
            ),
          ),
        )
        .animate()
        .fadeIn(duration: 200.ms, delay: (index * 60).ms)
        .slideX(begin: 0.1, end: 0, curve: Curves.easeOutQuad);
  }
}
