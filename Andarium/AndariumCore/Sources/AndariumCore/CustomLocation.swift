// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Where the guest's GNSS receiver takes its position from.
public enum LocationSource: String, Codable, Equatable, Sendable {
    /// This device's own position, read from iOS.
    case device
    /// A position the person typed (`CustomLocation`). iOS is not read and
    /// not asked.
    case custom
}

/// A position the person chose for the guest. It is reported as a precise,
/// stationary fix, dated afresh every period, as a receiver that stands still
/// reports it.
public struct CustomLocation: Codable, Equatable, Sendable {
    /// WGS 84, in degrees.
    public var latitude: Double
    public var longitude: Double
    /// Meters above sea level, when the person gave one.
    public var altitude: Double?
    /// The horizontal accuracy the guest is told, in meters.
    public var accuracy: Double

    public static let defaultAccuracy = 5.0
    /// The accuracies the person may give: finer than a meter is no receiver,
    /// coarser than 10 km is no position.
    public static let accuracyRange = 1.0...10_000.0
    /// Altitudes the person may give: below the Dead Sea shore and above
    /// Everest are typos.
    public static let altitudeRange = -500.0...9_000.0

    public init(latitude: Double, longitude: Double, altitude: Double? = nil, accuracy: Double = defaultAccuracy) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.accuracy = accuracy
    }

    /// Every value is finite and in range.
    public var isValid: Bool {
        guard latitude.isFinite, abs(latitude) <= 90, longitude.isFinite, abs(longitude) <= 180,
            accuracy.isFinite, Self.accuracyRange.contains(accuracy)
        else { return false }
        if let altitude { return altitude.isFinite && Self.altitudeRange.contains(altitude) }
        return true
    }

    /// The fix the guest is given at `utcNanoseconds`: precise, standing
    /// still, with no speed or course (a receiver that does not know them
    /// leaves them out).
    public func fix(at utcNanoseconds: Int64) -> LocationFix {
        LocationFix(
            utcNanoseconds: utcNanoseconds, latitude: latitude, longitude: longitude, approximate: false,
            altitude: altitude, horizontalAccuracy: accuracy, verticalAccuracy: altitude == nil ? nil : accuracy)
    }

    /// Reads a coordinate the person typed: a decimal number, with a point or
    /// the locale's separator, optionally signed. nil for anything else.
    public static func degrees(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }

    /// Reads "lat, lon" pasted from a map ("37.3349, -122.0090"). nil unless
    /// both are there and in range.
    public static func pair(from text: String) -> (latitude: Double, longitude: Double)? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).filter { !$0.isEmpty }
        guard parts.count == 2, let latitude = Double(parts[0]), let longitude = Double(parts[1]),
            CustomLocation(latitude: latitude, longitude: longitude).isValid
        else { return nil }
        return (latitude, longitude)
    }
}

/// Calls back every period while it runs: what keeps a custom position fresh
/// in the guest's receiver, which widens a precise fix's accuracy once it is
/// older than 10 seconds. A test drives its own.
@MainActor
public protocol LocationTicker: AnyObject {
    /// Starts calling `tick` every `period`, the first time after one period.
    /// Starting again replaces the earlier `tick`.
    func start(every period: Duration, _ tick: @escaping @MainActor () -> Void)
    /// No further call.
    func stop()
}

/// The application's ticker: a task on the main actor that sleeps a period
/// between calls.
@MainActor
public final class TaskLocationTicker: LocationTicker {
    private var task: Task<Void, Never>?

    public init() {}

    public func start(every period: Duration, _ tick: @escaping @MainActor () -> Void) {
        task?.cancel()
        // The loop ends with the ticker: a ticker that is gone calls no one.
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: period)
                guard !Task.isCancelled, self != nil else { return }
                tick()
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }
}
