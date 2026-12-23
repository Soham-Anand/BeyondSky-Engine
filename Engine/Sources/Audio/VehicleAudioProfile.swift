import Foundation

/// Engine architecture driving firing intervals and harmonic coloration.
public enum EngineCylinderLayout: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Four-cylinder inline with twin-scroll / rally firing warmth (`2.0L DOHC Turbo`).
    case inline4Turbo = "Inline-4 Turbo"
    /// High-revving naturally-aspirated 6-cylinder (`4.0L Flat-6`).
    case flat6NA = "Flat-6 NA"
    /// Cross-plane V8 with deep rumble & cam lope.
    case v8CrossPlane = "V8 Cross-Plane"
    /// Smooth refined 4-cylinder street engine.
    case inline4Street = "Inline-4 Street"

    public var id: String { rawValue }

    public var cylinderCount: Int {
        switch self {
        case .inline4Turbo, .inline4Street: 4
        case .flat6NA: 6
        case .v8CrossPlane: 8
        }
    }
}

/// Complete acoustic tuning blueprint for a vehicle's powertrain, turbo, transmission, and exhaust.
public struct VehicleAudioProfile: Codable, Sendable, Equatable {
    public enum Preset: String, Codable, Sendable, CaseIterable, Identifiable {
        case rallyTurboInline4 = "Rally Turbo I4"
        case gtFlat6 = "GT3 Flat-6"
        case driftTwinTurbo = "Drift Twin-Turbo"
        case roadInline4 = "Street I4"

        public var id: String { rawValue }
    }

    public var name: String
    public var layout: EngineCylinderLayout

    // Engine voice & combustion character
    public var exhaustBaseGain: Float
    public var intakeRoarGain: Float
    public var mechanicalTickGain: Float
    public var firingRoughness: Float
    public var halfOrderWeight: Float
    public var subBassWeight: Float
    public var midHarmonicWeight: Float
    public var exhaustDrive: Float
    public var exhaustPipeDelayMs: Float
    public var exhaustPipeFeedback: Float
    public var exhaustLowFormantHz: Float
    public var exhaustMidFormantHz: Float
    /// Maximum 4th-order muffler low-pass cutoff at full throttle redline (`Hz`).
    public var mufflerMaxCutoffHz: Float
    public var revLimiterCutHz: Float

    // Forced induction (Turbocharger + Wastegate / BOV)
    public var hasTurbo: Bool
    public var turboSpoolTime: Float
    public var turboWhineBaseHz: Float
    public var turboWhineSpanHz: Float
    public var turboWhineGain: Float
    public var turboFlutterGain: Float
    public var turboFlutterRateHz: Float
    public var bovHissGain: Float

    // Drivetrain, gearshifts & overrun anti-lag/burble
    public var gearboxWhineGain: Float
    public var reverseWhineGain: Float
    public var shiftClunkGain: Float
    public var upshiftPopGain: Float
    public var downshiftBlipGain: Float
    public var overrunCrackleIntensity: Float

    // Chassis / Tire scale modifiers
    public var tireSquealGain: Float
    public var gravelSprayGain: Float

