// Doctor fees, in US dollars (CutLuy only takes USD).
//
// A doctor may store its own fee in `doctors.feeUsd`. A doctor without one
// is charged the default fee from `APPOINTMENT_FEE_USD`.

/// Smallest amount CutLuy accepts.
const double minFeeUsd = 0.01;

/// Upper limit, to catch typing mistakes such as 2500 instead of 25.00.
const double maxFeeUsd = 1000;

/// Reads a fee sent by an admin. Returns the fee rounded to cents, or null if
/// [value] is not a number between [minFeeUsd] and [maxFeeUsd].
double? parseFeeUsd(Object? value) {
  final number = value is num ? value : num.tryParse(value?.toString() ?? '');

  if (number == null || !number.isFinite) {
    return null;
  }

  final rounded = double.parse(number.toStringAsFixed(2));

  if (rounded < minFeeUsd || rounded > maxFeeUsd) {
    return null;
  }

  return rounded;
}

/// The fee a patient pays for [doctor]: its own `feeUsd` when that is valid,
/// otherwise [defaultFeeUsd].
double feeForDoctor(Map<String, dynamic> doctor, double defaultFeeUsd) {
  return parseFeeUsd(doctor['feeUsd']) ?? defaultFeeUsd;
}

/// Message shown when an admin sends a fee that is out of range.
const String feeRangeMessage =
    'feeUsd must be a number from 0.01 to 1000, for example 5 or 12.50.';
