import SwiftUI

/// Everything the measurement sheet renders that depends only on *which* metric is being measured.
///
/// Kept apart from `MeasurementSheet` so the sheet is about the measurement's lifecycle — the stages,
/// the clock, the ring — and adding a sixth metric is a matter of answering these questions once,
/// rather than threading a new case through the middle of the state machine.
extension MeasurementSheet.Kind {
    var title: String {
        switch self {
        case .hr: return String(localized: "Heart Rate")
        case .spo2: return String(localized: "Blood Oxygen")
        case .hrv: return String(localized: "Heart Rate Variability")
        case .stress: return String(localized: "Stress")
        case .temperature: return String(localized: "Temperature")
        case .bloodPressure: return String(localized: "Blood Pressure")
        case .vitals: return String(localized: "Vitals")
        }
    }

    var unit: String {
        switch self {
        case .hr, .vitals: return String(localized: "bpm")
        case .spo2: return "%"
        case .hrv: return "ms"
        case .stress: return "/ 100"
        // The sheet shows the user's unit (`UnitsFormatter.temperatureUnit`); this is the stored one.
        case .temperature: return "°C"
        case .bloodPressure: return "mmHg"
        }
    }

    var tint: Color {
        switch self {
        case .hr, .vitals: return PulseColors.heartRate
        case .spo2: return PulseColors.spo2
        case .hrv: return PulseColors.hrv
        case .stress: return PulseColors.stress
        case .temperature: return PulseColors.temperature
        case .bloodPressure: return PulseColors.bloodPressure
        }
    }

    var symbolName: String {
        switch self {
        case .hr, .vitals: return "heart.fill"
        case .spo2: return "lungs.fill"
        case .hrv: return "waveform.path.ecg"
        case .stress: return "brain.head.profile"
        case .temperature: return "thermometer.medium"
        case .bloodPressure: return "heart.text.square"
        }
    }

    /// Shown while the sheet holds before arming — what the user should do to make the reading work.
    var instruction: String {
        switch self {
        case .hr: return String(localized: "Rest your wrist on a flat surface and keep still.")
        case .spo2: return String(localized: "Keep the ring pressed firmly to your skin and breathe normally.")
        case .hrv: return String(localized: "Sit still and breathe normally — HRV needs a steady stretch of beats.")
        case .stress: return String(localized: "Sit still and breathe normally — stress is read from a steady stretch of beats.")
        case .temperature: return String(localized: "Keep the ring snug and your hand still.")
        case .bloodPressure: return String(localized: "Sit upright, rest your hand at heart height, and stay still.")
        case .vitals: return String(localized: "Sit upright, rest your hand at heart height, and stay still. This takes about a minute.")
        }
    }

    /// Shown under the ring while the measurement runs.
    var workingCopy: String {
        switch self {
        case .hr: return String(localized: "Finding your pulse…")
        case .spo2: return String(localized: "Reading blood oxygen…")
        case .hrv: return String(localized: "Reading heart rate variability…")
        case .stress: return String(localized: "Measuring stress…")
        case .temperature: return String(localized: "Measuring temperature…")
        case .bloodPressure: return String(localized: "Measuring blood pressure…")
        case .vitals: return String(localized: "Measuring your vitals…")
        }
    }

    /// What went wrong, phrased as the thing the user can actually do about it.
    var failureMessage: String {
        switch self {
        case .hr:
            // HR's failure mode is now "we read you, but the numbers never agreed" — see
            // `HRSampleWindow`. Stillness is the lever the user has, so the copy asks for stillness.
            return String(localized: "Couldn't get a steady heart-rate reading. Keep the ring snug and your hand still, then try again.")
        case .spo2:
            return String(localized: "Couldn't get a blood-oxygen reading. Wear the ring snugly and keep still, then try again.")
        case .hrv:
            return String(localized: "Couldn't get an HRV reading. Wear the ring snugly, keep still, and try again.")
        case .stress:
            return String(localized: "Couldn't get a stress reading. Wear the ring snugly, keep still, and try again.")
        case .temperature:
            return String(localized: "Couldn't get a temperature reading. Wear the ring snugly, keep still, and try again.")
        case .bloodPressure:
            return String(localized:
                "Couldn't get a blood-pressure reading. Wear the ring snugly, rest your hand at heart height, and try again.")
        case .vitals:
            return String(localized: "Couldn't get a reading. Wear the ring snugly, keep still, and try again.")
        }
    }

    /// Shown instead of `failureMessage` when the ring reported it wasn't on the finger (CRP wear
    /// state). Deliberately one message for every kind: the fix is the same regardless of which vital
    /// was being measured, and naming the vital here would only bury the one instruction that matters.
    var notWornMessage: String {
        String(localized: "The ring isn't detecting your finger. Put it on snugly, then try again.")
    }

    /// SpO₂ breathes rather than beats — its ambient pulse runs at a slower cadence.
    var slowBreathing: Bool { self == .spo2 }
}

/// The header eyebrow — the one place the sheet names the stage the user is in.
extension MeasurementSheet.Stage {
    func eyebrow(isCombinedSweep: Bool) -> String {
        switch self {
        case .preparing: return String(localized: "GET READY")
        case .searching, .locking: return String(localized: "MEASURING")
        case .result: return isCombinedSweep ? String(localized: "RESULTS") : String(localized: "COMPLETE")
        case .error: return String(localized: "ISSUE")
        }
    }

    func eyebrowColor(tint: Color) -> Color {
        switch self {
        case .preparing: return PulseColors.textMuted
        case .searching, .locking: return tint
        case .result: return PulseColors.success
        case .error: return PulseColors.danger
        }
    }
}
