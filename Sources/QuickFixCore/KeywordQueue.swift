import Foundation
import Observation

public enum KeywordQueueError: LocalizedError {
  case notReported(keyword: String, found: [String])

  public var errorDescription: String? {
    switch self {
    case .notReported(let keyword, let found):
      "Photos didn't list the keyword “\(keyword)” afterwards"
        + (found.isEmpty ? "." : " (it lists: \(found.joined(separator: ", "))).")
    }
  }
}

/// Keyword writes owed to Photos, done one at a time in the background so the Archive key never holds up the
/// keyboard. The review store remembers each one (`pendingKeywords`) until Photos reports the keyword, so a
/// write that fails, or that the app quit before making, is still known about and can be tried again.
///
/// When a write fails, the ones queued behind it are passed over instead of being tried against a Photos that
/// isn't answering. The next write that works picks them up again, along with any left from an earlier launch.
/// A photo whose own write has failed twice is left for `retry`, so one photo Photos can't tag never holds up
/// the rest or gets asked about on every key press.
@MainActor
@Observable
public final class KeywordQueue {
  /// Adds `keyword` to the photo and returns the photo's keywords afterwards, as Photos reports them.
  public typealias Write = @MainActor (_ id: String, _ keyword: String) async throws -> [String]

  /// Writes queued or under way.
  public private(set) var working = 0
  /// Why the last write failed. Cleared by `retry` and by the next write that works.
  public private(set) var problem: String?
  /// How many writes have failed since launch. Compare before and after a `drain` to see if one just did.
  public var failures: Int { generation }

  /// Called after each write Photos confirmed, with the photo and its keywords.
  @ObservationIgnored public var onWritten: (@MainActor (_ id: String, _ keywords: [String]) -> Void)?
  /// Called when a write fails, with the photo and the reason.
  @ObservationIgnored public var onFailure: (@MainActor (_ id: String, _ reason: String) -> Void)?

  @ObservationIgnored private let store: ReviewStore
  @ObservationIgnored private let stillWanted: @MainActor (String) -> Bool
  @ObservationIgnored private let write: Write
  @ObservationIgnored private var tail: Task<Void, Never>?
  /// Goes up with every failure. A write queued before a failure is left owed instead of being tried.
  @ObservationIgnored private var generation = 0
  /// How many times each photo's write has failed since launch. Cleared when it works.
  @ObservationIgnored private var failedAttempts: [String: Int] = [:]
  /// True while something may be owed with nothing queued to do it: a write failed or was passed over, or the
  /// store came with some from an earlier launch.
  @ObservationIgnored private var leftBehind: Bool

  /// `stillWanted` is asked just before each write: a photo that has since been un-archived is left alone.
  public init(
    store: ReviewStore, stillWanted: @escaping @MainActor (String) -> Bool = { _ in true }, write: @escaping Write
  ) {
    self.store = store
    self.stillWanted = stillWanted
    self.write = write
    leftBehind = !store.pendingKeywords.isEmpty
  }

  /// Photos still owed a keyword, whether or not a write is queued for them.
  public var owed: [String] { store.pendingKeywords.keys.filter { stillWanted($0) }.sorted() }

  /// Notes in the store that `id` needs `keyword` and queues the write. The caller saves the store.
  public func add(_ keyword: String, to id: String) {
    store.setPendingKeyword(keyword, for: id)
    enqueue(id)
  }

  /// Queues every write still owed: after a failure, or for ones left over from an earlier launch.
  public func retry() {
    problem = nil
    catchUp(onRequest: true)
  }

  /// Queues what's owed. Photos that have failed before go last, so they can't stop the others; when this
  /// isn't the user asking, a photo that has already failed twice is left out.
  private func catchUp(onRequest: Bool) {
    leftBehind = false
    let ids = owed
    let untried = ids.filter { failedAttempts[$0] == nil }
    let again = ids.filter { id in failedAttempts[id].map { onRequest || $0 < 2 } ?? false }
    for id in untried + again { enqueue(id) }
  }

  /// Returns when nothing is queued or under way.
  public func drain() async {
    while working > 0, let tail { await tail.value }
  }

  private func enqueue(_ id: String) {
    working += 1
    let previous = tail
    let queuedIn = generation
    tail = Task { [weak self] in
      await previous?.value
      await self?.run(id, queuedIn: queuedIn)
    }
  }

  private func run(_ id: String, queuedIn: Int) async {
    defer { working -= 1 }
    // An earlier write failed after this one was queued. Leave it owed rather than keep asking a Photos that
    // isn't answering (each attempt can take most of a minute to give up); `retry` queues it again.
    guard queuedIn == generation else {
      leftBehind = true
      return
    }
    guard let keyword = store.pendingKeyword(for: id), stillWanted(id) else { return }
    do {
      let keywords = try await write(id, keyword)
      guard keywords.contains(keyword) else { throw KeywordQueueError.notReported(keyword: keyword, found: keywords) }
      if store.pendingKeyword(for: id) == keyword {
        store.setPendingKeyword(nil, for: id)
        store.save()
      }
      failedAttempts[id] = nil
      problem = nil
      onWritten?(id, keywords)
      // Photos is answering: pick up what was passed over while it wasn't.
      if leftBehind { catchUp(onRequest: false) }
    } catch {
      generation += 1
      failedAttempts[id, default: 0] += 1
      leftBehind = true
      problem = error.localizedDescription
      onFailure?(id, error.localizedDescription)
    }
  }
}
