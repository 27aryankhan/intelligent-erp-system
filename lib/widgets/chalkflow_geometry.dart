import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

// ============================================================================
// CHALKFLOW GEOMETRY (CHALKBOARD MATHS FIELD) — FLUTTER PORT
// ============================================================================

typedef Strokes = List<List<double>>;

// Geometry helper functions
List<double> _arc(
  double cx,
  double cy,
  double rx,
  double ry,
  double a0,
  double a1, {
  double step = 15.0,
}) {
  final out = <double>[];
  final span = a1 - a0;
  final n = math.max(2, (span.abs() / step).ceil());
  for (int i = 0; i <= n; i++) {
    final a = ((a0 + (span * i) / n) * math.pi) / 180.0;
    out.add(cx + math.cos(a) * rx);
    out.add(cy + math.sin(a) * ry);
  }
  return out;
}

List<double> _ell(double cx, double cy, double rx, double ry) =>
    _arc(cx, cy, rx, ry, 0.0, 360.0);

List<double> _p(List<double> pts) => pts;

class _Bounds {
  final double x0, y0, x1, y1;
  const _Bounds(this.x0, this.y0, this.x1, this.y1);
}

_Bounds _bounds(Strokes s) {
  double x0 = double.infinity, y0 = double.infinity;
  double x1 = -double.infinity, y1 = -double.infinity;
  for (final st in s) {
    for (int q = 0; q < st.length; q += 2) {
      if (st[q] < x0) x0 = st[q];
      if (st[q] > x1) x1 = st[q];
      if (st[q + 1] < y0) y0 = st[q + 1];
      if (st[q + 1] > y1) y1 = st[q + 1];
    }
  }
  if (!x0.isFinite) return const _Bounds(0, 0, 0, 0);
  return _Bounds(x0, y0, x1, y1);
}

void _shift(Strokes s, double dx, double dy) {
  for (final st in s) {
    for (int q = 0; q < st.length; q += 2) {
      st[q] += dx;
      st[q + 1] += dy;
    }
  }
}

Strokes _hatch(List<double> poly, double deg, double gap) {
  final a = (deg * math.pi) / 180.0;
  final ca = math.cos(a), sa = math.sin(a);
  final n = poly.length ~/ 2;
  final uList = <double>[];
  final vList = <double>[];
  double vmin = double.infinity, vmax = -double.infinity;

  for (int k = 0; k < n; k++) {
    final x = poly[k * 2], y = poly[k * 2 + 1];
    final u = x * ca + y * sa;
    final v = -x * sa + y * ca;
    uList.add(u);
    vList.add(v);
    if (v < vmin) vmin = v;
    if (v > vmax) vmax = v;
  }

  final out = <List<double>>[];
  if (gap <= 0) return out;
  bool flip = false;

  for (double v = vmin + gap * 0.5; v < vmax; v += gap) {
    final xs = <double>[];
    for (int k = 0; k < n; k++) {
      final k2 = (k + 1) % n;
      final v1 = vList[k], v2 = vList[k2];
      if ((v1 <= v && v2 > v) || (v2 <= v && v1 > v)) {
        final t = (v - v1) / (v2 - v1);
        xs.add(uList[k] + t * (uList[k2] - uList[k]));
      }
    }
    xs.sort();
    for (int m = 0; m + 1 < xs.length; m += 2) {
      double u1 = xs[m], u2 = xs[m + 1];
      if (flip) {
        final tmp = u1;
        u1 = u2;
        u2 = tmp;
      }
      out.add([
        u1 * ca - v * sa,
        u1 * sa + v * ca,
        u2 * ca - v * sa,
        u2 * sa + v * ca,
      ]);
    }
    flip = !flip;
  }
  return out;
}

// ----------------------------------------------------------------------------
// SINGLE-STROKE GLYPHS
// ----------------------------------------------------------------------------

class _Glyph {
  final double w;
  final Strokes s;
  const _Glyph(this.w, this.s);
}

_Glyph _g(double w, List<List<double>> strokes) => _Glyph(w, strokes);

final List<double> _lemniscate = () {
  final list = <double>[];
  for (int k = 0; k <= 32; k++) {
    final t = (k / 32.0) * math.pi * 2.0;
    final d = 1.0 + math.pow(math.sin(t), 2.0);
    list.add(0.4 + (0.38 * math.cos(t)) / d);
    list.add(0.7 + (0.38 * math.sin(t) * math.cos(t)) / d);
  }
  return list;
}();

