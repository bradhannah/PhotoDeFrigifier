import Foundation
import Testing

@testable import QuickFixCore

private func asset(_ id: String, year: Int? = 2010, kind: AssetSummary.Kind = .photo) -> AssetSummary {
  var date: Date?
  if let year {
    date = Calendar.current.date(from: DateComponents(year: year, month: 6, day: 1, hour: 12))
  }
  return AssetSummary(id: id, creationDate: date, kind: kind, pixelWidth: 4000, pixelHeight: 3000)
}

private func tempDir() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("qf-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

@Test func shuffleIsStableForASeedAndDiffersAcrossSeeds() {
  let assets = (0..<200).map { asset("ID-\($0)/L0/001") }
  let pass = PassState(number: 1, seed: 42, startedAt: .distantPast)
  let a = QueueBuilder.build(candidates: assets, records: [:], pass: pass, order: .shuffle, skipInOrder: true)
  let b = QueueBuilder.build(
    candidates: assets.reversed(), records: [:], pass: pass, order: .shuffle, skipInOrder: true)
  #expect(a.remaining == b.remaining)
  #expect(a.remaining.count == 200)
  #expect(a.total == 200 && a.done == 0)
  var other = pass
  other.seed = 43
  let c = QueueBuilder.build(candidates: assets, records: [:], pass: other, order: .shuffle, skipInOrder: true)
  #expect(c.remaining != a.remaining)
  #expect(Set(c.remaining) == Set(a.remaining))
}

@Test func reviewedThisPassIsDoneAndEarlierInOrderIsLeftOut() {
  let start = Date(timeIntervalSince1970: 1_000_000)
  let pass = PassState(number: 2, seed: 7, startedAt: start)
  var reviewedNow = AssetRecord()
  reviewedNow.verdict = .goodEnough
  reviewedNow.lastReviewedAt = start.addingTimeInterval(60)
  var inOrderBefore = AssetRecord()
  inOrderBefore.verdict = .inOrder
  inOrderBefore.lastReviewedAt = start.addingTimeInterval(-60)
  var inOrderNow = AssetRecord()
  inOrderNow.verdict = .inOrder
  inOrderNow.lastReviewedAt = start.addingTimeInterval(30)
  var lookLaterBefore = AssetRecord()
  lookLaterBefore.verdict = .lookLater
  lookLaterBefore.lastReviewedAt = start.addingTimeInterval(-60)
  var deleted = AssetRecord()
  deleted.deletedAt = start
  let records = ["a": reviewedNow, "b": inOrderBefore, "c": inOrderNow, "d": lookLaterBefore, "e": deleted]
  let assets = ["a", "b", "c", "d", "e", "f"].map { asset($0) }

  let snap = QueueBuilder.build(candidates: assets, records: records, pass: pass, order: .oldestFirst, skipInOrder: true)
  #expect(Set(snap.remaining) == ["d", "f"])
  #expect(snap.total == 4)  // a, c, d, f
  #expect(snap.done == 2)  // a, c

  let all = QueueBuilder.build(candidates: assets, records: records, pass: pass, order: .oldestFirst, skipInOrder: false)
  #expect(Set(all.remaining) == ["b", "d", "f"])
  #expect(all.total == 5)
}

@Test func skippedPhotosGoToTheBackInSkipOrder() {
  let assets = (1...5).map { asset("p\($0)", year: 2000 + $0) }
  let pass = PassState(number: 1, seed: 1, startedAt: .distantPast, skipped: ["p3", "p1"])
  let snap = QueueBuilder.build(candidates: assets, records: [:], pass: pass, order: .oldestFirst, skipInOrder: true)
  #expect(snap.remaining == ["p2", "p4", "p5", "p3", "p1"])
}

@Test func datedOrdersPutUndatedFirstOrLast() {
  let assets = [asset("new", year: 2020), asset("none", year: nil), asset("old", year: 1999)]
  let pass = PassState(number: 1, seed: 1, startedAt: .distantPast)
  let oldest = QueueBuilder.build(candidates: assets, records: [:], pass: pass, order: .oldestFirst, skipInOrder: true)
  #expect(oldest.remaining == ["none", "old", "new"])
  let newest = QueueBuilder.build(candidates: assets, records: [:], pass: pass, order: .newestFirst, skipInOrder: true)
  #expect(newest.remaining == ["new", "old", "none"])
}

@Test func smartQueuesMatchTheRightPhotos() {
  var flagged = AssetRecord()
  flagged.set(.delete, true)
  flagged.set(.blurry, true)
  flagged.reviewCount = 1
  var screenshot = asset("s")
  screenshot.isScreenshot = true
  var clip = asset("v", kind: .video)
  clip.duration = 1.5
  var tiny = asset("t")
  tiny.pixelWidth = 640
  tiny.pixelHeight = 480
  let undated = asset("u", year: 1900)
  let counts = QueueBuilder.queueCounts([screenshot, clip, tiny, undated, asset("x")], records: ["x": flagged])
  #expect(counts[.screenshots] == 1)
  #expect(counts[.shortVideos] == 1)
  #expect(counts[.lowResolution] == 1)
  #expect(counts[.undated] == 1)
  #expect(counts[.toDelete] == 1)
  #expect(counts[.blurry] == 1)
  #expect(counts[.notReviewed] == 4)
  #expect(counts[.noLocation] == 5)
}

@Test func placeholderDatesFollowTheConventions() throws {
  let cal = Calendar(identifier: .gregorian)
  let yearOnly = try #require(DateRules.placeholder(year: 1987, month: nil, day: nil, calendar: cal))
  #expect(cal.dateComponents([.year, .month, .day, .hour], from: yearOnly) == DateComponents(year: 1987, month: 7, day: 1, hour: 12))
  let monthOnly = try #require(DateRules.placeholder(year: 1987, month: 3, day: nil, calendar: cal))
  #expect(cal.component(.day, from: monthOnly) == 15)
  #expect(DateRules.placeholder(year: 1987, month: 2, day: 31, calendar: cal) == nil)
  #expect(DateRules.isApproximate(month: 3, day: nil))
  #expect(!DateRules.isApproximate(month: 3, day: 4))
  #expect(DateRules.isUndated(cal.date(from: DateComponents(year: 1900, month: 1, day: 1)), calendar: cal))
  #expect(!DateRules.isUndated(yearOnly, calendar: cal))
  #expect(DateRules.isUndated(nil))
}

@Test func storeRoundTripsAndKeepsADatedBackup() throws {
  let dir = try tempDir()
  let store = try ReviewStore(directory: dir)
  store.update("A/L0/001") { r in
    r.verdict = .lookLater
    r.set(.records, true)
    r.set(.blurry, true)
    r.reviewCount = 1
    r.filename = "IMG_0001.JPG"
  }
  store.setPass(PassState(number: 3, seed: 99, startedAt: Date(timeIntervalSince1970: 5)), for: "library")
  store.save()
  store.flush()
  store.log(ActionLogEntry(asset: "A/L0/001", action: "verdict", after: "lookLater"))
  store.log(ActionLogEntry(asset: "A/L0/001", action: "flag", after: "records"))
  // There was no file before the first save, so there's nothing to back up yet.
  #expect(!FileManager.default.fileExists(atPath: store.backupsDirectory.path))
  let firstSession = try Data(contentsOf: store.fileURL)

  let reopened = try ReviewStore(directory: dir)
  let record = try #require(reopened.record("A/L0/001"))
  #expect(record.flags == [.blurry, .records])
  #expect(record.mirrorLabels == ["Look at Later", "Blurry", "To Records"])
  #expect(reopened.data.passes["library"]?.seed == 99)
  reopened.update("B/L0/001") { $0.note = "second" }
  reopened.save()
  reopened.update("B/L0/001") { $0.note = "third" }
  reopened.save()
  reopened.flush()
  // One backup per launch, however many saves: the file exactly as the previous session left it.
  let backups = try FileManager.default.contentsOfDirectory(atPath: reopened.backupsDirectory.path)
  #expect(backups.count == 1)
  #expect(try Data(contentsOf: reopened.backupsDirectory.appendingPathComponent(backups[0])) == firstSession)
  let lines = try String(contentsOf: reopened.logURL, encoding: .utf8).split(separator: "\n")
  #expect(lines.count == 2)

  let json = try String(contentsOf: reopened.fileURL, encoding: .utf8)
  #expect(json.contains("\"format\" : \"photodefrigifier-review-store\""))
  #expect(json.contains("A/L0/001"))  // slashes not escaped, so the file is easy to read and grep
  #expect(json.contains("third"))
  #expect(!json.contains("pendingKeywords"))  // nothing owed, so the key stays out of the file
}

@Test func backupsAreNamedForTheirStateTrimmedAndAdoptTheOldSingleBackup() throws {
  let fm = FileManager.default
  let dir = try tempDir()
  let first = try ReviewStore(directory: dir, backupLimit: 3)
  first.update("A") { $0.note = "one" }
  first.save()
  first.flush()
  // The single rolling backup that earlier versions kept, and a known "last saved" time for the store itself.
  let legacy = dir.appendingPathComponent("review-store.backup.json")
  try Data("{}".utf8).write(to: legacy)
  let old = Date(timeIntervalSince1970: 1_700_000_000)
  let saved = Date(timeIntervalSince1970: 1_700_100_000)
  try fm.setAttributes([.modificationDate: old], ofItemAtPath: legacy.path)
  try fm.setAttributes([.modificationDate: saved], ofItemAtPath: first.fileURL.path)

  let second = try ReviewStore(directory: dir, backupLimit: 3)
  second.update("B") { $0.note = "two" }
  second.save()
  second.flush()
  var names = try fm.contentsOfDirectory(atPath: second.backupsDirectory.path).sorted()
  #expect(names == [ReviewStore.backupName(for: old), ReviewStore.backupName(for: saved)])
  #expect(!fm.fileExists(atPath: legacy.path))
  #expect(second.problem == nil)

  // Four more launches that each change something: only the newest three backups stay.
  for hour in 1...4 {
    try fm.setAttributes([.modificationDate: saved.addingTimeInterval(Double(hour) * 3600)], ofItemAtPath: second.fileURL.path)
    let next = try ReviewStore(directory: dir, backupLimit: 3)
    next.update("C\(hour)") { $0.note = "more" }
    next.save()
    next.flush()
  }
  names = try fm.contentsOfDirectory(atPath: second.backupsDirectory.path).sorted()
  #expect(names == (2...4).map { ReviewStore.backupName(for: saved.addingTimeInterval(Double($0) * 3600)) })
  let utc = try #require(TimeZone(identifier: "UTC"))
  #expect(ReviewStore.backupName(for: Date(timeIntervalSince1970: 0), timeZone: utc) == "review-store-1970-01-01-000000.json")
}

@Test func openingAndReadingAStoreWritesNothing() throws {
  let fm = FileManager.default
  let dir = try tempDir()
  let store = try ReviewStore(directory: dir)
  store.update("A") { $0.reviewCount = 1 }
  store.save()
  store.flush()
  let saved = Date(timeIntervalSince1970: 1_700_100_000)
  try fm.setAttributes([.modificationDate: saved], ofItemAtPath: store.fileURL.path)
  let before = try fm.contentsOfDirectory(atPath: dir.path).sorted()

  // What a read-only run (the self-check) does: open, look things up, quit.
  let reopened = try ReviewStore(directory: dir)
  _ = reopened.pass(for: "queue:undated")
  _ = reopened.record("A")
  _ = reopened.pendingKeywords
  reopened.flush()
  #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == before)
  #expect(try fm.attributesOfItem(atPath: reopened.fileURL.path)[.modificationDate] as? Date == saved)
}

@Test func savesPileUpSafelyAndFlushWaitsForTheLastOne() throws {
  let dir = try tempDir()
  let store = try ReviewStore(directory: dir)
  for i in 0..<300 {
    store.update("P\(i)") { $0.reviewCount = i }
    store.save()
  }
  store.flush()
  let reopened = try ReviewStore(directory: dir)
  #expect(reopened.data.assets == store.data.assets)
  #expect(reopened.data.assets.count == 300)
}

@Test func aFailedSaveIsReportedAndClearsOnceSavingWorksAgain() throws {
  let fm = FileManager.default
  let dir = try tempDir()
  let store = try ReviewStore(directory: dir)
  store.update("A") { $0.note = "kept" }
  try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
  store.save()
  store.flush()
  #expect(store.problem?.contains("Couldn't save the review store") == true)
  #expect(!fm.fileExists(atPath: store.fileURL.path))

  try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
  store.save()
  store.flush()
  #expect(store.problem == nil)
  #expect(try ReviewStore(directory: dir).record("A")?.note == "kept")
}

@Test func pendingKeywordsRoundTripAndOlderFilesStillOpen() throws {
  let dir = try tempDir()
  let store = try ReviewStore(directory: dir)
  store.setPendingKeyword("Archived", for: "A/L0/001")
  store.save()
  store.flush()
  #expect(try String(contentsOf: store.fileURL, encoding: .utf8).contains("\"pendingKeywords\""))

  let reopened = try ReviewStore(directory: dir)
  #expect(reopened.pendingKeyword(for: "A/L0/001") == "Archived")
  #expect(reopened.pendingKeywords == ["A/L0/001": "Archived"])
  reopened.setPendingKeyword(nil, for: "A/L0/001")
  reopened.save()
  reopened.flush()
  #expect(!(try String(contentsOf: reopened.fileURL, encoding: .utf8)).contains("pendingKeywords"))

  // A file from before the field existed.
  let old = try tempDir()
  let json = #"{"format":"photodefrigifier-review-store","version":1,"updatedAt":"2026-11-08T14:30:00Z","assets":{},"passes":{}}"#
  try Data(json.utf8).write(to: old.appendingPathComponent("review-store.json"))
  let opened = try ReviewStore(directory: old)
  #expect(opened.problem == nil && opened.pendingKeywords.isEmpty)
}

@Test func theLogReadsBackAndSkipsLinesItCannotRead() throws {
  let dir = try tempDir()
  let store = try ReviewStore(directory: dir)
  let at = Date(timeIntervalSince1970: 1_700_000_000)
  store.log(ActionLogEntry(at: at, asset: "A", filename: "IMG_1.JPG", action: "verdict", after: "inOrder", scope: "library"))
  let handle = try FileHandle(forWritingTo: store.logURL)
  try handle.seekToEnd()
  try handle.write(contentsOf: Data("not json\n\n".utf8))
  try handle.close()
  store.log(ActionLogEntry(at: at.addingTimeInterval(2), asset: "B", action: "skip"))
  let entries = ReviewStore.readLog(at: store.logURL)
  #expect(entries.map(\.asset) == ["A", "B"])
  #expect(entries.first?.at == at && entries.first?.filename == "IMG_1.JPG")
  #expect(ReviewStore.readLog(at: dir.appendingPathComponent("missing.jsonl")).isEmpty)
}

@Test func unreadableStoreIsSetAsideNotOverwritten() throws {
  let dir = try tempDir()
  try Data("{ not json".utf8).write(to: dir.appendingPathComponent("review-store.json"))
  let store = try ReviewStore(directory: dir)
  #expect(store.problem != nil)
  #expect(store.data.assets.isEmpty)
  let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
  #expect(names.contains { $0.hasPrefix("review-store.unreadable-") })
}

@Test func recordsWithMissingFieldsStillDecode() throws {
  let json = #"{"verdict":"inOrder"}"#
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  let record = try decoder.decode(AssetRecord.self, from: Data(json.utf8))
  #expect(record.verdict == .inOrder)
  #expect(record.flags.isEmpty)
  #expect(record.reviewCount == 0)
}

@Test func archivedPhotosAreFinishedLikeInOrder() {
  let start = Date(timeIntervalSince1970: 2_000_000)
  let pass = PassState(number: 2, seed: 5, startedAt: start)
  var archivedBefore = AssetRecord()
  archivedBefore.verdict = .archived
  archivedBefore.lastReviewedAt = start.addingTimeInterval(-10)
  let snap = QueueBuilder.build(
    candidates: [asset("kept"), asset("archived")], records: ["archived": archivedBefore], pass: pass,
    order: .oldestFirst, skipInOrder: true)
  #expect(snap.remaining == ["kept"])
  #expect(snap.total == 1)
  #expect(Verdict.archived.key == "A")
  #expect(Verdict.archived.pastTitle == "Archived")
  #expect(Verdict.inOrder.pastTitle == Verdict.inOrder.title)
}

@Test func healthRulesOnlyReportWhatCanBeMeasured() {
  let cal = Calendar(identifier: .gregorian)
  func statuses(_ a: AssetSummary, _ r: AssetRecord? = nil, albums: [String] = [], keywords: [String]? = nil)
    -> [HealthSignal: HealthStatus]
  {
    Dictionary(uniqueKeysWithValues: HealthRules.evaluate(a, record: r, albumPaths: albums, keywords: keywords, calendar: cal)
      .map { ($0.signal, $0.status) })
  }
  // An undated small scan, only in import albums, never reviewed.
  var scan = asset("scan", year: 1900)
  scan.pixelWidth = 900
  scan.pixelHeight = 700
  let s = statuses(scan, albums: ["From Amazon › All from Amazon", "Quick Fix › Blurry"])
  #expect(s[.date] == .missing && s[.location] == .missing && s[.size] == .missing)
  #expect(s[.sharpness] == .unsure && s[.album] == .unsure)

  // A good photo in one of the user's albums, reviewed, with a location.
  var good = asset("good", year: 2024)
  good.hasLocation = true
  var reviewed = AssetRecord()
  reviewed.reviewCount = 1
  let g = statuses(good, reviewed, albums: ["Family › Spring 2024"])
  #expect(g.values.allSatisfy { $0 == .good })

  // Approximate dates come from the app's own redates or the "Date approximate" keyword.
  #expect(statuses(good, keywords: ["Date approximate"])[.date] == .unsure)
  var approx = AssetRecord()
  approx.dateApproximate = true
  #expect(statuses(good, approx)[.date] == .unsure)

  // Screenshots and videos: rows that don't apply are grey, not red.
  var shot = asset("shot", year: 2021)
  shot.isScreenshot = true
  #expect(statuses(shot)[.location] == .notApplicable)
  #expect(statuses(shot)[.sharpness] == .notApplicable)
  var clip = asset("clip", year: 2015, kind: .video)
  clip.pixelWidth = 1280
  clip.pixelHeight = 720
  #expect(statuses(clip)[.size] == .good)
  #expect(statuses(clip)[.sharpness] == .notApplicable)

  // Marked blurry always shows as a problem.
  var blurry = AssetRecord()
  blurry.set(.blurry, true)
  #expect(statuses(clip, blurry)[.sharpness] == .missing)
  #expect(HealthStatus.unsure.glyph == "?")
}

@Test func albumRulesRankRecentsAndSkipBookkeeping() {
  let albums = [
    AlbumRef(id: "x", title: "Xmas at the Hannahs", path: "From Amazon › Events › Xmas at the Hannahs"),
    AlbumRef(id: "c", title: "crows", path: "From Amazon › Events › crows"),
    AlbumRef(id: "m", title: "Christmas morning", path: "Family › Christmas morning"),
    AlbumRef(id: "a", title: "All from Amazon", path: "From Amazon › All from Amazon"),
    AlbumRef(id: "e", title: "Éclairs", path: "Food › Éclairs"),
  ]
  #expect(AlbumRules.isBookkeeping("From Amazon › All from Amazon"))
  #expect(AlbumRules.isBookkeeping("From Amazon › Import batches › 03 2005-2006"))
  #expect(AlbumRules.isBookkeeping("Quick Fix › Blurry"))
  #expect(!AlbumRules.isBookkeeping("From Amazon › Events › crows"))
  #expect(AlbumRules.isMarker("Quick Fix › To Delete") && !AlbumRules.isMarker("From Amazon › Events › crows"))
  #expect(albums[0].folderPath == "From Amazon › Events")
  #expect(AlbumRef(id: "t", title: "Top", path: "Top").folderPath == "")

  // Every word must match title or path; recent albums first, then title-prefix matches, then A–Z.
  #expect(AlbumRules.search(albums, query: "xmas", recentIDs: []).map(\.id) == ["x"])
  #expect(AlbumRules.search(albums, query: "events", recentIDs: ["x"]).map(\.id) == ["x", "c"])
  #expect(AlbumRules.search(albums, query: "chr", recentIDs: []).map(\.id) == ["m"])
  #expect(AlbumRules.search(albums, query: "eclairs", recentIDs: []).map(\.id) == ["e"])
  #expect(AlbumRules.search(albums, query: "c", recentIDs: ["c"]).first?.id == "c")
  #expect(AlbumRules.search(albums, query: "", recentIDs: []).first?.id == "a")

  // Recent list: newest first, no repeats, capped.
  let t0 = Date(timeIntervalSince1970: 0)
  var recent: [RecentAlbum] = []
  recent = AlbumRules.bump("x", in: recent, at: t0)
  recent = AlbumRules.bump("c", in: recent, at: t0.addingTimeInterval(1))
  recent = AlbumRules.bump("x", in: recent, at: t0.addingTimeInterval(2))
  #expect(recent.map(\.id) == ["x", "c"])
  #expect(AlbumRules.bump("m", in: recent, at: t0, limit: 2).map(\.id) == ["m", "x"])

  // Event albums from the import now count as the user's own albums in the health panel.
  let good = HealthRules.album(["From Amazon › All from Amazon", "From Amazon › Events › crows"])
  #expect(good.status == .good && good.detail == "crows")
}

// MARK: Counting one photo at a time

/// A record in one of the states the app can leave it in.
private func someRecord(_ state: Int, reviewedAt: Date) -> AssetRecord? {
  var r = AssetRecord()
  switch state % 8 {
  case 0: return nil
  case 1: r.verdict = .inOrder
  case 2: r.verdict = .archived
  case 3: r.verdict = .lookLater
  case 4: r.set(.delete, true)
  case 5:
    r.set(.delete, true)
    r.deletedAt = reviewedAt
  case 6:
    r.verdict = .goodEnough
    r.set(.records, true)
    r.set(.blurry, true)
  default:
    r.set(.blurry, true)  // a mark that isn't a review
    return r
  }
  r.reviewCount = 1
  r.lastReviewedAt = reviewedAt
  return r
}

@Test func countingOnePhotoAtATimeMatchesCountingEverything() {
  var assets: [AssetSummary] = (0..<60).map { asset("p\($0)", year: $0 % 7 == 0 ? 1900 : 2000 + $0 % 20) }
  assets[3].isScreenshot = true
  assets[4].hasLocation = true
  assets[5].pixelWidth = 640
  assets[5].pixelHeight = 480
  let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
  let started = Date(timeIntervalSince1970: 1_000_000)
  let pass = PassState(number: 2, seed: 9, startedAt: started)
  let candidates = Array(assets.prefix(40))  // a scope smaller than the library
  let candidateIDs = Set(candidates.map(\.id))

  for skipInOrder in [true, false] {
    var records: [String: AssetRecord] = [:]
    var counts = QueueBuilder.queueCounts(assets, records: records)
    var waiting = WaitingCounts()
    var progress = QueueBuilder.progress(candidates: candidates, records: records, pass: pass, skipInOrder: skipInOrder)
    var step: UInt64 = 0
    for round in 0..<600 {
      step = QueueBuilder.shuffleKey("step-\(round)", step)
      let id = "p\(step % 60)"
      // Some reviews fall before the pass started, some after.
      let when = started.addingTimeInterval(Double(Int(step >> 8) % 2000) - 1000)
      let before = records[id]
      let after = someRecord(Int(step >> 4), reviewedAt: when)
      records[id] = after

      QueueBuilder.adjust(&counts, for: byID[id]!, from: before, to: after)
      waiting.adjust(from: before, to: after)
      if candidateIDs.contains(id) {
        let change = QueueBuilder.progressChange(from: before, to: after, pass: pass, skipInOrder: skipInOrder)
        progress.total += change.total
        progress.done += change.done
      }
    }
    let recount = QueueBuilder.queueCounts(assets, records: records)
    for queue in SmartQueue.allCases { #expect(counts[queue, default: 0] == recount[queue, default: 0]) }
    #expect(waiting == WaitingCounts(records: records) { byID[$0] != nil })
    #expect(waiting.toDelete == recount[.toDelete, default: 0])  // the toolbar and the sidebar agree
    #expect(waiting.toDelete > 0 && waiting.toHide > 0 && waiting.toRecords > 0)
    // A record whose photo has left the library counts for nothing.
    var gone = records
    gone["not-in-library"] = someRecord(4, reviewedAt: started)
    #expect(WaitingCounts(records: gone) { byID[$0] != nil } == waiting)
    let fresh = QueueBuilder.progress(candidates: candidates, records: records, pass: pass, skipInOrder: skipInOrder)
    #expect(progress == fresh)
    let built = QueueBuilder.build(candidates: candidates, records: records, pass: pass, order: .shuffle, skipInOrder: skipInOrder)
    #expect(built.total == fresh.total && built.done == fresh.done)
    #expect(built.remaining.count == fresh.total - fresh.done)
  }
}

// MARK: Tracking

private func utcCalendar() -> Calendar {
  var cal = Calendar(identifier: .gregorian)
  cal.timeZone = TimeZone(identifier: "UTC")!
  return cal
}

private func reviewed(_ at: Date, _ change: (inout AssetRecord) -> Void) -> AssetRecord {
  var r = AssetRecord()
  r.reviewCount = 1
  r.lastReviewedAt = at
  change(&r)
  return r
}

@Test func everyReviewedPhotoHasExactlyOneOutcome() {
  let at = Date(timeIntervalSince1970: 0)
  #expect(Outcome(AssetRecord()) == nil)  // never reviewed
  #expect(Outcome(reviewed(at) { $0.verdict = .inOrder }) == .kept)
  #expect(Outcome(reviewed(at) { $0.verdict = .goodEnough }) == .kept)
  #expect(Outcome(reviewed(at) { $0.verdict = .archived }) == .archived)
  #expect(Outcome(reviewed(at) { $0.verdict = .lookLater }) == .lookLater)
  // A To Delete mark wins over everything; To Records wins over the verdict; Blurry decides nothing.
  #expect(Outcome(reviewed(at) { $0.verdict = .archived; $0.set(.records, true); $0.set(.delete, true) }) == .toDelete)
  #expect(Outcome(reviewed(at) { $0.verdict = .inOrder; $0.set(.records, true) }) == .toRecords)
  #expect(Outcome(reviewed(at) { $0.verdict = .inOrder; $0.set(.blurry, true) }) == .kept)
  #expect(Outcome(reviewed(at) { _ in }) == .undecided)
  var blurryOnly = AssetRecord()
  blurryOnly.set(.blurry, true)
  #expect(Outcome(blurryOnly) == nil)

  var tally = OutcomeTally()
  tally.count(reviewed(at) { $0.verdict = .inOrder })
  tally.count(reviewed(at) { $0.verdict = .lookLater })
  tally.count(reviewed(at) { $0.set(.records, true) })
  tally.count(reviewed(at) { $0.set(.delete, true) })
  tally.count(nil)
  #expect(tally.total == 4 && tally.kept == 1 && tally.toDelete == 1 && tally.other == 2 && tally.archived == 0)
  tally.count(reviewed(at) { $0.set(.delete, true) }, by: -1)
  var same = OutcomeTally()
  same.add(1, to: .kept)
  same.add(1, to: .lookLater)
  same.add(1, to: .toRecords)
  #expect(tally == same)  // a count back at zero leaves no trace
}

@Test func activeTimeLeavesOutBreaksAndDaysAddUp() throws {
  let cal = utcCalendar()
  let day1 = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 9)))
  let day2 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 48)))
  func entry(_ at: Date, _ asset: String, _ action: String, _ after: String? = nil) -> ActionLogEntry {
    ActionLogEntry(at: at, asset: asset, action: action, after: after)
  }
  let log = [
    entry(day1, "a", "verdict", "inOrder"),
    entry(day1.addingTimeInterval(30), "b", "flag", "delete"),
    entry(day1.addingTimeInterval(90), "b", "flag", "blurry"),
    entry(day1.addingTimeInterval(90 + 121), "c", "archive", "keyword Archived"),  // a break: not counted
    entry(day1.addingTimeInterval(90 + 121 + 120), "c", "rotate", "90° clockwise"),  // exactly two minutes: counted
    entry(day2, "a", "verdict", "lookLater"),  // looked at again on another day
    entry(day2.addingTimeInterval(45), "d", "favorite", "true"),
    entry(day2.addingTimeInterval(60), "d", "favorite", "false"),
    entry(day2.addingTimeInterval(70), "d", "album-add", "Family › Spring"),
    entry(day2.addingTimeInterval(80), "d", "verdict", "inOrder"),
    entry(day2.addingTimeInterval(100), "e", "skip"),
  ]
  var activity = Activity(log.prefix(6), calendar: cal)
  for e in log.dropFirst(6) { activity.add(e) }  // built up live gives the same answer as read from the file
  #expect(activity == Activity(log, calendar: cal))

  let first = try #require(activity.days[cal.startOfDay(for: day1)])
  #expect(first.activeSeconds == 30 + 60 + 120)
  #expect(first.first == day1 && first.last == day1.addingTimeInterval(331))
  #expect(first.extras == [.markedBlurry: 1, .rotated: 1])
  let second = try #require(activity.days[cal.startOfDay(for: day2)])
  #expect(second.activeSeconds == 100)
  #expect(second.extras == [.favourited: 1, .addedToAlbum: 1])
  #expect(activity.firstDecision["a"] == day1 && activity.firstDecision["d"] == day2.addingTimeInterval(80))
  #expect(activity.firstDecision["e"] == nil)
  #expect(activity.totalActiveSeconds == 310)

  // The store after those two days: a looked at again on day 2, b to delete, c archived, d kept.
  let records = [
    "a": reviewed(day2) { $0.verdict = .lookLater; $0.reviewCount = 2 },
    "b": reviewed(day1.addingTimeInterval(30)) { $0.set(.delete, true); $0.set(.blurry, true) },
    "c": reviewed(day1.addingTimeInterval(211)) { $0.verdict = .archived },
    "d": reviewed(day2.addingTimeInterval(80)) { $0.verdict = .inOrder },
    "note-only": { var r = AssetRecord(); r.note = "never reviewed"; return r }(),
  ]
  let report = ReviewStats.report(records: records, activity: activity, libraryCount: 10, notReviewed: 7, calendar: cal)
  #expect(report.days.map(\.tally.total) == [2, 2])
  #expect(report.days[0].tally.toDelete == 1 && report.days[0].tally.archived == 1)
  #expect(report.days[1].tally.kept == 1 && report.days[1].tally.other == 1)
  #expect(report.tally.total == 4 && report.days.reduce(0) { $0 + $1.tally.total } == report.tally.total)
  #expect(report.reviewedInLibrary == 3 && report.goneFromLibrary == 1)
  // Four reviewed (one of them no longer in the library) and seven still waiting.
  #expect(report.allPhotos == 11 && abs(report.fractionReviewed - 4.0 / 11) < 1e-9)
  #expect(abs(report.fractionReviewed(before: 1) - 3.0 / 11) < 1e-9)
  // Deleting or hiding reviewed photos takes them out of the library, and the share stays where it was.
  let tidied = ReviewStats.report(records: records, activity: activity, libraryCount: 8, notReviewed: 7, calendar: cal)
  #expect(tidied.goneFromLibrary == 3 && tidied.fractionReviewed == report.fractionReviewed)
  // New photos arriving in the library are the only thing that takes it down.
  let arrived = ReviewStats.report(records: records, activity: activity, libraryCount: 12, notReviewed: 9, calendar: cal)
  #expect(abs(arrived.fractionReviewed - 4.0 / 13) < 1e-9)
  // Reviewing one of the waiting photos moves it up.
  var oneMore = records
  oneMore["e"] = reviewed(day2.addingTimeInterval(90)) { $0.verdict = .goodEnough }
  let oneMoreReport = ReviewStats.report(
    records: oneMore, activity: activity, libraryCount: 10, notReviewed: 6, calendar: cal)
  #expect(abs(oneMoreReport.fractionReviewed - 5.0 / 11) < 1e-9)
  #expect(ProgressReport(days: [], tally: OutcomeTally(), activeSeconds: 0, libraryCount: 0, notReviewed: 0).fractionReviewed == 0)
  #expect(report.activeSeconds == 310)
  // Worked out as typed values first: inside #expect, Swift 6.3 gives up type-checking this arithmetic.
  let firstDayPace: Double = 2 / (210.0 / 60)
  let pace: Double = 4 / (310.0 / 60)
  let secondsLeft: Double = 7 / pace * 60
  #expect(report.days[0].perMinute == firstDayPace)
  #expect(report.perMinute == pace)
  #expect(report.secondsLeft == secondsLeft)
  #expect(ReviewStats.perMinute(50, 59) == nil)  // under a minute is too little to go on

  // Day 2 reviewed two photos, but only d for the first time.
  let today = try #require(cal.dateInterval(of: .day, for: day2))
  #expect(ReviewStats.firstReviews(in: today, records: records, activity: activity) == 1)
  #expect(ReviewStats.firstReviews(in: today, records: records, activity: activity) { $0 != "d" } == 0)
  // With no log to go on, the review count decides.
  #expect(ReviewStats.firstReviews(in: today, records: records, activity: Activity(calendar: cal)) == 1)

  // The live tally for a day follows each change, including an undo.
  var live = DayTally(day: today, records: records)
  #expect(live.tally.total == 2 && live.tally.kept == 1)
  let before = records["d"]
  let after = reviewed(day2.addingTimeInterval(200)) { $0.verdict = .archived; $0.reviewCount = 2 }
  live.adjust(from: before, to: after)
  #expect(live.tally.kept == 0 && live.tally.archived == 1 && live.tally.total == 2)
  live.adjust(from: nil, to: reviewed(day1) { $0.verdict = .inOrder })  // another day: not today's
  #expect(live.tally.total == 2)
  live.adjust(from: after, to: nil)  // undone
  #expect(live.tally.total == 1 && live.tally.archived == 0)
  var recount = records
  recount["d"] = nil
  #expect(live == DayTally(day: today, records: recount))
}

