import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'theme.dart';

/// Six-box one-time-code input.
///
/// One invisible TextField sits over the boxes and owns the text, so the
/// keyboard, Backspace, paste and Android SMS code autofill all behave natively.
/// The boxes only draw the digits. [onCompleted] fires once per complete code.
class OtpBoxes extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String> onCompleted;
  final int length;
  final bool enabled;

  /// Shows red borders while the field is empty (e.g. right after a wrong code).
  final bool error;
  final bool autofocus;
  /// Default: the app's blue.
  final Color? accent;

  const OtpBoxes({
    super.key,
    required this.controller,
    required this.onCompleted,
    this.length = 6,
    this.enabled = true,
    this.error = false,
    this.autofocus = false,
    this.accent,
  });

  @override
  State<OtpBoxes> createState() => _OtpBoxesState();
}

class _OtpBoxesState extends State<OtpBoxes> {
  final _focus = FocusNode();
  String? _completed;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    _focus.addListener(_rebuild);
  }

  @override
  void didUpdateWidget(OtpBoxes old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
    }
    // The field is disabled while a code is being checked; take focus back afterwards.
    if (!old.enabled && widget.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _focus.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onChanged() {
    final ctrl = widget.controller;
    final text = ctrl.text;
    // Keep the caret at the end so digits always fill left to right.
    if (ctrl.selection.baseOffset != text.length || !ctrl.selection.isCollapsed) {
      ctrl.selection = TextSelection.collapsed(offset: text.length);
    }
    if (text.length < widget.length) _completed = null;
    _rebuild();
    if (text.length == widget.length && text != _completed) {
      _completed = text;
      widget.onCompleted(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.controller.text;
    final focused = _focus.hasFocus && widget.enabled;
    final active = text.length.clamp(0, widget.length - 1);
    final showError = widget.error && text.isEmpty;
    final accent = widget.accent ?? colors.blue;
    final red = colors.red;
    final divider = colors.divider;

    final boxes = Row(
      children: List.generate(widget.length, (i) {
        final digit = i < text.length ? text[i] : '';
        final isActive = focused && i == active;
        final borderColor = showError
            ? red
            : isActive
                ? accent
                : (digit.isNotEmpty ? accent.withValues(alpha: 0.5) : divider);
        return Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: AspectRatio(
              aspectRatio: 1 / 1.08,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: borderColor, width: isActive ? 2 : 1.5),
                  boxShadow: isActive
                      ? [BoxShadow(color: (showError ? red : accent).withValues(alpha: 0.25), blurRadius: 0, spreadRadius: 3)]
                      : null,
                ),
                child: digit.isNotEmpty
                    ? Text(digit, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600, color: colors.text))
                    : (isActive ? Container(width: 2, height: 24, color: accent) : null),
              ),
            ),
          ),
        );
      }),
    );

    return Semantics(
      label: 'Verification code, ${widget.length} digits',
      child: Stack(
        children: [
          boxes,
          // Invisible input covering the boxes: receives taps, typing, paste and autofill.
          Positioned.fill(
            child: TextField(
              controller: widget.controller,
              focusNode: _focus,
              enabled: widget.enabled,
              autofocus: widget.autofocus,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(widget.length),
              ],
              autocorrect: false,
              enableSuggestions: false,
              showCursor: false,
              style: const TextStyle(color: Colors.transparent, fontSize: 1),
              decoration: const InputDecoration(
                border: InputBorder.none,
                counterText: '',
                contentPadding: EdgeInsets.zero,
                isCollapsed: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