final Map<String, _Glyph> _glyphs = {
  "0": _g(0.6, [_ell(0.3, 0.5, 0.29, 0.5)]),
  "1": _g(0.4, [_p([0.05, 0.25, 0.28, 0.0, 0.28, 1.0])]),
  "2": _g(0.6, [[..._arc(0.29, 0.29, 0.27, 0.27, 200, 385), 0.0, 1.0, 0.6, 1.0]]),
  "3": _g(0.58, [[..._arc(0.27, 0.25, 0.26, 0.24, 205, 450), ..._arc(0.27, 0.72, 0.3, 0.27, 270, 520)]]),
  "4": _g(0.62, [_p([0.45, 1.0, 0.45, 0.0, 0.0, 0.68, 0.62, 0.68])]),
  "5": _g(0.58, [[0.52, 0.0, 0.1, 0.0, 0.06, 0.46, ..._arc(0.28, 0.69, 0.28, 0.31, 215, 515)]]),
  "6": _g(0.6, [_p([0.48, 0.02, 0.2, 0.3, 0.03, 0.68]), _ell(0.3, 0.7, 0.27, 0.29)]),
  "7": _g(0.58, [_p([0.0, 0.0, 0.58, 0.0, 0.18, 1.0])]),
  "8": _g(0.58, [_ell(0.29, 0.24, 0.22, 0.24), _ell(0.29, 0.73, 0.28, 0.27)]),
  "9": _g(0.58, [_ell(0.29, 0.3, 0.27, 0.3), _p([0.56, 0.3, 0.48, 1.0])]),
  "a": _g(0.56, [_ell(0.24, 0.7, 0.24, 0.3), _p([0.5, 0.4, 0.5, 1.0])]),
  "b": _g(0.55, [_p([0.0, 0.0, 0.0, 1.0]), _ell(0.26, 0.7, 0.25, 0.3)]),
  "c": _g(0.5, [_arc(0.27, 0.7, 0.26, 0.3, -40, -320)]),
  "d": _g(0.56, [_ell(0.25, 0.7, 0.25, 0.3), _p([0.52, 0.0, 0.52, 1.0])]),
  "e": _g(0.55, [[0.03, 0.7, 0.53, 0.7, ..._arc(0.28, 0.7, 0.26, 0.3, 0, -315)]]),
  "f": _g(0.42, [[..._arc(0.32, 0.16, 0.14, 0.16, -10, -180), 0.18, 1.0], _p([0.0, 0.45, 0.36, 0.45])]),
  "g": _g(0.56, [_ell(0.25, 0.66, 0.24, 0.26), [0.5, 0.4, 0.5, 1.12, ..._arc(0.27, 1.12, 0.23, 0.18, 0, 160)]]),
  "h": _g(0.5, [_p([0.0, 0.0, 0.0, 1.0]), [..._arc(0.22, 0.62, 0.22, 0.2, 180, 360), 0.44, 1.0]]),
  "i": _g(0.16, [_p([0.06, 0.42, 0.06, 1.0]), _p([0.06, 0.17, 0.07, 0.2])]),
  "j": _g(0.3, [_p([0.2, 0.42, 0.2, 1.15, 0.05, 1.3]), _p([0.2, 0.17, 0.21, 0.2])]),
  "k": _g(0.45, [_p([0.0, 0.0, 0.0, 1.0]), _p([0.4, 0.4, 0.0, 0.72, 0.42, 1.0])]),
  "l": _g(0.22, [_p([0.08, 0.0, 0.08, 0.9, 0.2, 1.0])]),
  "m": _g(0.72, [_p([0.0, 0.4, 0.0, 1.0]), [..._arc(0.17, 0.58, 0.17, 0.18, 180, 360), 0.34, 1.0], [..._arc(0.51, 0.58, 0.17, 0.18, 180, 360), 0.68, 1.0]]),
  "n": _g(0.5, [_p([0.0, 0.4, 0.0, 1.0]), [..._arc(0.22, 0.6, 0.22, 0.2, 180, 360), 0.44, 1.0]]),
  "o": _g(0.55, [_ell(0.27, 0.7, 0.26, 0.3)]),
  "p": _g(0.55, [_p([0.0, 0.4, 0.0, 1.32]), _ell(0.26, 0.7, 0.25, 0.3)]),
  "q": _g(0.58, [_ell(0.25, 0.7, 0.25, 0.3), _p([0.5, 0.4, 0.5, 1.32, 0.6, 1.22])]),
  "r": _g(0.4, [_p([0.0, 0.4, 0.0, 1.0]), _arc(0.24, 0.64, 0.24, 0.22, 185, 320)]),
  "s": _g(0.48, [_p([0.44, 0.46, 0.25, 0.4, 0.05, 0.47, 0.08, 0.63, 0.4, 0.75, 0.44, 0.9, 0.24, 1.0, 0.0, 0.94])]),
  "t": _g(0.38, [_p([0.15, 0.08, 0.15, 0.92, 0.32, 1.0]), _p([0.0, 0.4, 0.36, 0.4])]),
  "u": _g(0.5, [[0.0, 0.4, ..._arc(0.22, 0.8, 0.22, 0.2, 180, 0), 0.44, 0.4], _p([0.44, 0.4, 0.44, 1.0])]),
  "v": _g(0.48, [_p([0.0, 0.4, 0.22, 1.0, 0.44, 0.4])]),
  "w": _g(0.66, [_p([0.0, 0.4, 0.15, 1.0, 0.31, 0.6, 0.47, 1.0, 0.62, 0.4])]),
  "x": _g(0.48, [_p([0.0, 0.4, 0.44, 1.0]), _p([0.44, 0.4, 0.0, 1.0])]),
  "y": _g(0.48, [_p([0.0, 0.4, 0.22, 0.98]), _p([0.45, 0.4, 0.12, 1.32])]),
  "z": _g(0.46, [_p([0.0, 0.4, 0.42, 0.4, 0.0, 1.0, 0.45, 1.0])]),
  "A": _g(0.62, [_p([0.0, 1.0, 0.31, 0.0, 0.62, 1.0]), _p([0.13, 0.62, 0.5, 0.62])]),
  "B": _g(0.55, [_p([0.0, 0.0, 0.0, 1.0]), [0.0, 0.0, 0.3, 0.0, ..._arc(0.3, 0.24, 0.22, 0.24, -90, 90), 0.0, 0.48], [0.0, 0.48, 0.32, 0.48, ..._arc(0.32, 0.74, 0.24, 0.26, -90, 90), 0.0, 1.0]]),
  "C": _g(0.62, [_arc(0.34, 0.5, 0.33, 0.5, -40, -320)]),
  "D": _g(0.62, [_p([0.0, 0.0, 0.0, 1.0]), [0.0, 0.0, 0.18, 0.0, ..._arc(0.18, 0.5, 0.42, 0.5, -90, 90), 0.0, 1.0]]),
  "E": _g(0.5, [_p([0.48, 0.0, 0.0, 0.0, 0.0, 1.0, 0.5, 1.0]), _p([0.0, 0.5, 0.4, 0.5])]),
  "F": _g(0.5, [_p([0.48, 0.0, 0.0, 0.0, 0.0, 1.0]), _p([0.0, 0.5, 0.4, 0.5])]),
  "G": _g(0.68, [_arc(0.34, 0.5, 0.33, 0.5, -40, -320), _p([0.4, 0.58, 0.66, 0.58, 0.66, 0.88])]),
  "H": _g(0.6, [_p([0.0, 0.0, 0.0, 1.0]), _p([0.55, 0.0, 0.55, 1.0]), _p([0.0, 0.5, 0.55, 0.5])]),
  "I": _g(0.18, [_p([0.08, 0.0, 0.08, 1.0])]),
  "K": _g(0.58, [_p([0.0, 0.0, 0.0, 1.0]), _p([0.52, 0.0, 0.0, 0.6]), _p([0.2, 0.45, 0.55, 1.0])]),
  "L": _g(0.48, [_p([0.0, 0.0, 0.0, 1.0, 0.45, 1.0])]),
  "M": _g(0.78, [_p([0.0, 1.0, 0.06, 0.0, 0.37, 0.7, 0.68, 0.0, 0.74, 1.0])]),
  "N": _g(0.64, [_p([0.0, 1.0, 0.0, 0.0, 0.58, 1.0, 0.58, 0.0])]),
  "P": _g(0.55, [[0.0, 1.0, 0.0, 0.0, 0.26, 0.0, ..._arc(0.26, 0.25, 0.25, 0.25, -90, 90), 0.0, 0.5]]),
  "Q": _g(0.68, [_ell(0.33, 0.5, 0.32, 0.5), _p([0.4, 0.75, 0.68, 1.05])]),
  "R": _g(0.58, [[0.0, 1.0, 0.0, 0.0, 0.26, 0.0, ..._arc(0.26, 0.25, 0.25, 0.25, -90, 90), 0.0, 0.5], _p([0.24, 0.5, 0.56, 1.0])]),
  "S": _g(0.56, [_p([0.5, 0.1, 0.3, 0.0, 0.06, 0.08, 0.05, 0.32, 0.48, 0.58, 0.52, 0.86, 0.28, 1.0, 0.0, 0.92])]),
  "T": _g(0.6, [_p([0.0, 0.0, 0.6, 0.0]), _p([0.3, 0.0, 0.3, 1.0])]),
  "V": _g(0.62, [_p([0.0, 0.0, 0.3, 1.0, 0.6, 0.0])]),
  "X": _g(0.62, [_p([0.0, 0.0, 0.6, 1.0]), _p([0.6, 0.0, 0.0, 1.0])]),
  "+": _g(0.5, [_p([0.04, 0.66, 0.46, 0.66]), _p([0.25, 0.45, 0.25, 0.87])]),
  "-": _g(0.42, [_p([0.04, 0.66, 0.38, 0.66])]),
  "=": _g(0.5, [_p([0.04, 0.56, 0.46, 0.56]), _p([0.04, 0.78, 0.46, 0.78])]),
  "≠": _g(0.5, [_p([0.04, 0.56, 0.46, 0.56]), _p([0.04, 0.78, 0.46, 0.78]), _p([0.34, 0.42, 0.16, 0.92])]),
  "±": _g(0.5, [_p([0.04, 0.6, 0.46, 0.6]), _p([0.25, 0.4, 0.25, 0.8]), _p([0.04, 0.94, 0.46, 0.94])]),
  "(": _g(0.3, [_arc(0.55, 0.5, 0.48, 0.6, -128, -232)]),
  ")": _g(0.3, [_arc(-0.25, 0.5, 0.48, 0.6, -52, 52)]),
  "/": _g(0.42, [_p([0.38, -0.02, 0.02, 1.04])]),
  ".": _g(0.14, [_p([0.05, 0.96, 0.07, 0.99])]),
  ",": _g(0.16, [_p([0.08, 0.94, 0.02, 1.14])]),
  "·": _g(0.18, [_p([0.07, 0.64, 0.09, 0.67])]),
  ":": _g(0.16, [_p([0.06, 0.5, 0.07, 0.53]), _p([0.06, 0.95, 0.07, 0.98])]),
  ";": _g(0.16, [_p([0.06, 0.5, 0.07, 0.53]), _p([0.08, 0.94, 0.02, 1.12])]),
  "'": _g(0.14, [_p([0.08, 0.0, 0.04, 0.25])]),
  "!": _g(0.16, [_p([0.07, 0.0, 0.07, 0.72]), _p([0.07, 0.95, 0.08, 0.98])]),
  "|": _g(0.16, [_p([0.06, -0.05, 0.06, 1.08])]),
  ">": _g(0.46, [_p([0.04, 0.42, 0.42, 0.66, 0.04, 0.9])]),
  "<": _g(0.46, [_p([0.42, 0.42, 0.04, 0.66, 0.42, 0.9])]),
  "∫": _g(0.42, [_p([0.42, 0.02, 0.33, -0.08, 0.24, 0.05, 0.18, 0.95, 0.1, 1.1, 0.0, 1.04])]),
  "Σ": _g(0.62, [_p([0.58, 0.0, 0.0, 0.0, 0.32, 0.5, 0.0, 1.0, 0.6, 1.0])]),
  "π": _g(0.6, [_p([0.0, 0.46, 0.12, 0.4, 0.58, 0.4]), _p([0.17, 0.4, 0.13, 1.0]), _p([0.42, 0.4, 0.43, 0.94, 0.52, 1.0])]),
  "∞": _g(0.8, [_lemniscate]),
  "→": _g(0.62, [_p([0.0, 0.66, 0.6, 0.66]), _p([0.46, 0.56, 0.6, 0.66, 0.46, 0.76])]),
  "α": _g(0.6, [_p([0.56, 0.42, 0.4, 0.86, 0.3, 1.0, 0.12, 0.98, 0.02, 0.76, 0.1, 0.48, 0.27, 0.42, 0.42, 0.7, 0.56, 1.0])]),
  "Δ": _g(0.62, [_p([0.0, 1.0, 0.31, 0.0, 0.62, 1.0, 0.0, 1.0])]),
  "°": _g(0.25, [_ell(0.1, 0.12, 0.08, 0.1)]),
  "√": _g(0.6, [_p([0.0, 0.65, 0.12, 0.58, 0.26, 1.0, 0.45, 0.0, 0.6, 0.0])]),
};

