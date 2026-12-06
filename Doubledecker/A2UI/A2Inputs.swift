import SwiftUI

/// The input components. Each reads its value through its `value` binding
/// and writes changes back to the data model, which sends them to the
/// daemon so agents can read what was entered.
struct A2Input: View {
    let context: A2Context
    let component: JSONValue
    let scope: String

    private var surface: A2Surface { context.surface }
    private var binding: JSONValue? { component["value"] }
    private var label: String { surface.string(component["label"], scope: scope) ?? "" }

    var body: some View {
        switch component["component"]?.string {
        case "TextField": textField
        case "CheckBox": checkBox
        case "ChoicePicker": choicePicker
        case "Slider": slider
        default: dateTime
        }
    }

    // MARK: TextField

    private var text: Binding<String> {
        Binding(
            get: { surface.string(binding, scope: scope) ?? "" },
            set: { surface.write(.string($0), binding: binding, scope: scope) })
    }

    @ViewBuilder
    private var textField: some View {
        let placeholder = surface.string(component["placeholder"], scope: scope) ?? ""
        LabeledContent(label) {
            switch component["variant"]?.string {
            case "longText":
                TextField(placeholder, text: text, axis: .vertical)
                    .lineLimit(3 ... 8)
            case "obscured":
                SecureField(placeholder, text: text)
            case "number":
                TextField(placeholder, text: Binding(
                    get: { surface.string(binding, scope: scope) ?? "" },
                    set: { value in
                        let written: JSONValue = Double(value).map(JSONValue.number) ?? .string(value)
                        surface.write(written, binding: binding, scope: scope)
                    }))
                    .monospacedDigit()
            default:
                TextField(placeholder, text: text)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    // MARK: CheckBox

    private var checkBox: some View {
        Toggle(label, isOn: Binding(
            get: { surface.bool(binding, scope: scope) },
            set: { surface.write(.bool($0), binding: binding, scope: scope) }))
            .toggleStyle(.checkbox)
    }

    // MARK: ChoicePicker

    private var options: [(label: String, value: String)] {
        (component["options"]?.array ?? []).map {
            (surface.string($0["label"], scope: scope) ?? "", $0["value"]?.string ?? "")
        }
    }

    private var chosen: [String] {
        surface.list(binding, scope: scope).compactMap(\.string)
    }

    private func choose(_ values: [String]) {
        surface.write(.array(values.map(JSONValue.string)), binding: binding, scope: scope)
    }

    @ViewBuilder
    private var choicePicker: some View {
        let multiple = component["variant"]?.string == "multipleSelection"
        let checkboxes = component["displayStyle"]?.string == "checkbox"
        let options = options
        LabeledContent(label) {
            if multiple {
                if checkboxes {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(options, id: \.value) { option in
                            Toggle(option.label, isOn: Binding(
                                get: { chosen.contains(option.value) },
                                set: { on in
                                    choose(on ? chosen + [option.value] : chosen.filter { $0 != option.value })
                                }))
                                .toggleStyle(.checkbox)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        ForEach(options, id: \.value) { option in
                            let on = chosen.contains(option.value)
                            Button {
                                choose(on ? chosen.filter { $0 != option.value } : chosen + [option.value])
                            } label: {
                                Label(option.label, systemImage: on ? "checkmark" : "")
                                    .labelStyle(.titleAndIcon)
                            }
                            .buttonStyle(.bordered)
                            .tint(on ? .accentColor : nil)
                        }
                    }
                }
            } else {
                let selection = Binding(
                    get: { chosen.first ?? "" },
                    set: { choose([$0]) })
                if checkboxes {
                    Picker("", selection: selection) {
                        ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                } else if options.count <= 5 {
                    Picker("", selection: selection) {
                        ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                } else {
                    Picker("", selection: selection) {
                        ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }

    // MARK: Slider

    private var slider: some View {
        let minimum = component["min"]?.number ?? 0
        let maximum = max(component["max"]?.number ?? 1, minimum + 0.0001)
        let steps = component["steps"]?.number
        let value = Binding(
            get: { min(maximum, max(minimum, surface.number(binding, scope: scope) ?? minimum)) },
            set: { surface.write(.number($0), binding: binding, scope: scope) })
        return LabeledContent(label) {
            HStack {
                if let steps, steps > 0 {
                    Slider(value: value, in: minimum ... maximum, step: (maximum - minimum) / steps)
                } else {
                    Slider(value: value, in: minimum ... maximum)
                }
                Text(value.wrappedValue.formatted(.number.precision(.fractionLength(0 ... 2))))
                    .monospacedDigit()
                    .frame(minWidth: 36, alignment: .trailing)
            }
        }
    }

    // MARK: DateTimeInput

    private var dateTime: some View {
        var components: DatePickerComponents = []
        if component["enableDate"]?.bool ?? true { components.insert(.date) }
        if component["enableTime"]?.bool ?? false { components.insert(.hourAndMinute) }
        if components.isEmpty { components = .date }
        let date = Binding(
            get: { A2Dates.parse(surface.resolve(binding, scope: scope)) ?? Date() },
            set: { surface.write(.string(ISO8601DateFormatter().string(from: $0)), binding: binding, scope: scope) })
        return DatePicker(label, selection: date, displayedComponents: components)
    }
}
