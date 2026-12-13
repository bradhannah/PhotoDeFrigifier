import Foundation
import Observation

/// The file format of review-store.json. Documented in skills/photo-review-store/SKILL.md.
public struct ReviewStoreData: Codable, Sendable, Equatable {
  public static let formatName = "photodefrigifier-review-store"
  public static let currentVersion = 1

  public var format: String
  public var version: Int
  public var updatedAt: Date
  /// Keyed by PHAsset.localIdentifier ("<UUID>/L0/001" on a Mac).
  public var assets: [String: AssetRecord]
  /// Keyed by Scope.key ("library", "queue:undated", "album:<id>").
  public var passes: [String: PassState]
  /// Keywords the app still owes Photos, by asset. Archive records its verdict at once and adds the keyword in
  /// the background; the entry stays until Photos reports the keyword. Left out of the file when empty.
  public var pendingKeywords: [String: String]?

  public init(updatedAt: Date = .now, assets: [String: AssetRecord] = [:], passes: [String: PassState] = [:]) {
    format = Self.formatName
    version = Self.currentVersion
    self.updatedAt = updatedAt
    self.assets = assets
    self.passes = passes
  }
}

public enum ReviewStoreError: LocalizedError {
  case unreadable(URL, movedTo: URL, underlying: Error)
  case newerVersion(Int)

  public var errorDescription: String? {
    switch self {
    case .unreadable(_, let movedTo, let underlying):
      "The review store couldn't be read (\(underlying.localizedDescription)). It was kept as \(movedTo.lastPathComponent) and a new one was started."
    case .newerVersion(let v):
      "The review store was written by a newer version of PhotoDeFrigifier (format \(v)). Update the app before using it."
    }
  }
}

/// Holds the review store in memory and saves it as JSON. Every change is also appended to actions.jsonl.
/// Not thread-safe: the app uses it from the main actor only. (Writing the file happens on a background queue,
/// from a copy of the data, so a key press never waits for the disk.)
@Observable
public final class ReviewStore {
  public private(set) var data: ReviewStoreData
  public let directory: URL
  public var fileURL: URL { directory.appendingPathComponent("review-store.json") }
  public var logURL: URL { directory.appendingPathComponent("actions.jsonl") }
  /// One copy of the store per launch that changed something, named for when that state was last saved.
  public var backupsDirectory: URL { directory.appendingPathComponent("backups", isDirectory: true) }
  /// Set when loading had to start fresh or something went wrong saving; the app shows it.
  public var problem: String?

  /// How many dated backups are kept; the oldest go first.
  public static let defaultBackupLimit = 20