int _closeOf(String s, int i, String o, String c) {
  int d = 0;
  for (int j = i; j < s.length; j++) {
    if (s[j] == o) {
      d++;
    } else if (s[j] == c) {
      d--;
      if (d == 0) return j;
    }
  }
  return s.length;
}

Strokes _layoutSeq(
  String s,
  double size,
  double Function() r,
  double slant,
  double wob,
) {
  final out = <List<double>>[];
  double x = 0.0;
  int i = 0;

  while (i < s.length) {
    final c = s[i];

    if ((c == '^' || c == '_') && i + 1 < s.length) {
      String sub;
      if (s[i + 1] == '{') {
        final j = _closeOf(s, i + 1, '{', '}');
        sub = s.substring(i + 2, j);
        i = j + 1;
      } else {
        sub = s[i + 1];
        i += 2;
      }
      final b = _layoutSeq(sub, size * 0.62, r, slant, wob);
      final bb = _bounds(b);
      _shift(b, x - bb.x0 + size * 0.03, c == '^' ? -size * 0.52 : size * 0.3);
      out.addAll(b);
      x += bb.x1 - bb.x0 + size * 0.1;
      continue;
    }

    if (c == '[') {
      final j = _closeOf(s, i, '[', ']');
      final inner = s.substring(i + 1, j);
      i = j + 1;
      int cut = -1;
      int d = 0;
      for (int q = 0; q < inner.length; q++) {
        final ch = inner[q];
        if (ch == '[' || ch == '{') {
          d++;
        } else if (ch == ']' || ch == '}') {
          d--;
        } else if (ch == '~' && d == 0) {
          cut = q;
          break;
        }
      }
      final k = size * 0.78;
      final num = _layoutSeq(cut < 0 ? inner : inner.substring(0, cut), k, r, slant, wob);
      final den = _layoutSeq(cut < 0 ? '' : inner.substring(cut + 1), k, r, slant, wob);
      final nb = _bounds(num), db = _bounds(den);
      final w = math.max(nb.x1 - nb.x0, db.x1 - db.x0) + size * 0.3;
      final bar = -size * 0.34;
      _shift(num, x + (w - (nb.x1 - nb.x0)) / 2.0 - nb.x0, bar - size * 0.2);
      _shift(den, x + (w - (db.x1 - db.x0)) / 2.0 - db.x0, bar + size * 0.22 + k);
      out.addAll(num);
      out.add([
        x,
        bar + (r() - 0.5) * size * 0.06,
        x + w / 2.0,
        bar + (r() - 0.5) * size * 0.06,
        x + w,
        bar + (r() - 0.5) * size * 0.06,
      ]);
      out.addAll(den);
      x += w + size * 0.16;
      continue;
    }

    if (c == '√' && i + 1 < s.length && s[i + 1] == '{') {
      final j = _closeOf(s, i + 1, '{', '}');
      final b = _layoutSeq(s.substring(i + 2, j), size, r, slant, wob);
      i = j + 1;
      final bb = _bounds(b);
      final top = math.min(bb.y0, -size) - size * 0.18;
      final bw = bb.x1 - bb.x0;
      _shift(b, x + size * 0.55 - bb.x0, 0.0);
      out.add([
        x,
        -size * 0.36,
        x + size * 0.12,
        -size * 0.44,
        x + size * 0.26,
        0.0,
        x + size * 0.45,
        top,
        x + size * 0.7 + bw,
        top,
      ]);
      out.addAll(b);
      x += size * 0.82 + bw;
      continue;
    }

    i++;
    if (c == ' ') {
      x += size * 0.32;
      continue;
    }

    final gl = _glyphs[c];
    if (gl == null) continue;
    final sc = size * (1.0 + (r() - 0.5) * 0.12);
    final dy = (r() - 0.5) * size * 0.08;
    final sl = slant + (r() - 0.5) * 0.08;

    for (final st in gl.s) {
      final jx = (r() - 0.5) * size * wob;
      final jy = (r() - 0.5) * size * wob;
      final p = <double>[];
      for (int q = 0; q < st.length; q += 2) {
        final gx = st[q], gy = st[q + 1];
        p.add(x + gx * sc + (1.0 - gy) * sc * sl + jx);
        p.add((gy - 1.0) * sc + dy + jy);
      }
      out.add(p);
    }
    x += gl.w * sc + size * 0.13;
  }
  return out;
}

