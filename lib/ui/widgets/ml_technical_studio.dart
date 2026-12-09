import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../data/parking_forecast.dart';

/// Dark telemetry & 3D technical visualization studio for QPark's real ML models
/// (OLS Linear Regression + Logistic Regression). Pure presentation layer; zero math changes.
class MlTechnicalStudio extends StatefulWidget {
  const MlTechnicalStudio({
    super.key,
    required this.forecast,
    this.locationName,
  });
  final ParkingForecast forecast;
  final String? locationName;

  @override
  State<MlTechnicalStudio> createState() => _MlTechnicalStudioState();
}

class _MlTechnicalStudioState extends State<MlTechnicalStudio> {
  double _yawDeg = 28;
  double _pitchDeg = 32;
  bool _showLogisticWeights = false;

  static const _bg = Color(0xFF0B1220);
  static const _panel = Color(0xFF111B2E);
  static const _border = Color(0xFF1E2D47);
  static const _emerald = Color(0xFF10B981);
  static const _cyan = Color(0xFF38BDF8);
  static const _violet = Color(0xFFA78BFA);
  static const _amber = Color(0xFFF59E0B);
  static const _rose = Color(0xFFF43F5E);
  static const _ink = Color(0xFFE2E8F0);
  static const _muted = Color(0xFF94A3B8);

  TextStyle _mono(double size, {Color color = _ink, FontWeight weight = FontWeight.w600}) =>
      TextStyle(
        fontSize: size,
        color: color,
        fontWeight: weight,
        letterSpacing: 0.35,
        fontFeatures: const [FontFeature.tabularFigures()],
        height: 1.25,
      );

