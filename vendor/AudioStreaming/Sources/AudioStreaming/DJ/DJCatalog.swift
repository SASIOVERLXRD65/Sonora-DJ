import Foundation

// Reference for the matching factors: 阿伟 (weijun8421), HOW 2 DJ (MIT).
// Only user-local evidence is used. A missing key or speed is not a match.
public struct DJRecord: Codable, Sendable {
  public let id: Int, fingerprint: String
  public let head, tail: DJGrid?
  public let key, genre: String?
  // Optional fields let v1 records keep their user edits during reanalysis.
  public var analysisVersion: Int?
  public var middle: DJGrid?
  public var headIssue, tailIssue, middleIssue: String?
  public var tempo: DJGrid? { manual ?? head ?? middle ?? tail }
  public var reusable: Bool {
    analysisVersion == 2 && tempo != nil && headIssue == nil && tailIssue == nil
      && middleIssue == nil
  }
  public mutating func retainEdits(from previous: DJRecord?) {
    guard let previous, previous.fingerprint == fingerprint, previous.id == id else { return }
    manual = previous.manual
    pads = previous.pads
    cue = previous.cue
  }
  public var manual: DJGrid?
  public var cue: Double?
  public var pads: [Int: Double] = [:]
  public var start: DJGrid? { manual ?? head }
  public var end: DJGrid? { manual ?? tail }

  public init(
    id: Int, fingerprint: String, head: DJGrid?, tail: DJGrid?,
    key: String? = nil, genre: String? = nil
  ) {
    self.analysisVersion = 2
    self.id = id
    self.fingerprint = fingerprint
    self.head = head
    self.tail = tail
    self.key = Self.camelot(key)
    self.genre = genre
  }

  static func camelot(_ raw: String?) -> String? {
    guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
      return nil
    }
    if let n = Int(s.dropLast()), (1...12).contains(n),
      ["A", "B"].contains(s.suffix(1).uppercased())
    {
      return s.uppercased()
    }
    let minor = s.hasSuffix("m")
    if minor { s.removeLast() }
    s = s.uppercased().replacingOccurrences(of: "♯", with: "#").replacingOccurrences(
      of: "♭", with: "B")
    guard let root = s.first,
      let offset = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][String(root)]
    else { return nil }
    let accidental = String(s.dropFirst())
    guard ["", "#", "B"].contains(accidental) else { return nil }
    let note = offset + (accidental == "#" ? 1 : accidental == "B" ? -1 : 0)
    let number = (7 * note + (minor ? 4 : 7) + 12) % 12 + 1
    return String(number) + (minor ? "A" : "B")
  }
}

public struct DJCatalog: Codable, Sendable {
  private var records = [Int: DJRecord]()
  private var order = [Int]()
  private var transitions = [String]()
  public init() {}
  public subscript(id: Int) -> DJRecord? { records[id] }
  public mutating func save(_ item: DJRecord) {
    order.removeAll { $0 == item.id }
    order.append(item.id)
    records[item.id] = item
    while order.count > 256 { records.removeValue(forKey: order.removeFirst()) }
  }
  public mutating func log(_ a: Int, _ b: Int) {
    guard a != b else { return }
    transitions.append("\(a)>\(b)")
    if transitions.count > 512 { transitions.removeFirst() }
  }
  public func ranked(_ ids: [Int], after current: Int, excluding: Set<Int>) -> [Int] {
    let pairs = Dictionary(grouping: transitions, by: { $0 }).mapValues(\.count)
    var seen = excluding
    seen.insert(current)
    let a = records[current]
    var rows = [(Int, Double, Int)]()
    for id in ids where seen.insert(id).inserted {
      let b = records[id]
      let times = pairs["\(current)>\(id)"] ?? 0
      var value = min(0.15, Double(times) * 0.05)
      if let g = a?.end, let h = b?.start, let match = DJMatch(reference: g, rate: 1, incoming: h) {
        value += (match.multiple == 1 ? 0.52 : 0.29) * (1 - abs(match.rate - 1) * 5)
      } else if let g = a?.tempo, let h = b?.tempo {
        // Speed proximity can rank candidates. It cannot arm a transition.
        let ratio = g.bpm / h.bpm
        let distance = min(abs(ratio - 1), abs(ratio * 2 - 1), abs(ratio / 2 - 1))
        value += 0.10 * max(0, 1 - distance / 0.08)
      }
      if let x = a?.key, let y = b?.key, let m = Int(x.dropLast()), let n = Int(y.dropLast()) {
        if x == y {
          value += 0.25
        } else if m == n {
          value += 0.21
        } else if x.last == y.last && [1, 11].contains(abs(m - n)) {
          value += 0.18
        }
      }
      if let genre = a?.genre, !genre.isEmpty, genre.lowercased() == b?.genre?.lowercased() {
        value += 0.08
      }
      rows.append((id, value, rows.count))
    }
    rows.sort { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }
    return rows.map { $0.0 }
  }
}
