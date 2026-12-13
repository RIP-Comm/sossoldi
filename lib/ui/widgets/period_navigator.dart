import 'package:flutter/material.dart';

import '../device.dart';

class PeriodNavigator extends StatelessWidget {
  const PeriodNavigator({
    required this.label,
    required this.onPrevious,
    required this.onNext,
    super.key,
  });

  final String label;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  static const double _height = 30;
  static const double _buttonWidth = 60;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      clipBehavior: Clip.antiAlias,
      height: _height,
      decoration: BoxDecoration(
        color: colorScheme.tertiary,
        borderRadius: BorderRadius.circular(Sizes.borderRadius),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          GestureDetector(
            onTap: onPrevious,
            child: Container(
              height: _height,
              width: _buttonWidth,
              color: colorScheme.primary,
              child: Icon(
                Icons.chevron_left,
                color: colorScheme.primaryContainer,
              ),
            ),
          ),
          Text(label, style: Theme.of(context).textTheme.titleLarge),
          GestureDetector(
            onTap: onNext,
            child: Container(
              height: _height,
              width: _buttonWidth,
              color: colorScheme.primary,
              child: Icon(
                Icons.chevron_right,
                color: colorScheme.primaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
