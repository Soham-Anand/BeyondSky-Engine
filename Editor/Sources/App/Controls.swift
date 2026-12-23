/// Small reusable controls for the panels.

import BeyondSky
import SwiftUI

/// A labelled slider with its value shown.
struct ValueSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var format: String = "%.1f"

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value)).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            Slider(value: $value, in: range)
        }
    }
}

/// A number you can type.
struct NumberField: View {
    let title: String
    @Binding var value: Float

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
        }
        .font(.callout)
    }
}

/// Three numbers side by side, for positions and sizes.
struct VectorField: View {
    let title: String
    @Binding var value: Vec3

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout)
            HStack(spacing: 4) {
                component("X", \.x, .red)
                component("Y", \.y, .green)
                component("Z", \.z, .blue)
            }
        }
    }

    private func component(_ label: String, _ path: WritableKeyPath<Vec3, Float>, _ color: Color) -> some View {
        HStack(spacing: 2) {
            Text(label).font(.caption.bold()).foregroundStyle(color)
            TextField(label, value: Binding(get: { value[keyPath: path] }, set: { value[keyPath: path] = $0 }),
                      format: .number.precision(.fractionLength(0...2)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
        }
    }
}

/// An angle shown in degrees but stored in radians.
struct AngleField: View {
    let title: String
    @Binding var radians: Float

    var body: some View {
        NumberField(title: "\(title) (°)", value: Binding(get: { (radians.radiansToDegrees * 10).rounded() / 10 },
                                                          set: { radians = $0.degreesToRadians }))
    }
}

/// A colour picker for a Vec3 colour.
struct ColorField: View {
    let title: String
    @Binding var value: Vec3

    var body: some View {
        ColorPicker(title, selection: Binding(
            get: { Color(.sRGB, red: Double(value.x), green: Double(value.y), blue: Double(value.z)) },
            set: { color in
                let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
                value = Vec3(Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent))
            }), supportsOpacity: false)
        .font(.callout)
    }
}

/// A titled group in a panel.
struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.bold()).foregroundStyle(.secondary)
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

/// A small header bar for each panel, like Unreal's tab strips.
struct PanelHeader: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title).font(.callout.bold())
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
