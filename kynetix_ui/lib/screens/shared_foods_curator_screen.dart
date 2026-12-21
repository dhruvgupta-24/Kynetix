import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/app_theme.dart';
import '../services/internal/net_timeouts.dart';
import '../ui/k_toast.dart';

/// One entry of the global food list as a curator sees it.
class CuratedFood {
  final String key;
  final String unit;
  final String name;
  final double kcal;
  final double protein;
  final double? carbs;
  final double? fat;
  final double? fiber;
  final DateTime? createdAt;
  final bool byCurator;

  const CuratedFood({
    required this.key,
    required this.unit,
    required this.name,
    required this.kcal,
    required this.protein,
    this.carbs,
    this.fat,
    this.fiber,
    this.createdAt,
    this.byCurator = false,
  });

  static double? _num(Object? v) => v is num ? v.toDouble() : null;

  static CuratedFood? fromRow(Map<String, dynamic> j) {
    final key = j['food_key'], unit = j['unit'], name = j['name'];
    final kcal = _num(j['kcal']), protein = _num(j['protein']);
    if (key is! String || unit is! String || name is! String || kcal == null || protein == null) return null;
    return CuratedFood(
      key: key,
      unit: unit,
      name: name,
      kcal: kcal,
      protein: protein,
      carbs: _num(j['carbs']),
      fat: _num(j['fat']),
      fiber: _num(j['fiber']),
      createdAt: DateTime.tryParse(j['created_at']?.toString() ?? ''),
      byCurator: j['by_curator'] == true,
    );
  }
}

/// The curator's calls on the global food list (shared_foods). The server
/// checks the caller is a curator; anyone else gets an error.
class SharedFoodCurator {
  SharedFoodCurator._();

  static SupabaseClient get _db => Supabase.instance.client;

  static Future<List<CuratedFood>> search(String query) async {
    final rows = await _db
        .rpc('curator_shared_foods', params: {'p_query': query.trim(), 'p_limit': 60})
        .within(NetTimeouts.sync, 'shared food search');
    return [
      for (final r in (rows as List? ?? const []))
        if (r is Map<String, dynamic>) ?CuratedFood.fromRow(r),
    ];
  }

  /// Puts [f]'s numbers on the list (a new food, or a correction).
  static Future<void> save(CuratedFood f) => _db.rpc('curator_set_shared_food', params: {
        'p_name': f.name,
        'p_unit': f.unit,
        'p_kcal': f.kcal,
        'p_protein': f.protein,
        'p_carbs': f.carbs,
        'p_fat': f.fat,
        'p_fiber': f.fiber,
      }).within(NetTimeouts.sync, 'shared food save');

  static Future<void> remove(CuratedFood f) => _db
      .rpc('curator_delete_shared_food', params: {'p_key': f.key, 'p_unit': f.unit})
      .within(NetTimeouts.sync, 'shared food remove');
}

/// Curators only: look up a food on the global list, correct its numbers or
/// take it off. Corrections become the food's numbers for everyone.
class SharedFoodsCuratorScreen extends StatefulWidget {
  const SharedFoodsCuratorScreen({super.key});

  @override
  State<SharedFoodsCuratorScreen> createState() => _SharedFoodsCuratorScreenState();
}