// ----------------------------------------------------------------------------
// 20 GEOMETRIC SKETCHES
// ----------------------------------------------------------------------------

class _SketchOut {
  final double w;
  final double h;
  final Strokes s;
  const _SketchOut(this.w, this.h, this.s);
}

class _Sketch {
  final List<double> k;
  final _SketchOut Function(
    double hs,
    double Function() r,
    Strokes Function(String s, double z) txt,
  ) f;
  const _Sketch(this.k, this.f);
}

double _yArea(double x) => 0.85 - 0.54 * math.sin(((x - 0.08) / 0.9) * math.pi);

final List<_Sketch> _sketches = [
  _Sketch([4.0, 6.5], (hs, r, txt) {
    return _SketchOut(1.0, 1.0, [
      [0.0, 0.78, 0.55, 1.0, 1.0, 0.8],
      [0.5, 0.0, 0.0, 0.78],
      [0.5, 0.0, 0.55, 1.0],
      [0.5, 0.0, 1.0, 0.8],
      [0.0, 0.78, 0.45, 0.62, 1.0, 0.8],
      [0.5, 0.0, 0.45, 0.62],
      ..._hatch([0.5, 0.0, 0.55, 1.0, 1.0, 0.8], 70.0, hs),
    ]);
  }),
  _Sketch([3.5, 5.5], (hs, r, txt) {
    return _SketchOut(1.0, 1.0, [
      [0.0, 0.3, 0.7, 0.3, 0.7, 1.0, 0.0, 1.0, 0.0, 0.3],
      [0.0, 0.3, 0.3, 0.0, 1.0, 0.0, 0.7, 0.3],
      [1.0, 0.0, 1.0, 0.7, 0.7, 1.0],
      ..._hatch([0.7, 0.3, 1.0, 0.0, 1.0, 0.7, 0.7, 1.0], 45.0, hs),
    ]);
  }),
  _Sketch([4.5, 6.5], (hs, r, txt) {
    return const _SketchOut(1.0, 0.9, [
      [0.0, 0.68, 0.55, 0.9, 1.0, 0.7],
      [0.25, 0.12, 0.55, 0.2, 0.8, 0.1, 0.5, 0.03, 0.25, 0.12],
      [0.0, 0.68, 0.25, 0.12],
      [0.55, 0.9, 0.55, 0.2],
      [1.0, 0.7, 0.8, 0.1],
      [0.0, 0.68, 0.45, 0.52, 1.0, 0.7],
      [0.45, 0.52, 0.5, 0.03],
    ]);
  }),
  _Sketch([3.5, 5.5], (hs, r, txt) {
    final s = <List<double>>[
      _ell(0.5, 0.12, 0.38, 0.12),
      [0.12, 0.12, 0.12, 0.88],
      [0.88, 0.12, 0.88, 0.88],
      _arc(0.5, 0.88, 0.38, 0.12, 0.0, 180.0),
    ];
    if (r() < 0.5) {
      s.addAll(_hatch([
        ..._arc(0.5, 0.12, 0.38, 0.12, 180.0, 0.0),
        ..._arc(0.5, 0.88, 0.38, 0.12, 0.0, 180.0),
      ], 100.0, hs * 1.3));
    }
    return _SketchOut(1.0, 1.0, s);
  }),
  _Sketch([4.0, 6.0], (hs, r, txt) {
    return _SketchOut(0.9, 1.0, [
      [0.45, 0.0, 0.05, 0.86],
      [0.45, 0.0, 0.85, 0.86],
      _ell(0.45, 0.86, 0.4, 0.12),
      [0.45, 0.0, 0.45, 0.86],
      [0.45, 0.86, 0.85, 0.86],
    ]);
  }),
  _Sketch([4.0, 6.0], (hs, r, txt) {
    return _SketchOut(1.0, 1.0, [
      _ell(0.5, 0.5, 0.5, 0.5),
      _ell(0.5, 0.5, 0.5, 0.14),
      _arc(0.5, 0.27, 0.42, 0.1, 0.0, 180.0),
      _arc(0.5, 0.73, 0.42, 0.1, 0.0, 180.0),
      _arc(0.5, 0.5, 0.2, 0.5, -90.0, 90.0),
    ]);
  }),
  _Sketch([4.0, 5.5], (hs, r, txt) {
    const a0 = -35.0, a1 = 55.0;
    const c0 = (a0 * math.pi) / 180.0, c1 = (a1 * math.pi) / 180.0;
    return _SketchOut(1.0, 1.0, [
      _ell(0.5, 0.5, 0.48, 0.48),
      [0.5, 0.5, 0.5 + 0.48 * math.cos(c0), 0.5 + 0.48 * math.sin(c0)],
      [0.5, 0.5, 0.5 + 0.48 * math.cos(c1), 0.5 + 0.48 * math.sin(c1)],
      ..._hatch([0.5, 0.5, ..._arc(0.5, 0.5, 0.48, 0.48, a0, a1)], 30.0, hs),
    ]);
  }),
  _Sketch([8.0, 11.0], (hs, r, txt) {
    final c = <double>[];
    for (int i = 0; i <= 40; i++) {
      c.add(0.04 + (0.94 * i) / 40.0);
      c.add(0.3 - 0.2 * math.sin((i / 40.0) * math.pi * 3.0));
    }
    return _SketchOut(1.0, 0.6, [
      [0.0, 0.3, 1.0, 0.3],
      [0.95, 0.27, 1.0, 0.3, 0.95, 0.33],
      [0.1, 0.6, 0.1, 0.0],
      [0.07, 0.05, 0.1, 0.0, 0.13, 0.05],
      c,
    ]);
  }),
  _Sketch([6.0, 8.0], (hs, r, txt) {
    final b1 = <double>[], b2 = <double>[];
    for (int i = 0; i <= 20; i++) {
      final x = 0.56 + (0.42 * i) / 20.0;
      final y = 0.5 - 0.03 / (x - 0.5);
      b1.addAll([x, y]);
      b2.addAll([1.0 - x, 1.0 - y]);
    }
    return _SketchOut(1.0, 1.0, [
      [0.0, 0.5, 1.0, 0.5],
      [0.5, 1.0, 0.5, 0.0],
      b1,
      b2,
    ]);
  }),
  _Sketch([5.0, 7.0], (hs, r, txt) {
    return const _SketchOut(1.0, 1.0, [
      [0.0, 0.6, 1.0, 0.6],
      [0.4, 1.0, 0.4, 0.0],
      [0.05, 0.95, 0.95, 0.1],
      [0.05, 0.15, 0.9, 0.9],
      [0.9, 0.57, 0.96, 0.6, 0.9, 0.63],
    ]);
  }),
  _Sketch([6.0, 8.0], (hs, r, txt) {
    final s = <List<double>>[
      [0.0, 0.0, 1.0, 0.0, 1.0, 0.22, 0.0, 0.22, 0.0, 0.0]
    ];
    for (int k = 1; k < 20; k++) {
      s.add([k / 20.0, 0.0, k / 20.0, k % 5 == 0 ? 0.12 : 0.07]);
    }
    return _SketchOut(1.0, 0.22, s);
  }),
  _Sketch([6.0, 9.0], (hs, r, txt) {
    final s = <List<double>>[
      [0.0, 0.92, 1.0, 0.92],
      [0.03, 1.0, 0.03, 0.02],
      [0.0, 0.08, 0.03, 0.02, 0.06, 0.08],
    ];
    for (int k = 0; k < 5; k++) {
      s.add(_arc(0.14 + k * 0.19, 0.92, 0.08, 0.75 - (k % 2) * 0.25 - k * 0.04, 180.0, 360.0));
    }
    return _SketchOut(1.0, 1.0, s);
  }),
  _Sketch([7.0, 9.0], (hs, r, txt) {
    final s = <List<double>>[
      [0.0, 0.5, 1.0, 0.5],
      _arc(0.5, 0.5, 0.5, 0.5, 180.0, 360.0),
      _arc(0.5, 0.5, 0.32, 0.32, 180.0, 360.0),
    ];
    for (int a = 190; a < 360; a += 10) {
      final t = (a * math.pi) / 180.0;
      final r0 = a % 30 == 0 ? 0.4 : 0.45;
      s.add([
        0.5 + math.cos(t) * r0,
        0.5 + math.sin(t) * r0,
        0.5 + math.cos(t) * 0.5,
        0.5 + math.sin(t) * 0.5,
      ]);
    }
    return _SketchOut(1.0, 0.5, s);
  }),
  _Sketch([5.0, 7.0], (hs, r, txt) {
    return _SketchOut(1.0, 0.7, [
      _ell(0.35, 0.35, 0.33, 0.33),
      _ell(0.65, 0.35, 0.33, 0.33),
      ..._hatch([
        ..._arc(0.35, 0.35, 0.33, 0.33, -63.0, 63.0),
        ..._arc(0.65, 0.35, 0.33, 0.33, 117.0, 243.0),
      ], 45.0, hs),
    ]);
  }),
  _Sketch([3.5, 5.0], (hs, r, txt) {
    const t = [0.0, 1.0, 0.55, 0.0, 1.0, 0.85];
    return _SketchOut(1.0, 1.0, [
      [...t, 0.0, 1.0],
      ..._hatch(t, -30.0, hs),
    ]);
  }),
  _Sketch([6.0, 8.0], (hs, r, txt) {
    final c = <double>[];
    for (int i = 0; i <= 24; i++) {
      final x = 0.08 + (0.9 * i) / 24.0;
      c.addAll([x, _yArea(x)]);
    }
    final reg = <double>[];
    for (int i = 0; i <= 12; i++) {
      final x = 0.35 + (0.3 * i) / 12.0;
      reg.addAll([x, _yArea(x)]);
    }
    reg.addAll([0.65, 0.88, 0.35, 0.88]);
    return _SketchOut(1.0, 1.0, [
      [0.0, 0.88, 1.0, 0.88],
      [0.06, 1.0, 0.06, 0.0],
      c,
      [0.35, 0.88, 0.35, _yArea(0.35)],
      [0.65, 0.88, 0.65, _yArea(0.65)],
      ..._hatch(reg, 45.0, hs),
    ]);
  }),
  _Sketch([4.5, 6.0], (hs, r, txt) {
    final out = <double>[], inn = <double>[];
    for (int k = 0; k <= 10; k++) {
      final a = ((-90.0 + k * 36.0) * math.pi) / 180.0;
      out.addAll([0.5 + 0.5 * math.cos(a), 0.5 + 0.5 * math.sin(a)]);
    }
    for (int k = 0; k <= 5; k++) {
      final a = ((-90.0 + k * 72.0) * math.pi) / 180.0;
      inn.addAll([0.5 + 0.26 * math.cos(a), 0.5 + 0.26 * math.sin(a)]);
    }
    final s = <List<double>>[out, inn];
    for (int k = 0; k < 5; k++) {
      final a = ((-90.0 + k * 72.0) * math.pi) / 180.0;
      s.add([
        0.5 + 0.26 * math.cos(a),
        0.5 + 0.26 * math.sin(a),
        0.5 + 0.5 * math.cos(a),
        0.5 + 0.5 * math.sin(a),
      ]);
    }
    return _SketchOut(1.0, 1.0, s);
  }),
  _Sketch([5.0, 7.0], (hs, r, txt) {
    final c = <double>[];
    for (int i = 0; i <= 24; i++) {
      final x = 0.1 + (0.8 * i) / 24.0;
      c.addAll([x, 0.85 - 0.75 * math.pow((x - 0.5) / 0.4, 2.0)]);
    }
    return _SketchOut(1.0, 1.0, [
      [0.0, 0.7, 1.0, 0.7],
      [0.5, 1.0, 0.5, 0.0],
      c,
    ]);
  }),
  _Sketch([4.0, 5.5], (hs, r, txt) {
    return _SketchOut(1.0, 1.0, [
      _ell(0.5, 0.5, 0.48, 0.48),
      [0.5, 0.02, 0.5, 0.98],
      ..._hatch(_arc(0.5, 0.5, 0.48, 0.48, -90.0, 90.0), 45.0, hs),
    ]);
  }),
  _Sketch([4.0, 5.5], (hs, r, txt) {
    final s = <List<double>>[
      _arc(0.32, 0.5, 0.3, 0.55, -140.0, -220.0),
    ];
    final rows = ["0 1 0 1", "0 1 1 0", "1 0 0 1"];
    for (int i = 0; i < rows.length; i++) {
      final t = txt(rows[i], 0.16);
      _shift(t, 0.14, 0.32 + i * 0.25);
      s.addAll(t);
    }
    s.add(_arc(0.53, 0.5, 0.3, 0.55, -40.0, 40.0));
    return _SketchOut(0.85, 1.0, s);
  }),
];