  Widget _badge(String text, Color accent) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: accent.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: accent.withValues(alpha: 0.45)),
    ),
    child: Text(text, style: _mono(10.5, color: accent, weight: FontWeight.w700)),
  );

  Widget _subPanel(String tag, String title, Widget child) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: _panel,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: _border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: _emerald,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                '$tag · $title',
                style: _mono(11, color: _cyan, weight: FontWeight.w700),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        child,
      ],
    ),
  );

  Widget _legendDot(String text, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      const SizedBox(width: 5),
      Text(text, style: _mono(10, color: color)),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final fontFamily = DefaultTextStyle.of(context).style.fontFamily;
    final f = widget.forecast;
    final tm = f.testMetrics;
    final vm = f.validationMetrics;
    final totalSplit = (f.trainCount + f.validationCount + f.testCount).clamp(1, 1 << 30);
    final linearPass = f.predicted != null;
    final logisticPass = f.probability != null;

    final tp = (tm['tp'] ?? 0).round();
    final fp = (tm['fp'] ?? 0).round();
    final fn = (tm['fn'] ?? 0).round();
    final tn = (tm['tn'] ?? 0).round();
    final prec = tm['precision'] ?? 0;
    final rec = tm['recall'] ?? 0;
    final f1 = (prec + rec) == 0 ? 0.0 : (2 * prec * rec) / (prec + rec);

    final activeWeights = _showLogisticWeights && f.logisticFeatureWeights.isNotEmpty
        ? f.logisticFeatureWeights
        : f.olsFeatureWeights;

    return Container(
      key: const Key('ml-technical-studio'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _bg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _border, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.22),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. ML TELEMETRY CONSOLE HEADER
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: linearPass || logisticPass ? _emerald : _amber,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: (linearPass || logisticPass ? _emerald : _amber)
                              .withValues(alpha: 0.7),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'QPARK ML TELEMETRY STUDIO',
                      style: _mono(12.5, color: _ink, weight: FontWeight.w800),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              _badge('OLS GRAM-SCHMIDT', _emerald),
              _badge('LOGISTIC GD · 800 EP', _cyan),
              _badge('N=${f.samples} SAMPLES', _violet),
              if (widget.locationName != null &&
                  widget.locationName!.isNotEmpty)
                _badge('SCOPE: ${widget.locationName!.toUpperCase()}', _amber),
            ],
          ),
          const SizedBox(height: 12),

          // Chronological Split Pipeline Bar
          if (f.trainCount > 0) ...[
            Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(
                  'CHRONOLOGICAL SPLIT (ANTI-LEAKAGE)',
                  style: _mono(10, color: _muted),
                ),
                Text(
                  '${f.trainCount} / ${f.validationCount} / ${f.testCount}',
                  style: _mono(10, color: _ink),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 10,
                child: Row(
                  children: [
                    Expanded(
                      flex: math.max(1, (f.trainCount * 100 ~/ totalSplit)),
                      child: Container(color: _emerald),
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      flex: math.max(1, (f.validationCount * 100 ~/ totalSplit)),
                      child: Container(color: _cyan),
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      flex: math.max(1, (f.testCount * 100 ~/ totalSplit)),
                      child: Container(color: _violet),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                _legendDot('TRAIN 60% (${f.trainCount})', _emerald),
                _legendDot('VAL 20% (${f.validationCount})', _cyan),
                _legendDot('TEST 20% (${f.testCount})', _violet),
              ],
            ),
            const SizedBox(height: 14),
          ],

          // Telemetry Metrics Comparison Strip
          if (tm.isNotEmpty) ...[
            _metricsTable(vm, tm, linearPass, logisticPass, f1),
            const SizedBox(height: 14),
          ],

          // 2. INTERACTIVE 3D ISOMETRIC OCCUPANCY SURFACE (7 DAYS x 8 TIME BLOCKS)
          _subPanel(
            '3D MATRIX',
            'ISOMETRIC OCCUPANCY TOPOGRAPHY (7 HARI × BLOK JAM WIB)',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 245,
                  child: CustomPaint(
                    key: const Key('ml-3d-surface'),
                    painter: _Isometric3DSurfacePainter(
                      grid: f.surfaceGrid,
                      yawRad: _yawDeg * math.pi / 180,
                      pitchRad: _pitchDeg * math.pi / 180,
                      fontFamily: fontFamily,
                    ),
                    size: Size.infinite,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    _legendDot('<50% AMAN', _emerald),
                    _legendDot('50–79% RAMAI', _amber),
                    _legendDot('>=80% KRITIS', _rose),
                  ],
                ),
                const SizedBox(height: 6),
                LayoutBuilder(
                  builder: (context, c) {
                    final sliders = [
                      _sliderControl(
                        label: 'ROTASI 3D (${_yawDeg.round()}°)',
                        value: _yawDeg,
                        min: -35,
                        max: 45,
                        onChanged: (v) => setState(() => _yawDeg = v),
                      ),
                      _sliderControl(
                        label: 'ELEVASI (${_pitchDeg.round()}°)',
                        value: _pitchDeg,
                        min: 18,
                        max: 52,
                        onChanged: (v) => setState(() => _pitchDeg = v),
                      ),
                    ];
                    if (c.maxWidth >= 520) {
                      return Row(
                        children: [
                          Expanded(child: sliders[0]),
                          const SizedBox(width: 14),
                          Expanded(child: sliders[1]),
                        ],
                      );
                    }
                    return Column(children: sliders);
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 3 & 4. SCATTER PLOT + CONFUSION MATRIX / GAUGE (Responsive 2-column on wide)
          LayoutBuilder(
            builder: (context, constraints) {
              final scatterCard = _subPanel(
                'OLS REGRESSION',
                'ACTUAL (y) vs PREDICTED (ŷ) · TEST SPLIT',
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 205,
                      child: f.testPairs.isEmpty
                          ? Center(
                              child: Text(
                                'MENUNGGU DATA UJI...',
                                style: _mono(11, color: _muted),
                              ),
                            )
                          : CustomPaint(
                              key: const Key('ml-scatter-plot'),
                              painter: _ActualVsPredictedPainter(
                                pairs: f.testPairs,
                                capacity: f.capacity,
                                mae: tm['mae'] ?? 0,
                                liveCurrent: f.current.toDouble(),
                                livePredicted: f.predicted,
                                fontFamily: fontFamily,
                              ),
                              size: Size.infinite,
                            ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        _legendDot('TEST SAMPLE (n=${f.testPairs.length})', _cyan),
                        _legendDot('IDEAL y=ŷ', _emerald),
                        if (tm['mae'] != null)
                          _legendDot('BAND +-MAE (${tm['mae']!.toStringAsFixed(2)})', _muted),
                      ],
                    ),
                  ],
                ),
              );

              final logisticCard = _subPanel(
                'LOGISTIC CLASSIFIER',
                'SIGMOID GAUGE & 2×2 CONFUSION MATRIX (≥80%)',
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 118,
                      child: CustomPaint(
                        key: const Key('ml-sigmoid-gauge'),
                        painter: _SigmoidGaugePainter(
                          probability: f.probability,
                          thresholdCount: (f.capacity * 0.8).ceil(),
                          fontFamily: fontFamily,
                        ),
                        size: Size.infinite,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (tm.containsKey('tp'))
                      _confusionMatrix(tp: tp, fp: fp, fn: fn, tn: tn)
                    else
                      Text(
                        'MATRIX BELUM TERSEDIA (KELAS POSITIF < 10)',
                        style: _mono(10.5, color: _amber),
                        textAlign: TextAlign.center,
                      ),
                  ],
                ),
              );

              if (constraints.maxWidth >= 700) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: scatterCard),
                    const SizedBox(width: 14),
                    Expanded(child: logisticCard),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  scatterCard,
                  const SizedBox(height: 14),
                  logisticCard,
                ],
              );
            },
          ),

          // 5. FEATURE WEIGHTS TELEMETRY (11 ENGINEERED FEATURES)
          if (activeWeights.isNotEmpty) ...[
            const SizedBox(height: 14),
            _subPanel(
              'FEATURE VECTOR',
              'KOEFISIEN STANDAR 11 FITUR (${_showLogisticWeights ? "LOGISTIC β" : "OLS β"})',
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (f.logisticFeatureWeights.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _modeChip(
                            'OLS Linear (β)',
                            !_showLogisticWeights,
                            () => setState(() => _showLogisticWeights = false),
                          ),
                          _modeChip(
                            'Logistic Sigmoid (w)',
                            _showLogisticWeights,
                            () => setState(() => _showLogisticWeights = true),
                          ),
                        ],
                      ),
                    ),
                  _featureWeightsChart(activeWeights),
                ],
              ),
            ),
          ],

          // 6. DATA PROVENANCE & MODEL SELECTION RATIONALE (Academic Transparency)
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _panel,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'PROVENANCE & MODEL RATIONALE',
                  style: _mono(10, color: _amber, weight: FontWeight.w800),
                ),
                const SizedBox(height: 5),
                Text(
                  '• Live Pipeline: Dilatih ulang otomatis dari riwayat lokasi aktif (termasuk transaksi live baru) dengan chronological split 60/20/20 anti-leakage. Data simulasi/seed hanya memvalidasi pipeline, bukan akurasi lapangan nyata.',
                  style: _mono(9.8, color: _muted, weight: FontWeight.w500),
                ),
                const SizedBox(height: 4),
                Text(
                  '• Alasan OLS + Logistic: Inferensi <50ms di klien tanpa GPU, bobot 11 fitur mudah diinterpretasi, dan stabil terhadap overfitting pada dataset ratusan–ribuan sampel. Gemini hanya menjelaskan hasil, tidak menghitung angka.',
                  style: _mono(9.8, color: _muted, weight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeChip(String label, bool active, VoidCallback onTap) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: active ? _emerald.withValues(alpha: 0.2) : _bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: active ? _emerald : _border),
      ),
      child: Text(
        label,
        style: _mono(10.5, color: active ? _emerald : _muted, weight: FontWeight.w700),
      ),
    ),
  );

  Widget _sliderControl({
    required String label,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) => Row(
    children: [
      SizedBox(
        width: 118,
        child: Text(label, style: _mono(10, color: _muted)),
      ),
      Expanded(
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: _emerald,
            inactiveTrackColor: _border,
            thumbColor: _cyan,
            overlayColor: _cyan.withValues(alpha: 0.2),
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
          ),
          child: Slider(value: value, min: min, max: max, onChanged: onChanged),
        ),
      ),
    ],
  );

  Widget _metricsTable(
    Map<String, double> vm,
    Map<String, double> tm,
    bool linearPass,
    bool logisticPass,
    double f1,
  ) {
    Widget cell(String text, {Color color = _ink, bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Text(
        text,
        style: _mono(10.5, color: color, weight: bold ? FontWeight.w800 : FontWeight.w600),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: _panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _border),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: const TableBorder(
            horizontalInside: BorderSide(color: _border, width: 0.8),
          ),
          children: [
            TableRow(
              decoration: BoxDecoration(color: _bg.withValues(alpha: 0.6)),
              children: [
                cell('MODEL', color: _muted, bold: true),
                cell('VAL', color: _muted, bold: true),
                cell('TEST', color: _muted, bold: true),
                cell('BASELINE', color: _muted, bold: true),
                cell('EXTRA', color: _muted, bold: true),
                cell('GATE', color: _muted, bold: true),
              ],
            ),
            TableRow(
              children: [
                cell('OLS Linear (MAE)', color: _ink, bold: true),
                cell((vm['mae'] ?? 0).toStringAsFixed(2), color: _cyan),
                cell((tm['mae'] ?? 0).toStringAsFixed(2), color: _emerald, bold: true),
                cell((tm['baseline_mae'] ?? 0).toStringAsFixed(2), color: _muted),
                cell('RMSE ${(tm['rmse'] ?? 0).toStringAsFixed(2)}', color: _ink),
                cell(
                  linearPass ? 'PASS' : 'HOLD',
                  color: linearPass ? _emerald : _amber,
                  bold: true,
                ),
              ],
            ),
            if (tm.containsKey('brier'))
              TableRow(
                children: [
                  cell('Logistic (Brier)', color: _ink, bold: true),
                  cell((vm['brier'] ?? 0).toStringAsFixed(3), color: _cyan),
                  cell((tm['brier'] ?? 0).toStringAsFixed(3), color: _emerald, bold: true),
                  cell((tm['baseline_brier'] ?? 0).toStringAsFixed(3), color: _muted),
                  cell(
                    'P ${(tm['precision']! * 100).round()}% · R ${(tm['recall']! * 100).round()}% · F1 ${(f1 * 100).round()}%',
                    color: _ink,
                  ),
                  cell(
                    logisticPass ? 'PASS' : 'HOLD',
                    color: logisticPass ? _emerald : _amber,
                    bold: true,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _confusionMatrix({
    required int tp,
    required int fp,
    required int fn,
    required int tn,
  }) {
    final total = math.max(1, tp + fp + fn + tn);
    Widget box(String code, String sub, int value, Color color) {
      final ratio = (value / total).clamp(0.0, 1.0);
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10 + ratio * 0.28),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Column(
          children: [
            Text(code, style: _mono(9.5, color: color, weight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text('$value', style: _mono(16, color: _ink, weight: FontWeight.w800)),
            Text(sub, style: _mono(9, color: _muted)),
          ],
        ),
      );
    }

    return Column(
      children: [
        Row(
          children: [
            Expanded(child: box('TP (BENAR PENUH)', 'Act≥80 · Pred≥80', tp, _emerald)),
            const SizedBox(width: 8),
            Expanded(child: box('FP (ALARM PALSU)', 'Act<80 · Pred≥80', fp, _amber)),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: box('FN (TERLEWAT)', 'Act≥80 · Pred<80', fn, _rose)),
            const SizedBox(width: 8),
            Expanded(child: box('TN (BENAR AMAN)', 'Act<80 · Pred<80', tn, _cyan)),
          ],
        ),
      ],
    );
  }

  Widget _featureWeightsChart(List<double> weights) {
    final maxAbs = weights.fold<double>(
      0.01,
      (acc, v) => math.max(acc, v.abs()),
    );
    final entries = List.generate(
      math.min(weights.length, ParkingForecast.featureNames.length),
      (i) => (ParkingForecast.featureNames[i], weights[i]),
    )..sort((a, b) => b.$2.abs().compareTo(a.$2.abs()));

    return Column(
      children: entries.map((e) {
        final frac = (e.$2.abs() / maxAbs).clamp(0.0, 1.0);
        final pos = e.$2 >= 0;
        final color = pos ? _emerald : _rose;
        return Padding(
          padding: const EdgeInsets.only(bottom: 7),
          child: Row(
            children: [
              SizedBox(
                width: 102,
                child: Text(
                  e.$1,
                  style: _mono(10, color: _ink),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Stack(
                  children: [
                    Container(
                      height: 10,
                      decoration: BoxDecoration(
                        color: _bg,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                    FractionallySizedBox(
                      widthFactor: math.max(0.03, frac),
                      child: Container(
                        height: 10,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [color.withValues(alpha: 0.55), color],
                          ),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 52,
                child: Text(
                  '${pos ? '+' : ''}${e.$2.toStringAsFixed(2)}',
                  textAlign: TextAlign.right,
                  style: _mono(10, color: color, weight: FontWeight.w700),
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }
}

/// True 3D isometric prism renderer for 7 days × 8 WIB time blocks.
class _Isometric3DSurfacePainter extends CustomPainter {
  _Isometric3DSurfacePainter({
    required this.grid,
    required this.yawRad,
    required this.pitchRad,
    this.fontFamily,
  });

  final List<List<double>> grid;
  final double yawRad;
  final double pitchRad;
  final String? fontFamily;

  static const _days = ['Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min'];
  static const _hours = ['00', '03', '06', '09', '12', '15', '18', '21'];

  Color _colorForRatio(double r) {
    if (r >= 0.80) return const Color(0xFFF43F5E);
    if (r >= 0.50) return const Color(0xFFF59E0B);
    return const Color(0xFF10B981);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rows = grid.length; // 7 days
    final cols = grid.isEmpty ? 0 : grid.first.length; // 8 time blocks
    if (rows == 0 || cols == 0) return;

    final scale = math.min(size.width / 11.8, size.height / 7.8);
    final cx = size.width * 0.50;
    final cy = size.height * 0.66;
    final cosY = math.cos(yawRad);
    final sinY = math.sin(yawRad);
    final sinP = math.sin(pitchRad);
    final cosP = math.cos(pitchRad);

    Offset project(double x, double y, double z) {
      // Center grid around origin
      final gx = x - cols / 2.0;
      final gy = y - rows / 2.0;
      final rx = gx * cosY - gy * sinY;
      final ry = gx * sinY + gy * cosY;
      final sx = cx + rx * scale;
      final sy = cy + (ry * sinP - z * cosP) * scale;
      return Offset(sx, sy);
    }

    // Draw 3D base floor plate
    final floorPath = Path()
      ..moveTo(project(0, 0, 0).dx, project(0, 0, 0).dy)
      ..lineTo(project(cols.toDouble(), 0, 0).dx, project(cols.toDouble(), 0, 0).dy)
      ..lineTo(project(cols.toDouble(), rows.toDouble(), 0).dx, project(cols.toDouble(), rows.toDouble(), 0).dy)
      ..lineTo(project(0, rows.toDouble(), 0).dx, project(0, rows.toDouble(), 0).dy)
      ..close();
    canvas.drawPath(
      floorPath,
      Paint()..color = const Color(0xFF0A1220),
    );
    canvas.drawPath(
      floorPath,
      Paint()
        ..color = const Color(0xFF233554)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // Subtle floor grid lines
    final gridPaint = Paint()
      ..color = const Color(0xFF1B2B45)
      ..strokeWidth = 0.7;
    for (var i = 1; i < cols; i++) {
      canvas.drawLine(project(i.toDouble(), 0, 0), project(i.toDouble(), rows.toDouble(), 0), gridPaint);
    }
    for (var j = 1; j < rows; j++) {
      canvas.drawLine(project(0, j.toDouble(), 0), project(cols.toDouble(), j.toDouble(), 0), gridPaint);
    }

    // Painter's algorithm: sort cells back-to-front by rotated depth `ry`
    final cells = <(int d, int h, double depth)>[];
    for (var d = 0; d < rows; d++) {
      for (var h = 0; h < cols; h++) {
        final gx = (h + 0.5) - cols / 2.0;
        final gy = (d + 0.5) - rows / 2.0;
        final depth = gx * sinY + gy * cosY;
        cells.add((d, h, depth));
      }
    }
    cells.sort((a, b) => a.$3.compareTo(b.$3));

    const pad = 0.14;
    const maxHeight = 3.2;

    for (final (d, h, _) in cells) {
      final ratio = grid[d][h].clamp(0.0, 1.0);
      final height = math.max(0.12, ratio * maxHeight);
      final base = _colorForRatio(ratio);
      final x0 = h + pad, x1 = h + 1 - pad;
      final y0 = d + pad, y1 = d + 1 - pad;

      // 8 corners of 3D prism
      final b00 = project(x0, y0, 0);
      final b10 = project(x1, y0, 0);
      final b11 = project(x1, y1, 0);
      final b01 = project(x0, y1, 0);
      final t00 = project(x0, y0, height);
      final t10 = project(x1, y0, height);
      final t11 = project(x1, y1, height);
      final t01 = project(x0, y1, height);

      // Draw front-facing side walls depending on yaw
      final frontY = Path()
        ..moveTo(b01.dx, b01.dy)
        ..lineTo(b11.dx, b11.dy)
        ..lineTo(t11.dx, t11.dy)
        ..lineTo(t01.dx, t01.dy)
        ..close();
      canvas.drawPath(
        frontY,
        Paint()..color = Color.lerp(base, Colors.black, 0.32)!,
      );

      if (sinY >= 0) {
        final sideRight = Path()
          ..moveTo(b10.dx, b10.dy)
          ..lineTo(b11.dx, b11.dy)
          ..lineTo(t11.dx, t11.dy)
          ..lineTo(t10.dx, t10.dy)
          ..close();
        canvas.drawPath(
          sideRight,
          Paint()..color = Color.lerp(base, Colors.black, 0.48)!,
        );
      } else {
        final sideLeft = Path()
          ..moveTo(b00.dx, b00.dy)
          ..lineTo(b01.dx, b01.dy)
          ..lineTo(t01.dx, t01.dy)
          ..lineTo(t00.dx, t00.dy)
          ..close();
        canvas.drawPath(
          sideLeft,
          Paint()..color = Color.lerp(base, Colors.black, 0.48)!,
        );
      }

      // Top face (brightest highlight)
      final topFace = Path()
        ..moveTo(t00.dx, t00.dy)
        ..lineTo(t10.dx, t10.dy)
        ..lineTo(t11.dx, t11.dy)
        ..lineTo(t01.dx, t01.dy)
        ..close();
      canvas.drawPath(
        topFace,
        Paint()..color = Color.lerp(base, Colors.white, 0.16)!,
      );
      canvas.drawPath(
        topFace,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.25)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6,
      );
    }

    // Axis labels (Hours along front X-edge, Days along left/right Y-edge)
    void drawLabel(String text, Offset pos) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: fontFamily,
            fontSize: 9.5,
            color: const Color(0xFF94A3B8),
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    }

    for (var h = 0; h < cols; h += 2) {
      drawLabel('${_hours[h]}h', project(h + 0.5, rows + 0.65, 0));
    }
    final dayEdgeX = sinY >= 0 ? -0.75 : cols + 0.75;
    for (var d = 0; d < rows; d += 2) {
      drawLabel(_days[d], project(dayEdgeX, d + 0.5, 0));
    }
  }

  @override
  bool shouldRepaint(covariant _Isometric3DSurfacePainter old) =>
      old.yawRad != yawRad || old.pitchRad != pitchRad || old.grid != grid;
}

/// Actual vs Predicted scatter plot with ideal diagonal & +-MAE error band.
class _ActualVsPredictedPainter extends CustomPainter {
  _ActualVsPredictedPainter({
    required this.pairs,
    required this.capacity,
    required this.mae,
    required this.liveCurrent,
    required this.livePredicted,
    this.fontFamily,
  });

  final List<List<double>> pairs;
  final int capacity;
  final double mae;
  final double liveCurrent;
  final double? livePredicted;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    const left = 30.0, right = 10.0, top = 10.0, bottom = 24.0;
    final w = math.max(10.0, size.width - left - right);
    final h = math.max(10.0, size.height - top - bottom);
    final maxV = math.max(1.0, capacity.toDouble());

    Offset pt(double actual, double pred) => Offset(
      left + (actual.clamp(0, maxV) / maxV) * w,
      top + h - (pred.clamp(0, maxV) / maxV) * h,
    );

    // Background grid
    final gridPaint = Paint()
      ..color = const Color(0xFF1E2D47)
      ..strokeWidth = 0.8;
    for (var i = 0; i <= 4; i++) {
      final frac = i / 4;
      final y = top + h - frac * h;
      final x = left + frac * w;
      canvas.drawLine(Offset(left, y), Offset(left + w, y), gridPaint);
      canvas.drawLine(Offset(x, top), Offset(x, top + h), gridPaint);

      final labelVal = (maxV * frac).round().toString();
      final tpY = TextPainter(
        text: TextSpan(
          text: labelVal,
          style: TextStyle(
            fontFamily: fontFamily,
            fontSize: 9,
            color: const Color(0xFF64748B),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tpY.paint(canvas, Offset(left - tpY.width - 5, y - tpY.height / 2));
    }

    // +-MAE ribbon around diagonal y = x
    if (mae > 0) {
      final band = Path()
        ..moveTo(pt(0, mae).dx, pt(0, mae).dy)
        ..lineTo(pt(maxV, maxV + mae).dx, pt(maxV, maxV + mae).dy)
        ..lineTo(pt(maxV, maxV - mae).dx, pt(maxV, maxV - mae).dy)
        ..lineTo(pt(0, -mae).dx, pt(0, -mae).dy)
        ..close();
      canvas.drawPath(
        band,
        Paint()..color = const Color(0xFF10B981).withValues(alpha: 0.11),
      );
    }

    // Ideal y = y_hat diagonal line
    canvas.drawLine(
      pt(0, 0),
      pt(maxV, maxV),
      Paint()
        ..color = const Color(0xFF10B981)
        ..strokeWidth = 1.4,
    );

    // Scatter points (cap stride if huge so frame stays crisp)
    final dotPaint = Paint()..color = const Color(0xFF38BDF8).withValues(alpha: 0.72);
    final step = math.max(1, pairs.length ~/ 220);
    for (var i = 0; i < pairs.length; i += step) {
      canvas.drawCircle(pt(pairs[i][0], pairs[i][1]), 2.6, dotPaint);
    }

    // Live 30m forecast highlight point
    if (livePredicted != null) {
      final livePt = pt(liveCurrent, livePredicted!);
      canvas.drawCircle(
        livePt,
        7.0,
        Paint()..color = const Color(0xFFF59E0B).withValues(alpha: 0.28),
      );
      canvas.drawCircle(
        livePt,
        3.8,
        Paint()..color = const Color(0xFFF59E0B),
      );
    }

    // Axis caption
    final cap = TextPainter(
      text: TextSpan(
        text: 'Aktual (y)  |  Vertikal: Prediksi (ŷ)',
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: 9,
          color: const Color(0xFF94A3B8),
          letterSpacing: 0.3,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    cap.paint(canvas, Offset(left + (w - cap.width) / 2, top + h + 6));
  }

  @override
  bool shouldRepaint(covariant _ActualVsPredictedPainter old) =>
      old.pairs != pairs || old.livePredicted != livePredicted;
}

/// Semi-circular radial gauge for Logistic Regression probability P(>=80%).
class _SigmoidGaugePainter extends CustomPainter {
  _SigmoidGaugePainter({
    required this.probability,
    required this.thresholdCount,
    this.fontFamily,
  });
  final double? probability;
  final int thresholdCount;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.84);
    final radius = math.min(size.width * 0.38, size.height * 0.72);
    final rect = Rect.fromCircle(center: center, radius: radius);

    // Track arc
    canvas.drawArc(
      rect,
      math.pi,
      math.pi,
      false,
      Paint()
        ..color = const Color(0xFF1E2D47)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 12
        ..strokeCap = StrokeCap.round,
    );

    final p = (probability ?? 0.0).clamp(0.0, 1.0);
    final activeColor = p >= 0.7
        ? const Color(0xFFF43F5E)
        : p >= 0.4
        ? const Color(0xFFF59E0B)
        : const Color(0xFF10B981);

    if (probability != null && p > 0) {
      canvas.drawArc(
        rect,
        math.pi,
        math.pi * p,
        false,
        Paint()
          ..color = activeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 12
          ..strokeCap = StrokeCap.round,
      );
    }

    // Decision boundary tick at P = 0.50 (top center)
    canvas.drawLine(
      Offset(center.dx, center.dy - radius - 8),
      Offset(center.dx, center.dy - radius + 8),
      Paint()
        ..color = const Color(0xFFE2E8F0)
        ..strokeWidth = 1.6,
    );

    // Value text
    final valueText = probability == null ? 'N/A' : '${(p * 100).round()}%';
    final tpVal = TextPainter(
      text: TextSpan(
        text: valueText,
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: probability == null ? const Color(0xFF94A3B8) : activeColor,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tpVal.paint(canvas, Offset(center.dx - tpVal.width / 2, center.dy - 34));

    final tpSub = TextPainter(
      text: TextSpan(
        text: 'P(≥$thresholdCount kend.) · Thr=0.50',
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: 9.5,
          color: const Color(0xFF94A3B8),
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tpSub.paint(canvas, Offset(center.dx - tpSub.width / 2, center.dy - 4));
  }

  @override
  bool shouldRepaint(covariant _SigmoidGaugePainter old) =>
      old.probability != probability || old.thresholdCount != thresholdCount;
}
