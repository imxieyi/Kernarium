// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing

@testable import AndariumCore

/// The position source and the receiver as a test plays them, with the
/// ticker the test fires by hand.
@MainActor
private final class CustomRig: LocationUpdates, LocationSink {
    enum Event: Equatable {
        case start, stop, discard, clear
        case report(LocationFix)
    }

    private(set) var events: [Event] = []
    private(set) var stream: LocationStream?
    let ticker = ManualTicker()

    func start(_ stream: LocationStream) {
        events.append(.start)
        self.stream = stream
    }
    func stop() { events.append(.stop) }
    func discard() { events.append(.discard) }
    func report(_ fix: LocationFix) { events.append(.report(fix)) }
    func clear() { events.append(.clear) }

    var ticking: Bool { ticker.ticking }
    var tickerStarts: Int { ticker.starts }
    func fire() { ticker.fire() }

    var starts: Int { events.filter { $0 == .start }.count }
    var clears: Int { events.filter { $0 == .clear }.count }
    var reports: [LocationFix] { events.compactMap { if case .report(let fix) = $0 { fix } else { nil } } }
    func forget() { events.removeAll() }
}

@MainActor
private final class ManualTicker: LocationTicker {
    private var tick: (@MainActor () -> Void)?
    private(set) var starts = 0
    var ticking: Bool { tick != nil }

    func start(every period: Duration, _ tick: @escaping @MainActor () -> Void) {
        #expect(period == LocationSession.customPeriod)
        starts += 1
        self.tick = tick
    }
    func stop() { tick = nil }
    func fire() { tick?() }
}

@MainActor
struct CustomLocationSessionTests {
    private final class Clocks {
        var wall: Int64 = 1_800_001_000 * 1_000_000_000
        var monotonic: Int64 = 5_000_000_000_000
        func pass(_ seconds: Double) {
            wall += Int64(seconds * 1e9)
            monotonic += Int64(seconds * 1e9)
        }
    }

    private let clocks = Clocks()
    private let place = CustomLocation(latitude: 48.85837, longitude: 2.29448, altitude: 35, accuracy: 4)

    private func rig() -> (LocationSession, CustomRig) {
        let rig = CustomRig()
        let clocks = clocks
        let session = LocationSession(
            updates: rig, sink: rig,
            clocks: LocationClocks(wall: { clocks.wall }, monotonic: { clocks.monotonic }), ticker: rig.ticker)
        return (session, rig)
    }

    private func reading(
        _ authorization: LocationAuthorization = .denied, custom: CustomLocation? = nil
    ) -> (LocationSession, CustomRig) {
        let (session, rig) = rig()
        session.update(
            enabled: true, authorization: authorization, foreground: true, running: true, custom: custom ?? place)
        session.receiverPower(true)
        return (session, rig)
    }

    @Test(arguments: [LocationAuthorization.notDetermined, .denied, .restricted, .servicesOff, .approximate, .precise])
    func aCustomPositionNeedsNoAccessAndNeverStartsCoreLocation(_ access: LocationAuthorization) throws {
        let (session, rig) = reading(access)
        #expect(session.isLocating && session.isCustom)
        #expect(rig.starts == 0)
        let fix = try #require(rig.reports.last)
        #expect(fix.latitude == place.latitude && fix.longitude == place.longitude)
        #expect(fix.approximate == false)
        #expect(fix.horizontalAccuracy == 4 && fix.altitude == 35)
        #expect(fix.speed == nil && fix.course == nil)
        #expect(fix.utcNanoseconds == clocks.wall)
        #expect(rig.ticking)
    }

    @Test func itIsReportedAgainEveryPeriodDatedThen() throws {
        let (session, rig) = reading()
        rig.forget()
        for _ in 0..<3 {
            clocks.pass(1)
            rig.fire()
        }
        #expect(session.isLocating)
        let times = rig.reports.map(\.utcNanoseconds)
        #expect(times.count == 3)
        #expect(times == times.sorted() && Set(times).count == 3)
        #expect(times.last == clocks.wall)
    }

    @Test func nothingIsReportedUntilTheGuestPowersItsReceiver() {
        let (session, rig) = rig()
        session.update(enabled: true, authorization: .precise, foreground: true, running: true, custom: place)
        #expect(rig.reports.isEmpty && !rig.ticking && !session.isLocating)
        session.receiverPower(true)
        #expect(rig.reports.count == 1)
        session.receiverPower(false)
        #expect(!rig.ticking && !session.isLocating)
        #expect(rig.events.last == .clear)
    }

