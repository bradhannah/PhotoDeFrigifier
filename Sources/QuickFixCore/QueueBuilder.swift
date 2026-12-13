import Foundation

public struct QueueSnapshot: Sendable, Equatable {
  /// Photos still to see this pass, in order (skipped ones at the back).
  public var remaining: [String]
  /// Photos in the pass (candidates, minus any left out because they're already "in order").
  public var total: Int
  /// Photos in the pass already reviewed since the pass started.
  public var done: Int

  public init(remaining: [String], total: Int, done: Int) {
    self.remaining = remaining
    self.total = total
    self.done = done
  }
}

public enum QueueBuilder {
  /// Orders a scope's photos for one pass.
  /// - A photo already reviewed during this pass is done and left out of `remaining`.
  /// - With `skipInOrder`, photos marked "Everything is in Order!" or archived in an EARLIER pass are left out;
  ///   they were finished. Marked during this pass, they count as done.
  /// - The shuffle is stable for a given seed, so closing and reopening resumes in the same order.
  public static func build(
    candidates: [AssetSummary], records: [String: AssetRecord], pass: PassState, order: ReviewOrder,
    skipInOrder: Bool
  ) -> QueueSnapshot {
    var total = 0
    var done = 0
    var open: [AssetSummary] = []
    for asset in candidates {
      let standing = standing(records[asset.id], pass: pass, skipInOrder: skipInOrder)
      guard standing.inPass else { continue }
      total += 1
      if standing.done { done += 1 } else { open.append(asset) }
    }

    switch order {
    case .shuffle:
      open.sort { shuffleKey($0.id, pass.seed) < shuffleKey($1.id, pass.seed) }
    case .oldestFirst:
      open.sort { ($0.creationDate ?? .distantPast, $0.id) < ($1.creationDate ?? .distantPast, $1.id) }
    case .newestFirst:
      open.sort { ($0.creationDate ?? .distantPast, $0.id) > ($1.creationDate ?? .distantPast, $1.id) }
    }

    var ids = open.map(\.id)
    if !pass.skipped.isEmpty {
      let skippedOrder = Dictionary(pass.skipped.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
      let front = ids.filter { skippedOrder[$0] == nil }
      let back = ids.filter { skippedOrder[$0] != nil }.sorted { skippedOrder[$0]! < skippedOrder[$1]! }
      ids = front + back
    }
    return QueueSnapshot(remaining: ids, total: total, done: done)
  }

  /// Where one photo stands in a pass: whether it belongs to the pass at all, and whether it's done.
  /// `build`, `progress` and `progressChange` all go through here, so they can't disagree.
  public static func standing(_ record: AssetRecord?, pass: PassState, skipInOrder: Bool) -> (inPass: Bool, done: Bool) {
    guard let record else { return (true, false) }
    if record.deletedAt != nil { return (false, false) }
    let reviewedThisPass = record.reviewed(since: pass.startedAt)
    if skipInOrder, record.verdict == .inOrder || record.verdict == .archived, !reviewedThisPass { return (false, false) }
    return (true, reviewedThisPass)
  }

  /// The `total` and `done` that `build` would report, without ordering anything.
  public static func progress(
    candidates: [AssetSummary], records: [String: AssetRecord], pass: PassState, skipInOrder: Bool
  ) -> (total: Int, done: Int) {
    var total = 0
    var done = 0
    for asset in candidates {
      let standing = standing(records[asset.id], pass: pass, skipInOrder: skipInOrder)
      if standing.inPass { total += 1 }
      if standing.done { done += 1 }
    }
    return (total, done)
  }

  /// How `total` and `done` move when one candidate's record goes from `before` to `after`. Lets the review
  /// screen keep its progress current on every key press without going through the whole scope again.
  public static func progressChange(
    from before: AssetRecord?, to after: AssetRecord?, pass: PassState, skipInOrder: Bool
  ) -> (total: Int, done: Int) {
    let was = standing(before, pass: pass, skipInOrder: skipInOrder)
    let now = standing(after, pass: pass, skipInOrder: skipInOrder)
    return ((now.inPass ? 1 : 0) - (was.inPass ? 1 : 0), (now.done ? 1 : 0) - (was.done ? 1 : 0))
  }

  /// Deterministic 64-bit mix of an identifier and a seed (FNV-1a, then a SplitMix64 finaliser).
  /// Swift's Hasher is randomised per launch, so it can't be used for an order that must persist.
  public static func shuffleKey(_ id: String, _ seed: UInt64) -> UInt64 {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in id.utf8 {
      h ^= UInt64(byte)
      h = h &* 0x0000_0100_0000_01b3
    }
    var z = h ^ seed &+ 0x9e37_79b9_7f4a_7c15
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  /// Counts for every smart queue in one pass over the library.
  public static func queueCounts(_ assets: [AssetSummary], records: [String: AssetRecord]) -> [SmartQueue: Int] {
    var counts: [SmartQueue: Int] = [:]
    for asset in assets {
      let record = records[asset.id]
      for queue in SmartQueue.allCases where queue.matches(asset, record) {
        counts[queue, default: 0] += 1
      }
    }
    return counts
  }

  /// Brings `counts` up to date for one photo whose record went from `before` to `after`: the same result as
  /// counting the library again, for the price of one photo.
  public static func adjust(
    _ counts: inout [SmartQueue: Int], for asset: AssetSummary, from before: AssetRecord?, to after: AssetRecord?
  ) {
    for queue in SmartQueue.allCases {
      let was = queue.matches(asset, before)
      let now = queue.matches(asset, after)
      if was != now { counts[queue, default: 0] += now ? 1 : -1 }
    }
  }
}

/// What's marked and still waiting to be dealt with in Photos: the numbers on the toolbar. Only photos that are
/// in the library count, so the caller passes records for those alone.
public struct WaitingCounts: Equatable, Sendable {
  /// Marked To Delete and not deleted yet.
  public var toDelete = 0
  /// Archived and not hidden yet.
  public var toHide = 0
  /// Marked To Records and not deleted yet (saved or not).
  public var toRecords = 0

  public init() {}

  /// Counts every record whose photo `inLibrary` says is still there.
  public init(records: [String: AssetRecord], inLibrary: (String) -> Bool) {
    for (id, record) in records
    where (Self.isToDelete(record) || Self.isToHide(record) || Self.isToRecords(record)) && inLibrary(id) {
      adjust(from: nil, to: record)
    }
  }

  public static func isToDelete(_ record: AssetRecord) -> Bool { record.has(.delete) && record.deletedAt == nil }
  public static func isToHide(_ record: AssetRecord) -> Bool { record.verdict == .archived && record.hiddenAt == nil }
  public static func isToRecords(_ record: AssetRecord) -> Bool { record.has(.records) && record.deletedAt == nil }

  /// Moves the counts for one photo (one that's in the library) whose record went from `before` to `after`.
  public mutating func adjust(from before: AssetRecord?, to after: AssetRecord?) {
    func change(_ test: (AssetRecord) -> Bool) -> Int { (after.map(test) == true ? 1 : 0) - (before.map(test) == true ? 1 : 0) }
    toDelete += change(Self.isToDelete)
    toHide += change(Self.isToHide)
    toRecords += change(Self.isToRecords)
  }
}
