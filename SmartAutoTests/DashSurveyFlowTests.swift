import XCTest
@testable import SmartAuto

final class DashSurveyFlowTests: XCTestCase {
    @MainActor
    func testDisconnectedOrTimedOutTrialCannotComplete() {
        let store = BikeDataStore.shared
        let old = store.forwardedButtons
        defer { store.forwardedButtons = old }
        store.forwardedButtons = ForwardedButtonSession()
        let survey = DashSurvey(model: .g368ETC)
        defer { survey.cancel() }
        survey.begin()
        XCTAssertEqual(survey.phase, .intro)
        XCTAssertNil(survey.trial)
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        for reason in [DashButtonTrial.Outcome.timedOut, .interrupted, .completed] {
            survey.begin()
            XCTAssertEqual(survey.phase, .testing)
            survey.confirmPress(for: .ok)
            survey.endTrial(reason)
            XCTAssertEqual(survey.phase, .intro)
            XCTAssertNil(survey.trial)
            XCTAssertNil(store.forwardedButtons.testID)
        }
    }

    @MainActor
    func testCancellationReleasesOnlyOwnTrialAndCannotRestart() throws {
        let store = BikeDataStore.shared
        let old = store.forwardedButtons
        defer { store.forwardedButtons = old }
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        let survey = DashSurvey(model: .g368ETC)
        defer { survey.cancel() }
        survey.begin()
        survey.confirmPress(for: .ok)
        survey.cancelByRider()
        XCTAssertNil(store.forwardedButtons.testID)
        survey.begin()
        survey.confirmPress(for: .ok)
        XCTAssertEqual(survey.phase, .intro)
        XCTAssertNil(survey.trial)
        let next = DashSurvey(model: .g368ETC)
        defer { next.cancel() }
        next.begin()
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        store.forwardedButtons.begin()
        let replacement = try XCTUnwrap(store.forwardedButtons.testID)
        next.linkChanged()
        next.begin()
        next.cancelByRider()
        XCTAssertNil(next.trial)
        XCTAssertEqual(next.phase, .intro)
        XCTAssertEqual(replacement, store.forwardedButtons.testID)
    }

    @MainActor
    func testDoubleTapCannotConfirmAnotherButtonOrComplete() throws {
        let store = BikeDataStore.shared
        let old = store.forwardedButtons
        defer { store.forwardedButtons = old }
        for model in DashModel.all {
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            let survey = DashSurvey(model: model)
            defer { survey.cancelByRider() }
            survey.begin()
            let first = try XCTUnwrap(survey.trial?.current?.prompt)
            survey.confirmPress(for: first)
            survey.confirmPress(for: first)
            XCTAssertEqual(survey.phase, .testing)
            XCTAssertEqual(survey.trial?.steps.count, 2)
            XCTAssertNil(survey.trial?.current?.confirmed)
        }
    }

    @MainActor
    func testCompleteLegacyTrialStaysInMemoryAndReleasesControls() throws {
        let store = BikeDataStore.shared
        let old = store.forwardedButtons
        defer { store.forwardedButtons = old }
        let before = Set(DashReports.pending().map(\.key))
        for model in DashModel.all {
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            let survey = DashSurvey(model: model)
            survey.begin()
            let prompts = try XCTUnwrap(survey.trial?.prompts)
            for prompt in prompts { survey.confirmPress(for: prompt) }
            XCTAssertEqual(survey.phase, .completed)
            XCTAssertNil(store.forwardedButtons.testID)
            XCTAssertNil(store.forwardedButtons.surveySignal)
            XCTAssertEqual(Set(DashReports.pending().map(\.key)), before)
        }
    }

    @MainActor
    func testDisconnectImmediatelyBeforeFinalConfirmation() {
        let store = BikeDataStore.shared
        let old = store.forwardedButtons
        defer { store.forwardedButtons = old }
        for model in DashModel.all {
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            let survey = DashSurvey(model: model)
            survey.begin()
            let count = survey.trial?.prompts.count ?? 0
            XCTAssertGreaterThan(count, 1)
            let prompts = survey.trial?.prompts ?? []
            for prompt in prompts.dropLast() { survey.confirmPress(for: prompt) }
            XCTAssertEqual(survey.trial?.current?.prompt, prompts.last)
            store.forwardedButtons = ForwardedButtonSession()
            if let last = prompts.last { survey.confirmPress(for: last) }
            XCTAssertEqual(survey.phase, .intro)
            XCTAssertNil(survey.trial)
            XCTAssertNil(store.forwardedButtons.testID)
            survey.cancel()
        }
    }
}
