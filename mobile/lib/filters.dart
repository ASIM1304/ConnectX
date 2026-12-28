import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Chat filters on one line. Swipe from right to left to reach the rest.
class FilterRow extends StatelessWidget {
  const FilterRow({super.key, required this.selected, required this.onSelected, required this.onGroups});
  final String selected;
  final ValueChanged<String> onSelected;
  final VoidCallback onGroups;

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
        // Also lets a mouse drag the row on the web
        behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            for (final f in ['All', 'Unread', 'Pinned', 'Archived'])
              Padding(padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(f), selected: selected == f, onSelected: (_) => onSelected(f))),
            ActionChip(label: const Text('Groups'), onPressed: onGroups),
          ]),
        ),
      );
}
