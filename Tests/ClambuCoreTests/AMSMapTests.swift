@testable import ClambuCore
import Foundation
import XCTest

final class AMSMapTests: XCTestCase {
    let gcode = """
    ; filament_colour = #F2754E;#FFFFFF
    ; filament_settings_id = "Bambu PLA Basic @BBL A1M";"Bambu PLA Basic @BBL A1M"
    ; filament_type = PLA;PLA
    ; CHANGE_LAYER
    """
    let sliceInfo = """
    <config>
      <plate>
        <metadata key="index" value="1"/>
        <filament id="1" type="PLA" color="#F2754E" used_m="0.44"/>
        <filament id="2" type="PLA" color="#FFFFFF" used_m="0.76"/>
      </plate>
    </config>
    """

    func filaments(_ types: [String], _ colours: [String], used: Set<Int>? = nil) -> [FileFilament] {
        types.indices.map { FileFilament(index: $0 + 1, type: types[$0], colour: colours[$0], used: used?.contains($0 + 1) ?? true) }
    }

    func testSplitList() {
        XCTAssertEqual(splitFilamentList("PLA;PETG"), ["PLA", "PETG"])
        XCTAssertEqual(splitFilamentList("\"A\";\"B\""), ["A", "B"])
        XCTAssertEqual(splitFilamentList("PLA"), ["PLA"])
        XCTAssertEqual(splitFilamentList(nil), [])
    }

    func testReadsEveryFilament() {
        let f = fileFilaments(gcode: gcode, sliceInfo: sliceInfo)
        XCTAssertEqual(f, [FileFilament(index: 1, type: "PLA", colour: "#F2754E", used: true),
                           FileFilament(index: 2, type: "PLA", colour: "#FFFFFF", used: true)])
        XCTAssertTrue(isMulticolour(f))
    }

    func testUnusedFilamentFromSliceInfo() {
        let g = "; filament_type = PLA;PLA;PLA;PLA\n; filament_colour = #1F5FBF;#C12E1F;#161616;#FFFFFF\n"
        let info = "<plate>\n<metadata key=\"index\" value=\"1\"/>\n<filament id=\"1\"/>\n<filament id=\"2\"/>\n<filament id=\"3\"/>\n</plate>"
        let f = fileFilaments(gcode: g, sliceInfo: info)
        XCTAssertEqual(f.map { $0.used }, [true, true, true, false])
        XCTAssertEqual(fileFilaments(gcode: g, sliceInfo: nil).map { $0.used }, [true, true, true, true])
    }

    func testSingleFilamentIsNotMulticolour() {
        XCTAssertFalse(isMulticolour(fileFilaments(gcode: "; filament_type = PLA\n", sliceInfo: nil)))
    }

    func testParseMap() throws {
        let f = filaments(["PLA", "PLA"], ["#F2754E", "#FFFFFF"])
        XCTAssertEqual(try parseAMSMap("1,3", filaments: f), [1, 3])
        XCTAssertEqual(amsMappingArray(try parseAMSMap("1,3", filaments: f)), [0, 2])
    }

    func testParseMapWithUnused() throws {
        let f = filaments(["PLA", "PLA", "PLA", "PLA"], ["a", "b", "c", "d"], used: [1, 2, 3])
        XCTAssertEqual(amsMappingArray(try parseAMSMap("2,1,3,-", filaments: f)), [1, 0, 2, -1])
        XCTAssertThrowsError(try parseAMSMap("2,1,-,-", filaments: f))
    }

    func testParseMapRejectsBadInput() {
        let f = filaments(["PLA", "PLA"], ["a", "b"])
        XCTAssertThrowsError(try parseAMSMap("1", filaments: f))
        XCTAssertThrowsError(try parseAMSMap("1,17", filaments: f))
        XCTAssertThrowsError(try parseAMSMap("1,x", filaments: f))
        XCTAssertThrowsError(try parseAMSMap("1,-", filaments: f))
    }

    func testAutoMatchByColour() {
        let f = filaments(["PLA", "PLA"], ["#D4AF37", "#000000"])
        let trays = [AMSTray(slot: 1, type: "PLA", colour: "D4AF37FF"), AMSTray(slot: 2, type: "PLA", colour: "FFFFFFFF"),
                     AMSTray(slot: 3, type: "PLA", colour: "000000FF"), AMSTray(slot: 4, type: "", colour: "")]
        guard case .mapped(let m) = autoMatch(f, trays: trays) else { return XCTFail("expected a mapping") }
        XCTAssertEqual(amsMappingArray(m), [0, 2])
    }

    func testAutoMatchAmbiguousWhenColoursDiffer() {
        let f = filaments(["PLA", "PLA"], ["#D4AF37", "#000000"])
        let trays = [AMSTray(slot: 1, type: "PLA", colour: "FFFFFFFF"), AMSTray(slot: 2, type: "PLA", colour: "FFFFFFFF")]
        guard case .ambiguous = autoMatch(f, trays: trays) else { return XCTFail("expected ambiguous") }
    }

    func testAutoMatchTypeOnlyWhenUnique() {
        let f = filaments(["PETG", "PLA"], ["#123456", "#654321"])
        let trays = [AMSTray(slot: 1, type: "PLA", colour: "FFFFFFFF"), AMSTray(slot: 4, type: "PETG", colour: "FFFFFFFF")]
        guard case .mapped(let m) = autoMatch(f, trays: trays) else { return XCTFail("expected a mapping") }
        XCTAssertEqual(amsMappingArray(m), [3, 0])
    }