// MARK: Keywords in the background

@MainActor private final class FakePhotos {
  var calls: [String] = []
  var failing: Set<String> = []
  var silent: Set<String> = []  // Photos answers, but the keyword isn't in the list
  var existing = ["Family"]
  var archived: Set<String> = []

  func write(_ id: String, _ keyword: String) async throws -> [String] {
    calls.append(id)
    await Task.yield()
    if failing.contains(id) { throw CocoaError(.fileNoSuchFile) }
    return silent.contains(id) ? existing : existing + [keyword]
  }
}

@MainActor @Test func keywordsAreWrittenInOrderAndForgottenOncePhotosConfirms() async throws {
  let store = try ReviewStore(directory: tempDir())
  let photos = FakePhotos()
  let queue = KeywordQueue(store: store) { try await photos.write($0, $1) }
  var confirmed: [String] = []
  queue.onWritten = { id, keywords in if keywords.contains("Archived") { confirmed.append(id) } }

  for id in ["a", "b", "c"] { queue.add("Archived", to: id) }
  // Nothing has reached Photos yet, and the store already remembers all three.
  #expect(photos.calls.isEmpty && queue.working == 3)
  #expect(store.pendingKeywords == ["a": "Archived", "b": "Archived", "c": "Archived"])
  #expect(queue.owed == ["a", "b", "c"])

  await queue.drain()
  #expect(photos.calls == ["a", "b", "c"] && confirmed == ["a", "b", "c"])
  #expect(store.pendingKeywords.isEmpty && queue.owed.isEmpty)
  #expect(queue.working == 0 && queue.problem == nil)
  store.flush()
  #expect(try ReviewStore(directory: store.directory).pendingKeywords.isEmpty)
  await queue.drain()  // nothing to wait for
}

