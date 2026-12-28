import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'billing.dart';
import 'location.dart';
import 'theme.dart';

/// One consumer, full screen: who it is, the previous reading, the new reading, and the bill
/// it makes (consumption, water charge, past due, total) before anything is saved or printed.
/// Nothing is saved until the reader taps Save; leaving with an unsaved reading asks first.
class ReadingScreen extends StatefulWidget {
  /// The consumers in the order the list showed them; Next/Previous walk through these.
  final List<Map<String, dynamic>> consumers;
  final int initialIndex;
  final String readingDate;
  final String barangayName;
  final List<dynamic> rates;
  /// The reading saved on this phone for a consumer, sent or not (null = none).
  final dynamic Function(int consumerId) savedReading;
  /// Whether that reading was already sent to the office.
  final bool Function(int consumerId) isSent;
  /// Save (or with null, remove) the reading, with where the phone was.
  final Future<void> Function(Map<String, dynamic> consumer, int? reading, Map<String, dynamic>? location) onSave;
  final Future<void> Function(Map<String, dynamic> consumer, int reading) onPrint;
  /// Print the consumer's current bill (they ask for it between readings).
  final Future<void> Function(Map<String, dynamic> consumer) onPrintBill;
  /// Menu → Display → Show current bill (off by default).
  final bool showCurrentBill;
  /// Follows the phone's position while this screen is open (given in tests).
  final LocationTracker? tracker;

  const ReadingScreen({
    super.key,
    required this.consumers,
    required this.initialIndex,
    required this.readingDate,
    required this.barangayName,
    required this.rates,
    required this.savedReading,
    required this.isSent,
    required this.onSave,
    required this.onPrint,
    required this.onPrintBill,
    this.showCurrentBill = false,
    this.tracker,
  });

  @override
  State<ReadingScreen> createState() => _ReadingScreenState();
}

class _ReadingScreenState extends State<ReadingScreen> with WidgetsBindingObserver {
  late int _index = widget.initialIndex;
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  late final LocationTracker _gps = widget.tracker ?? LocationTracker();