  @ObservationIgnored private let writer: StoreWriter
  /// The save failure currently shown in `problem`, so it can be cleared when saving works again.
  @ObservationIgnored private var shownSaveFailure: String?
  @ObservationIgnored private let lineEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .iso8601
    return e
  }()

  public static var defaultDirectory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PhotoDeFrigifier", isDirectory: true)
  }

  /// Opens (or creates) the store in `directory`. A file that can't be decoded is never overwritten:
  /// it's renamed aside and `problem` explains what happened. Opening writes nothing else.
  public init(directory: URL = ReviewStore.defaultDirectory, backupLimit: Int = ReviewStore.defaultBackupLimit) throws {
    self.directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("review-store.json")
    writer = StoreWriter(
      fileURL: url,
      backupsDirectory: directory.appendingPathComponent("backups", isDirectory: true),
      legacyBackupURL: directory.appendingPathComponent("review-store.backup.json"),
      backupLimit: backupLimit)
    guard FileManager.default.fileExists(atPath: url.path) else {
      data = ReviewStoreData()
      return
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do {
      let loaded = try decoder.decode(ReviewStoreData.self, from: Data(contentsOf: url))
      if loaded.version > ReviewStoreData.currentVersion { throw ReviewStoreError.newerVersion(loaded.version) }
      data = loaded
    } catch let error as ReviewStoreError {
      throw error
    } catch {
      let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
      let aside = directory.appendingPathComponent("review-store.unreadable-\(stamp).json")
      try FileManager.default.moveItem(at: url, to: aside)
      data = ReviewStoreData()
      problem = ReviewStoreError.unreadable(url, movedTo: aside, underlying: error).errorDescription
    }
  }

  // MARK: Records

  public func record(_ id: String) -> AssetRecord? { data.assets[id] }

  /// Applies `change` to the record (creating it if needed) and returns (before, after).
  @discardableResult
  public func update(_ id: String, _ change: (inout AssetRecord) -> Void) -> (AssetRecord?, AssetRecord) {
    let before = data.assets[id]
    var record = before ?? AssetRecord()
    change(&record)
    data.assets[id] = record
    return (before, record)
  }

  /// Puts a record back exactly as it was (nil removes it). Used by undo.
  public func restore(_ id: String, to record: AssetRecord?) {
    data.assets[id] = record
  }

  // MARK: Passes

  public func pass(for key: String) -> PassState {
    if let pass = data.passes[key] { return pass }
    let fresh = PassState.fresh()
    data.passes[key] = fresh
    return fresh
  }

  public func setPass(_ pass: PassState, for key: String) {
    data.passes[key] = pass
  }

  // MARK: Keywords owed to Photos

  public var pendingKeywords: [String: String] { data.pendingKeywords ?? [:] }

  public func pendingKeyword(for id: String) -> String? { data.pendingKeywords?[id] }

  /// Remembers that `id` still needs `keyword` in Photos; nil forgets it.
  public func setPendingKeyword(_ keyword: String?, for id: String) {
    guard data.pendingKeywords?[id] != keyword else { return }
    var pending = data.pendingKeywords ?? [:]
    pending[id] = keyword
    data.pendingKeywords = pending.isEmpty ? nil : pending
  }

  // MARK: Saving

  /// Queues the current state to be written in the background and returns at once. If several saves pile up,
  /// only the newest state is written. The first save of a launch backs up the file as it was (see `backups`).
  public func save() {
    checkSaves()
    data.updatedAt = .now
    writer.submit(data)
  }

  /// Waits until everything saved so far is on disk. Call it before quitting.
  public func flush() {
    writer.flush()
    checkSaves()
  }

  /// Brings `problem` up to date with how the most recent write went: set when it failed, cleared when a later
  /// one worked. `save` and `flush` do this themselves.
  public func checkSaves() {
    if let failure = writer.failure {
      if problem != failure { problem = failure }
      shownSaveFailure = failure
    } else if let shown = shownSaveFailure {
      if problem == shown { problem = nil }
      shownSaveFailure = nil
    }
  }

  /// `handler` runs on a background thread whenever saving starts failing or recovers. The app hops to the main
  /// actor and calls `checkSaves`, so the problem shows without waiting for the next save.
  public func onSaveStateChange(_ handler: @escaping @Sendable () -> Void) {
    writer.setStateHandler(handler)
  }

  public func log(_ entry: ActionLogEntry) {
    do {
      var line = try lineEncoder.encode(entry)
      line.append(0x0A)
      if let handle = try? FileHandle(forWritingTo: logURL) {
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
      } else {
        try line.write(to: logURL)
      }
    } catch {
      problem = "Couldn't write the action log: \(error.localizedDescription)"
    }
  }

  /// Every entry in an action log, oldest first. Lines that can't be read are skipped. Safe on any thread.
  public static func readLog(at url: URL) -> [ActionLogEntry] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var entries: [ActionLogEntry] = []
    for line in data.split(separator: 0x0A) {
      if let entry = try? decoder.decode(ActionLogEntry.self, from: line) { entries.append(entry) }
    }
    return entries
  }

  /// "review-store-2026-12-05-104012.json": the name of the backup holding the state last saved at `date`.
  public static func backupName(for date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd-HHmmss"
    return "review-store-\(formatter.string(from: date)).json"
  }
}