@MainActor @Test func aFailedKeywordStopsTheQueueAndTheNextOneThatWorksCatchesUp() async throws {
  let store = try ReviewStore(directory: tempDir())
  let photos = FakePhotos()
  photos.failing = ["b"]
  let queue = KeywordQueue(store: store) { try await photos.write($0, $1) }
  var failed: [String] = []
  queue.onFailure = { id, _ in failed.append(id) }

  for id in ["a", "b", "c", "d"] { queue.add("Archived", to: id) }
  await queue.drain()
  // a went through; b failed; c and d were left alone rather than tried against a Photos that isn't answering.
  #expect(photos.calls == ["a", "b"] && failed == ["b"] && queue.failures == 1)
  #expect(queue.owed == ["b", "c", "d"] && queue.problem != nil && queue.working == 0)

  // Photos is back. The next photo archived goes through, and that picks up the ones passed over (those never
  // tried first, then the one that failed).
  photos.failing = []
  queue.add("Archived", to: "e")
  await queue.drain()
  #expect(photos.calls == ["a", "b", "e", "c", "d", "b"])
  #expect(store.pendingKeywords.isEmpty && queue.owed.isEmpty && queue.problem == nil && queue.working == 0)

  queue.retry()  // nothing owed: nothing to do
  await queue.drain()
  #expect(photos.calls.count == 6)
}

