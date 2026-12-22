// SPDX-License-Identifier: GPL-2.0-or-later
import AndariumCore
import AndariumCoreTestSupport
import Foundation
import Testing
@testable import Andarium

/// With custom coordinates the Location switch neither asks iOS nor depends on
/// its access, the guest gets the typed position, and going back to this
/// device asks iOS as the switch does. Nothing here reads a real location.
@MainActor
struct CustomLocationFlowTests {
    private let host = HostDevice(
        name: "iPad", processorCount: 6, memory: MemoryPolicy(maximumsMiB: [4096]), freeStorageBytes: 40_000_000_000
    )
    private let place = CustomLocation(latitude: 51.50073, longitude: -0.12463)

    private struct Setup {
        let model: AppModel
        let driver: StubDriver
        let system: FakeLocationAccess
        let receiver: RecordingReceiver
        let session: LocationSession
    }

    /// The device's wiring, with the session set as `LiveRuntime.updateLocation`
    /// sets it, for a normal run in front.
    private func setup(_ access: LocationAuthorization = .notDetermined, custom: Bool = true, on: Bool = false) -> Setup {
        let system = SystemInfo(
            version: "17", release: "r2", kernel: "Linux 6.18",
            architecture: "arm64, 4 KiB pages", appVersion: "1"
        )
        var guest = Guest.fresh(on: host)
        guest.location = on
        guest.customLocation = place
        guest.locationSource = custom ? .custom : .device
        let model = AppModel(guest: guest, host: host, system: system, capabilities: .device, createRequirementBytes: 1)
        let driver = StubDriver(plan: .normal)
        model.driver = driver
        model.openSettings = {}
        let fake = FakeLocationAccess(access)
        let receiver = RecordingReceiver()
        let session = LocationSession(updates: receiver, sink: receiver)
        model.location = LocationController(model: model, source: fake) { [weak model] in
            guard let model else { return }
            session.update(
                enabled: model.locationShownOn, authorization: model.locationAuthorization,
                foreground: true, running: true, custom: model.guest?.activeCustomLocation)
        }
        return Setup(model: model, driver: driver, system: fake, receiver: receiver, session: session)
    }

    @Test(arguments: [LocationAuthorization.notDetermined, .denied, .restricted, .servicesOff])
    func turningItOnWithCustomCoordinatesAsksNothing(_ access: LocationAuthorization) throws {
        let s = setup(access)
        s.model.setLocation(true)
        #expect(s.system.asked == 0)
        #expect(s.model.permissionPrompt == nil)
        #expect(s.model.guest?.location == true && s.model.locationShownOn)
        #expect(s.model.effectiveLocationAuthorization == .precise)
        s.session.receiverPower(true)
        #expect(s.session.isLocating && s.session.isCustom)
        let fix = try #require(s.receiver.reports.last)
        #expect(fix.latitude == place.latitude && fix.longitude == place.longitude && !fix.approximate)
        #expect(!s.receiver.reading)
        #expect(s.driver.savedGuest?.location == true)
    }

    @Test func iOSTakingItsAccessAwayLeavesACustomPositionOn() {
        let s = setup(.precise, on: true)
        s.model.location?.refresh()
        s.session.receiverPower(true)
        #expect(s.session.isLocating)
        s.system.answer(.denied)
        #expect(s.model.guest?.location == true && s.model.locationShownOn)
        #expect(s.session.isLocating)
        s.system.answer(.notDetermined)
        #expect(s.model.guest?.location == true && s.session.isLocating)
    }

    @Test func choosingCustomCoordinatesInARunReplacesThisDevicesPosition() throws {
        let s = setup(.precise, custom: false, on: true)
        s.model.location?.refresh()
        s.session.receiverPower(true)
        #expect(s.receiver.reading && !s.session.isCustom)
        let moved = CustomLocation(latitude: 40.68925, longitude: -74.04450, accuracy: 10)
        s.model.setLocationSource(.custom, custom: moved)
        #expect(s.session.isCustom && s.session.isLocating && !s.receiver.reading)
        #expect(try #require(s.receiver.reports.last).latitude == moved.latitude)
        #expect(s.driver.savedGuest?.locationSource == .custom)
        #expect(s.driver.savedGuest?.customLocation == moved)
    }

    @Test func goingBackToThisDeviceWithTheSwitchOnAsksIOSTheFirstTime() {
        let s = setup(.notDetermined, on: true)
        s.model.location?.refresh()
        #expect(s.model.locationShownOn)
        s.model.setLocationSource(.device, custom: nil)
        #expect(s.system.asked == 1)
        #expect(s.model.guest?.locationSource == .device)
        // The position stays for the next time Custom is chosen.
        #expect(s.model.guest?.customLocation == place)
        s.system.answer(.precise)
        #expect(s.model.locationShownOn)
        s.session.receiverPower(true)
        #expect(s.receiver.reading && !s.session.isCustom)
    }

    @Test func goingBackToThisDeviceWhereIOSRefusesTurnsItOffAndSaysWhy() {
        let s = setup(.denied, on: true)
        s.model.location?.refresh()
        s.session.receiverPower(true)
        #expect(s.session.isLocating)
        s.model.setLocationSource(.device, custom: nil)
        #expect(s.model.permissionPrompt == .location)
        #expect(s.model.guest?.location == false && !s.model.locationShownOn)
        #expect(!s.session.isLocating)
    }

    @Test func anInvalidPositionIsNotSavedAndTheSourceStaysThisDevice() {
        let s = setup(.precise, custom: false)
        s.model.setLocationSource(.custom, custom: CustomLocation(latitude: 123, longitude: 0))
        #expect(s.model.guest?.locationSource == .custom)  // the stored valid `place` is used
        #expect(s.model.guest?.customLocation == place)

        var guest = s.model.guest
        guest?.customLocation = nil
        guest?.locationSource = .device
        s.model.guest = guest
        s.model.setLocationSource(.custom, custom: CustomLocation(latitude: 123, longitude: 0))
        #expect(s.model.guest?.locationSource == .device && s.model.guest?.customLocation == nil)
    }

    @Test func theNoticeAndTheReportFollowTheCustomSource() throws {
        let s = setup(.denied, on: true)
        s.model.location?.refresh()
        #expect(s.model.locationNoticeCause == nil)
        let entry = try #require(s.model.locationReportEntry())
        let text = String(decoding: entry.data, as: UTF8.self)
        #expect(text.contains("location source: custom") && text.contains("location switch: on"))
        #expect(!text.contains("51.5") && !text.contains("0.124"))
    }

    @Test func theRowSaysTheSource() {
        #expect(LocationSourceWords.subtitle(source: .device, custom: place) == "This device")
        #expect(LocationSourceWords.subtitle(source: .custom, custom: place) == "Custom coordinates · 51.50073, -0.12463")
    }
}