/// Writes snapshots of the store on its own queue: newest state only, whole file, atomically.
private final class StoreWriter: @unchecked Sendable {
  private let fileURL: URL
  private let backupsDirectory: URL
  private let legacyBackupURL: URL
  private let backupLimit: Int
  private let queue = DispatchQueue(label: "PhotoDeFrigifier.review-store.writer", qos: .userInitiated)
  private let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .iso8601
    return e
  }()

  // Guarded by `lock`.
  private let lock = NSLock()
  private var waiting: ReviewStoreData?
  private var scheduled = false
  private var lastFailure: String?
  private var stateHandler: (@Sendable () -> Void)?

  // Used on `queue` only.
  private var backedUp = false

  init(fileURL: URL, backupsDirectory: URL, legacyBackupURL: URL, backupLimit: Int) {
    self.fileURL = fileURL
    self.backupsDirectory = backupsDirectory
    self.legacyBackupURL = legacyBackupURL
    self.backupLimit = max(backupLimit, 1)
  }

  /// What went wrong with the most recent write, or nil if it worked.
  var failure: String? { lock.withLock { lastFailure } }

  func setStateHandler(_ handler: @escaping @Sendable () -> Void) {
    lock.withLock { stateHandler = handler }
  }

  func submit(_ snapshot: ReviewStoreData) {
    let start = lock.withLock {
      waiting = snapshot
      defer { scheduled = true }
      return !scheduled
    }
    if start { queue.async { self.writeWaiting() } }
  }

  /// Returns once every snapshot submitted before the call is on disk (or has failed).
  func flush() { queue.sync {} }

  private func writeWaiting() {
    while true {
      let next: ReviewStoreData? = lock.withLock {
        defer { waiting = nil }
        if waiting == nil { scheduled = false }
        return waiting
      }
      guard let next else { return }
      write(next)
    }
  }

  private func write(_ snapshot: ReviewStoreData) {
    var message: String?
    if !backedUp {
      do {
        try backUp()
        backedUp = true
      } catch {
        // Still save: losing this session's work would be worse than missing one backup. Tried again next save.
        message = "Couldn't back up the review store: \(error.localizedDescription)"
      }
    }
    do {
      try encoder.encode(snapshot).write(to: fileURL, options: .atomic)
    } catch {
      message = "Couldn't save the review store: \(error.localizedDescription)"
    }
    let handler: (@Sendable () -> Void)? = lock.withLock {
      defer { lastFailure = message }
      return lastFailure == message ? nil : stateHandler
    }
    handler?()
  }

  /// Copies the file as it stands (the state the previous session left) into the backups folder, named for when
  /// it was last saved, and trims the folder to the newest `backupLimit`.
  private func backUp() throws {
    let fm = FileManager.default
    guard fm.fileExists(atPath: fileURL.path) else { return }
    try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
    // Earlier versions kept a single rolling backup. It joins the dated ones instead of going stale.
    if fm.fileExists(atPath: legacyBackupURL.path) {
      let legacy = backupsDirectory.appendingPathComponent(ReviewStore.backupName(for: Self.modified(legacyBackupURL)))
      if !fm.fileExists(atPath: legacy.path) { try? fm.moveItem(at: legacyBackupURL, to: legacy) }
    }
    let copy = backupsDirectory.appendingPathComponent(ReviewStore.backupName(for: Self.modified(fileURL)))
    if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: fileURL, to: copy) }
    let dated = ((try? fm.contentsOfDirectory(atPath: backupsDirectory.path)) ?? [])
      .filter { $0.hasPrefix("review-store-") && $0.hasSuffix(".json") }
      .sorted()
    for name in dated.dropLast(backupLimit) {
      try? fm.removeItem(at: backupsDirectory.appendingPathComponent(name))
    }
  }

  private static func modified(_ url: URL) -> Date {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .now
  }
}