@MainActor @Test func onePhotoThatCannotBeTaggedDoesNotHoldUpTheRest() async throws {
  let store = try ReviewStore(directory: tempDir())
  let photos = FakePhotos()
  photos.failing = ["b"]  // and it stays that way
  let queue = KeywordQueue(store: store) { try await photos.write($0, $1) }
  var failed: [String] = []
  queue.onFailure = { id, _ in failed.append(id) }

  for id in ["a", "b", "c", "d"] { queue.add("Archived", to: id) }
  await queue.drain()
  #expect(photos.calls == ["a", "b"] && queue.owed == ["b", "c", "d"])

  // The next one that works catches up c and d before trying b once more.
  queue.add("Archived", to: "e")
  await queue.drain()
  #expect(photos.calls == ["a", "b", "e", "c", "d", "b"] && failed == ["b", "b"])
  #expect(queue.owed == ["b"] && queue.problem != nil)

  // After two failures b is left alone: archiving more photos doesn't ask Photos about it again.
  queue.add("Archived", to: "f")
  queue.add("Archived", to: "g")
  await queue.drain()
  #expect(photos.calls == ["a", "b", "e", "c", "d", "b", "f", "g"] && failed == ["b", "b"])
  #expect(queue.owed == ["b"] && queue.problem == nil)

  // Asking for it by hand tries it again, after anything else that's owed.
  photos.failing = []
  queue.retry()
  await queue.drain()
  #expect(photos.calls.last == "b" && photos.calls.count == 9)
  #expect(store.pendingKeywords.isEmpty && queue.problem == nil && queue.working == 0)
}

