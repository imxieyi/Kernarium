// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import SwiftUI

/// The words of the Location source row and its sheet, in one place so the
/// text can change without touching the logic.
enum LocationSourceWords {
    static let title = String(localized: "Location source")
    static let device = String(localized: "This device")
    static let custom = String(localized: "Custom coordinates")
    static let editName = String(localized: "Edit location source")
    static let invalid = String(localized: "Latitude is −90 to 90 and longitude −180 to 180, in decimal degrees.")
    static let note = String(localized: "With custom coordinates, Android sees this position as a precise GPS fix and iOS’s location is neither read nor asked for.")

    /// The line under the row's title: the source, and the coordinates when
    /// they are custom.
    static func subtitle(source: LocationSource, custom: CustomLocation?) -> String {
        guard source == .custom, let location = custom else { return device }
        return "\(Self.custom) · \(coordinates(location))"
    }

    /// "37.33490, −122.00900": five decimals, about a meter.
    static func coordinates(_ location: CustomLocation) -> String {
        "\(degrees(location.latitude)), \(degrees(location.longitude))"
    }

    static func degrees(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(5)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }
}

/// Under the Location switch: where the position comes from, with Edit
/// opening the sheet that chooses it. It applies at once, in a run too.
struct LocationSourceRow: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false

    var body: some View {
        let guest = model.guest
        let source = guest?.locationSource ?? .device
        SystemRow(
            symbol: source == .custom ? "mappin.and.ellipse" : "iphone.gen3",
            title: LocationSourceWords.title,
            subtitle: LocationSourceWords.subtitle(source: source, custom: guest?.customLocation),
            button: SystemRowButton(
                title: SystemRowButton.edit, identifier: "home-location-source-edit",
                accessibilityName: LocationSourceWords.editName,
                action: { editing = true }))
            .sheet(isPresented: $editing) {
                CustomLocationSheet(
                    source: source, location: guest?.customLocation
                ) { source, location in
                    model.setLocationSource(source, custom: location)
                }
            }
    }
}

/// The sheet that chooses the Location source and types a custom position.
struct CustomLocationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var source: LocationSource
    @State private var latitude: String
    @State private var longitude: String
    @State private var altitude: String
    @State private var accuracy: String
    let save: (LocationSource, CustomLocation?) -> Void

    init(source: LocationSource, location: CustomLocation?, save: @escaping (LocationSource, CustomLocation?) -> Void) {
        _source = State(initialValue: source)
        _latitude = State(initialValue: location.map { LocationSourceWords.degrees($0.latitude) } ?? "")
        _longitude = State(initialValue: location.map { LocationSourceWords.degrees($0.longitude) } ?? "")
        _altitude = State(initialValue: location?.altitude.map { Self.plain($0) } ?? "")
        _accuracy = State(initialValue: Self.plain(location?.accuracy ?? CustomLocation.defaultAccuracy))
        self.save = save
    }

    /// The position the fields hold, when every filled field reads and is in
    /// range; nil otherwise.
    private var typed: CustomLocation? {
        guard let latitude = CustomLocation.degrees(from: latitude),
              let longitude = CustomLocation.degrees(from: longitude)
        else { return nil }
        var location = CustomLocation(latitude: latitude, longitude: longitude)
        let altitudeText = altitude.trimmingCharacters(in: .whitespaces)
        if !altitudeText.isEmpty {
            guard let value = CustomLocation.degrees(from: altitudeText) else { return nil }
            location.altitude = value
        }
        let accuracyText = accuracy.trimmingCharacters(in: .whitespaces)
        if !accuracyText.isEmpty {
            guard let value = CustomLocation.degrees(from: accuracyText) else { return nil }
            location.accuracy = value
        }
        return location.isValid ? location : nil
    }

    private var canSave: Bool { source == .device || typed != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(LocationSourceWords.title, selection: $source) {
                        Text(LocationSourceWords.device).tag(LocationSource.device)
                        Text(LocationSourceWords.custom).tag(LocationSource.custom)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("location-source-picker")
                } footer: {
                    Text(LocationSourceWords.note)
                }
                if source == .custom {
                    Section {
                        field("Latitude", text: $latitude, placeholder: "37.33490", identifier: "location-latitude")
                        field("Longitude", text: $longitude, placeholder: "-122.00900", identifier: "location-longitude")
                        Button {
                            if let pasted = UIPasteboard.general.string, let pair = CustomLocation.pair(from: pasted) {
                                latitude = LocationSourceWords.degrees(pair.latitude)
                                longitude = LocationSourceWords.degrees(pair.longitude)
                            }
                        } label: {
                            Label("Paste “latitude, longitude”", systemImage: "doc.on.clipboard")
                        }
                    } header: {
                        Text("Position")
                    } footer: {
                        Text("Decimal degrees, as a map app copies them. South and west are negative.")
                    }
                    Section {
                        field("Altitude (m)", text: $altitude, placeholder: String(localized: "None"), identifier: "location-altitude")
                        field("Accuracy (m)", text: $accuracy, placeholder: Self.plain(CustomLocation.defaultAccuracy), identifier: "location-accuracy")
                    } header: {
                        Text("Optional")
                    }
                    if typed == nil, !(latitude.isEmpty && longitude.isEmpty) {
                        Section {
                            Label(LocationSourceWords.invalid, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .navigationTitle(LocationSourceWords.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(source, source == .custom ? typed : nil)
                        dismiss()
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("location-source-save")
                }
            }
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, placeholder: String, identifier: String) -> some View {
        LabeledContent(title) {
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
        }
    }

    /// A number without a fraction when it has none: "5", "12.5".
    private static func plain(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }
}
