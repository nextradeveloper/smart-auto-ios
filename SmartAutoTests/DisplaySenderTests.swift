import XCTest
@testable import SmartAuto

final class DisplaySenderTests: XCTestCase {
    func testAllDisplayLayoutsAndDirectionalActions() throws {
        for model in DashModel.all {
            var session = DashSenderSession(allowButtons: true)
            let greeting = try XCTUnwrap(DashKeyMessage(line: "BUTTONS 1 \(model.reportKey)"))
            XCTAssertTrue(session.accept(greeting))
            XCTAssertEqual(session.buttonModel, model)
            XCTAssertNil(session.version)
            let joystick = ["368G ETC (2026)", "368E ETC", "703F"].contains(model.id)
            let keys: [HandlebarKey.Button] = joystick ? [.ok, .up, .down, .left, .right] : [.mod, .set]
            XCTAssertTrue(session.accept(.status(.waiting)))
            XCTAssertFalse(session.accept(.key(.init(button: keys[0], press: .short))))
            XCTAssertTrue(session.accept(.status(.ready)))
            for button in HandlebarKey.Button.allCases {
                for press in ["SHORT", "LONG"] {
                    let message = try XCTUnwrap(DashKeyMessage(line: "KEY \(button.rawValue) \(press)"))
                    XCTAssertEqual(session.accept(message), keys.contains(button))
                }
            }
            XCTAssertFalse(session.accept(.mode(1)))
            XCTAssertFalse(session.accept(.raw(1)))
            XCTAssertFalse(session.accept(.data(["odo": "123"])))
            XCTAssertTrue(session.accept(.status(.unsupported)))
            XCTAssertFalse(session.accept(.key(.init(button: keys[0], press: .short))))
        }
        XCTAssertEqual(HandlebarMapping.defaultAction(.up, .short), .previous)
        XCTAssertEqual(HandlebarMapping.defaultAction(.down, .short), .next)
        XCTAssertEqual(HandlebarMapping.defaultAction(.left, .short), .back)
        XCTAssertEqual(HandlebarMapping.defaultAction(.right, .short), .home)
    }

    func testButtonOnlyStreamCannotSatisfyInstallerOrUnknownProfile() {
        var installer = DashSenderSession()
        XCTAssertFalse(installer.accept(.buttons(version: 1, model: "368D")))
        XCTAssertFalse(installer.accept(.status(.ready)))
        var consumer = DashSenderSession(allowButtons: true)
        XCTAssertFalse(consumer.accept(.buttons(version: 2, model: "368D")))
        XCTAssertFalse(consumer.accept(.buttons(version: 1, model: "unknown")))
        XCTAssertFalse(consumer.accept(.status(.ready)))
        XCTAssertTrue(consumer.accept(.hello(version: 4)))
        XCTAssertTrue(consumer.accept(.status(.ready)))
        XCTAssertFalse(consumer.accept(.key(.init(button: .up, press: .short))))
        XCTAssertTrue(consumer.accept(.key(.init(button: .mod, press: .short))))
    }

    func testSourceMustMatchTheSelectedBikeOrExplicitTrial() throws {
        let d = try XCTUnwrap(DashModel.all.first { $0.id == "368D" })
        let k = try XCTUnwrap(DashModel.all.first { $0.id == "368K" })
        var input = ForwardedButtonSession(connected: true)
        input.senderStatus(.buttons(version: 1, model: "368D"))
        XCTAssertFalse(input.acceptsSender(profile: d))
        input.senderStatus(.status(.ready))
        XCTAssertTrue(input.acceptsSender(profile: d))
        XCTAssertFalse(input.acceptsSender(profile: nil))
        XCTAssertFalse(input.acceptsSender(profile: k))
        input.begin(model: d)
        XCTAssertTrue(input.acceptsSender(profile: k))
        input.finish()
        XCTAssertFalse(input.acceptsSender(profile: k))
        input.senderStatus(.status(.waiting))
        XCTAssertFalse(input.acceptsSender(profile: d))
    }

    func testSubmissionRequiresAllPhysicalPressConfirmationsEvenWhenSilent() {
        for model in DashModel.all {
            var trial = DashButtonTrial(model: model, outcome: .running)
            for index in trial.prompts.indices {
                XCTAssertFalse(trial.permitsCollection)
                trial.advance(confirmed: true, at: 1000 * (index + 1))
            }
            XCTAssertTrue(trial.permitsCollection)
            XCTAssertEqual(trial.easyConnCount, 0)
            var skipped = DashButtonTrial(model: model, outcome: .running)
            for index in skipped.prompts.indices {
                skipped.advance(confirmed: index != 0, at: 1000 * (index + 1))
            }
            XCTAssertFalse(skipped.permitsCollection)
            for reason in [DashButtonTrial.Outcome.timedOut, .interrupted, .disconnected, .completed] {
                var partial = DashButtonTrial(model: model, outcome: .running)
                partial.advance(confirmed: true, at: 500)
                partial.finish(reason, at: 1000)
                XCTAssertFalse(partial.permitsCollection)
            }
        }
    }

    @MainActor
    func testReadyDisplayDoesNotDoubleFireMirroredEasyConnButton() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let bike = BikeDataStore(defaults: defaults)
        let key = try XCTUnwrap(ForwardedButton(code: 5501, type: 2))
        bike.chooseModel(.g368ETC)
        bike.setAction(.previous, for: key)
        bike.forwardedButtons = ForwardedButtonSession(connected: true)
        bike.forwardedButtons.senderStatus(.buttons(version: 1, model: DashModel.g368ETC.reportKey))
        XCTAssertEqual(bike.receiveForwardedButton(key), .knobPrevious)
        bike.forwardedButtons.senderStatus(.status(.ready))
        XCTAssertNil(bike.receiveForwardedButton(key))
        bike.forwardedButtons.senderStatus(.status(.waiting))
        XCTAssertEqual(bike.receiveForwardedButton(key), .knobPrevious)
        bike.forwardedButtons.clearSource()
        XCTAssertEqual(bike.receiveForwardedButton(key), .knobPrevious)
    }
}