@MainActor @Test func keywordsNoLongerWantedOrNotConfirmedAreHandled() async throws {
  let store = try ReviewStore(directory: tempDir())
  let photos = FakePhotos()
  photos.archived = ["a", "b", "c"]
  let queue = KeywordQueue(store: store, stillWanted: { photos.archived.contains($0) }) { try await photos.write($0, $1) }

  queue.add("Archived", to: "a")
  queue.add("Archived", to: "b")
  queue.add("Archived", to: "c")
  photos.archived.remove("a")  // verdict changed before its turn came: Photos is never asked
  store.setPendingKeyword(nil, for: "b")  // undone before its turn came
  photos.silent = ["c"]  // Photos answers without the keyword: that counts as a failure
  await queue.drain()
  #expect(photos.calls == ["c"])
  #expect(queue.owed == ["c"])
  #expect(queue.problem?.contains("Archived") == true)
  #expect(store.pendingKeyword(for: "a") == "Archived")  // dormant: kept in case it's archived again

  // Leftovers from an earlier launch: a new queue on the same store does nothing until asked.
  photos.silent = []
  let next = KeywordQueue(store: store, stillWanted: { photos.archived.contains($0) }) { try await photos.write($0, $1) }
  #expect(next.owed == ["c"] && next.working == 0)
  await next.drain()
  #expect(photos.calls == ["c"])
  next.retry()
  await next.drain()
  #expect(photos.calls == ["c", "c"] && next.owed.isEmpty)

  // Or the first photo archived in the new launch brings the leftovers along with it.
  store.setPendingKeyword("Archived", for: "b")
  let later = KeywordQueue(store: store, stillWanted: { photos.archived.contains($0) }) { try await photos.write($0, $1) }
  photos.archived.insert("z")
  later.add("Archived", to: "z")
  await later.drain()
  #expect(photos.calls == ["c", "c", "z", "b"] && later.owed.isEmpty)
  #expect(store.pendingKeywords == ["a": "Archived"])  // a is still not archived, so still dormant
}