    @Test func theSwitchTheFrontAndTheRunEachStopIt() {
        for change in 0..<3 {
            let (session, rig) = reading()
            session.update(
                enabled: change != 0, authorization: .denied, foreground: change != 1, running: change != 2,
                custom: place)
            #expect(!session.isLocating && !rig.ticking)
            #expect(rig.clears >= 1)
            rig.forget()
            rig.fire()
            #expect(rig.reports.isEmpty)
        }
    }

    @Test func movingThePositionWithdrawsTheOldOneAndReportsTheNewAtOnce() throws {
        let (session, rig) = reading()
        rig.forget()
        let moved = CustomLocation(latitude: -33.85678, longitude: 151.21530)
        session.update(enabled: true, authorization: .denied, foreground: true, running: true, custom: moved)
        #expect(rig.events.first == .clear)
        let fix = try #require(rig.reports.last)
        #expect(fix.latitude == moved.latitude && fix.longitude == moved.longitude)
        #expect(fix.altitude == nil && fix.verticalAccuracy == nil)
        #expect(fix.horizontalAccuracy == CustomLocation.defaultAccuracy)
        #expect(session.isLocating)
    }

    @Test func goingBackToThisDeviceNeedsIOSAgain() {
        let (session, rig) = reading(.denied)
        rig.forget()
        session.update(enabled: true, authorization: .denied, foreground: true, running: true, custom: nil)
        #expect(!session.isLocating && !session.isCustom && !rig.ticking)
        #expect(rig.events.contains(.clear) && rig.starts == 0)
        // With access, this device's position is read as before.
        session.update(enabled: true, authorization: .precise, foreground: true, running: true, custom: nil)
        #expect(session.isLocating && rig.starts == 1)
    }

    @Test func aPositionOfCoreLocationIsIgnoredWhileTheCustomOneIsTaken() {
        let (session, rig) = rig()
        session.update(enabled: true, authorization: .precise, foreground: true, running: true)
        session.receiverPower(true)
        let stream = rig.stream
        session.update(enabled: true, authorization: .precise, foreground: true, running: true, custom: place)
        rig.forget()
        clocks.pass(1)
        stream?.deliver(LocationFix(
            utcNanoseconds: clocks.wall, latitude: 1, longitude: 1, approximate: false, horizontalAccuracy: 5))
        stream?.failed(.denied)
        #expect(rig.reports.isEmpty)
        #expect(session.failure == nil && session.isLocating)
    }

    @Test func aSessionThatIsGoneIsNotKeptAliveByItsTicker() {
        var (session, rig): (LocationSession?, CustomRig) = reading()
        #expect(session?.isLocating == true)
        weak let gone = session
        session = nil
        #expect(gone == nil)
        rig.forget()
        rig.fire()
        #expect(rig.reports.isEmpty)
    }

    @Test func anInvalidPositionIsNoCustomPosition() {
        let (session, rig) = rig()
        session.update(
            enabled: true, authorization: .denied, foreground: true, running: true,
            custom: CustomLocation(latitude: 91, longitude: 0))
        session.receiverPower(true)
        #expect(!session.isCustom && !session.isLocating && rig.reports.isEmpty)
    }

    @Test func aStepOfTheWallClockBeginsANewReadingThatReportsItself() {
        let (session, rig) = reading()
        rig.forget()
        clocks.wall += 3_600 * 1_000_000_000
        rig.fire()
        #expect(rig.events.first == .clear)
        #expect(rig.reports.count == 1)
        #expect(rig.reports.last?.utcNanoseconds == clocks.wall)
        #expect(session.isLocating && rig.ticking && rig.tickerStarts == 2)
    }

    @Test func theFirstAnswerOfALaunchIsNoChangeOfACustomPosition() {
        let (session, rig) = reading(.notDetermined)
        rig.forget()
        session.update(enabled: true, authorization: .precise, foreground: true, running: true, custom: place)
        // A new reading (an answer is a change) withdraws and reports again at once.
        #expect(session.isLocating)
        #expect(rig.reports.count <= 1)
    }
}

struct CustomLocationTests {
    @Test func aPositionIsValidOnlyInRange() {
        #expect(CustomLocation(latitude: 0, longitude: 0).isValid)
        #expect(CustomLocation(latitude: 90, longitude: -180).isValid)
        #expect(!CustomLocation(latitude: 90.0001, longitude: 0).isValid)
        #expect(!CustomLocation(latitude: 0, longitude: 180.5).isValid)
        #expect(!CustomLocation(latitude: .nan, longitude: 0).isValid)
        #expect(!CustomLocation(latitude: 0, longitude: 0, accuracy: 0.5).isValid)
        #expect(!CustomLocation(latitude: 0, longitude: 0, accuracy: 20_000).isValid)
        #expect(!CustomLocation(latitude: 0, longitude: 0, altitude: 12_000).isValid)
        #expect(CustomLocation(latitude: 0, longitude: 0, altitude: -400).isValid)
    }