const List<String> _formulas = [
  "(a+b)^2=a^2+2ab+b^2", "D=b^2-4ac", "a_n=a_1+d(n-1)", "e=2,718", "π=3,14",
  "tg(2a)=[2tga~1-tg^2a]", "cos2x=cos^2x-sin^2x", "sin^2x+cos^2x=1", "lim_{x→∞}f(x)=∞",
  "log_ab", "log_2=0,693", "S_n=[b_1(1-q^n)~1-q]", "ctgX=[cosX~sinX]", "tgX=[sinX~cosX]",
  "y=kx+b", "√{a^2+b^2}", "x_{1,2}=[-b±√{D}~2a]", "∫f(x)dx=F(x)+C", "Σ[x^n~n!]",
  "f(x)=√{x}", "y=ax^2+bx+c", "2x+5=3x-1", "x^a·x^b=x^{a+b}", "(x^2+a)=([y~2])^2",
  "lg100=2", "2^x=8", "S=πR^2", "L=2πR", "V=[4~3]πR^3", "a^2+b^2=c^2", "sin(a+b)",
  "ctg(-x)=-ctgx", "lim[√{n^3+1}+n~n-√{3n+2}]", "y=sinx", "e^xcosx", "log_ax=[1~k]",
  "P=2(a+b)", "A(x_1;y_1)", "137", "lg_{10}e", "2,302", "k=[y_2-y_1~x_2-x_1]",
  "Δt=[1~2]", "(a-b)^3", "f'(x)=0", "∫_a^bxdx", "sinα=[a~c]", "R2L", "3x-2y=6",
  "[x~2]+[x~3]=5", "tg(-x)", "b_n=b_1q^{n-1}", "x≠0", "x>0", "|x|=3", "S=[a+b~2]h",
  "y=x^3", "cos(-x)=cosx", "e^{x}=[1~x]", "∫[du~u]=ln|u|+C", "Σ_{n=1}^∞[1~n^2]",
  "[P(x)~Q(x)]", "G(x)+R^2", "x+y=7", "R_0=3πL", "b=√{c^2-a^2}", "[a~sinA]=[b~sinB]",
  "80:00=80,0", "(1+[1~n])^n", "2πr", "4X+2X-1", "Δ=b^2-4ac", "y'=2x",
  "S_Δ=√{p(p-a)(p-b)}", "x^2-y^2=(x-y)(x+y)", "tg(x)=[1~ctgx]",
];

