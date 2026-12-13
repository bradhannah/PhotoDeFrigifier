import AppKit
import Observation
import Photos
import QuickFixCore
import SwiftUI

/// The review session: which scope you're in, where you are in it, and every action you can take on a photo.
@MainActor
@Observable
final class ReviewModel {
  let library = PhotoLibrary()
  let store: ReviewStore
  /// Adds the Archived keyword in Photos in the background, so the Archive key doesn't wait for Photos.
  let tagger: KeywordQueue

  // Where we are
  private(set) var scope: Scope = .library
  private(set) var trail: [String] = []
  private(set) var position = -1
  private(set) var passTotal = 0
  private(set) var passDone = 0
  private(set) var queueCounts: [SmartQueue: Int] = [:]
  /// What's marked and still waiting in Photos (to delete, to hide, to records): the toolbar's numbers.
  private(set) var waiting = WaitingCounts()
  @ObservationIgnored private var upcoming: [String] = []
  @ObservationIgnored private var upcomingIndex = 0
  @ObservationIgnored private var candidates: [AssetSummary] = []
  @ObservationIgnored private var candidateIDs: Set<String> = []

  // Tracking
  /// Photos reviewed today, by where they stand now. Kept current one change at a time.
  private(set) var today: DayTally
  /// Time at the keyboard and first decisions: read from the action log at launch, added to as you go.
  private(set) var activity = Activity()
  private(set) var lastAppliedDate: Date?

  // Current photo details
  private(set) var currentFilename: String?
  private(set) var currentAlbums: [AlbumRef] = []
  /// The photo's keywords as Photos reports them (read through AppleScript, a moment after it's shown);
  /// nil until read, or when Photos can't be asked.
  private(set) var currentKeywords: [String]?
  @ObservationIgnored private var keywordCache: [String: [String]] = [:]
  @ObservationIgnored private var keywordTask: Task<Void, Never>?
  @ObservationIgnored private var keywordsUnavailable = false

  // UI state
  var status: String?
  var busy = false
  var showRedate = false
  var showDeleteReview = false
  var showRecords = false
  var showAlbumPicker = false
  var showSummary = false
  var sheetOpen: Bool { showRedate || showDeleteReview || showRecords || showAlbumPicker || showSummary }
  /// Opens the Progress window. Set by the main window, which is where SwiftUI hands out that ability.
  @ObservationIgnored var openProgressWindow: (() -> Void)?

  /// Albums you've added photos to, newest first (kept between launches).
  private(set) var recentAlbumEntries: [RecentAlbum] = [] {
    didSet {
      if let data = try? JSONEncoder().encode(recentAlbumEntries) {
        UserDefaults.standard.set(data, forKey: "recentAlbums")
      }
    }
  }
  /// Until you've used a few albums, Recent is filled from the albums of photos you reviewed most recently.
  @ObservationIgnored private var seedAlbumIDs: [String] = []

  // Settings
  var order: ReviewOrder {
    didSet { UserDefaults.standard.set(order.rawValue, forKey: "order"); rebuildQueue() }
  }
  var skipInOrder: Bool {
    didSet { UserDefaults.standard.set(skipInOrder, forKey: "skipInOrder"); rebuildQueue() }
  }
  var mirrorToAlbums: Bool {
    didSet { UserDefaults.standard.set(mirrorToAlbums, forKey: "mirrorToAlbums") }
  }
  /// The health panel on the photo; when off, a slim colour strip stays on the edge (H toggles).
  var showHealth: Bool {
    didSet { UserDefaults.standard.set(showHealth, forKey: "showHealth") }
  }
  var recordsFolder: URL? {
    didSet { UserDefaults.standard.set(recordsFolder?.path, forKey: "recordsFolder") }
  }

  @ObservationIgnored private var undoStack: [UndoItem] = []
  @ObservationIgnored private var statusTask: Task<Void, Never>?
  @ObservationIgnored private var noteSaveTask: Task<Void, Never>?
  /// The photo whose note has been typed but not yet saved and logged.
  @ObservationIgnored private var pendingNote: String?
  @ObservationIgnored private var recountTask: Task<Void, Never>?
  /// A day whose details the Progress chart shows without the pointer over it. Only the snapshot aid sets it.
  private(set) var chartHighlight: Date?
  /// With `--snapshot --album`: the one album the review screen may name, so a picture made to be shown to
  /// other people carries no other album names. Nil in normal use.
  private(set) var onlyAlbumShown: AlbumRef?
  /// Development aid (with --snapshot only): the moment to treat as "now" when working out today.
  @ObservationIgnored private var asOf: Date?
  @ObservationIgnored private var keyMonitor: Any?
  @ObservationIgnored private var mirrorChain: Task<Void, Never>?
  /// The main review window; single-key shortcuts only apply there.
  @ObservationIgnored weak var reviewWindow: NSWindow?

  enum UndoItem {
    case record(id: String, before: AssetRecord?, after: AssetRecord)
    case favorite(id: String, before: Bool)
    case date(id: String, before: Date?, recordBefore: AssetRecord?)
    case rotate(id: String, quarterTurns: Int)
    case skip(id: String, scopeKey: String, passBefore: PassState)
    case archive(id: String, before: AssetRecord?, after: AssetRecord)
    case album(id: String, album: AlbumRef, added: Bool)
  }

