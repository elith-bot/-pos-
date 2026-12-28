import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../services/permissions_service.dart';
import '../widgets/sale_receipt_dialog.dart';

const _gamesPath = '/api/sales/games';
const _gameLabels = {'playstation': 'بليستيشن', 'billiards': 'بليارد'};

class TimedGamesScreen extends StatefulWidget {
  const TimedGamesScreen({
    super.key,
    required this.tables,
    required this.onAddToSale,
  });

  final List<Map<String, dynamic>> tables;
  final ValueChanged<Map<String, dynamic>>? onAddToSale;

  @override
  State<TimedGamesScreen> createState() => _TimedGamesScreenState();
}

class _TimedGamesScreenState extends State<TimedGamesScreen> {
  final _clock = Stopwatch();
  late final Timer _timer;
  List<Map<String, dynamic>> _stations = [];
  Map<String, dynamic>? _lastSale;
  String? _error;
  int _revision = 0;
  bool _ready = false;
  bool _reading = false;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (timer.tick % 10 == 0 && !_working) unawaited(_load());
      if (_clock.isRunning &&
          _stations.any((station) {
            final session = station['session'] as Map?;
            return session?['running'] == true;
          })) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  String _message(Object error) =>
      error.toString().replaceFirst('Exception: ', '');

  Future<void> _load({bool afterMutation = false}) async {
    if (_reading && !afterMutation) return;
    final revision = ++_revision;
    setState(() => _reading = true);
    try {
      final response = await ApiService.businessRequest('$_gamesPath/stations');
      if (!mounted || revision != _revision) return;
      setState(() {
        _stations = List<Map<String, dynamic>>.from(
          response['stations'] as List,
        );
        _clock
          ..reset()
          ..start();
        _ready = true;
        _error = null;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _clock.stop();
        _error = _message(error);
      });
    } finally {
      if (mounted && revision == _revision) setState(() => _reading = false);
    }
  }

