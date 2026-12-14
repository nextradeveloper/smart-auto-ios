import XCTest
@testable import SmartAuto

final class ButtonPairingTests: XCTestCase {
    private func button(_ code: Int) throws -> ForwardedButton {
        try XCTUnwrap(ForwardedButton(code: code, type: 2))
    }

    func testPairingIsAvailableWithoutGrantingInstallerAccess() throws {
        XCTAssertEqual(Set(DashModel.all.filter(\.canPairButtons).map(\.id)),
                       ["368G", "368G ETC (2026)", "368D", "368K", "368E ETC", "703F", "350D", "350E", "150X"])
        XCTAssertEqual(Set(DashModel.all.filter(\.canCheck).map(\.id)), ["368G", "368D"])
        for model in DashModel.all where !model.canPairButtons {
            XCTAssertNil(ButtonPairing(model: model))
        }
        for model in DashModel.all where ["368D", "368K"].contains(model.id) {
            let draft = try XCTUnwrap(ButtonPairing(model: model))
            XCTAssertEqual(draft.prompts, [.mod, .set])
        }
    }

    func testFiveWayJoystickIsLearnedFromObservedCodesOnly() throws {
        var draft = try XCTUnwrap(ButtonPairing(model: .g368ETC))
        XCTAssertEqual(draft.prompts, [.ok, .up, .down, .left, .right])
        let expected: [CarPlayControl] = [.select, .knobPrevious, .knobNext, .back, .home]
        for index in expected.indices {
            let input = PairedButtonInput.easyConn(try button(5100 + index))
            draft.receive(input)
            draft.receive(input) // duplicate packet before the rider arms the second press
            draft.advance(skip: false)
            XCTAssertEqual(draft.index, index)
            draft.confirmAgain()
            draft.receive(input)
            draft.advance(skip: false)
        }
        let saved = try XCTUnwrap(draft.result)
        for index in expected.indices {
            XCTAssertEqual(saved.control(for: .easyConn(try button(5100 + index))), expected[index])
        }
        XCTAssertNil(saved.control(for: .easyConn(try button(4359))))
        XCTAssertNil(saved.control(for: .sender(.init(button: .ok, press: .short))))
        draft.setAction(.playPause, at: 4)
        XCTAssertEqual(draft.result?.control(for: .easyConn(try button(5104))), .playPause)
    }

    func testNoSignalMismatchAndDuplicateCannotCreatePhantomBindings() throws {
        var draft = try XCTUnwrap(ButtonPairing(model: .g368ETC))
        let key = PairedButtonInput.easyConn(try button(5222))
        draft.receive(key)
        draft.confirmAgain()
        draft.receive(.easyConn(try button(5223)))
        XCTAssertEqual(draft.stage, .different)
        draft.retry()
        draft.receive(key)
        draft.confirmAgain()
        draft.receive(key)
        draft.advance(skip: false)
        draft.receive(key)
        XCTAssertEqual(draft.stage, .duplicate)
        draft.advance(skip: false)
        XCTAssertEqual(draft.index, 1)
        while draft.current != nil { draft.advance(skip: true) }
        XCTAssertEqual(draft.result?.bindings.count, 1)
        for model in DashModel.all where model.canPairButtons {
            var silent = try XCTUnwrap(ButtonPairing(model: model))
            for _ in silent.prompts { silent.advance(skip: true) }
            XCTAssertNil(silent.result)
        }
    }

    func testSenderOnlyAfterGreetingAndReadyAndNoSecondRoute() throws {
        var sender = DashSenderSession()
        let event = try XCTUnwrap(DashKeyMessage(line: "KEY MOD SHORT"))
        XCTAssertFalse(sender.accept(event))
        XCTAssertTrue(sender.accept(.hello(version: 4)))
        XCTAssertTrue(sender.accept(.status(.unsupported)))
        XCTAssertFalse(sender.accept(event))
        XCTAssertTrue(sender.accept(.status(.ready)))
        XCTAssertTrue(sender.accept(event))
        guard case .key(let key) = event else { return XCTFail() }
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368K" })
        var session = ForwardedButtonSession(connected: true)
        session.startPairing(for: model)
        let id = try XCTUnwrap(session.testID)
        session.captureSender(key)
        session.changePairing(id) { $0.confirmAgain() }
        session.capture(try button(4359))
        session.captureSender(key)
        session.changePairing(id) { $0.advance(skip: false) }
        session.capture(try button(4359))
        XCTAssertEqual(session.pairing?.stage, .listening)
        session.changePairing(id) { $0.advance(skip: true) }
        let saved = try XCTUnwrap(session.pairing?.result)
        XCTAssertEqual(saved.control(for: .sender(key)), .knobNext)
        XCTAssertNil(saved.control(for: .easyConn(try button(4359))))
        XCTAssertNil(saved.control(for: .sender(.init(button: .mod, press: .long))))
        session.finish()
        XCTAssertNil(session.pairing)
    }

    @MainActor
    func testVehicleScopedSaveReloadDisconnectAndReset() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let bike = BikeDataStore(defaults: defaults)
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368D" })
        let key = try button(5501)
        bike.selectVehicle("A")
        bike.chooseModel(model)
        bike.setAction(.previous, for: key)
        bike.forwardedButtons.startPairing(for: model)
        XCTAssertNil(bike.forwardedButtons.testID)
        bike.forwardedButtons = ForwardedButtonSession(connected: true)
        bike.forwardedButtons.startPairing(for: model)
        let id = try XCTUnwrap(bike.forwardedButtons.testID)
        XCTAssertNil(bike.receiveForwardedButton(key))
        XCTAssertFalse(bike.savePairing(id))
        bike.forwardedButtons.changePairing(id) { $0.confirmAgain() }
        XCTAssertNil(bike.receiveForwardedButton(key))
        bike.forwardedButtons.changePairing(id) {
            $0.advance(skip: false)
            $0.advance(skip: true)
        }
        XCTAssertTrue(bike.savePairing(id))
        XCTAssertFalse(bike.profile.installed)
        XCTAssertEqual(bike.receiveForwardedButton(key), .knobNext)
        bike.setPairedAction(.back, for: .mod)
        XCTAssertEqual(bike.receiveForwardedButton(key), .back)
        bike.forwardedButtons.startPairing(for: model)
        let stale = try XCTUnwrap(bike.forwardedButtons.testID)
        bike.forwardedButtons = ForwardedButtonSession()
        XCTAssertFalse(bike.savePairing(stale))
        XCTAssertNil(bike.receiveForwardedButton(key))
        bike.selectVehicle("B")
        XCTAssertNil(bike.pairedButtons)
        bike.selectVehicle("A")
        bike.forwardedButtons = ForwardedButtonSession(connected: true)
        XCTAssertEqual(bike.receiveForwardedButton(key), .back)
        bike.chooseModel(.g368ETC)
        XCTAssertNil(bike.pairedButtons)
        bike.chooseModel(model)
        XCTAssertEqual(bike.receiveForwardedButton(key), .back)
        bike.resetPairing()
        XCTAssertEqual(bike.receiveForwardedButton(key), .knobPrevious)
    }
}
