import 'package:flutter/material.dart';

import '../domain/expense_schedule.dart';

/// Optional inclusive end date for a schedule. Empty means no end date.
class ScheduleEndDateField extends StatefulWidget {
  const ScheduleEndDateField({
    required this.initialValue,
    required this.anchorDate,
    required this.onChanged,
    super.key,
  });

  final String initialValue;

  /// Reads the anchor currently entered in the same form.
  final String Function() anchorDate;
  final ValueChanged<String> onChanged;

  @override
  State<ScheduleEndDateField> createState() => _ScheduleEndDateFieldState();
}

class _ScheduleEndDateFieldState extends State<ScheduleEndDateField> {
  late final _controller = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _clear() {
    _controller.clear();
    widget.onChanged('');
  }

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: _controller,
    decoration: InputDecoration(
      labelText: 'End date (YYYY-MM-DD, optional)',
      helperText:
          'Inclusive. Leave empty for no end date. An edited end date must be '
          'today or later. Extending or clearing a past end date can add '
          'proposals for dates in the last 90 days; they still need your '
          'review before anything is posted.',
      helperMaxLines: 8,
      suffixIcon: IconButton(
        tooltip: 'Clear end date',
        onPressed: _clear,
        icon: const Icon(Icons.clear),
      ),
    ),
    onChanged: widget.onChanged,
    validator: (value) => scheduleEndDateError(value, widget.anchorDate()),
  );
}
