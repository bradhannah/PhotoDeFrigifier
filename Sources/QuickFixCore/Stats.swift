import Foundation

/// Where a reviewed photo stands now. One photo has one outcome: a To Delete mark wins, then a To Records mark,
/// then the verdict. So the outcomes of any set of photos always add up to the number of photos.
public enum Outcome: String, CaseIterable, Sendable, Hashable {
  case kept
  case archived
  case toDelete
  case toRecords
  case lookLater
  /// Reviewed, but nothing stands now (marked To Delete and then unmarked, say).
  case undecided

  /// Nil when the photo hasn't been reviewed.
  public init?(_ record: AssetRecord) {
    guard record.reviewCount > 0 else { return nil }
    if record.has(.delete) {
      self = .toDelete
    } else if record.has(.records) {
      self = .toRecords
    } else {
      switch record.verdict {
      case .archived: self = .archived
      case .inOrder, .goodEnough: self = .kept
      case .lookLater: self = .lookLater
      case nil: self = .undecided
      }
    }
  }
}

/// How many photos ended up under each outcome.
public struct OutcomeTally: Equatable, Sendable {
  private var counts: [Outcome: Int] = [:]

  public init() {}

  public subscript(_ outcome: Outcome) -> Int { counts[outcome] ?? 0 }

  public var total: Int { counts.values.reduce(0, +) }
  public var kept: Int { self[.kept] }
  public var archived: Int { self[.archived] }
  public var toDelete: Int { self[.toDelete] }
  /// To Records, Look at Later and undecided together: the small remainder shown as one neutral group.
  public var other: Int { self[.toRecords] + self[.lookLater] + self[.undecided] }

  /// Counts `record` under where it stands now (`by` -1 takes it back out). Unreviewed records count nowhere.
  public mutating func count(_ record: AssetRecord?, by amount: Int = 1) {
    guard let record, let outcome = Outcome(record) else { return }
    add(amount, to: outcome)
  }

  public mutating func add(_ amount: Int, to outcome: Outcome) {
    let value = self[outcome] + amount
    counts[outcome] = value == 0 ? nil : value
  }

  public static func + (a: OutcomeTally, b: OutcomeTally) -> OutcomeTally {
    var sum = a
    for (outcome, n) in b.counts { sum.add(n, to: outcome) }
    return sum
  }
}

/// Finds the local day a moment falls in. Reviews cluster on a few days, so the days already seen are tried
/// before asking the calendar, which is slow by comparison.
struct DayFinder {
  let calendar: Calendar
  private var known: [DateInterval] = []

  init(calendar: Calendar) { self.calendar = calendar }

  mutating func startOfDay(for date: Date) -> Date {
    if let hit = known.first(where: { $0.start <= date && date < $0.end }) { return hit.start }
    guard let day = calendar.dateInterval(of: .day, for: date) else { return calendar.startOfDay(for: date) }
    known.insert(day, at: 0)
    return day.start
  }
}

/// One day's tally, kept current one record change at a time (the live count in the review header).
public struct DayTally: Equatable, Sendable {
  public let day: DateInterval
  public private(set) var tally = OutcomeTally()

  /// Counts every photo whose latest review falls in `day`.
  public init(day: DateInterval, records: [String: AssetRecord] = [:]) {
    self.day = day
    for record in records.values where covers(record) { tally.count(record) }
  }

  /// Whether the record's latest review falls in this day.
  public func covers(_ record: AssetRecord?) -> Bool {
    guard let record, record.reviewCount > 0, let at = record.lastReviewedAt else { return false }
    return day.start <= at && at < day.end
  }

  public mutating func adjust(from before: AssetRecord?, to after: AssetRecord?) {
    if covers(before) { tally.count(before, by: -1) }
    if covers(after) { tally.count(after) }
  }
}

/// Time spent reviewing, worked out from the action log: the gap between one logged action and the next counts
/// as time at the keyboard when it's two minutes or less, and as a break when it's longer.
public struct Activity: Equatable, Sendable {
  public static let longestGap: TimeInterval = 120