    public init(
        name: String = Preset.rallyTurboInline4.rawValue,
        layout: EngineCylinderLayout = .inline4Turbo,
        exhaustBaseGain: Float = 0.78,
        intakeRoarGain: Float = 0.34,
        mechanicalTickGain: Float = 0.02,
        firingRoughness: Float = 0.14,
        halfOrderWeight: Float = 0.28,
        subBassWeight: Float = 0.65,
        midHarmonicWeight: Float = 0.56,
        exhaustDrive: Float = 1.65,
        exhaustPipeDelayMs: Float = 9.2,
        exhaustPipeFeedback: Float = 0.18,
        exhaustLowFormantHz: Float = 92,
        exhaustMidFormantHz: Float = 240,
        mufflerMaxCutoffHz: Float = 1_350,
        revLimiterCutHz: Float = 13.5,
        hasTurbo: Bool = true,
        turboSpoolTime: Float = 0.45,
        turboWhineBaseHz: Float = 1_150,
        turboWhineSpanHz: Float = 1_650,
        turboWhineGain: Float = 0.04,
        turboFlutterGain: Float = 0.30,
        turboFlutterRateHz: Float = 13.5,
        bovHissGain: Float = 0.16,
        gearboxWhineGain: Float = 0.035,
        reverseWhineGain: Float = 0.07,
        shiftClunkGain: Float = 0.34,
        upshiftPopGain: Float = 0.38,
        downshiftBlipGain: Float = 0.55,
        overrunCrackleIntensity: Float = 0.32,
        tireSquealGain: Float = 0.32,
        gravelSprayGain: Float = 0.52
    ) {
        self.name = name
        self.layout = layout
        self.exhaustBaseGain = exhaustBaseGain
        self.intakeRoarGain = intakeRoarGain
        self.mechanicalTickGain = mechanicalTickGain
        self.firingRoughness = firingRoughness
        self.halfOrderWeight = halfOrderWeight
        self.subBassWeight = subBassWeight
        self.midHarmonicWeight = midHarmonicWeight
        self.exhaustDrive = exhaustDrive
        self.exhaustPipeDelayMs = exhaustPipeDelayMs
        self.exhaustPipeFeedback = exhaustPipeFeedback
        self.exhaustLowFormantHz = exhaustLowFormantHz
        self.exhaustMidFormantHz = exhaustMidFormantHz
        self.mufflerMaxCutoffHz = mufflerMaxCutoffHz
        self.revLimiterCutHz = revLimiterCutHz
        self.hasTurbo = hasTurbo
        self.turboSpoolTime = turboSpoolTime
        self.turboWhineBaseHz = turboWhineBaseHz
        self.turboWhineSpanHz = turboWhineSpanHz
        self.turboWhineGain = turboWhineGain
        self.turboFlutterGain = turboFlutterGain
        self.turboFlutterRateHz = turboFlutterRateHz
        self.bovHissGain = bovHissGain
        self.gearboxWhineGain = gearboxWhineGain
        self.reverseWhineGain = reverseWhineGain
        self.shiftClunkGain = shiftClunkGain
        self.upshiftPopGain = upshiftPopGain
        self.downshiftBlipGain = downshiftBlipGain
        self.overrunCrackleIntensity = overrunCrackleIntensity
        self.tireSquealGain = tireSquealGain
        self.gravelSprayGain = gravelSprayGain
    }

    /// Selects a tailored acoustic profile matching a named vehicle configuration preset.
    public static func preset(forName name: String) -> VehicleAudioProfile {
        let lower = name.lowercased()
        if lower.contains("rally") || lower.contains("evo") {
            return preset(.rallyTurboInline4)
        }
        if lower.contains("gt") || lower.contains("coastal") {
            return preset(.gtFlat6)
        }
        if lower.contains("drift") {
            return preset(.driftTwinTurbo)
        }
        return preset(.roadInline4)
    }