  Future<void> _mutate(
    String path, {
    String method = 'POST',
    Map<String, dynamic>? body,
  }) async {
    if (_working) return;
    setState(() {
      _working = true;
      _revision++;
    });
    Map<String, dynamic>? result;
    try {
      result = await ApiService.businessRequest(
        '$_gamesPath/$path',
        method: method,
        body: body,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_message(error))));
      }
    }
    if (!mounted) return;
    await _load(afterMutation: true);
    if (!mounted) return;
    setState(() => _working = false);
    if (result?['sale'] case final Map<String, dynamic> sale) {
      setState(() => _lastSale = sale);
      await showDialog<void>(
        context: context,
        builder: (_) => SaleReceiptDialog(
          sale: sale,
          afterCheckout: result?['already_paid'] != true,
        ),
      );
    }
  }

  Future<void> _confirm({
    required String title,
    required String message,
    required String action,
    required String path,
  }) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) await _mutate(path);
  }

  Future<void> _edit([Map<String, dynamic>? station]) async {
    final input = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _StationEditor(station: station),
    );
    if (input == null || !mounted) return;
    await _mutate(
      station == null ? 'stations' : 'stations/${station['id']}',
      method: station == null ? 'POST' : 'PUT',
      body: input,
    );
  }

  Future<void> _start(Map<String, dynamic> station) async {
    final path = 'stations/${station['id']}/start';
    final tables = appPermissions.has('tables.edit')
        ? widget.tables
        : <Map<String, dynamic>>[];
    if (tables.isEmpty) {
      await _mutate(path);
      return;
    }
    var tableId = 0;
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('بدء جلسة ${station['name']}'),
        content: DropdownButtonFormField<int>(
          initialValue: 0,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'لحساب'),
          items: [
            const DropdownMenuItem(value: 0, child: Text('بيع مباشر')),
            for (final table in tables)
              DropdownMenuItem(
                value: table['id'] as int,
                child: Text('${table['name']}'),
              ),
          ],
          onChanged: (value) => tableId = value ?? 0,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, tableId),
            child: const Text('ابدأ'),
          ),
        ],
      ),
    );
    if (selected != null && mounted) {
      await _mutate(path, body: {'table_id': selected == 0 ? null : selected});
    }
  }

  Widget _stationCard(Map<String, dynamic> station) {
    final session = station['session'] as Map<String, dynamic>?;
    final running = session?['running'] == true;
    final elapsed = session == null
        ? 0
        : (session['seconds'] as int) +
              (running ? _clock.elapsed.inSeconds : 0);
    final clock = [
      elapsed ~/ 3600,
      elapsed ~/ 60 % 60,
      elapsed % 60,
    ].map((part) => part.toString().padLeft(2, '0')).join(':');
    final minutes = elapsed == 0 ? 1 : (elapsed + 59) ~/ 60;
    final amount = session == null
        ? 0
        : running
        ? ((session['hourly_rate'] as int) * minutes + 30) ~/ 60
        : session['amount'] as int;
    final canManage = appPermissions.has('games.manage');
    final enabled = !_working && _error == null;
    final sessionPath = 'sessions/${session?['id']}';
    final tableId = session?['table_id'];
    final table = widget.tables
        .where((table) => table['id'] == tableId)
        .firstOrNull;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  station['game'] == 'billiards'
                      ? Icons.sports_rounded
                      : Icons.sports_esports,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${station['name']}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (session == null && canManage)
                  IconButton(
                    tooltip: 'تعديل المحطة',
                    onPressed: enabled ? () => _edit(station) : null,
                    icon: const Icon(Icons.edit_outlined),
                  ),
              ],
            ),
            Text(
              '${_gameLabels[station['game']]} • ${station['hourly_rate']} د.ع / ساعة',
            ),
            const SizedBox(height: 8),
            Text(
              session == null
                  ? 'متاحة'
                  : running
                  ? 'قيد اللعب'
                  : 'بانتظار الدفع',
            ),
            if (session != null) ...[
              Text(
                tableId == null
                    ? 'بيع مباشر'
                    : 'تُحسب على ${table?['name'] ?? 'الطاولة $tableId'}',
              ),
              Text(
                clock,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              Text(
                '${running ? 'المبلغ الحالي' : 'المبلغ المستحق'}  $amount د.ع',
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (session == null)
                  FilledButton.icon(
                    onPressed: enabled ? () => _start(station) : null,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('بدء الجلسة'),
                  )
                else if (running)
                  FilledButton.icon(
                    onPressed: enabled
                        ? () => _mutate('$sessionPath/stop')
                        : null,
                    icon: const Icon(Icons.stop),
                    label: const Text('إنهاء الوقت'),
                  )
                else if (tableId == null) ...[
                  FilledButton.icon(
                    onPressed: enabled
                        ? () => _confirm(
                            title: 'تسديد جلسة ${station['name']}',
                            message:
                                  'المبلغ المستلم نقداً $amount د.ع.',
                            action: 'تأكيد الدفع',
                            path: '$sessionPath/pay',
                          )
                        : null,
                    icon: const Icon(Icons.payments_outlined),
                    label: const Text('تسديد وطباعة وصل'),
                  ),
                  if (widget.onAddToSale case final add?)
                    OutlinedButton(
                      onPressed: enabled ? () => add(session) : null,
                      child: const Text('إضافة لسلة البيع'),
                    ),
                ],
                if (session != null && canManage)
                  TextButton(
                    onPressed: enabled
                        ? () => _confirm(
                            title: 'إلغاء جلسة ${station['name']}؟',
                            message: 'تعود المحطة متاحة ويُلغى المبلغ المستحق.',
                            action: 'إلغاء الجلسة',
                            path: '$sessionPath/cancel',
                          )
                        : null,
                    child: const Text('إلغاء'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, space) {
        final columns = space.maxWidth >= 1050
            ? 3
            : space.maxWidth >= 680
            ? 2
            : 1;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (appPermissions.has('games.manage'))
                  FilledButton.icon(
                    onPressed: _working || !_ready || _error != null
                        ? null
                        : () => _edit(),
                    icon: const Icon(Icons.add),
                    label: const Text('إضافة محطة'),
                  ),
                IconButton(
                  tooltip: 'تحديث المحطات',
                  onPressed: _reading || _working ? null : () => _load(),
                  icon: const Icon(Icons.refresh),
                ),
                if (_lastSale case final sale?)
                  TextButton.icon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => SaleReceiptDialog(sale: sale),
                    ),
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: const Text('آخر وصل جلسة'),
                  ),
              ],
            ),
            if (_working || (_reading && !_ready))
              const LinearProgressIndicator(),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_ready && _stations.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('بعد ماكو محطات بليستيشن أو بليارد مضافة.'),
              ),
            Wrap(
              children: [
                for (final station in _stations)
                  SizedBox(
                    width: (space.maxWidth - 32) / columns,
                    child: _stationCard(station),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _StationEditor extends StatefulWidget {
  const _StationEditor({required this.station});

  final Map<String, dynamic>? station;

  @override
  State<_StationEditor> createState() => _StationEditorState();
}

class _StationEditorState extends State<_StationEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.station?['name'] as String?,
  );
  late final _rate = TextEditingController(
    text: widget.station?['hourly_rate']?.toString(),
  );
  late String _game = (widget.station?['game'] as String?) ?? 'playstation';

  @override
  void dispose() {
    _name.dispose();
    _rate.dispose();
    super.dispose();
  }

  int? _hourlyRate(String text) {
    final digits = text.trim().replaceAllMapped(RegExp('[٠-٩۰-۹]'), (match) {
      final code = match[0]!.codeUnitAt(0);
      return (code >= 0x6f0 ? code - 0x6f0 : code - 0x660).toString();
    });
    return int.tryParse(digits);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.station == null ? 'إضافة محطة' : 'تعديل المحطة'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'اسم الجهاز أو الطاولة',
              ),
              maxLength: 50,
              validator: (name) =>
                  name!.trim().isEmpty ? 'أدخل اسم المحطة' : null,
            ),
            DropdownButtonFormField<String>(
              initialValue: _game,
              decoration: const InputDecoration(labelText: 'نوع اللعب'),
              items: [
                for (final entry in _gameLabels.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: (game) => setState(() => _game = game!),
            ),
            TextFormField(
              controller: _rate,
              decoration: const InputDecoration(
                labelText: 'سعر الساعة بالدينار',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[0-9٠-٩۰-۹]')),
              ],
              validator: (text) {
                final rate = _hourlyRate(text!);
                return rate == null || rate < 60 || rate > 100000000
                    ? 'أدخل سعراً من 60 إلى 100,000,000 د.ع'
                    : null;
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('رجوع'),
      ),
      FilledButton(
        onPressed: () {
          if (!_form.currentState!.validate()) return;
          Navigator.pop(context, {
            'name': _name.text.trim(),
            'game': _game,
            'hourly_rate': _hourlyRate(_rate.text),
          });
        },
        child: const Text('حفظ'),
      ),
    ],
  );
}