  /// Things done along the way that aren't decisions.
  public enum Extra: String, CaseIterable, Sendable, Hashable {
    case favourited, rotated, addedToAlbum, markedBlurry, redated

    init?(_ entry: ActionLogEntry) {
      switch (entry.action, entry.after) {
      case ("favorite", "true"): self = .favourited
      case ("rotate", _): self = .rotated
      case ("album-add", _), ("album-create", _): self = .addedToAlbum
      case ("flag", "blurry"): self = .markedBlurry
      case ("date", _): self = .redated
      default: return nil
      }
    }
  }

  public struct Day: Equatable, Sendable {
    public var activeSeconds: TimeInterval = 0
    public var first: Date
    public var last: Date
    public var extras: [Extra: Int] = [:]
  }

  /// Keyed by the start of the local day.
  public private(set) var days: [Date: Day] = [:]
  /// When each photo first got a decision, to tell a photo reviewed for the first time from one looked at again.
  public private(set) var firstDecision: [String: Date] = [:]
  public private(set) var lastActionAt: Date?
  private var finder: DayFinder

  public init(calendar: Calendar = .current) {
    finder = DayFinder(calendar: calendar)
  }

  /// `entries` oldest first, as they are in the log.
  public init(_ entries: some Sequence<ActionLogEntry>, calendar: Calendar = .current) {
    self.init(calendar: calendar)
    for entry in entries { add(entry) }
  }

  public static func == (a: Activity, b: Activity) -> Bool {
    a.days == b.days && a.firstDecision == b.firstDecision && a.lastActionAt == b.lastActionAt
  }

  /// A key press that closes a photo: a verdict, an archive, or a To Delete or To Records mark.
  public static func isDecision(_ entry: ActionLogEntry) -> Bool {
    switch entry.action {
    case "verdict", "archive": true
    case "flag": entry.after == Flag.delete.rawValue || entry.after == Flag.records.rawValue
    default: false
    }
  }

  public mutating func add(_ entry: ActionLogEntry) {
    let start = finder.startOfDay(for: entry.at)
    var day = days[start] ?? Day(first: entry.at, last: entry.at)
    if let previous = lastActionAt {
      let gap = entry.at.timeIntervalSince(previous)
      if gap > 0, gap <= Self.longestGap { day.activeSeconds += gap }
    }
    day.first = min(day.first, entry.at)
    day.last = max(day.last, entry.at)
    if let extra = Extra(entry) { day.extras[extra, default: 0] += 1 }
    days[start] = day
    lastActionAt = max(lastActionAt ?? entry.at, entry.at)
    if Self.isDecision(entry), firstDecision[entry.asset] == nil { firstDecision[entry.asset] = entry.at }
  }

  public var totalActiveSeconds: TimeInterval { days.values.reduce(0) { $0 + $1.activeSeconds } }
}

/// One day of reviewing: what was decided (from the store) and how long it took (from the log).
public struct DayReport: Equatable, Sendable, Identifiable {
  /// Start of the local day.
  public var day: Date
  public var tally: OutcomeTally
  public var activeSeconds: TimeInterval
  public var first: Date?
  public var last: Date?
  public var extras: [Activity.Extra: Int]

  public init(
    day: Date, tally: OutcomeTally, activeSeconds: TimeInterval = 0, first: Date? = nil, last: Date? = nil,
    extras: [Activity.Extra: Int] = [:]
  ) {
    self.day = day
    self.tally = tally
    self.activeSeconds = activeSeconds
    self.first = first
    self.last = last
    self.extras = extras
  }

  public var id: Date { day }
  /// Photos a minute over the active time. Nil until there's a minute to go on.
  public var perMinute: Double? { ReviewStats.perMinute(tally.total, activeSeconds) }
}

/// Everything the Progress window shows.
public struct ProgressReport: Equatable, Sendable {
  /// Days with at least one reviewed photo, oldest first.
  public var days: [DayReport]
  /// Every reviewed photo, under where it stands now.
  public var tally: OutcomeTally
  public var activeSeconds: TimeInterval
  /// Photos in the visible library, and how many of them haven't been reviewed.
  public var libraryCount: Int
  public var notReviewed: Int