class _SharedFoodsCuratorScreenState extends State<SharedFoodsCuratorScreen> {
  final _query = TextEditingController();
  Timer? _debounce;
  List<CuratedFood>? _foods;
  bool _failed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() => _failed = false);
    try {
      final foods = await SharedFoodCurator.search(_query.text);
      if (!mounted || request != _request) return;
      setState(() => _foods = foods);
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() => _failed = true);
    }
  }

  void _onQuery(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _load);
  }

  Future<void> _edit(CuratedFood? food) async {
    final saved = await showKSheet<CuratedFood>(
      context: context,
      builder: (_) => _FoodEditor(food: food),
    );
    if (saved == null || !mounted) return;
    try {
      await SharedFoodCurator.save(saved);
      if (!mounted) return;
      KHaptics.commit();
      showKToast(context, 'Saved ${saved.name} for everyone.');
      _load();
    } catch (_) {
      if (mounted) showKToast(context, "Couldn't save. Check your connection and try again.", kind: KToastKind.error);
    }
  }

  Future<void> _remove(CuratedFood food) async {
    try {
      await SharedFoodCurator.remove(food);
    } catch (_) {
      if (mounted) showKToast(context, "Couldn't remove it. Try again.", kind: KToastKind.error);
      return;
    }
    if (!mounted) return;
    KHaptics.commit();
    setState(() => _foods = [...?_foods]..remove(food));
    showKToast(
      context,
      'Took ${food.name} off the list.',
      actionLabel: 'Undo',
      onAction: () async {
        try {
          await SharedFoodCurator.save(food);
        } catch (_) {}
        if (mounted) _load();
      },
    ).ignore();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final foods = _foods;
    final Widget list;
    if (foods == null && !_failed) {
      list = const Center(child: KSpinner(size: 22));
    } else if (foods == null || (_failed && foods.isEmpty)) {
      list = _Message(
        title: "Couldn't load the list.",
        body: 'Check your connection, then try again.',
        action: 'Try again',
        onAction: _load,
      );
    } else if (foods.isEmpty) {
      list = _Message(
        title: _query.text.trim().isEmpty ? 'The list is empty.' : 'No food matches "${_query.text.trim()}".',
        body: 'Add a food with its numbers per unit.',
        action: 'Add a food',
        onAction: () => _edit(null),
      );
    } else {
      list = ListView.separated(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, KSpacing.xxxl + bottom),
        itemCount: foods.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: KColor.divider),
        itemBuilder: (context, i) => _FoodRow(
          food: foods[i],
          onTap: () => _edit(foods[i]),
          onRemove: () => _remove(foods[i]),
        ),
      );
    }

    return KPage(
      tone: KTone.neutral,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text('Shared food list', style: KText.h2),
        actions: [
          IconButton(
            tooltip: 'Add a food',
            icon: Icon(Icons.add_rounded, color: KColor.textPrimary),
            onPressed: () => _edit(null),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, KSpacing.xs),
            child: TextField(
              controller: _query,
              onChanged: _onQuery,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _load(),
              decoration: const InputDecoration(
                hintText: 'Search a food',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(child: list),
        ],
      ),
    );
  }
}

String _n(double? v) {
  if (v == null) return '';
  final r = (v * 100).round() / 100;
  return r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();
}

