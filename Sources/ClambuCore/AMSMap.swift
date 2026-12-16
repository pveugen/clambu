import Foundation

// Multicolour (AMS) support: read every filament in a sliced file and map each one to an AMS slot.

public struct FileFilament: Codable, Equatable {
    public var index: Int          // 1-based filament number in the file (T0 is filament 1)
    public var type: String
    public var colour: String      // as written in the file, e.g. "#F2754E"
    public var used: Bool          // printed on this plate, according to slice_info.config
    public init(index: Int, type: String, colour: String, used: Bool) {
        self.index = index; self.type = type; self.colour = colour; self.used = used
    }
}

public struct AMSTray: Equatable {
    public var slot: Int           // 1-based AMS slot
    public var type: String
    public var colour: String
    public init(slot: Int, type: String, colour: String) { self.slot = slot; self.type = type; self.colour = colour }
}

/// Splits a G-code settings list such as `PLA;PLA` or `"A";"B"` into one entry per filament.
public func splitFilamentList(_ v: String?) -> [String] {
    guard let v, !v.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
    return v.split(separator: ";", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
}

func gcodeSettings(_ text: String) -> [String: String] {
    var s: [String: String] = [:]
    for line in text.split(separator: "\n") where line.hasPrefix("; ") {
        guard let eq = line.range(of: " = ") else { continue }
        let key = String(line[line.index(line.startIndex, offsetBy: 2)..<eq.lowerBound])
        if !key.isEmpty, s[key] == nil { s[key] = String(line[eq.upperBound...]).trimmingCharacters(in: .whitespaces) }
    }
    return s
}

func attributeOf(_ line: String, _ name: String) -> String? {
    guard let r = line.range(of: " \(name)=\"") else { return nil }
    let rest = line[r.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
}

/// Filament ids (1-based) listed for one plate in Metadata/slice_info.config, or nil if that plate isn't listed.
public func plateFilamentIds(_ sliceInfo: String, plate: Int) -> Set<Int>? {
    var current: Int?
    var found: [Int: Set<Int>] = [:]
    for raw in sliceInfo.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("<plate") { current = -1 }
        if line.hasPrefix("</plate>") { current = nil }
        if line.contains("key=\"index\""), current != nil, let v = attributeOf(line, "value").flatMap(Int.init) { current = v }
        if line.hasPrefix("<filament "), let c = current, let id = attributeOf(line, "id").flatMap(Int.init) {
            found[c, default: []].insert(id)
        }
    }
    return found[plate]
}

/// Every filament in the file, in filament order, with `used` set from slice_info.config when present.
public func fileFilaments(gcode: String, sliceInfo: String?, plate: Int = 1) -> [FileFilament] {
    let s = gcodeSettings(gcode)
    let types = splitFilamentList(s["filament_type"])
    let colours = splitFilamentList(s["filament_colour"])
    let n = max(types.count, colours.count)
    let used = sliceInfo.flatMap { plateFilamentIds($0, plate: plate) }
    return (0..<n).map { i in
        FileFilament(index: i + 1, type: i < types.count ? types[i] : "",
                     colour: i < colours.count ? colours[i] : "",
                     used: used.map { $0.contains(i + 1) } ?? true)
    }
}

public func readFileFilaments(_ path: String, gcode: String, plate: Int = 1) -> [FileFilament] {
    var info: String?
    if let r = try? run("/usr/bin/unzip", ["-p", path, "Metadata/slice_info.config"], timeout: 30), r.code == 0, !r.out.isEmpty {
        info = String(decoding: r.out, as: UTF8.self)
    }
    return fileFilaments(gcode: gcode, sliceInfo: info, plate: plate)
}

public func isMulticolour(_ f: [FileFilament]) -> Bool { f.filter { $0.used }.count > 1 }

/// AMS slots count on across units, as in Report.trays: 1-4 is the first AMS, 5-8 the second.
public let amsSlots = 1...16

/// Reads the slots in `--ams-map 1,3` (or `1,-,3,-` with `-`/`0` for a filament the plate doesn't use): the 1-based slot, or nil.
public func parseSlots(_ text: String) throws -> [Int?] {
    try text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }.map { p in
        if p == "-" || p == "0" { return nil }
        guard let n = Int(p), amsSlots.contains(n) else {
            throw Stop("--ams-map: '\(p)' is not an AMS slot (1-4 on the first AMS, 5-8 on the second; - for a filament the plate doesn't use)",
                       .usage)
        }
        return n
    }
}

/// Parses `--ams-map` for a file. Returns one entry per filament: the 1-based slot, or nil for unused.
public func parseAMSMap(_ text: String, filaments: [FileFilament]) throws -> [Int?] {
    let out = try parseSlots(text)
    guard out.count == filaments.count else {
        throw Stop("--ams-map has \(out.count) entries, but the file has \(filaments.count) filaments; give one slot per filament, e.g. "
                   + exampleMap(filaments), .usage)
    }
    for f in filaments {
        if f.used && out[f.index - 1] == nil {
            throw Stop("--ams-map: filament \(f.index) (\(f.type) \(f.colour)) is used by the plate but has no slot", .usage)
        }
    }
    return out
}