const List<String> _shortItems = [
  "x", "y", "n", "a", "2", "3", "5", "7", "0", "1", "+", "=", "π", "Σ", "∞",
  "→", "x^2", "√{x}", "e", "k", "f(x)", "n!", "-1", "b", "α", "Δx", "[1~2]",
  "x_n", "ln", "dx", "4", "9", "n=1", "y^2", "13"
];

// ----------------------------------------------------------------------------
// FIELD BUILDER & SEAMLESS TILING
// ----------------------------------------------------------------------------

const double _tw = 1500.0, _th = 1000.0, _cell = 4.0;

class _Item {
  final double x;
  final double y;
  final ui.Path path;
  final Strokes s;
  final List<double> lens;
  final List<double> cum;
  final double total;
  final double r;

  const _Item({
    required this.x,
    required this.y,
    required this.path,
    required this.s,
    required this.lens,
    required this.cum,
    required this.total,
    required this.r,
  });
}

class _Field {
  final List<_Item> items;
  final List<int> picks;
  const _Field(this.items, this.picks);
}

double _mod(double a, double m) => ((a % m) + m) % m;

_Item _makeItem(Strokes strokes, double cx, double cy, double angDeg) {
  final b = _bounds(strokes);
  final mx = (b.x0 + b.x1) / 2.0, my = (b.y0 + b.y1) / 2.0;
  final a = (angDeg * math.pi) / 180.0;
  final ca = math.cos(a), sa = math.sin(a);

  final path = ui.Path();
  final lens = <double>[];
  final cum = <double>[];
  double total = 0.0, rr = 0.0;

  final s = strokes.map((st) {
    final p = <double>[];
    double len = 0.0;
    for (int q = 0; q < st.length; q += 2) {
      final dx = st[q] - mx, dy = st[q + 1] - my;
      final x = dx * ca - dy * sa;
      final y = dx * sa + dy * ca;
      p.addAll([x, y]);
      rr = math.max(rr, math.sqrt(x * x + y * y));
      if (q == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
        final px = p[q - 2], py = p[q - 1];
        len += math.sqrt((x - px) * (x - px) + (y - py) * (y - py));
      }
    }
    cum.add(total);
    lens.add(len);
    total += len;
    return p;
  }).toList();

  return _Item(
    x: cx,
    y: cy,
    path: path,
    s: s,
    lens: lens,
    cum: cum,
    total: total,
    r: rr + 3.0,
  );
}