    @Test func typedDegreesAcceptAPointOrACommaAndASign() {
        #expect(CustomLocation.degrees(from: " 37.3349 ") == 37.3349)
        #expect(CustomLocation.degrees(from: "-122,009") == -122.009)
        #expect(CustomLocation.degrees(from: "+12") == 12)
        #expect(CustomLocation.degrees(from: "") == nil)
        #expect(CustomLocation.degrees(from: "north") == nil)
        #expect(CustomLocation.degrees(from: "inf") == nil)
    }

    @Test func aPairPastedFromAMapIsRead() throws {
        let pair = try #require(CustomLocation.pair(from: "37.33490, -122.00900"))
        #expect(pair.latitude == 37.3349 && pair.longitude == -122.009)
        #expect(CustomLocation.pair(from: "48.85837 2.29448")?.longitude == 2.29448)
        #expect(CustomLocation.pair(from: "91, 0") == nil)
        #expect(CustomLocation.pair(from: "1, 2, 3") == nil)
        #expect(CustomLocation.pair(from: "Paris") == nil)
    }
}

struct GuestLocationSourceTests {
    private let ipad = HostDevice(
        name: "iPad", processorCount: 6, memory: MemoryPolicy(maximumsMiB: [4096]), freeStorageBytes: 40_000_000_000)

    @Test func aGuestStoredBeforeTheChoiceTakesThisDevicesPosition() throws {
        let before = Data(#"{"cores":2,"memoryMiB":1024,"capacityGiB":8,"microphone":false,"includeInBackups":false,"location":true}"#.utf8)
        let guest = try JSONDecoder().decode(Guest.self, from: before)
        #expect(guest.location)
        #expect(guest.locationSource == .device && guest.customLocation == nil && guest.activeCustomLocation == nil)
        #expect(Guest.fresh(on: ipad).locationSource == .device)
    }

    @Test func theChoiceAndThePositionAreKeptThroughSaveAndErase() throws {
        var guest = Guest.fresh(on: ipad)
        guest.customLocation = CustomLocation(latitude: 35.65858, longitude: 139.74543, altitude: 40, accuracy: 3)
        guest.locationSource = .custom
        let decoded = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest))
        #expect(decoded.locationSource == .custom)
        #expect(decoded.activeCustomLocation == guest.customLocation)
        let erased = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest.erased))
        #expect(erased.activeCustomLocation == guest.customLocation)
        // Back to this device: the position stays for the next time.
        guest.locationSource = .device
        let back = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest))
        #expect(back.activeCustomLocation == nil && back.customLocation == guest.customLocation)
    }

    @Test(arguments: [
        #""locationSource":"custom""#,
        #""locationSource":"custom","customLocation":{"latitude":95,"longitude":0,"accuracy":5}"#,
        #""locationSource":"custom","customLocation":"Paris""#,
        #""locationSource":"satellite","customLocation":{"latitude":1,"longitude":2,"accuracy":5}"#,
        #""locationSource":7"#,
    ])
    func aStoredChoiceThisVersionCannotUseFallsBackToThisDevice(_ fields: String) throws {
        let data = Data(#"{"cores":2,"memoryMiB":1024,"capacityGiB":8,"microphone":false,"includeInBackups":false,\#(fields)}"#.utf8)
        let guest = try JSONDecoder().decode(Guest.self, from: data)
        #expect(guest.locationSource == .device && guest.activeCustomLocation == nil)
        // The other choices load as stored.
        #expect(guest.cores == 2 && guest.capacityGiB == 8)
    }

    @Test func aGuestMadeWithAnInvalidPositionTakesThisDevices() {
        let guest = Guest(
            cores: 2, memoryMiB: 1024, capacityGiB: 8, locationSource: .custom,
            customLocation: CustomLocation(latitude: 200, longitude: 0))
        #expect(guest.locationSource == .device && guest.activeCustomLocation == nil)
    }
}

struct LocationReportSourceTests {
    @Test func theReportNamesTheSourceButNoPosition() {
        let text = LocationReport.text(switchOn: true, access: .denied, source: .custom, requests: 2)
        #expect(text.contains("location source: custom"))
        #expect(LocationReport.text(switchOn: true, access: .precise, requests: 0).contains("location source: this device"))
        #expect(text.filter(\.isNumber) == "2")
    }
}