  public init(days: [DayReport], tally: OutcomeTally, activeSeconds: TimeInterval, libraryCount: Int, notReviewed: Int) {
    self.days = days
    self.tally = tally
    self.activeSeconds = activeSeconds
    self.libraryCount = libraryCount
    self.notReviewed = notReviewed
  }

  public var reviewedInLibrary: Int { max(libraryCount - notReviewed, 0) }
  /// Reviewed photos that have since left the visible library (deleted, hidden or removed in Photos).
  public var goneFromLibrary: Int { max(tally.total - reviewedInLibrary, 0) }
  /// Every photo that has needed a decision: the ones reviewed so far, wherever they are now, and the ones in
  /// the library still waiting for a first look.
  public var allPhotos: Int { tally.total + notReviewed }
  /// The share reviewed. A reviewed photo keeps counting after it's deleted or hidden, so tidying up never
  /// takes this down: it only slips back when new photos arrive.
  public var fractionReviewed: Double { fractionReviewed(before: 0) }
  /// The same share as it stood before `firstReviews` of the photos were reviewed for the first time.
  public func fractionReviewed(before firstReviews: Int) -> Double {
    allPhotos > 0 ? Double(max(tally.total - firstReviews, 0)) / Double(allPhotos) : 0
  }
  public var perMinute: Double? { ReviewStats.perMinute(tally.total, activeSeconds) }
  /// How long the photos not yet reviewed would take at the pace so far.
  public var secondsLeft: TimeInterval? { perMinute.map { Double(notReviewed) / $0 * 60 } }
}

public enum ReviewStats {
  public static func perMinute(_ photos: Int, _ activeSeconds: TimeInterval) -> Double? {
    activeSeconds >= 60 && photos > 0 ? Double(photos) / (activeSeconds / 60) : nil
  }

  /// Reviewed photos per local day. Each photo counts once: on the day of its latest review, under where it
  /// stands now. So the days always add up to the number of reviewed photos, and an undo takes a photo back out.
  public static func tallies(_ records: [String: AssetRecord], calendar: Calendar = .current) -> [Date: OutcomeTally] {
    var finder = DayFinder(calendar: calendar)
    var days: [Date: OutcomeTally] = [:]
    for record in records.values {
      guard record.reviewCount > 0, let at = record.lastReviewedAt else { continue }
      days[finder.startOfDay(for: at), default: OutcomeTally()].count(record)
    }
    return days
  }

  public static func report(
    records: [String: AssetRecord], activity: Activity, libraryCount: Int, notReviewed: Int,
    calendar: Calendar = .current
  ) -> ProgressReport {
    let tallies = tallies(records, calendar: calendar)
    let days = tallies.keys.sorted().map { day in
      let log = activity.days[day]
      return DayReport(
        day: day, tally: tallies[day] ?? OutcomeTally(), activeSeconds: log?.activeSeconds ?? 0, first: log?.first,
        last: log?.last, extras: log?.extras ?? [:])
    }
    return ProgressReport(
      days: days, tally: days.reduce(OutcomeTally()) { $0 + $1.tally },
      // Only days that still have a reviewed photo: time spent on photos since undone would skew the pace.
      activeSeconds: days.reduce(0) { $0 + $1.activeSeconds }, libraryCount: libraryCount, notReviewed: notReviewed)
  }

  /// Photos reviewed for the first time during `day`, as opposed to ones looked at again. A photo with no
  /// decision in the log (an old or trimmed log) goes by its review count.
  public static func firstReviews(
    in day: DateInterval, records: [String: AssetRecord], activity: Activity,
    where included: (String) -> Bool = { _ in true }
  ) -> Int {
    var count = 0
    for (id, record) in records {
      guard record.reviewCount > 0, let at = record.lastReviewedAt, day.start <= at, at < day.end else { continue }
      let isFirst = activity.firstDecision[id].map { $0 >= day.start } ?? (record.reviewCount == 1)
      if isFirst, included(id) { count += 1 }
    }
    return count
  }
}