_Field _buildField({
  int seed = 7,
  double textSize = 11.0,
  double density = 1.0,
  int sketchCount = 70,
  int dotCount = 180,
  double gap = 3.0,
  double tilt = 10.0,
  double slant = 0.08,
  double wobble = 0.04,
  double hatchSpacing = 3.0,
}) {
  final rng = math.Random(seed);
  double r() => rng.nextDouble();

  final size = textSize.clamp(4.0, 40.0);
  final pad = math.max(0.0, gap) / 2.0;
  final gw = (_tw / _cell).toInt();
  final gh = (_th / _cell).toInt();
  final occ = List<int>.filled(gw * gh, 0);

  final items = <_Item>[];
  final picks = <int>[];

  List<double> rotBox(double w, double h, double ang, double p) {
    final a = (ang * math.pi) / 180.0;
    final c = math.cos(a).abs(), s = math.sin(a).abs();
    return [(w * c + h * s) / 2.0 + p, (w * s + h * c) / 2.0 + p];
  }

  bool tryPlace(double cx, double cy, double hw, double hh) {
    final x0 = ((cx - hw) / _cell).floor();
    final x1 = ((cx + hw) / _cell).floor();
    final y0 = ((cy - hh) / _cell).floor();
    final y1 = ((cy + hh) / _cell).floor();
    if (x1 - x0 >= gw || y1 - y0 >= gh) return false;

    for (int gy = y0; gy <= y1; gy++) {
      final row = ((gy % gh + gh) % gh) * gw;
      for (int gx = x0; gx <= x1; gx++) {
        if (occ[row + ((gx % gw + gw) % gw)] != 0) return false;
      }
    }
    for (int gy = y0; gy <= y1; gy++) {
      final row = ((gy % gh + gh) % gh) * gw;
      for (int gx = x0; gx <= x1; gx++) {
        occ[row + ((gx % gw + gw) % gw)] = 1;
      }
    }
    return true;
  }

  Strokes txt(String s, double z) => _layoutSeq(s, z, r, slant, wobble);

  // 1. Place geometry sketches
  for (int n = 0; n < sketchCount; n++) {
    final def = _sketches[n % _sketches.length];
    final sScale = size * (def.k[0] + r() * (def.k[1] - def.k[0]));
    final res = def.f(hatchSpacing / sScale, r, txt);
    final ang = (r() * 2.0 - 1.0) * tilt * 0.6;
    final box = rotBox(res.w * sScale, res.h * sScale, ang, pad);
    for (int a = 0; a < 60; a++) {
      final cx = r() * _tw, cy = r() * _th;
      if (!tryPlace(cx, cy, box[0], box[1])) continue;
      final strokes = res.s
          .map((st) => st.map((v) => v * sScale).toList())
          .toList();
      items.add(_makeItem(strokes, cx, cy, ang));
      picks.add(items.length - 1);
      break;
    }
  }

  // 2. Place long formulas
  final formulaBounds = _formulas.map((f) {
    final b = _bounds(_layoutSeq(f, 1.0, () => 0.5, slant, 0.0));
    return [b.x1 - b.x0, b.y1 - b.y0];
  }).toList();

  final tries = (12000 * density).round();
  for (int t = 0; t < tries; t++) {
    final fi = (r() * _formulas.length).floor();
    final sz = size * (0.85 + r() * 0.4);
    final ang = (r() * 2.0 - 1.0) * tilt;
    final cx = r() * _tw, cy = r() * _th;
    final fb = formulaBounds[fi];
    final box = rotBox(fb[0] * sz, fb[1] * sz, ang, pad);
    if (!tryPlace(cx, cy, box[0], box[1])) continue;
    items.add(_makeItem(_layoutSeq(_formulas[fi], sz, r, slant, wobble), cx, cy, ang));
    picks.add(items.length - 1);
  }

  // 3. Place short symbols
  final shortBounds = _shortItems.map((f) {
    final b = _bounds(_layoutSeq(f, 1.0, () => 0.5, slant, 0.0));
    return [b.x1 - b.x0, b.y1 - b.y0];
  }).toList();

  final shortTries = (6000 * density).round();
  for (int t = 0; t < shortTries; t++) {
    final fi = (r() * _shortItems.length).floor();
    final sz = size * (0.8 + r() * 0.3);
    final ang = (r() * 2.0 - 1.0) * tilt;
    final cx = r() * _tw, cy = r() * _th;
    final sb = shortBounds[fi];
    final box = rotBox(sb[0] * sz, sb[1] * sz, ang, pad * 0.7);
    if (!tryPlace(cx, cy, box[0], box[1])) continue;
    items.add(_makeItem(_layoutSeq(_shortItems[fi], sz, r, slant, wobble), cx, cy, ang));
  }

  // 4. Place math dots & crosshairs
  for (int n = 0; n < dotCount; n++) {
    for (int a = 0; a < 8; a++) {
      final cx = r() * _tw, cy = r() * _th;
      final mark = r();
      final w = mark < 0.75 ? 0.6 : size * 0.4;
      if (!tryPlace(cx, cy, w / 2.0 + 1.0, w / 2.0 + 1.0)) continue;
      final s = mark < 0.75
          ? [
              [0.0, 0.0, 0.5, 0.25]
            ]
          : mark < 0.9
              ? [
                  [-w / 2.0, 0.0, w / 2.0, 0.0],
                  [0.0, -w / 2.0, 0.0, w / 2.0],
                ]
              : [
                  [-w / 2.0, 0.0, w / 2.0, 0.0]
                ];
      items.add(_makeItem(s, cx, cy, (r() * 2.0 - 1.0) * 20.0));
      break;
    }
  }

  return _Field(items, picks);
}

// ============================================================================
// WIDGET: CHALKFLOW GEOMETRY (CHALKBOARD MATHS FIELD)
// ============================================================================

class ChalkflowGeometry extends StatefulWidget {
  final Color backgroundColor;
  final Color inkColor;
  final double inkOpacity;
  final double speed;
  final double direction; // degrees
  final double scale;
  final int rewrites;

  const ChalkflowGeometry({
    super.key,
    this.backgroundColor = const Color(0xFF000000),
    this.inkColor = const Color(0xFFF2F2F2),
    this.inkOpacity = 0.45,
    this.speed = 30.0,
    this.direction = 215.0,
    this.scale = 135.0,
    this.rewrites = 12,
  });

  @override
  State<ChalkflowGeometry> createState() => _ChalkflowGeometryState();
}

class _ActiveRewrite {
  final double t0;
  final double duration;
  const _ActiveRewrite(this.t0, this.duration);
}

