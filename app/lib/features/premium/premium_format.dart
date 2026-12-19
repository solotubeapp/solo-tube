import 'billing.dart';

/// Groups thousands with a dot: 49900 -> "49.900".
String _grouped(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
    b.write(s[i]);
  }
  return b.toString();
}

/// A price the way the plans show it: "49.900đ" for Vietnamese đồng (rounded down to
/// the hundred, as the design shows), else "USD 4.99".
String formatMoney(double amount, String currency) {
  if (currency == 'VND') return '${_grouped((amount / 100).floor() * 100)}đ';
  return '$currency ${amount.toStringAsFixed(2)}';
}

/// The plan's price per month.
String monthlyPrice(StorePlan plan) => formatMoney(plan.rawPrice / plan.months, plan.currencyCode);

/// How much cheaper per month the 12-month plan is than the 6-month one (whole
/// percent), or null when the prices are unknown or it is not cheaper.
int? savePercent(List<StorePlan> plans) {
  StorePlan? by(int m) => plans.where((p) => p.months == m).firstOrNull;
  final year = by(12), half = by(6);
  if (year == null || half == null || half.rawPrice <= 0 || year.currencyCode != half.currencyCode) return null;
  final pct = ((1 - (year.rawPrice / 12) / (half.rawPrice / 6)) * 100).round();
  return pct > 0 ? pct : null;
}

/// dd/MM/yyyy, as Vietnamese learners write dates.
String formatDate(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