  init() {
    let defaults = UserDefaults.standard
    order = ReviewOrder(rawValue: defaults.string(forKey: "order") ?? "") ?? .shuffle
    skipInOrder = defaults.object(forKey: "skipInOrder") as? Bool ?? true
    mirrorToAlbums = defaults.object(forKey: "mirrorToAlbums") as? Bool ?? true
    showHealth = defaults.object(forKey: "showHealth") as? Bool ?? true
    if let data = defaults.data(forKey: "recentAlbums"),
      let saved = try? JSONDecoder().decode([RecentAlbum].self, from: data)
    {
      recentAlbumEntries = saved
    }
    recordsFolder = defaults.string(forKey: "recordsFolder").map { URL(fileURLWithPath: $0) } ?? Self.findRecordsFolder()
    do {
      store = try ReviewStore()
    } catch {
      // Fall back to a store in a temporary folder so the app still opens; the problem is shown.
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoDeFrigifier-\(UUID().uuidString)")
      store = (try? ReviewStore(directory: temp))!
      store.problem = "\(error.localizedDescription) Reviews this session are NOT being saved."
    }
    today = DayTally(day: Self.dayInterval(for: .now), records: store.data.assets)
    tagger = KeywordQueue(
      store: store,
      // Only photos that are still archived and still in the library get the keyword.
      stillWanted: { [store, library] id in store.record(id)?.verdict == .archived && library.summaryByID[id] != nil },
      write: { [library] id, keyword in try await library.setKeyword(id, keyword, add: true) })
    tagger.onWritten = { [weak self] id, keywords in
      guard let self else { return }
      keywordCache[id] = keywords
      if currentID == id { currentKeywords = keywords }
    }
    tagger.onFailure = { [weak self] id, reason in self?.taggingFailed(id, reason) }
    // Saving happens on a background queue, so a failure is reported from there.
    store.onSaveStateChange { [weak self] in
      Task { @MainActor in self?.store.checkSaves() }
    }
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.prepareToQuit() }
    }
  }

  /// Last thing before the app goes: a note still being typed is saved, and every save reaches the disk.
  private func prepareToQuit() {
    commitNote()
    store.flush()
  }

  static func dayInterval(for date: Date) -> DateInterval {
    Calendar.current.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86_400)
  }

  // MARK: Derived

  var currentID: String? { trail.indices.contains(position) ? trail[position] : nil }
  var current: AssetSummary? { currentID.flatMap { library.summaryByID[$0] } }
  var currentRecord: AssetRecord? { currentID.flatMap { store.record($0) } }

  /// What the health panel shows for the current photo. Only measured facts: see QuickFixCore/Health.swift.
  var health: [HealthItem] {
    guard let asset = current else { return [] }
    return HealthRules.evaluate(
      asset, record: currentRecord, albumPaths: currentAlbums.map(\.path), keywords: currentKeywords)
  }
  var isPassComplete: Bool { position >= trail.count && upcomingIndex >= upcoming.count && passTotal > 0 }
  var isScopeEmpty: Bool { passTotal == 0 && !library.isLoading }
  var passNumber: Int { store.data.passes[scope.key]?.number ?? 1 }
  var canGoBack: Bool { position > 0 }
  var canUndo: Bool { !undoStack.isEmpty }

  // These three lists go through every record, so they're for the sheets and the batch actions. Anything that
  // only needs the number (toolbar, menus, summaries) reads `waiting`, which is kept current per change.
  var flaggedForDeletion: [String] {
    store.data.assets.compactMap { id, r in
      WaitingCounts.isToDelete(r) && library.summaryByID[id] != nil ? id : nil
    }.sorted()
  }

  /// Archived photos that are still visible, waiting for the batch hide.
  var archivedToHide: [String] {
    store.data.assets.compactMap { id, r in
      WaitingCounts.isToHide(r) && library.summaryByID[id] != nil ? id : nil
    }.sorted()
  }

  var flaggedForRecords: [String] {
    store.data.assets.compactMap { id, r in
      WaitingCounts.isToRecords(r) && library.summaryByID[id] != nil ? id : nil
    }.sorted()
  }

  /// Archived photos Photos hasn't been given the keyword for, with nothing queued to do it: a write failed,
  /// or the app quit before it was made. They wait for Try Again (or the next Hide Archived).
  var untaggedArchived: [String] { tagger.working == 0 ? tagger.owed : [] }

  // MARK: Tracking

  /// Today so far: what was decided (from the store) and how long it took (from the log).
  var todayReport: DayReport {
    let log = activity.days[today.day.start]
    return DayReport(
      day: today.day.start, tally: today.tally, activeSeconds: log?.activeSeconds ?? 0, first: log?.first,
      last: log?.last, extras: log?.extras ?? [:])
  }

  /// Every day so far, for the Progress window.
  var progressReport: ProgressReport {
    ReviewStats.report(
      records: store.data.assets, activity: activity, libraryCount: library.summaries.count,
      notReviewed: queueCounts[.notReviewed] ?? 0)
  }

  /// Photos reviewed for the first time today (not ones looked at again), whether or not they're still in the
  /// library: one deleted or hidden since still counts as reviewed.
  var firstReviewsToday: Int {
    ReviewStats.firstReviews(in: today.day, records: store.data.assets, activity: activity)
  }

  func retryTagging() {
    tagger.retry()
  }

  /// Puts the first archived photo that's still missing its keyword on screen.
  func showUntagged() {
    if let id = untaggedArchived.first { jump(to: id) }
  }

  private func taggingFailed(_ id: String, _ reason: String) {
    let name = store.record(id)?.filename
    log(ActionLogEntry(asset: id, filename: name, action: "keyword", after: "failed: \(reason)"))
    flash("Couldn't tag \(name ?? "a photo") as Archived in Photos: \(reason)", seconds: 8)
  }

  /// Appends to the action log and keeps today's timing in step with it.
  private func log(_ entry: ActionLogEntry) {
    store.log(entry)
    activity.add(entry)
  }

  // MARK: Start-up and scope

  func start() async {
    let args = CommandLine.arguments
    if args.contains("--snapshot"), let i = args.firstIndex(of: "--as-of"), i + 1 < args.count,
      let date = ISO8601DateFormatter().date(from: args[i + 1])
    {
      asOf = date
    }
    let logURL = store.logURL
    async let history = Task.detached(priority: .userInitiated) { ReviewStore.readLog(at: logURL) }.value
    await library.start()
    // Nothing can be logged before a scope is selected below, so the log on disk is the whole story so far.
    activity = Activity(await history)
    if library.access == .granted {
      select(scope)
      seedRecentAlbums()
    }
    if let problem = store.problem { flash(problem, seconds: 12) }
    if args.contains("--self-check") { await writeSelfCheck() }
    if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
      await writeSnapshots(to: URL(fileURLWithPath: args[i + 1]))
    }
  }

  /// Development aid: `open PhotoDeFrigifier.app --args --snapshot <folder>` draws the app into PNGs (the app
  /// drawing its own views, so no screen-recording permission is needed) and quits. Changes nothing in Photos
  /// or the review store. It writes:
  /// - `window-<size>.png`: the main window at three sizes (its size is put back afterwards), plus
  ///   `album-picker.png` and `summary-to-deletions.png`, the sheets as they open over it.
  /// - `review.png`, `summary.png`, `progress.png` and `progress-720x700.png`: the review screen, Today's
  ///   Summary and the Progress page on their own, drawn off screen at twice the size so they're sharp on any
  ///   display. These are the ones the README uses.
  /// Options:
  /// - `--as-of 2026-12-05T18:00:00Z`: treat that as today, to see the tally and summary for an earlier day.
  /// - `--appearance light` (or `dark`): draw in that appearance.
  /// - `--album "<title>"`: work through that album, and name no other album on the review screen. This is
  ///   how a picture is made without showing the rest of the library.
  /// - `--photo <number or file name>`: with `--album`, the photo to show (numbered as in the contact sheet).
  /// - `--contact-sheet yes`: with `--album`, also draw its photos as numbered grids to choose from.
  /// - `--scale 1`: draw the off-screen pictures at their plain size instead of twice it.
  private func writeSnapshots(to folder: URL) async {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let args = CommandLine.arguments
    func value(_ flag: String) -> String? {
      args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
    func giveUp(_ why: String) {
      try? (why + "\n").write(to: folder.appendingPathComponent("snapshot-problem.txt"), atomically: true, encoding: .utf8)
      NSApp.terminate(nil)
    }
    if let appearance = value("--appearance") {
      NSApp.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
    }
    let scale = CGFloat(min(max(value("--scale").flatMap(Double.init) ?? 2, 1), 3))
    if let title = value("--album") {
      let matches = library.albumByID.values.filter { $0.title.compare(title, options: .caseInsensitive) == .orderedSame }
      guard let album = matches.min(by: { $0.path < $1.path }) else {
        return giveUp("No album called “\(title)”. The albums are:\n" + library.pickableAlbums.map(\.path).sorted().joined(separator: "\n"))
      }
      onlyAlbumShown = album
      select(.album(id: album.id, title: album.title))
      let members = library.memberIDs(of: album.id).filter { library.summaryByID[$0] != nil }
      if args.contains("--contact-sheet") { await writeContactSheets(of: members, to: folder) }
      if members.isEmpty { return giveUp("“\(album.title)” has no photos to show.") }
      if let which = value("--photo") {
        let byNumber = Int(which).flatMap { members.indices.contains($0 - 1) ? members[$0 - 1] : nil }
        let chosen = byNumber ?? members.first {
          library.filename($0)?.compare(which, options: .caseInsensitive) == .orderedSame
        }
        guard let chosen else { return giveUp("“\(album.title)” has no photo “\(which)”.") }
        jump(to: chosen)
      } else if current == nil, let first = members.first {
        jump(to: first)
      }
    }
    try? await Task.sleep(for: .seconds(2))
    guard let window = reviewWindow else {
      NSApp.terminate(nil)
      return
    }
    let original = window.frame
    for size in [CGSize(width: 1440, height: 900), CGSize(width: 1100, height: 760), CGSize(width: 860, height: 640)] {
      window.setContentSize(size)
      try? await Task.sleep(for: .seconds(2))
      Self.snapshot(
        window.contentView?.superview ?? window.contentView,
        to: folder.appendingPathComponent("window-\(Int(size.width))x\(Int(size.height)).png"))
    }
    window.setFrame(original, display: false)
    // The album picker, as a sheet (read-only: opening it changes nothing).
    if current != nil {
      showAlbumPicker = true
      try? await Task.sleep(for: .seconds(2))
      Self.snapshot(window.attachedSheet?.contentView, to: folder.appendingPathComponent("album-picker.png"))
      showAlbumPicker = false
      try? await Task.sleep(for: .milliseconds(700))
    }
    // Today's summary, as a sheet, and the hand-over from it to the delete review (also read-only to open).
    showSummary = true
    try? await Task.sleep(for: .seconds(2))
    openFromSummary { self.showDeleteReview = true }
    try? await Task.sleep(for: .seconds(3))
    Self.snapshot(window.attachedSheet?.contentView, to: folder.appendingPathComponent("summary-to-deletions.png"))
    showDeleteReview = false
    try? await Task.sleep(for: .milliseconds(700))
    // The pictures: each view on its own, off screen.
    await picture(
      ReviewView(), size: CGSize(width: 1120, height: 760), scale: scale, wait: .seconds(5),
      to: folder.appendingPathComponent("review.png"))
    await picture(SummarySheet(), scale: scale, to: folder.appendingPathComponent("summary.png"))
    // The whole Progress page, however long; then small, with one day's details showing as if pointed at.
    await picture(ProgressWindow().frame(width: 940), scale: scale, to: folder.appendingPathComponent("progress.png"))
    chartHighlight = asOf ?? .now
    await picture(
      ProgressWindow(), size: CGSize(width: 720, height: 700), scale: scale,
      to: folder.appendingPathComponent("progress-720x700.png"))
    chartHighlight = nil
    NSApp.terminate(nil)
  }

  /// Draws a view into a PNG from a window of its own that never comes on screen. The window claims a backing
  /// store `scale` times the size of the view, so the picture is as sharp on a plain display as on a Retina
  /// one, and the view is told it's in the front window, so its buttons keep their colour. Without `size` the
  /// view is drawn at the size it asks for. `wait` is how long it gets to load (a photo, say) before it's drawn.
  private func picture(
    _ view: some View, size: CGSize? = nil, scale: CGFloat, wait: Duration = .seconds(1), to url: URL
  ) async {
    let host = NSHostingView(rootView: view.environment(self).environment(library).environment(\.appearsActive, true))
    let window = PictureWindow(
      contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size ?? host.fittingSize),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.scale = scale
    window.isReleasedWhenClosed = false
    window.appearance = NSApp.appearance
    window.contentView = host
    window.orderFrontRegardless()
    try? await Task.sleep(for: wait)
    Self.snapshot(host, to: url)
    window.close()
  }

  /// The album's photos as numbered grids (`contact-sheet-1.png`, …) and a list (`contact-sheet.txt`), for
  /// choosing which one a picture should show. These show the user's photos: they're for looking at, not sharing.
  private func writeContactSheets(of ids: [String], to folder: URL) async {
    let perSheet = 40
    let columns = 8
    let cell: CGFloat = 200
    let label: CGFloat = 22
    let gap: CGFloat = 8
    var list = ""
    for (index, id) in ids.enumerated() {
      let a = library.summaryByID[id]
      let date = a?.creationDate.map { $0.formatted(.iso8601.year().month().day()) } ?? "no date"
      list += "\(index + 1)\t\(library.filename(id) ?? "?")\t\(date)\t\(a?.pixelWidth ?? 0)x\(a?.pixelHeight ?? 0)\t\(a.map { "\($0.kind)" } ?? "")\n"
    }
    try? list.write(to: folder.appendingPathComponent("contact-sheet.txt"), atomically: true, encoding: .utf8)
    for (sheet, start) in stride(from: 0, to: min(ids.count, perSheet * 8), by: perSheet).enumerated() {
      let shown = Array(ids[start..<min(start + perSheet, ids.count)])
      var images: [NSImage?] = []
      for id in shown {
        images.append(await library.image(for: id, size: CGSize(width: cell * 2, height: cell * 2), fast: false))
      }
      let rows = (shown.count + columns - 1) / columns
      let width = CGFloat(columns) * (cell + gap) + gap
      let height = CGFloat(rows) * (cell + label + gap) + gap
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height), bitsPerSample: 8, samplesPerPixel: 4,
          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: rep)
      else { continue }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      NSColor.black.setFill()
      NSRect(x: 0, y: 0, width: width, height: height).fill()
      for (n, image) in images.enumerated() {
        let x = gap + CGFloat(n % columns) * (cell + gap)
        let top = gap + CGFloat(n / columns) * (cell + label + gap)
        let box = NSRect(x: x, y: height - top - cell, width: cell, height: cell)
        if let image, image.size.width > 0, image.size.height > 0 {
          let fit = min(cell / image.size.width, cell / image.size.height)
          let drawn = NSSize(width: image.size.width * fit, height: image.size.height * fit)
          image.draw(
            in: NSRect(x: box.midX - drawn.width / 2, y: box.midY - drawn.height / 2, width: drawn.width, height: drawn.height))
        }
        let name = "\(start + n + 1)  \(library.filename(shown[n]) ?? "?")" as NSString
        name.draw(
          in: NSRect(x: x, y: box.minY - label, width: cell, height: label - 4),
          withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.white])
      }
      NSGraphicsContext.restoreGraphicsState()
      try? rep.representation(using: .png, properties: [:])?.write(
        to: folder.appendingPathComponent("contact-sheet-\(sheet + 1).png"))
    }
  }

  /// Draws a view into a PNG, at the scale of the window it's in.
  private static func snapshot(_ view: NSView?, to url: URL) {
    guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    // A sheet's own background is a material the cache leaves out, so its light text would sit on nothing.
    // Put the window colour behind whatever was drawn.
    let bounds = NSRect(origin: .zero, size: rep.size)
    guard
      let flat = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else {
      try? rep.representation(using: .png, properties: [:])?.write(to: url)
      return
    }
    // The size in points has to be set before the context is made, or a 2x picture is drawn into one corner.
    flat.size = rep.size
    guard let context = NSGraphicsContext(bitmapImageRep: flat) else {
      try? rep.representation(using: .png, properties: [:])?.write(to: url)
      return
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
      NSColor.windowBackgroundColor.setFill()
      bounds.fill()
    }
    rep.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
    try? flat.representation(using: .png, properties: [:])?.write(to: url)
  }

  func openFromSummary(_ next: @escaping @MainActor () -> Void) {
    showSummary = false
    Task {
      try? await Task.sleep(for: .milliseconds(450))
      next()
    }
  }

  /// Read-only diagnostics: `open PhotoDeFrigifier.app --args --self-check` writes self-check.json next to the
  /// review store (counts and timings only, no photo content) and quits. Changes nothing in Photos.
  private func writeSelfCheck() async {
    var report: [String: Any] = ["access": "\(library.access)", "at": Self.logDate(.now)]
    let ids = library.summaries.map(\.id)
    report["assets"] = ids.count
    report["kinds"] = Dictionary(grouping: library.summaries, by: \.kind.rawValue).mapValues(\.count)
    let hidden = library.hiddenCount()
    report["hidden"] = ["inPhotos": hidden.count, "shownInApp": hidden.shown]
    report["queues"] = Dictionary(uniqueKeysWithValues: queueCounts.map { ($0.key.rawValue, $0.value) })
    func flatten(_ nodes: [AlbumNode]) -> [AlbumNode] { nodes.flatMap { [$0] + flatten($0.children ?? []) } }
    let all = flatten(library.albums)
    report["albums"] = all.filter { !$0.isFolder }.count
    report["folders"] = all.filter(\.isFolder).count
    report["identifierFormatOK"] = ids.prefix(50).allSatisfy { $0.hasSuffix("/L0/001") }
    let sample = Array(ids.shuffled().prefix(50))
    var t = Date()
    let names = sample.compactMap { library.filename($0) }
    report["filenameLookups"] = ["found": names.count, "of": sample.count, "msEach": Date().timeIntervalSince(t) * 1000 / 50]
    t = Date()
    let memberships = sample.map { library.albums(containing: $0).count }
    report["albumLookups"] = ["withAlbums": memberships.filter { $0 > 0 }.count, "msEach": Date().timeIntervalSince(t) * 1000 / 50]
    if let biggest = all.filter({ !$0.isFolder }).max(by: { ($0.count ?? 0) < ($1.count ?? 0) }) {
      t = Date()
      report["biggestAlbumMembers"] = ["count": biggest.count ?? 0, "fetched": library.memberIDs(of: biggest.id).count,
                                       "ms": Date().timeIntervalSince(t) * 1000]
    }
    if let folder = all.first(where: \.isFolder) {
      report["firstFolderMembers"] = library.memberIDs(of: folder.id).count
    }
    if let first = sample.first {
      t = Date()
      let thumb = await library.image(for: first, size: CGSize(width: 400, height: 400), fast: true)
      report["thumbnail"] = ["ok": thumb != nil, "ms": Date().timeIntervalSince(t) * 1000]
    }
    report["queue"] = ["scope": scope.key, "total": passTotal, "done": passDone, "current": currentID != nil]
    report["mirrorFolderExists"] = library.albums.contains { $0.title == PhotoLibrary.mirrorFolderTitle }
    // Exercise each PhotoKit callback path that runs on Photos' own queues, without changing anything:
    // an empty change block, a video player item, an editing input, and an export to a temporary folder.
    var callbacks: [String: String] = [:]
    do { try await library.emptyChange(); callbacks["performChanges"] = "ok" } catch {
      callbacks["performChanges"] = error.localizedDescription
    }
    if let video = library.summaries.first(where: \.isVideo) {
      callbacks["playerItem"] = await library.playerItem(for: video.id) != nil ? "ok" : "nil"
    }
    if let photo = library.summaries.last(where: { $0.kind == .photo }), let a = library.asset(photo.id) {
      do { _ = try await library.contentEditingInput(for: a); callbacks["editingInput"] = "ok" } catch {
        callbacks["editingInput"] = error.localizedDescription
      }
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-selfcheck-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      do { _ = try await library.exportOriginal(photo.id, to: temp); callbacks["export"] = "ok" } catch {
        callbacks["export"] = error.localizedDescription
      }
      try? FileManager.default.removeItem(at: temp)
    }
    // Read-only AppleScript check (the Archive key's keyword path). The first run asks to control Photos.
    if let first = library.summaries.first {
      do { _ = try await library.keywords(first.id); callbacks["keywordsRead"] = "ok" } catch {
        callbacks["keywordsRead"] = error.localizedDescription
      }
    }
    report["callbacks"] = callbacks
    let url = store.directory.appendingPathComponent("self-check.json")
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: url)
    }
    NSApp.terminate(nil)
  }

  func select(_ newScope: Scope) {
    scope = newScope
    switch newScope {
    case .library: candidates = library.summaries
    case .queue(let q): candidates = library.summaries.filter { q.matches($0, store.record($0.id)) }
    case .album(let id, _): candidates = library.memberIDs(of: id).compactMap { library.summaryByID[$0] }
    }
    candidateIDs = Set(candidates.map(\.id))
    trail = []
    position = -1
    rebuildQueue()
    advance()
  }

  /// Re-orders what's left (after a settings change) without losing the photos already visited.
  private func rebuildQueue() {
    let pass = store.pass(for: scope.key)
    let snap = QueueBuilder.build(
      candidates: candidates, records: store.data.assets, pass: pass, order: order, skipInOrder: skipInOrder)
    let visited = Set(trail)
    upcoming = snap.remaining.filter { !visited.contains($0) }
    upcomingIndex = 0
    passTotal = snap.total
    passDone = snap.done
    recountLibrary()
  }

  /// The counts that don't depend on the scope: sidebar queues, what's waiting in Photos, today's tally.
  private func recountLibrary() {
    queueCounts = QueueBuilder.queueCounts(library.summaries, records: store.data.assets)
    waiting = WaitingCounts(records: store.data.assets) { library.summaryByID[$0] != nil }
    today = DayTally(day: Self.dayInterval(for: asOf ?? .now), records: store.data.assets)
  }

  /// Counts everything again: pass progress, the sidebar queues and today's tally. For changes to many
  /// records at once and for when the library itself changes. A single key press uses `recordChanged`.
  private func recount() {
    let pass = store.pass(for: scope.key)
    let progress = QueueBuilder.progress(
      candidates: candidates, records: store.data.assets, pass: pass, skipInOrder: skipInOrder)
    passTotal = progress.total
    passDone = progress.done
    recountLibrary()
  }

  /// Moves the counts for ONE record that went from `before` to `after`, so a key press costs the same
  /// however big the library is. Gives the same numbers as `recount` (QuickFixCore's tests hold it to that).
  private func recordChanged(_ id: String, from before: AssetRecord?, to after: AssetRecord?) {
    if let asset = library.summaryByID[id] {
      QueueBuilder.adjust(&queueCounts, for: asset, from: before, to: after)
      waiting.adjust(from: before, to: after)
    }
    if candidateIDs.contains(id) {
      let change = QueueBuilder.progressChange(
        from: before, to: after, pass: store.pass(for: scope.key), skipInOrder: skipInOrder)
      passTotal += change.total
      passDone += change.done
    }
    let now = asOf ?? Date()
    if now < today.day.start || now >= today.day.end {
      // Past midnight since the tally was started: begin the new day's.
      today = DayTally(day: Self.dayInterval(for: now), records: store.data.assets)
    } else {
      today.adjust(from: before, to: after)
    }
  }

  /// Photos were added, removed or changed in Photos (by this app or anything else). The counts are worked out
  /// again shortly after, once a burst of changes has settled.
  func libraryChanged() {
    recountTask?.cancel()
    recountTask = Task {
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      recount()
    }
  }

  func startNextPass() {
    let old = store.pass(for: scope.key)
    store.setPass(PassState.fresh(number: old.number + 1), for: scope.key)
    store.save()
    select(scope)
  }

  // MARK: Navigation

  func advance() {
    if position + 1 < trail.count {
      position += 1
      loadDetails()
      return
    }
    let pass = store.pass(for: scope.key)
    while upcomingIndex < upcoming.count {
      let next = upcoming[upcomingIndex]
      upcomingIndex += 1
      // Reviewed somewhere else since the queue was built, or gone from the library.
      if store.record(next)?.reviewed(since: pass.startedAt) == true { continue }
      guard library.summaryByID[next] != nil else { continue }
      trail.append(next)
      position = trail.count - 1
      loadDetails()
      library.prefetch(Array(upcoming[upcomingIndex..<min(upcomingIndex + 3, upcoming.count)]))
      return
    }
    position = trail.count
    loadDetails()
  }

  func goBack() {
    guard position > 0 else { return }
    position = min(position, trail.count) - 1
    loadDetails()
  }

  func jump(to id: String) {
    if let i = trail.lastIndex(of: id) {
      position = i
    } else {
      trail.insert(id, at: min(max(position, 0), trail.count))
      position = trail.firstIndex(of: id) ?? 0
    }
    loadDetails()
  }

  private func loadDetails() {
    keywordTask?.cancel()
    guard let id = currentID else {
      currentFilename = nil
      currentAlbums = []
      currentKeywords = nil
      return
    }
    currentFilename = library.filename(id)
    currentAlbums = albumsToShow(for: id)
    currentKeywords = keywordCache[id]
    guard currentKeywords == nil, !keywordsUnavailable else { return }
    // Asking Photos takes a moment, so wait until the photo has been on screen briefly (skipping fast is free).
    keywordTask = Task {
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled, currentID == id else { return }
      do {
        let keywords = try await library.keywords(id)
        keywordCache[id] = keywords
        if currentID == id { currentKeywords = keywords }
      } catch {
        // No permission or Photos not answering: stop asking this session; Date falls back to the app's own notes.
        keywordsUnavailable = true
      }
    }
  }

  func refreshAlbumsForCurrent() {
    if let id = currentID { currentAlbums = albumsToShow(for: id) }
  }

  private func albumsToShow(for id: String) -> [AlbumRef] {
    let albums = library.albums(containing: id)
    guard let only = onlyAlbumShown else { return albums }
    return albums.filter { $0.id == only.id }
  }

  // MARK: Review actions

  func setVerdict(_ verdict: Verdict) {
    if verdict == .archived {
      archive()
      return
    }
    guard let id = currentID else { return }
    changeRecord(id, action: "verdict", detail: verdict.rawValue, countsAsReview: true) { r in
      r.verdict = verdict
      r.verdictAt = .now
    }
    advance()
  }

  func toggle(_ flag: Flag) {
    guard let id = currentID else { return }
    let turningOn = !(store.record(id)?.has(flag) ?? false)
    // Marking for deletion or for records finishes with the photo, so it counts as reviewed and moves on.
    let finishes = turningOn && (flag == .delete || flag == .records)
    changeRecord(id, action: turningOn ? "flag" : "unflag", detail: flag.rawValue, countsAsReview: finishes) { r in
      r.set(flag, turningOn)
    }
    if finishes { advance() }
  }

  func skip() {
    guard let id = currentID else {
      advance()
      return
    }
    var pass = store.pass(for: scope.key)
    let before = pass
    if !pass.skipped.contains(id) {
      pass.skipped.append(id)
      store.setPass(pass, for: scope.key)
      store.save()
      log(ActionLogEntry(asset: id, filename: currentFilename, action: "skip", scope: scope.key))
      undoStack.append(.skip(id: id, scopeKey: scope.key, passBefore: before))
    }
    advance()
  }

  func setNote(_ text: String) {
    guard let id = currentID else { return }
    if pendingNote != id { commitNote() }
    store.update(id) { r in
      r.note = text.isEmpty ? nil : text
      if r.filename == nil { r.filename = currentFilename }
    }
    pendingNote = id
    noteSaveTask?.cancel()
    noteSaveTask = Task {
      try? await Task.sleep(for: .milliseconds(800))
      guard !Task.isCancelled else { return }
      commitNote()
    }
  }

  /// Saves and logs a note once typing pauses, another photo's note starts, or the app quits.
  private func commitNote() {
    guard let id = pendingNote else { return }
    pendingNote = nil
    noteSaveTask?.cancel()
    store.save()
    let record = store.record(id)
    log(ActionLogEntry(asset: id, filename: record?.filename, action: "note", after: record?.note ?? "", scope: scope.key))
  }

  /// Every review-store change goes through here: before/after for undo, the log, saving, and album mirroring.
  @discardableResult
  private func changeRecord(
    _ id: String, action: String, detail: String, countsAsReview: Bool, pushUndo: Bool = true,
    _ change: (inout AssetRecord) -> Void
  ) -> (before: AssetRecord?, after: AssetRecord) {
    let name = currentFilename
    let (before, after) = store.update(id) { r in
      change(&r)
      if r.filename == nil { r.filename = name }
      if countsAsReview {
        r.reviewCount += 1
        r.lastReviewedAt = .now
      }
    }
    store.save()
    log(ActionLogEntry(asset: id, filename: after.filename, action: action, after: detail, scope: scope.key))
    if pushUndo { undoStack.append(.record(id: id, before: before, after: after)) }
    mirror(id, from: before, to: after)
    recordChanged(id, from: before, to: after)
    return (before, after)
  }

  /// Important to keep, but not to see every day. Records the verdict and moves on at once; the "Archived"
  /// keyword is added in Photos in the background (`tagger`), and the store remembers it's owed until Photos
  /// reports it. Hiding happens later for the whole batch (`hideArchived`), because macOS asks for confirmation
  /// on every hide request.
  func archive() {
    guard let id = currentID, !busy else { return }
    let keyword = PhotoLibrary.archiveKeyword
    tagger.add(keyword, to: id)
    let change = changeRecord(
      id, action: "archive", detail: "keyword \(keyword)", countsAsReview: true, pushUndo: false
    ) { r in
      r.verdict = .archived
      r.verdictAt = .now
    }
    undoStack.append(.archive(id: id, before: change.before, after: change.after))
    advance()
    flash("Archived. \(waiting.toHide) waiting to be hidden: use Hide Archived when you're done.")
  }

  /// Hides every archived photo that's still visible, in one request: one macOS confirmation for the batch.
  /// A photo is only hidden once Photos has its Archived keyword, so it can always be found again by keyword.
  func hideArchived() async {
    guard waiting.toHide > 0, !busy else { return }
    busy = true
    defer { busy = false }
    if tagger.working > 0 || !tagger.owed.isEmpty {
      // Let queued keywords finish, then try once more any that failed earlier or were left from another
      // launch. If Photos has only just refused one, don't ask it again straight away.
      status = "Finishing the Archived keyword in Photos…"
      let failuresBefore = tagger.failures
      await tagger.drain()
      if !tagger.owed.isEmpty, tagger.failures == failuresBefore {
        tagger.retry()
        await tagger.drain()
      }
      status = nil
    }
    let visible = archivedToHide
    let ids = visible.filter { store.pendingKeyword(for: $0) == nil }
    let untagged = visible.count - ids.count
    guard !ids.isEmpty else {
      flash("Nothing was hidden: Photos couldn't be given the Archived keyword. \(tagger.problem ?? "")", seconds: 8)
      return
    }
    do {
      try await library.setHidden(ids, true)
    } catch {
      let ns = error as NSError
      if (error as? PHPhotosError)?.code == .userCancelled || ns.code == NSUserCancelledError {
        flash("Nothing was hidden.")
      } else {
        flash("Couldn't hide: \(error.localizedDescription)")
      }
      return
    }
    let now = Date()
    for id in ids {
      store.update(id) { $0.hiddenAt = now }
      log(ActionLogEntry(asset: id, filename: store.record(id)?.filename, action: "hide", after: "hidden"))
    }
    store.save()
    recount()
    flash(
      "\(ids.count) archived photo\(ids.count == 1 ? "" : "s") hidden in Photos."
        + (untagged > 0 ? " \(untagged) couldn't be tagged yet, so they stay in view." : ""), seconds: 6)
  }

  private func mirror(_ id: String, from before: AssetRecord?, to after: AssetRecord?) {
    guard mirrorToAlbums else { return }
    let old = before?.mirrorLabels ?? []
    let new = after?.mirrorLabels ?? []
    let changes = new.subtracting(old).map { ($0, true) } + old.subtracting(new).map { ($0, false) }
    guard !changes.isEmpty else { return }
    let previous = mirrorChain
    mirrorChain = Task {
      await previous?.value
      do {
        for (label, on) in changes { try await library.setMirror(id, label: label, on: on) }
        if id == currentID { refreshAlbumsForCurrent() }
      } catch {
        flash("Couldn't update the Quick Fix albums in Photos: \(error.localizedDescription)")
      }
    }
  }

  // MARK: Albums

  /// Up to five albums for ⌥1–⌥5 and the top of the picker: ones you used, newest first, then seeds.
  var recentAlbums: [AlbumRef] {
    if let only = onlyAlbumShown { return [only] }
    var out: [AlbumRef] = []
    var seen = Set<String>()
    for id in recentAlbumEntries.map(\.id) + seedAlbumIDs where seen.insert(id).inserted {
      if let album = library.albumByID[id] { out.append(album) }
      if out.count == 5 { break }
    }
    return out
  }

  func recentLabel(_ albumID: String) -> String {
    guard let used = recentAlbumEntries.first(where: { $0.id == albumID })?.usedAt else { return "From recent photos" }
    if Date().timeIntervalSince(used) < 60 { return "Used just now" }
    return "Used " + used.formatted(.relative(presentation: .named))
  }

  func isInAlbum(_ albumID: String) -> Bool { currentAlbums.contains { $0.id == albumID } }

  private func seedRecentAlbums() {
    let reviewed = store.data.assets
      .compactMap { id, r in r.lastReviewedAt.map { (id, $0) } }
      .sorted { $0.1 > $1.1 }
      .prefix(40)
    var ids: [String] = []
    for (assetID, _) in reviewed where library.summaryByID[assetID] != nil {
      for album in library.albums(containing: assetID)
      where library.albumByID[album.id] != nil && !AlbumRules.isBookkeeping(album.path) && !ids.contains(album.id) {
        ids.append(album.id)
      }
      if ids.count >= 5 { break }
    }
    seedAlbumIDs = ids
  }

  /// ⌥1–⌥5: add the photo to (or take it out of) that recent album.
  func quickAlbum(_ index: Int) {
    let recent = recentAlbums
    guard recent.indices.contains(index) else {
      flash("No recent album \(index + 1) yet. Press L to pick one.")
      return
    }
    toggleAlbum(recent[index])
  }

  /// Adds the current photo to the album, or removes it if it's already there. With `thenNext`, moves on after.
  func toggleAlbum(_ album: AlbumRef, thenNext: Bool = false) {
    guard let id = currentID, !busy else { return }
    let adding = !isInAlbum(album.id)
    if thenNext && !adding {
      skip()
      return
    }
    run(nil) {
      try await self.library.setAlbum(id, albumID: album.id, member: adding)
      self.undoStack.append(.album(id: id, album: album, added: adding))
      self.log(ActionLogEntry(asset: id, filename: self.currentFilename, action: adding ? "album-add" : "album-remove",
                                    after: album.path, scope: self.scope.key))
      if adding { self.recentAlbumEntries = AlbumRules.bump(album.id, in: self.recentAlbumEntries, at: .now) }
      if self.currentID == id { self.refreshAlbumsForCurrent() }
      self.flash(adding ? "Added to \(album.title) · ⌘Z to undo" : "Removed from \(album.title) · ⌘Z to undo")
      if thenNext { self.skip() }
    }
  }

  /// Makes a new album with the current photo in it; it becomes ⌥1.
  func createAlbumAndAdd(title: String, folderID: String?) {
    guard let id = currentID, !busy else { return }
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    run("Making the album…") {
      let albumID = try await self.library.createAlbum(title: name, folderID: folderID, adding: id)
      let album = self.library.albumByID[albumID] ?? AlbumRef(id: albumID, title: name, path: name)
      self.undoStack.append(.album(id: id, album: album, added: true))
      self.log(ActionLogEntry(asset: id, filename: self.currentFilename, action: "album-create",
                                    after: album.path, scope: self.scope.key))
      self.recentAlbumEntries = AlbumRules.bump(albumID, in: self.recentAlbumEntries, at: .now)
      if self.currentID == id { self.refreshAlbumsForCurrent() }
      self.flash("Made “\(name)” and added the photo · ⌘Z to undo")
    }
  }

  // MARK: Clipboard

  /// ⌘C or right-click › Copy: a photo goes on the clipboard as a full-size image (edits included);
  /// a video goes on as a file, so it pastes into Finder, Messages or Mail.
  func copyCurrent() {
    guard let id = currentID, let asset = current, !busy else { return }
    busy = true
    status = asset.isVideo ? "Copying the video…" : "Copying the photo…"
    Task {
      defer { busy = false }
      let board = NSPasteboard.general
      do {
        if asset.isVideo {
          let url = try await library.exportForClipboard(id)
          board.clearContents()
          board.writeObjects([url as NSURL])
        } else {
          guard let image = await library.fullImage(for: id) else { throw PhotoLibraryError.noResource }
          board.clearContents()
          board.writeObjects([image])
        }
        flash(asset.isVideo ? "Video copied. Paste it into Finder, Messages or Mail." : "Photo copied to the clipboard.")
      } catch {
        flash("Couldn't copy: \(error.localizedDescription)", seconds: 6)
      }
    }
  }

  func copyFilename() {
    guard let name = currentFilename else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(name, forType: .string)
    flash("Copied “\(name)”")
  }

  func showInPhotos() {
    guard let id = currentID else { return }
    run(nil) { try await self.library.showInPhotos(id) }
  }

  // MARK: Photo fixes

  func rotate(clockwise: Bool) {
    guard let id = currentID, !busy else { return }
    let turns = clockwise ? 1 : -1
    run("Rotating…") {
      try await self.library.rotate(id, quarterTurns: turns)
      self.undoStack.append(.rotate(id: id, quarterTurns: turns))
      self.log(ActionLogEntry(asset: id, filename: self.currentFilename, action: "rotate",
                                    after: clockwise ? "90° clockwise" : "90° anticlockwise", scope: self.scope.key))
    }
  }

  func toggleFavorite() {
    guard let id = currentID, let asset = current else { return }
    let before = asset.isFavorite
    run(nil) {
      try await self.library.setFavorite(id, !before)
      self.undoStack.append(.favorite(id: id, before: before))
      self.log(ActionLogEntry(asset: id, filename: self.currentFilename, action: "favorite",
                                    before: String(before), after: String(!before), scope: self.scope.key))
    }
  }

  func applyDate(_ date: Date, approximate: Bool) {
    guard let id = currentID else { return }
    let before = current?.creationDate
    let recordBefore = store.record(id)
    run("Changing the date…") {
      try await self.library.setDate(id, date)
      self.store.update(id) { r in
        r.dateApproximate = approximate ? true : nil
        if r.filename == nil { r.filename = self.currentFilename }
      }
      self.store.save()
      self.log(ActionLogEntry(asset: id, filename: self.currentFilename, action: "date",
                                    before: before.map(Self.logDate), after: Self.logDate(date), scope: self.scope.key))
      self.undoStack.append(.date(id: id, before: before, recordBefore: recordBefore))
      self.lastAppliedDate = date
      self.recordChanged(id, from: recordBefore, to: self.store.record(id))
    }
  }

  // MARK: Undo

  func undo() {
    // Check `busy` first: popping and then finding the app busy would throw the step away.
    guard !busy, let item = undoStack.popLast() else { return }
    switch item {
    case .record(let id, let before, let after):
      let current = store.record(id)
      store.restore(id, to: before)
      store.save()
      log(ActionLogEntry(asset: id, filename: after.filename, action: "undo", scope: scope.key))
      mirror(id, from: after, to: before)
      recordChanged(id, from: current, to: before)
      jump(to: id)
      flash("Undone")
    case .skip(let id, let key, let passBefore):
      store.setPass(passBefore, for: key)
      store.save()
      log(ActionLogEntry(asset: id, action: "undo", after: "skip", scope: key))
      jump(to: id)
      flash("Undone")
    case .favorite(let id, let before):
      runUndo(item) {
        try await self.library.setFavorite(id, before)
        self.jump(to: id)
      }
    case .date(let id, let before, let recordBefore):
      guard let before else {
        // The photo had no date at all before this one was set, and Photos has no way to take a date off again.
        // Say so instead of dropping the step silently; the date and its "approximate" note stay as they are.
        jump(to: id)
        flash("This photo had no date before, so there's none to put back. Press T to set a different one.", seconds: 7)
        return
      }
      runUndo(item) {
        try await self.library.setDate(id, before)
        let current = self.store.record(id)
        self.store.restore(id, to: recordBefore)
        self.store.save()
        self.log(ActionLogEntry(asset: id, action: "undo", after: Self.logDate(before), scope: self.scope.key))
        self.recordChanged(id, from: current, to: recordBefore)
        self.jump(to: id)
      }
    case .archive(let id, let before, let after):
      runUndo(item) {
        // Its keyword may still be on its way to Photos: let that finish, so what's undone is what's there.
        await self.tagger.drain()
        if self.store.record(id)?.hiddenAt != nil { try await self.library.setHidden([id], false) }
        // If it was archived before this too, the keyword (or the note that it's owed) still belongs to it.
        if before?.verdict != .archived {
          if self.store.pendingKeyword(for: id) != nil {
            // Photos never got the keyword, so there's nothing to take off.
            self.store.setPendingKeyword(nil, for: id)
          } else {
            let keywords = try await self.library.setKeyword(id, PhotoLibrary.archiveKeyword, add: false)
            self.keywordCache[id] = keywords
            if self.currentID == id { self.currentKeywords = keywords }
          }
        }
        let current = self.store.record(id)
        self.store.restore(id, to: before)
        self.store.save()
        self.log(ActionLogEntry(asset: id, filename: after.filename, action: "undo", after: "unarchive",
                                scope: self.scope.key))
        self.recordChanged(id, from: current, to: before)
        self.jump(to: id)
      }
    case .album(let id, let album, let added):
      runUndo(item) {
        try await self.library.setAlbum(id, albumID: album.id, member: !added)
        self.log(ActionLogEntry(asset: id, action: "undo", after: (added ? "album-add " : "album-remove ") + album.path,
                                scope: self.scope.key))
        self.jump(to: id)
        self.flash(added ? "Taken back out of \(album.title)" : "Put back in \(album.title)")
      }
    case .rotate(let id, let turns):
      runUndo(item) {
        try await self.library.rotate(id, quarterTurns: -turns)
        self.jump(to: id)
      }
    }
  }

  /// An undo that has to ask Photos. If Photos refuses, the step goes back on the stack so it can be tried
  /// again, instead of being lost.
  private func runUndo(_ item: UndoItem, _ work: @escaping @MainActor () async throws -> Void) {
    run("Undoing…") {
      do {
        try await work()
      } catch {
        self.undoStack.append(item)
        throw error
      }
    }
  }

  // MARK: Deleting and records

  func deleteFlagged(_ ids: [String]) async -> Bool {
    guard !ids.isEmpty else { return false }
    busy = true
    defer { busy = false }
    do {
      try await library.delete(ids)
    } catch {
      let ns = error as NSError
      if (error as? PHPhotosError)?.code == .userCancelled || ns.code == NSUserCancelledError {
        flash("Nothing was deleted.")
      } else {
        flash("Couldn't delete: \(error.localizedDescription)")
      }
      return false
    }
    for id in ids {
      store.update(id) { $0.deletedAt = .now }
      log(ActionLogEntry(asset: id, filename: store.record(id)?.filename, action: "delete", after: "Recently Deleted"))
    }
    store.save()
    recount()
    flash("\(ids.count) moved to Recently Deleted in Photos (kept there for 30 days).", seconds: 5)
    return true
  }

  func unflag(_ ids: [String], _ flag: Flag) {
    for id in ids {
      let (before, after) = store.update(id) { $0.set(flag, false) }
      log(ActionLogEntry(asset: id, filename: after.filename, action: "unflag", after: flag.rawValue))
      mirror(id, from: before, to: after)
    }
    store.save()
    recount()
  }

  /// Saves each item's original into the records folder, then marks it for deletion so it shows up in the
  /// delete review. Nothing is removed from Photos here.
  func exportRecords(_ ids: [String], progress: @escaping (Int, Int) -> Void) async -> (saved: Int, failed: [String]) {
    guard let folder = recordsFolder else { return (0, ids) }
    busy = true
    defer { busy = false }
    var saved = 0
    var failed: [String] = []
    for (i, id) in ids.enumerated() {
      progress(i, ids.count)
      do {
        let url = try await library.exportOriginal(id, to: folder)
        let (before, after) = store.update(id) { r in
          r.exportedTo = url.path
          r.set(.delete, true)
          if r.filename == nil { r.filename = self.library.filename(id) }
        }
        log(ActionLogEntry(asset: id, filename: after.filename, action: "export", after: url.path))
        mirror(id, from: before, to: after)
        saved += 1
      } catch {
        failed.append(store.record(id)?.filename ?? id)
      }
    }
    progress(ids.count, ids.count)
    store.save()
    recount()
    return (saved, failed)
  }

  /// Looks for a Google Drive "Personal Records" folder to offer as the default destination.
  static func findRecordsFolder() -> URL? {
    let cloud = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
    guard let drives = try? FileManager.default.contentsOfDirectory(atPath: cloud.path) else { return nil }
    for drive in drives where drive.hasPrefix("GoogleDrive-") {
      let myDrive = cloud.appendingPathComponent(drive).appendingPathComponent("My Drive")
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: myDrive.path) else { continue }
      if let match = names.first(where: { $0.lowercased().contains("personal") && $0.lowercased().contains("record") }) {
        return myDrive.appendingPathComponent(match)
      }
    }
    return nil
  }

  // MARK: Helpers

  private func run(_ message: String?, _ work: @escaping @MainActor () async throws -> Void) {
    busy = true
    if let message { status = message }
    Task {
      defer { busy = false }
      do {
        try await work()
        if message != nil { status = nil }
      } catch {
        flash(error.localizedDescription, seconds: 6)
      }
    }
  }

  func flash(_ message: String, seconds: Double = 3) {
    status = message
    statusTask?.cancel()
    statusTask = Task {
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      status = nil
    }
  }

  static func logDate(_ date: Date) -> String {
    date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.colon))
  }

  // MARK: Keyboard

  func installKeyMonitor() {
    guard keyMonitor == nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return self.handle(event) ? nil : event
    }
  }

  /// Single-key shortcuts for the review screen. Ignored while typing in a text field or when a sheet is open.
  private func handle(_ event: NSEvent) -> Bool {
    if sheetOpen || busy { return false }
    guard let window = event.window, window === reviewWindow else { return false }
    if window.firstResponder is NSTextView { return false }
    let mods = event.modifierFlags.intersection([.command, .control, .option])
    if mods == [.command], event.charactersIgnoringModifiers == "z" {
      undo()
      return true
    }
    if mods == [.command], event.charactersIgnoringModifiers == "c", current != nil {
      copyCurrent()
      return true
    }
    if mods == [.option], current != nil, let c = event.charactersIgnoringModifiers, let n = Int(c), (1...5).contains(n) {
      quickAlbum(n - 1)
      return true
    }
    guard mods.isEmpty else { return false }
    switch event.keyCode {
    case 123: goBack(); return true  // ←
    case 124, 49: skip(); return true  // → or space
    default: break
    }
    guard current != nil, let key = event.charactersIgnoringModifiers?.lowercased().first else { return false }
    switch key {
    case "1": setVerdict(.goodEnough)
    case "2": setVerdict(.lookLater)
    case "3": setVerdict(.inOrder)
    case "a": archive()
    case "d": toggle(.delete)
    case "b": toggle(.blurry)
    case "p": toggle(.records)
    case "r", "]": rotate(clockwise: true)
    case "e", "[": rotate(clockwise: false)
    case "f": toggleFavorite()
    case "t": showRedate = true
    case "u": undo()
    case "h": showHealth.toggle()
    case "l": showAlbumPicker = true
    default: return false
    }
    return true
  }
}


/// A window for drawing a view into a picture (see `ReviewModel.picture`): it claims the backing store of a
/// sharper display than the real one, which is what SwiftUI goes by when it draws.
private final class PictureWindow: NSWindow {
  var scale: CGFloat = 2
  override var backingScaleFactor: CGFloat { scale }
}