class _ChalkflowGeometryState extends State<ChalkflowGeometry>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final Stopwatch _stopwatch = Stopwatch();
  final ValueNotifier<int> _repaintNotifier = ValueNotifier<int>(0);
  final math.Random _rng = math.Random();

  _Field? _field;
  final Map<int, _ActiveRewrite> _active = {};
  double _ox = 0.0;
  double _oy = 0.0;
  double _t = 0.0;
  double _spawnAcc = 0.0;
  double _lastTimeMs = 0.0;

  @override
  void initState() {
    super.initState();
    _field = _buildField(seed: 7);
    _stopwatch.start();
    _ticker = createTicker(_onTick);
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _stopwatch.stop();
    _repaintNotifier.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    if (!mounted || _field == null) return;

    final nowMs = _stopwatch.elapsedMilliseconds.toDouble();
    double dt = (_lastTimeMs <= 0.0) ? 0.016 : (nowMs - _lastTimeMs) / 1000.0;
    _lastTimeMs = nowMs;
    if (dt > 0.05) dt = 0.05;

    final sp = (widget.speed / 50.0).clamp(0.0, 2.0);
    final dtA = dt * sp;
    _t += dtA;

    // Seamless drift along direction angle
    const driftRate = 0.02 * 600.0;
    final rad = (widget.direction * math.pi) / 180.0;
    _ox = _mod(_ox - math.cos(rad) * driftRate * dtA, _tw);
    _oy = _mod(_oy - math.sin(rad) * driftRate * dtA, _th);

    // Active item lifetime cleanup
    const fade = 0.4;
    const blank = 0.3;
    const settle = 0.6;
    _active.removeWhere((idx, a) => _t - a.t0 > fade + blank + a.duration + settle);

    // Dynamic stroke rewrite spawning
    const spawnInt = 0.35;
    _spawnAcc += dtA;
    if (_spawnAcc >= spawnInt && _active.length < widget.rewrites && _field!.picks.isNotEmpty) {
      _spawnAcc = 0.0;
      for (int tries = 0; tries < 20; tries++) {
        final idx = _field!.picks[_rng.nextInt(_field!.picks.length)];
        if (!_active.containsKey(idx)) {
          final it = _field!.items[idx];
          final k = (it.total / (11.0 * 70.0)).clamp(0.0, 1.0);
          final d = 1.2 + (2.0 - 1.2) * k;
          _active[idx] = _ActiveRewrite(_t, d);
          break;
        }
      }
    }

    _repaintNotifier.value = _repaintNotifier.value + 1;
  }

  @override
  Widget build(BuildContext context) {
    if (_field == null) {
      return Container(color: widget.backgroundColor);
    }

    return RepaintBoundary(
      child: CustomPaint(
        painter: _ChalkflowPainter(
          repaint: _repaintNotifier,
          field: _field!,
          active: _active,
          getT: () => _t,
          getOx: () => _ox,
          getOy: () => _oy,
          scale: widget.scale,
          backgroundColor: widget.backgroundColor,
          inkColor: widget.inkColor,
          inkOpacity: widget.inkOpacity,
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// PAINTER: HIGH PERFORMANCE CANVAS RENDERING
// ----------------------------------------------------------------------------

class _ChalkflowPainter extends CustomPainter {
  final _Field field;
  final Map<int, _ActiveRewrite> active;
  final double Function() getT;
  final double Function() getOx;
  final double Function() getOy;
  final double scale;
  final Color backgroundColor;
  final Color inkColor;
  final double inkOpacity;
  final Paint _basePaint;
  final Paint _rewritePaint;
  final Paint _fadePaint;
  final ui.Path _strokePath = ui.Path();

  _ChalkflowPainter({
    required Listenable repaint,
    required this.field,
    required this.active,
    required this.getT,
    required this.getOx,
    required this.getOy,
    required this.scale,
    required this.backgroundColor,
    required this.inkColor,
    required this.inkOpacity,
  })  : _basePaint = Paint()
          ..color = inkColor.withValues(alpha: inkOpacity.clamp(0.0, 1.0))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
        _rewritePaint = Paint()
          ..color = Colors.white.withValues(alpha: math.min(1.0, inkOpacity * 1.5))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.35
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
        _fadePaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round,
        super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final t = getT();
    final ox = getOx();
    final oy = getOy();

    // 1. OLED Black background
    canvas.drawColor(backgroundColor, BlendMode.src);

    final u = (size.height / 800.0) * (scale.clamp(10.0, 300.0) / 100.0);
    final vw = size.width / u;
    final vh = size.height / u;

    canvas.save();
    canvas.scale(u, u);

    const fade = 0.4;
    const blank = 0.3;

    for (int n = 0; n < field.items.length; n++) {
      final it = field.items[n];
      final a = active[n];

      final sx0 = _mod(it.x - ox, _tw);
      final sy0 = _mod(it.y - oy, _th);

      for (double x = sx0 - _tw; x < vw + it.r; x += _tw) {
        if (x + it.r < 0) continue;
        for (double y = sy0 - _th; y < vh + it.r; y += _th) {
          if (y + it.r < 0) continue;

          canvas.save();
          canvas.translate(x, y);

          if (a == null) {
            // Resting state: full cached vector path
            canvas.drawPath(it.path, _basePaint);
          } else {
            // Rewrite state
            final e = t - a.t0;
            if (e < fade) {
              // Fade out
              final alpha = (1.0 - (e / fade) * (e / fade)) * inkOpacity;
              _fadePaint.color = inkColor.withValues(alpha: alpha.clamp(0.0, 1.0));
              canvas.drawPath(it.path, _fadePaint);
            } else if (e >= fade + blank) {
              // Stroke-by-stroke rewrite
              final tw = e - fade - blank;
              for (int s = 0; s < it.s.length; s++) {
                final sk = it.total > 0 ? (a.duration * it.cum[s]) / it.total : 0.0;
                final dk = it.total > 0 ? (a.duration * it.lens[s]) / it.total : 0.0;
                if (tw < sk) break;

                final pts = it.s[s];
                if (tw >= sk + dk) {
                  // Stroke is completed
                  _drawStroke(canvas, pts, double.infinity, _rewritePaint);
                } else {
                  // Stroke currently being drawn
                  final pr = dk > 1e-6 ? _easeInOutCubic((tw - sk) / dk) : 1.0;
                  _drawStroke(canvas, pts, it.lens[s] * pr, _rewritePaint);
                }
              }
            }
          }

          canvas.restore();
        }
      }
    }

    canvas.restore();
  }

  void _drawStroke(Canvas canvas, List<double> pts, double maxLen, Paint paint) {
    if (pts.length < 4) return;
    _strokePath.reset();
    _strokePath.moveTo(pts[0], pts[1]);
    double acc = 0.0;

    for (int q = 2; q < pts.length; q += 2) {
      final x0 = pts[q - 2], y0 = pts[q - 1];
      final x1 = pts[q], y1 = pts[q + 1];
      final d = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));

      if (acc + d >= maxLen) {
        final ratio = d > 0 ? (maxLen - acc) / d : 0.0;
        _strokePath.lineTo(x0 + (x1 - x0) * ratio, y0 + (y1 - y0) * ratio);
        break;
      }
      _strokePath.lineTo(x1, y1);
      acc += d;
    }
    canvas.drawPath(_strokePath, paint);
  }

  double _easeInOutCubic(double t) {
    return t < 0.5 ? 4.0 * t * t * t : 1.0 - math.pow(-2.0 * t + 2.0, 3.0) / 2.0;
  }

  @override
  bool shouldRepaint(covariant _ChalkflowPainter oldDelegate) {
    return oldDelegate.field != field ||
        oldDelegate.scale != scale ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.inkColor != inkColor ||
        oldDelegate.inkOpacity != inkOpacity;
  }
}