    func testAutoMatchSkipsUnused() {
        let f = filaments(["PLA", "PLA", "PLA"], ["#D4AF37", "#000000", "#FFFFFF"], used: [1, 2])
        let trays = [AMSTray(slot: 1, type: "PLA", colour: "D4AF37FF"), AMSTray(slot: 3, type: "PLA", colour: "000000FF")]
        guard case .mapped(let m) = autoMatch(f, trays: trays) else { return XCTFail("expected a mapping") }
        XCTAssertEqual(amsMappingArray(m), [0, 2, -1])
    }

    func testTraysReadColour() {
        let r = Report(["ams": ["ams": [["id": "0", "tray": [["id": "0", "tray_type": "PLA", "tray_color": "D4AF37FF"],
                                                             ["id": "2", "tray_type": "PLA", "tray_color": "000000FF"]]]]]])
        XCTAssertEqual(r.trays, [AMSTray(slot: 1, type: "PLA", colour: "D4AF37FF"), AMSTray(slot: 3, type: "PLA", colour: "000000FF")])
    }

    func testSecondAMSSlots() throws {
        let r = Report(["ams": ["ams": [["id": "1", "tray": [["id": "0", "tray_type": "PETG", "tray_color": "FFFFFFFF"]]]]]])
        XCTAssertEqual(r.trays, [AMSTray(slot: 5, type: "PETG", colour: "FFFFFFFF")])
        let f = filaments(["PLA", "PETG"], ["a", "b"])
        XCTAssertEqual(amsMappingArray(try parseAMSMap("1,5", filaments: f)), [0, 4])
    }

    func testOtherPlatesFilamentsAreNotBorrowed() {
        let one = "<plate>\n<metadata key=\"index\" value=\"1\"/>\n<filament id=\"1\"/>\n</plate>"
        XCTAssertNil(plateFilamentIds(one, plate: 2))
        XCTAssertEqual(fileFilaments(gcode: "; filament_type = PLA;PLA\n", sliceInfo: one, plate: 2).map { $0.used }, [true, true])
        let two = one + "\n<plate>\n<metadata key=\"index\" value=\"2\"/>\n<filament id=\"2\"/>\n</plate>"
        XCTAssertEqual(plateFilamentIds(two, plate: 2), [2])
        XCTAssertEqual(plateFilamentIds(two, plate: 1), [1])
    }

    func assertUsage(_ body: @autoclosure () throws -> Any, _ text: String, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { e in
            XCTAssertEqual((e as? Stop)?.exit, .usage, line: line)
            XCTAssertTrue("\(e)".contains(text), "\(e)", line: line)
        }
    }

    func testOptionsAreCheckedOnTheirOwn() {
        XCTAssertNoThrow(try checkAMSOptions(slot: nil, mapText: nil))
        XCTAssertNoThrow(try checkAMSOptions(slot: 2, mapText: nil))
        XCTAssertNoThrow(try checkAMSOptions(slot: nil, mapText: "1,-,5"))
        assertUsage(try checkAMSOptions(slot: 5, mapText: nil), "--ams-slot must be 1-4")
        assertUsage(try checkAMSOptions(slot: 1, mapText: "1,2"), "not both")
        assertUsage(try checkAMSOptions(slot: nil, mapText: "1,x"), "'x' is not an AMS slot")
        assertUsage(try checkAMSOptions(slot: nil, mapText: "1,17"), "'17' is not an AMS slot")
    }

    func testOneFilamentKeepsTheSpoolPath() throws {
        let f = filaments(["PLA"], ["#FFFFFF"])
        XCTAssertEqual(try amsPlan(f, slot: nil, mapText: nil), .spool(nil))
        XCTAssertEqual(try amsPlan(f, slot: 2, mapText: nil), .spool(2))
        XCTAssertEqual(try amsPlan([], slot: nil, mapText: nil), .spool(nil))
        XCTAssertEqual(try amsPlan(f, slot: nil, mapText: "3"), .mapped([3]))
    }

    func testMulticolourMatchesOrMaps() throws {
        let f = filaments(["PLA", "PLA", "PLA"], ["a", "b", "c"], used: [1, 3])
        XCTAssertEqual(try amsPlan(f, slot: nil, mapText: nil), .match)
        XCTAssertEqual(try amsPlan(f, slot: nil, mapText: "2,-,1"), .mapped([2, nil, 1]))
        assertUsage(try amsPlan(f, slot: 1, mapText: nil), "use --ams-map instead of --ams-slot")
        assertUsage(try amsPlan(f, slot: nil, mapText: "2,1"), "has 2 entries, but the file has 3 filaments")
        assertUsage(try amsPlan(f, slot: nil, mapText: "2,1,-"), "filament 3 (PLA c) is used by the plate but has no slot")
    }

    func testOneLaterFilamentKeepsItsPlace() throws {
        let f = filaments(["PLA", "PLA", "PETG"], ["a", "b", "c"], used: [3])
        XCTAssertEqual(try amsPlan(f, slot: 2, mapText: nil), .mapped([nil, nil, 2]))
        XCTAssertEqual(amsStartFields(slot: 2, map: [nil, nil, 2]).mapping, [-1, -1, 1])
        XCTAssertEqual(try amsPlan(f, slot: nil, mapText: nil), .spool(nil))
    }

    func testStartFields() {
        XCTAssertTrue(amsStartFields(slot: nil, map: nil) == (false, []))
        XCTAssertTrue(amsStartFields(slot: 3, map: nil) == (true, [2]))
        XCTAssertTrue(amsStartFields(slot: nil, map: [1, nil, 4]) == (true, [0, -1, 3]))
    }
}