public func exampleMap(_ f: [FileFilament]) -> String {
    "--ams-map " + f.enumerated().map { i, x in x.used ? "\((i % 4) + 1)" : "-" }.joined(separator: ",")
}

/// Checks --ams-slot and --ams-map on their own, before the file is read or the printer contacted.
public func checkAMSOptions(slot: Int?, mapText: String?) throws {
    if let slot, !(1...4).contains(slot) { throw Stop("--ams-slot must be 1-4", .usage) }
    if slot != nil && mapText != nil { throw Stop("use either --ams-slot or --ams-map, not both", .usage) }
    if let mapText { _ = try parseSlots(mapText) }
}

/// Where the filaments come from, decided from the file and the options before clambu contacts the printer.
public enum AMSPlan: Equatable {
    case spool(Int?)       // the one-colour path: the external spool, or the AMS slot from --ams-slot
    case mapped([Int?])    // an AMS slot for every filament in the file, nil where the plate doesn't use it
    case match             // several filaments and no --ams-map: match them to the loaded slots by type and colour
}

public func amsPlan(_ filaments: [FileFilament], slot: Int?, mapText: String?) throws -> AMSPlan {
    try checkAMSOptions(slot: slot, mapText: mapText)
    if let mapText { return .mapped(try parseAMSMap(mapText, filaments: filaments)) }
    if filaments.count < 2 { return .spool(slot) }
    let used = filaments.filter { $0.used }
    if used.count > 1 {
        if slot != nil { throw Stop("this plate uses \(used.count) filaments; use --ams-map instead of --ams-slot, e.g. \(exampleMap(filaments))", .usage) }
        return .match
    }
    // Several filaments in the file but one on this plate: --ams-slot is that filament's slot,
    // sent at its place in the file's filament list. Without it the plate prints from the external spool.
    guard let slot, used.count == 1 else { return .spool(slot) }
    var map = [Int?](repeating: nil, count: filaments.count)
    map[used[0].index - 1] = slot
    return .mapped(map)
}

/// use_ams and ams_mapping for the start command. A map sends one tray per file filament;
/// the one-colour path sends the --ams-slot tray, or nothing for the external spool.
public func amsStartFields(slot: Int?, map: [Int?]?) -> (useAMS: Bool, mapping: [Int]) {
    if let map { return (true, amsMappingArray(map)) }
    return (slot != nil, slot.map { [$0 - 1] } ?? [])
}

/// Bambu's legacy ams_mapping: one entry per file filament, the 0-based tray index, -1 for unused.
public func amsMappingArray(_ map: [Int?]) -> [Int] { map.map { $0.map { $0 - 1 } ?? -1 } }

public func normalizeColour(_ c: String) -> String {
    var s = c.trimmingCharacters(in: .whitespaces).uppercased()
    if s.hasPrefix("#") { s.removeFirst() }
    return String(s.prefix(6))
}

public enum AutoMatch {
    case mapped([Int?])
    case ambiguous(String)
}

/// Matches each used filament to a loaded tray with the same type and colour.
/// Falls back to type alone only when exactly one tray has that type. Anything else is ambiguous.
public func autoMatch(_ filaments: [FileFilament], trays: [AMSTray]) -> AutoMatch {
    var out = [Int?](repeating: nil, count: filaments.count)
    var problems: [String] = []
    let loaded = trays.filter { !$0.type.isEmpty }
    for f in filaments where f.used {
        let sameType = loaded.filter { $0.type.uppercased() == f.type.uppercased() }
        let exact = sameType.filter { !f.colour.isEmpty && normalizeColour($0.colour) == normalizeColour(f.colour) }
        let name = "filament \(f.index) (\(f.type) \(f.colour))"
        if exact.count == 1 {
            out[f.index - 1] = exact[0].slot
        } else if exact.count > 1 {
            problems.append("\(name) matches more than one slot: \(exact.map { "slot \($0.slot)" }.joined(separator: ", "))")
        } else if sameType.count == 1 {
            out[f.index - 1] = sameType[0].slot
        } else if sameType.isEmpty {
            problems.append("no AMS slot has \(f.type) for \(name)")
        } else {
            problems.append("\(name) has no slot with the same colour, and \(sameType.count) slots have \(f.type)")
        }
    }
    if !problems.isEmpty {
        let slots = trays.map { "slot \($0.slot): \($0.type.isEmpty ? "empty" : "\($0.type) \($0.colour)")" }.joined(separator: "; ")
        return .ambiguous(problems.joined(separator: "; ") + ". Loaded: \(slots). Pass \(exampleMap(filaments)) to choose.")
    }
    return .mapped(out)
}

public func describeMapping(_ filaments: [FileFilament], _ map: [Int?]) -> [String] {
    filaments.map { f in
        let slot = f.index - 1 < map.count ? map[f.index - 1] : nil
        let to = slot.map { "AMS slot \($0)" } ?? (f.used ? "not mapped" : "not used")
        return "filament \(f.index): \(f.type) \(f.colour)\(f.used ? "" : " (not used on this plate)") -> \(to)"
    }
}
