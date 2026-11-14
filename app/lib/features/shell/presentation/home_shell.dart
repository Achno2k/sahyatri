import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';

class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  static const _tabs = [
    (Icons.search, 'Search'),
    (Icons.add_circle_outline, 'Publish'),
    (Icons.calendar_month_outlined, 'Your rides'),
    (Icons.chat_bubble_outline, 'Inbox'),
    (Icons.person_outline, 'Profile'),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: shell,
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.line))),
        child: NavigationBar(
          selectedIndex: shell.currentIndex,
          // Re-tapping the current tab pops it back to its root.
          onDestinationSelected: (i) => shell.goBranch(i, initialLocation: i == shell.currentIndex),
          destinations: [for (final (icon, label) in _tabs) NavigationDestination(icon: Icon(icon), label: label)],
        ),
      ),
    );
  }
}