    public static func preset(_ kind: Preset) -> VehicleAudioProfile {
        switch kind {
        case .rallyTurboInline4:
            // Mitsubishi Lancer EVO X Group N rally tune:
            // Muscular 110-420 Hz chest/exhaust bark, subtle unequal header thrum,
            // soft twin-scroll air spool + wastegate flutter, crisp muffled shifts.
            return VehicleAudioProfile(
                name: Preset.rallyTurboInline4.rawValue,
                layout: .inline4Turbo,
                exhaustBaseGain: 0.80,
                intakeRoarGain: 0.42,
                mechanicalTickGain: 0.015,
                firingRoughness: 0.10,
                halfOrderWeight: 0.18,
                subBassWeight: 0.36,
                midHarmonicWeight: 0.72,
                exhaustDrive: 1.55,
                exhaustPipeDelayMs: 6.8,
                exhaustPipeFeedback: 0.16,
                exhaustLowFormantHz: 118,
                exhaustMidFormantHz: 330,
                mufflerMaxCutoffHz: 1_750,
                revLimiterCutHz: 13.5,
                hasTurbo: true,
                turboSpoolTime: 0.42,
                turboWhineBaseHz: 1_250,
                turboWhineSpanHz: 1_650,
                turboWhineGain: 0.038,
                turboFlutterGain: 0.30,
                turboFlutterRateHz: 13.5,
                bovHissGain: 0.16,
                gearboxWhineGain: 0.025,
                reverseWhineGain: 0.065,
                shiftClunkGain: 0.36,
                upshiftPopGain: 0.42,
                downshiftBlipGain: 0.58,
                overrunCrackleIntensity: 0.30,
                tireSquealGain: 0.30,
                gravelSprayGain: 0.55
            )

        case .gtFlat6:
            // Creamy naturally-aspirated 4.0L Flat-6 singing cleanly up to 8400 RPM
            // with warm intake harmonics and fast rev-matched DCT shifts.
            return VehicleAudioProfile(
                name: Preset.gtFlat6.rawValue,
                layout: .flat6NA,
                exhaustBaseGain: 0.76,
                intakeRoarGain: 0.46,
                mechanicalTickGain: 0.02,
                firingRoughness: 0.04,
                halfOrderWeight: 0.08,
                subBassWeight: 0.28,
                midHarmonicWeight: 0.80,
                exhaustDrive: 1.45,
                exhaustPipeDelayMs: 5.5,
                exhaustPipeFeedback: 0.18,
                exhaustLowFormantHz: 135,
                exhaustMidFormantHz: 420,
                mufflerMaxCutoffHz: 2_100,
                revLimiterCutHz: 16.0,
                hasTurbo: false,
                turboSpoolTime: 0.35,
                turboWhineBaseHz: 1_400,
                turboWhineSpanHz: 1_200,
                turboWhineGain: 0,
                turboFlutterGain: 0,
                turboFlutterRateHz: 12.0,
                bovHissGain: 0,
                gearboxWhineGain: 0.020,
                reverseWhineGain: 0.055,
                shiftClunkGain: 0.26,
                upshiftPopGain: 0.28,
                downshiftBlipGain: 0.68,
                overrunCrackleIntensity: 0.22,
                tireSquealGain: 0.34,
                gravelSprayGain: 0.42
            )

        case .driftTwinTurbo:
            // Muscular cross-plane V8 cam lope at idle, deep bass-heavy roar,
            // smooth twin-turbo boost & clean blow-off vent.
            return VehicleAudioProfile(
                name: Preset.driftTwinTurbo.rawValue,
                layout: .v8CrossPlane,
                exhaustBaseGain: 0.82,
                intakeRoarGain: 0.36,
                mechanicalTickGain: 0.015,
                firingRoughness: 0.16,
                halfOrderWeight: 0.30,
                subBassWeight: 0.50,
                midHarmonicWeight: 0.64,
                exhaustDrive: 1.70,
                exhaustPipeDelayMs: 8.4,
                exhaustPipeFeedback: 0.20,
                exhaustLowFormantHz: 96,
                exhaustMidFormantHz: 265,
                mufflerMaxCutoffHz: 1_520,
                revLimiterCutHz: 12.5,
                hasTurbo: true,
                turboSpoolTime: 0.50,
                turboWhineBaseHz: 1_050,
                turboWhineSpanHz: 1_750,
                turboWhineGain: 0.040,
                turboFlutterGain: 0.34,
                turboFlutterRateHz: 12.0,
                bovHissGain: 0.22,
                gearboxWhineGain: 0.015,
                reverseWhineGain: 0.05,
                shiftClunkGain: 0.32,
                upshiftPopGain: 0.34,
                downshiftBlipGain: 0.44,
                overrunCrackleIntensity: 0.26,
                tireSquealGain: 0.44,
                gravelSprayGain: 0.48
            )

        case .roadInline4:
            // Refined muted sporty street coupe: smooth, warm idle, clean transitions.
            return VehicleAudioProfile(
                name: Preset.roadInline4.rawValue,
                layout: .inline4Street,
                exhaustBaseGain: 0.64,
                intakeRoarGain: 0.30,
                mechanicalTickGain: 0.01,
                firingRoughness: 0.04,
                halfOrderWeight: 0.10,
                subBassWeight: 0.32,
                midHarmonicWeight: 0.55,
                exhaustDrive: 1.25,
                exhaustPipeDelayMs: 7.2,
                exhaustPipeFeedback: 0.12,
                exhaustLowFormantHz: 108,
                exhaustMidFormantHz: 275,
                mufflerMaxCutoffHz: 1_320,
                revLimiterCutHz: 13.0,
                hasTurbo: true,
                turboSpoolTime: 0.60,
                turboWhineBaseHz: 1_300,
                turboWhineSpanHz: 1_100,
                turboWhineGain: 0.012,
                turboFlutterGain: 0.05,
                turboFlutterRateHz: 14.0,
                bovHissGain: 0.07,
                gearboxWhineGain: 0.004,
                reverseWhineGain: 0.03,
                shiftClunkGain: 0.16,
                upshiftPopGain: 0.08,
                downshiftBlipGain: 0.22,
                overrunCrackleIntensity: 0.05,
                tireSquealGain: 0.28,
                gravelSprayGain: 0.45
            )
        }
    }
}