  Map<String, dynamic> get _c => widget.consumers[_index];
  int get _id => _c['id'] as int;
  String get _saved => widget.savedReading(_id)?.toString() ?? '';
  bool get _dirty => _ctrl.text.trim() != _saved;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gps.start();
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the phone's settings, perhaps with the location switched on (or off).
    if (state == AppLifecycleState.resumed) _gps.start(ask: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gps.dispose();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _load() {
    _ctrl.text = _saved;
    _ctrl.selection = TextSelection.collapsed(offset: _ctrl.text.length);
    // Ready to type, unless this consumer already has a saved reading.
    if (_saved.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _focus.requestFocus(); });
    } else {
      _focus.unfocus();
    }
  }

  BillPreview get _bill => BillPreview.compute(
        typed: _ctrl.text,
        previousReading: _c['last_reading'],
        consumerType: (_c['consumer_type'] ?? 'Residential').toString(),
        rates: widget.rates,
        balance: _c['balance'],
        lastConsumption: _c['last_consumption'],
      );

  /// Ask before throwing away a typed reading. true = go ahead.
  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reading not saved'),
        content: Text('The reading ${_ctrl.text.trim().isEmpty ? '(empty)' : _ctrl.text.trim()} for ${_c['name']} is not saved.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Leave without saving', style: TextStyle(color: colors.red))),
          FilledButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
        ],
      ),
    );
    return leave == true;
  }

  Future<void> _go(int delta) async {
    final next = _index + delta;
    if (next < 0 || next >= widget.consumers.length) return;
    if (!await _confirmLeave()) return;
    setState(() => _index = next);
    _load();
  }

  Future<bool> _save() async {
    final bill = _bill;
    if (!bill.canSave) return false;
    setState(() => _busy = true);
    await _gps.start(); // switched off since the screen opened? (asks for the permission if needed)
    final location = await _gps.capture(); // a few seconds at most
    if (!mounted) return false; // left without saving meanwhile
    if (location['status'] == 'off' || location['status'] == 'denied') {
      setState(() => _busy = false);
      await _askForLocation(off: location['status'] == 'off');
      return false;
    }
    await widget.onSave(_c, bill.reading, location);
    if (!mounted) return false;
    setState(() { _busy = false; _ctrl.text = _saved; });
    return true;
  }

  /// Readings are only saved with the phone's location on; the typed reading stays on the screen.
  Future<void> _askForLocation({required bool off}) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(off ? 'Turn on location' : 'Allow location'),
        content: Text(off
            ? 'The reading is not saved yet. Turn on the phone\'s location (GPS), then save again.'
            : 'The reading is not saved yet. Allow this app to use the phone\'s location, then save again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(off ? 'Turn on' : 'Allow')),
        ],
      ),
    );
    if (go == true) await _gps.openSettings();
  }

  Future<void> _saveAndNext() async {
    if (!await _save() || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Saved ${_ctrl.text} for ${_c['name']}'), duration: const Duration(seconds: 2)));
    if (_index + 1 < widget.consumers.length) {
      setState(() => _index++);
      _load();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> _print() async {
    if (_dirty && !await _save()) return;
    final reading = int.tryParse(_saved);
    if (reading == null || !mounted) return;
    _focus.unfocus();
    await widget.onPrint(_c, reading);
  }

  Future<void> _remove() async {
    final sent = widget.isSent(_id);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove reading?'),
        content: Text(sent
            ? 'The reading $_saved for ${_c['name']} was already sent. It will also be removed from the office\'s records once the phone is online.'
            : 'Remove the reading $_saved for ${_c['name']}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.light.red),
            onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.onSave(_c, null, null);
    if (!mounted) return;
    setState(() => _ctrl.clear());
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final bill = _bill;
    final last = _index + 1 >= widget.consumers.length;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) {
          _ctrl.text = _saved; // nothing unsaved left, so the pop goes through
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: colors.bg,
        appBar: AppBar(
          title: Text('${_index + 1} of ${widget.consumers.length}  ·  ${widget.barangayName}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          actions: [
            IconButton(tooltip: 'Previous consumer', onPressed: _index > 0 && !_busy ? () => _go(-1) : null, icon: const Icon(Icons.chevron_left)),
            IconButton(tooltip: 'Next consumer', onPressed: !last && !_busy ? () => _go(1) : null, icon: const Icon(Icons.chevron_right)),
          ],
        ),
        body: ListView(padding: const EdgeInsets.all(12), children: [
          _consumerCard(),
          const SizedBox(height: 10),
          _readingCard(bill),
          const SizedBox(height: 10),
          if (_currentBill != null) ...[_currentBillCard(_currentBill!), const SizedBox(height: 10)],
          _billCard(bill),
          if (_saved.isNotEmpty) ...[
            const SizedBox(height: 4),
            Align(child: TextButton.icon(
              onPressed: _busy ? null : _remove,
              icon: Icon(Icons.delete_outline, size: 18, color: colors.red),
              label: Text('Remove reading', style: TextStyle(color: colors.red)),
            )),
          ],
        ]),
        bottomNavigationBar: SafeArea(child: Container(
          color: colors.card,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(children: [
            Expanded(child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: bill.canSave && !_busy ? _print : null,
              icon: const Icon(Icons.print),
              label: Text(_dirty ? 'Save & Print' : 'Print'),
            )),
            const SizedBox(width: 10),
            Expanded(child: FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: bill.canSave && !_busy ? _saveAndNext : null,
              icon: Icon(last ? Icons.check : Icons.arrow_forward),
              label: Text(_busy ? 'Saving…' : last ? 'Save & Close' : 'Save & Next'),
            )),
          ]),
        )),
      ),
    );
  }

  Widget _card(String title, List<Widget> children) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: colors.card, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title.toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: colors.secondary, letterSpacing: 0.6)),
          const SizedBox(height: 10),
          ...children,
        ]),
      );

  Widget _chip(String text, {Color? bg, Color? fg}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: bg ?? colors.lightBlue, borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: TextStyle(color: fg ?? colors.blue, fontSize: 13, fontWeight: FontWeight.w600)),
      );

  Widget _consumerCard() {
    final type = (_c['consumer_type'] ?? 'Residential').toString();
    final address = (_c['address'] ?? '').toString().trim();
    return _card('Consumer', [
      Text('${_c['name']}', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: colors.text)),
      const SizedBox(height: 4),
      Text('${_c['account_code']}', style: TextStyle(fontSize: 17, color: colors.text, fontWeight: FontWeight.w600, letterSpacing: 0.5)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 6, children: [
        _chip(type, bg: type == 'Residential' ? colors.lightBlue : colors.amberBg, fg: type == 'Residential' ? colors.blue : colors.amber),
        _chip(widget.barangayName, bg: colors.bg, fg: colors.text),
        if (_saved.isNotEmpty) _chip('${widget.isSent(_id) ? 'Sent' : 'Saved'}: $_saved', bg: colors.greenBg, fg: colors.greenText),
      ]),
      if (address.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(address, style: TextStyle(color: colors.secondary, fontSize: 14)),
      ],
    ]);
  }

  /// The bill to print on request; gives way to the new bill while a reading is typed. Not once
  /// the consumer is read today: the reading's own Print
  /// is the current bill then, and the downloaded one may still hold a reading since removed.
  Map? get _currentBill {
    final b = _c['current_bill'];
    return widget.showCurrentBill && b is Map && _saved.isEmpty && _ctrl.text.trim().isEmpty && '${b['reading_date']}' != widget.readingDate ? b : null;
  }

  Widget _currentBillCard(Map b) {
    final due = num.tryParse('${b['amount_due']}') ?? 0;
    return _card('Current bill', [
      Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(due > 0 ? 'P ${money(due)}' : 'Paid',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: due > 0 ? colors.text : colors.greenText)),
          const SizedBox(height: 2),
          Text('${periodText(b['period'])}${due > 0 && b['due_date'] != null ? '  ·  Due ${isoDateText(b['due_date'])}' : ''}',
              style: TextStyle(color: colors.secondary, fontSize: 13)),
        ])),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: _busy ? null : () { _focus.unfocus(); widget.onPrintBill(_c); },
          icon: const Icon(Icons.print, size: 18),
          label: const Text('Print bill'),
        ),
      ]),
    ]);
  }

  Widget _readingCard(BillPreview bill) {
    final prev = _c['last_reading'];
    return _card('Meter reading', [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Previous', style: TextStyle(color: colors.secondary, fontSize: 14)),
          Text(prev == null ? '—' : '$prev', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: colors.text)),
          Text(prev == null ? 'No reading yet' : isoDateText(_c['last_reading_date']), style: TextStyle(color: colors.secondary, fontSize: 13)),
        ])),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Reading date', style: TextStyle(color: colors.secondary, fontSize: 14)),
          const SizedBox(height: 6),
          Text(isoDateText(widget.readingDate), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: colors.text)),
        ])),
      ]),
      const SizedBox(height: 14),
      TextField(
        controller: _ctrl,
        focusNode: _focus,
        readOnly: _busy,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 34, fontWeight: FontWeight.bold, color: colors.text, letterSpacing: 2),
        decoration: InputDecoration(
          labelText: 'New reading',
          floatingLabelBehavior: FloatingLabelBehavior.always,
          filled: true,
          fillColor: bill.error != null ? colors.redBg : colors.lightBlue,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: bill.error != null ? colors.red : Colors.transparent, width: 1.5)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: bill.error != null ? colors.red : colors.blue, width: 2)),
        ),
        onChanged: (_) => setState(() {}),
      ),
      if (bill.error != null) _banner(Icons.error_outline, bill.error!, colors.red, colors.redBg),
      if (bill.warning != null) _banner(Icons.warning_amber_rounded, bill.warning!, colors.amber, colors.amberBg),
      if (bill.note != null) _banner(Icons.info_outline, bill.note!, colors.blue, colors.lightBlue),
      const SizedBox(height: 10),
      ListenableBuilder(listenable: _gps, builder: (context, _) => _locationLine()),
    ]);
  }

  /// Tells the reader that the location goes with the reading, and what is wrong when it can't.
  Widget _locationLine() {
    final accuracy = _gps.accuracy;
    if (_gps.state == GpsState.off || _gps.state == GpsState.denied) {
      final off = _gps.state == GpsState.off;
      return Row(children: [
        Icon(Icons.location_off, size: 18, color: colors.amber),
        const SizedBox(width: 6),
        Expanded(child: Text(
            off ? 'Location is off. Turn it on to save readings.'
                : 'Location is not allowed. Allow it to save readings.',
            style: TextStyle(color: colors.amber, fontSize: 13, fontWeight: FontWeight.w600))),
        TextButton(onPressed: _gps.openSettings, child: Text(off ? 'Turn on' : 'Allow')),
      ]);
    }
    return Row(children: [
      Icon(accuracy == null ? Icons.location_searching : Icons.my_location, size: 18, color: accuracy == null ? colors.secondary : colors.green),
      const SizedBox(width: 6),
      Expanded(child: Text(
          accuracy == null ? 'Finding your location…' : 'Location is saved with the reading (±${accuracy.ceil()} m)',
          style: TextStyle(color: colors.secondary, fontSize: 13))),
    ]);
  }

  Widget _banner(IconData icon, String text, Color fg, Color bg) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: fg, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600))),
        ]),
      );

  Widget _line(String label, String value, {String? sub, bool strong = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(fontSize: strong ? 18 : 16, fontWeight: strong ? FontWeight.bold : FontWeight.w500, color: colors.text)),
            if (sub != null) Text(sub, style: TextStyle(color: colors.secondary, fontSize: 12.5)),
          ])),
          Text(value, style: TextStyle(fontSize: strong ? 24 : 17, fontWeight: strong ? FontWeight.bold : FontWeight.w600, color: color ?? colors.text)),
        ]),
      );

  Widget _billCard(BillPreview bill) {
    final lastUse = _c['last_consumption'];
    final period = _c['last_bill_period'];
    final asOf = DateTime.tryParse('${_c['balance_as_of'] ?? ''}')?.toLocal();
    final asOfText = asOf == null ? null : 'As of ${dateText(asOf)} ${timeText(asOf)}';
    final type = (_c['consumer_type'] ?? 'Residential').toString();
    return _card('Bill', [
      _line('Consumption',
          bill.consumption == null ? '—' : '${bill.consumption} cu.m.',
          sub: lastUse == null ? null : 'Last bill${period == null ? '' : ' ($period)'}: $lastUse cu.m.'),
      _line('Water charge', bill.water == null ? '—' : 'P ${money(bill.water!)}',
          sub: bill.breakdown == null ? '$type rate' : '$type: ${bill.breakdown}'),
      _line('Past due', bill.pastDue == null ? 'not downloaded' : 'P ${money(bill.pastDue!)}',
          sub: bill.pastDue == null ? 'Connect to the internet to get balances' : asOfText,
          color: (bill.pastDue ?? 0) > 0 ? colors.red : null),
      const Divider(height: 18),
      _line('Total amount due', bill.total == null ? '—' : 'P ${money(bill.total!)}', strong: true, color: colors.blue),
      if (dueDateFor(widget.readingDate) != null)
        _line('Due date', dateText(dueDateFor(widget.readingDate)!), sub: 'Pay on or before this date'),
    ]);
  }
}
