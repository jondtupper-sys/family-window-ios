import XCTest

/// Brief: "add a unit or UI-logic test that toggling A then B yields exactly [A, B], and
/// toggling A twice yields []" — exercises ShareSheetViewModel's real selection logic directly
/// (plain source sharing with FamilyWindowShare, not a copy), the same code the compose screen's
/// people grid and the new chip row both call. Doesn't prove SwiftUI redraws correctly on a real
/// device (nothing short of an interactive re-test can) — proves the underlying model, which
/// both the tile fill and the chip row read from, is correct, so any remaining issue is provably
/// in rendering/hit-testing, not in this data.
@MainActor
final class ShareSheetViewModelTests: XCTestCase {
    private let alex = Person(name: "Alex", relationship: "grandson")
    private let olive = Person(name: "Olive", relationship: "granddaughter")

    private func makeModel() -> ShareSheetViewModel {
        ShareSheetViewModel(attachments: [])
    }

    func testToggleAThenBSelectsExactlyBoth() {
        let model = makeModel()
        model.toggle(alex)
        model.toggle(olive)
        XCTAssertEqual(model.selectedPeople, [alex, olive])
    }

    func testTogglingTheSamePersonTwiceDeselectsThem() {
        let model = makeModel()
        model.toggle(alex)
        XCTAssertEqual(model.selectedPeople, [alex])
        model.toggle(alex)
        XCTAssertEqual(model.selectedPeople, [])
    }

    func testIsSelectedReflectsCurrentSelection() {
        let model = makeModel()
        XCTAssertFalse(model.isSelected(alex))
        model.toggle(alex)
        XCTAssertTrue(model.isSelected(alex))
        XCTAssertFalse(model.isSelected(olive))
    }

    /// Guards against a name/relationship-keying regression: the same name with two different
    /// relationships must be treated as the same person (matching `Person.id`, which is
    /// name-only) — selecting "Jon" must never accidentally leave a stray second entry around
    /// for a differently-spelled relationship.
    func testTogglingByNameIsRelationshipAgnostic() {
        let model = makeModel()
        model.toggle(Person(name: "Jon", relationship: "son"))
        XCTAssertTrue(model.isSelected(Person(name: "Jon", relationship: "father")))
        model.toggle(Person(name: "Jon", relationship: "father"))
        XCTAssertEqual(model.selectedPeople, [])
    }

    func testToggleOrderIsPreservedForTheChipRow() {
        let model = makeModel()
        model.toggle(olive)
        model.toggle(alex)
        XCTAssertEqual(model.selectedPeople, [olive, alex])
    }
}