class _FoodRow extends StatelessWidget {
  final CuratedFood food;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _FoodRow({required this.food, required this.onTap, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final per = food.unit == 'g' || food.unit == 'ml' ? 'per 100 ${food.unit}' : 'per ${food.unit}';
    final scale = food.unit == 'g' || food.unit == 'ml' ? 100.0 : 1.0;
    final numbers = '${_n(food.kcal * scale)} kcal, ${_n(food.protein * scale)} g protein $per';
    // The row's own node (label + tap) covers the text only, so the remove
    // button keeps its own node: a row-wide excludeSemantics used to hide it
    // from TalkBack, and dropped the row's tap action too.
    return InkWell(
      onTap: onTap,
      excludeFromSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                container: true,
                button: true,
                label: '${food.name}, $numbers. Opens the editor',
                onTap: onTap,
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: KSpacing.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(food.name, style: KText.bodyMedium.copyWith(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        food.byCurator ? '$numbers · set by a curator' : numbers,
                        style: KText.caption.copyWith(
                          color: KColor.textMuted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Take ${food.name} off the list',
              icon: Icon(Icons.remove_circle_outline_rounded, color: KColor.textMuted),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final String title;
  final String body;
  final String action;
  final VoidCallback onAction;

  const _Message({required this.title, required this.body, required this.action, required this.onAction});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(KSpacing.p, 96, KSpacing.p, KSpacing.xxxl),
      children: [
        Text(title, textAlign: TextAlign.center, style: KText.h3),
        const SizedBox(height: KSpacing.xs),
        Text(body, textAlign: TextAlign.center, style: KText.caption.copyWith(color: KColor.textMuted)),
        const SizedBox(height: KSpacing.md),
        Center(child: TextButton(onPressed: onAction, child: Text(action))),
      ],
    );
  }
}

/// Edits one food's numbers per unit (a new food when [food] is null).
class _FoodEditor extends StatefulWidget {
  final CuratedFood? food;
  const _FoodEditor({this.food});

  @override
  State<_FoodEditor> createState() => _FoodEditorState();
}

class _FoodEditorState extends State<_FoodEditor> {
  late final _name = TextEditingController(text: widget.food?.name ?? '');
  late final _unit = TextEditingController(text: widget.food?.unit ?? 'serving');
  late final _kcal = TextEditingController(text: _n(widget.food?.kcal));
  late final _protein = TextEditingController(text: _n(widget.food?.protein));
  late final _carbs = TextEditingController(text: _n(widget.food?.carbs));
  late final _fat = TextEditingController(text: _n(widget.food?.fat));
  late final _fiber = TextEditingController(text: _n(widget.food?.fiber));
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _unit, _kcal, _protein, _carbs, _fat, _fiber]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    double? v(TextEditingController c) => double.tryParse(c.text.trim());
    final name = _name.text.trim(), unit = _unit.text.trim();
    final kcal = v(_kcal), protein = v(_protein);
    if (name.length < 2 || unit.isEmpty || kcal == null || kcal <= 0 || protein == null || protein < 0) {
      setState(() => _error = 'Name, unit, calories and protein are needed.');
      return;
    }
    Navigator.of(context).pop(CuratedFood(
      key: widget.food?.key ?? '',
      unit: unit,
      name: name,
      kcal: kcal,
      protein: protein,
      carbs: v(_carbs),
      fat: v(_fat),
      fiber: v(_fiber),
    ));
  }

  Widget _field(String label, TextEditingController c, {bool number = true, bool enabled = true}) {
    return TextField(
      controller: c,
      enabled: enabled,
      textInputAction: TextInputAction.next,
      keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
      inputFormatters: number ? [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*'))] : null,
      decoration: InputDecoration(labelText: label),
    );
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.food != null;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, KSpacing.lg + inset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(existing ? 'Correct ${widget.food!.name}' : 'Add a food', style: KText.h2),
            const SizedBox(height: KSpacing.xs),
            Text(
              'Numbers per unit (per 1 g or 1 ml for grams and ml). They become this food\'s numbers for everyone.',
              style: KText.caption.copyWith(color: KColor.textMuted),
            ),
            const SizedBox(height: KSpacing.md),
            _field('Food name', _name, number: false, enabled: !existing),
            const SizedBox(height: KSpacing.sm),
            _field('Unit (serving, piece, g, ml, katori...)', _unit, number: false, enabled: !existing),
            const SizedBox(height: KSpacing.sm),
            Row(children: [
              Expanded(child: _field('Calories', _kcal)),
              const SizedBox(width: KSpacing.sm),
              Expanded(child: _field('Protein (g)', _protein)),
            ]),
            const SizedBox(height: KSpacing.sm),
            Row(children: [
              Expanded(child: _field('Carbs (g)', _carbs)),
              const SizedBox(width: KSpacing.sm),
              Expanded(child: _field('Fat (g)', _fat)),
              const SizedBox(width: KSpacing.sm),
              Expanded(child: _field('Fiber (g)', _fiber)),
            ]),
            if (_error != null) ...[
              const SizedBox(height: KSpacing.sm),
              Semantics(
                liveRegion: true,
                child: Text(_error!, style: KText.caption.copyWith(color: KColor.danger)),
              ),
            ],
            const SizedBox(height: KSpacing.lg),
            KButton(label: existing ? 'Save correction' : 'Add to the list', onTap: _save),
          ],
        ),
      ),
    );
  }
}
