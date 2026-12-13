import AppKit
import Charts
import QuickFixCore
import SwiftUI

// MARK: What the numbers are grouped and coloured by

/// The four groups every count in the app is shown under. To Records, Look at Later and the odd undecided
/// photo are few, so they share one neutral group.
enum OutcomeGroup: String, CaseIterable, Identifiable {
  case kept, archived, toDelete, other

  var id: String { rawValue }

  var title: String {
    switch self {
    case .kept: "Kept"
    case .archived: "Archived"
    case .toDelete: "To delete"
    case .other: "Other"
    }
  }

  func count(in tally: OutcomeTally) -> Int {
    switch self {
    case .kept: tally.kept
    case .archived: tally.archived
    case .toDelete: tally.toDelete
    case .other: tally.other
    }
  }

  /// Green, amber and red that stay apart for colour-blind readers and stand out from the window in light
  /// and in dark (checked with the dataviz palette validator); grey for the remainder.
  var color: Color {
    switch self {
    case .kept: Self.adaptive(light: 0x10602D, dark: 0x1C7F4C)
    case .archived: Self.adaptive(light: 0xB16F23, dark: 0xC28E24)
    case .toDelete: Self.adaptive(light: 0xAD274D, dark: 0xD23855)
    case .other: Color(nsColor: .systemGray)
    }
  }

  private static func adaptive(light: Int, dark: Int) -> Color {
    func color(_ hex: Int) -> NSColor {
      NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    return Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? color(dark) : color(light)
      })
  }
}

/// How the tracking views word numbers and times.
enum Wording {
  static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

  static func share(_ part: Int, of whole: Int) -> String { whole > 0 ? percent(Double(part) / Double(whole)) : "0%" }

  /// "50 min", "2 h 38 min". Time actually spent, so it's given exactly.
  static func spent(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes < 1 { return "under a minute" }
    return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
  }

  /// "about 40 minutes", "about 4½ hours". An estimate, so it's rounded the way you'd say it.
  static func estimate(_ seconds: TimeInterval) -> String {
    let minutes = seconds / 60
    if minutes < 1.5 { return "about a minute" }
    if minutes < 10 { return "about \(Int(minutes.rounded())) minutes" }
    if minutes < 52.5 { return "about \(Int((minutes / 5).rounded()) * 5) minutes" }
    let halves = Int((minutes / 30).rounded())
    if halves == 2 { return "about an hour" }
    let whole = halves / 2
    return "about \(whole)\(halves % 2 == 1 ? "½" : "") hours"
  }

  static func pace(_ perMinute: Double) -> String { "\(Int(perMinute.rounded()))" }

  static func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }

  /// "Sat, Dec 5", or "Dec 5, 2026" when `year` is set: for lists of days that run over more than one year,
  /// where the short form would stop being unique.
  static func day(_ date: Date, year: Bool = false) -> String {
    year
      ? date.formatted(.dateTime.day().month(.abbreviated).year())
      : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
  }

  static func spanYears(_ days: [DayReport]) -> Bool {
    Set(days.map { Calendar.current.component(.year, from: $0.day) }).count > 1
  }

  /// "4 favourited, 4 rotated, 5 added to an album": the things done along the way, or nil if there were none.
  static func extras(_ extras: [Activity.Extra: Int]) -> String? {
    let names: [(Activity.Extra, String)] = [
      (.favourited, "favourited"), (.rotated, "rotated"), (.addedToAlbum, "added to an album"),
      (.markedBlurry, "marked blurry"), (.redated, "redated"),
    ]
    let parts = names.compactMap { extra, name in extras[extra].map { "\($0.formatted()) \(name)" } }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
}

// MARK: The tally in the review header

/// Today's count in the header: kept, archived, to delete and the pace. Click it for the summary.
struct TodayButton: View {
  @Environment(ReviewModel.self) private var model
  @State private var hovering = false

  var body: some View {
    let report = model.todayReport
    Button {
      model.showSummary = true
    } label: {
      Group {
        if report.tally.total == 0 {
          Text("Nothing reviewed yet today").foregroundStyle(.secondary)
        } else {
          // Widest that fits: with words, numbers only, then just the total.
          ViewThatFits(in: .horizontal) {
            chips(report, words: true)
            chips(report, words: false)
            Text("\(report.tally.total.formatted()) today")
          }
        }
      }
      .font(.callout)
      .lineLimit(1)
      .padding(.horizontal, 10).padding(.vertical, 5)
      .background(Color.primary.opacity(hovering ? 0.10 : 0.05), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help("Photos reviewed today, by where they stand now. Click for today's summary.")
    .accessibilityLabel(accessibilityText(report))
  }

  private func chips(_ report: DayReport, words: Bool) -> some View {
    HStack(spacing: words ? 12 : 9) {
      ForEach(OutcomeGroup.allCases) { group in
        let count = group.count(in: report.tally)
        if count > 0 || group != .other {
          HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(group.color).frame(width: 9, height: 9)
            Text(count.formatted()).fontWeight(.semibold).monospacedDigit()
            if words { Text(group.title.lowercased()).foregroundStyle(.secondary) }
          }
        }
      }
      if let pace = report.perMinute {
        HStack(spacing: 4) {
          Text(Wording.pace(pace)).fontWeight(.semibold).monospacedDigit()
          Text(words ? "a minute" : "/min").foregroundStyle(.secondary)
        }
      }
    }
    .fixedSize()
  }

  private func accessibilityText(_ report: DayReport) -> String {
    guard report.tally.total > 0 else { return "Nothing reviewed yet today" }
    return "Today: " + OutcomeGroup.allCases.map { "\($0.count(in: report.tally)) \($0.title.lowercased())" }
      .joined(separator: ", ")
  }
}

/// A slim strip across the top of the review screen for something that needs attention until it's dealt with.
struct NoticeBar: View {
  struct Action: Identifiable {
    let title: String
    let run: () -> Void
    var id: String { title }
  }

  let text: String
  let systemImage: String
  let tint: Color
  var actions: [Action] = []

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: systemImage).foregroundStyle(tint)
      Text(text).font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      ForEach(actions) { action in Button(action.title, action: action.run).controlSize(.small) }
    }
    .padding(.horizontal, 16).padding(.vertical, 7)
    .background(tint.opacity(0.14))
  }
}

// MARK: Shared pieces

/// One horizontal bar split by outcome, with a gap between the parts.
struct OutcomeBar: View {
  let tally: OutcomeTally
  var height: CGFloat = 12

  var body: some View {
    GeometryReader { geo in
      let parts = OutcomeGroup.allCases.map { ($0, $0.count(in: tally)) }.filter { $0.1 > 0 }
      let gaps = CGFloat(max(parts.count - 1, 0)) * 2
      let total = CGFloat(max(tally.total, 1))
      HStack(spacing: 2) {
        ForEach(parts, id: \.0) { group, count in
          RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(group.color)
            .frame(width: max((geo.size.width - gaps) * CGFloat(count) / total, 2))
            .help("\(group.title): \(count.formatted()) (\(Wording.share(count, of: tally.total)))")
        }
      }
    }
    .frame(height: height)
    .accessibilityHidden(true)
  }
}

/// A row of the outcome list: swatch, name, a line of detail, the count and its share.
struct OutcomeRow: View {
  let group: OutcomeGroup
  let count: Int
  let total: Int
  var detail: String?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(group.color).frame(width: 10, height: 10)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
      Text(group.title).fontWeight(.medium)
      if let detail { Text(detail).foregroundStyle(.secondary).lineLimit(1) }
      Spacer(minLength: 12)
      Text(count.formatted()).fontWeight(.semibold).monospacedDigit()
      Text(Wording.share(count, of: total)).foregroundStyle(.secondary).monospacedDigit()
        .frame(width: 44, alignment: .trailing)
    }
  }
}

/// What's still waiting in Photos, with the two existing ways to deal with it.
struct WaitingInPhotos: View {
  @Environment(ReviewModel.self) private var model
  /// Runs before either button acts (the summary sheet closes itself first; the Progress window brings the
  /// review window forward).
  let before: (@escaping @MainActor () -> Void) -> Void

  var body: some View {
    let toDelete = model.waiting.toDelete
    let toHide = model.waiting.toHide
    if toDelete + toHide > 0 {
      VStack(alignment: .leading, spacing: 10) {
        Text("Still waiting in Photos").font(.headline)
        Text(sentence(toDelete, toHide)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          if toDelete > 0 {
            Button("Review Deletions…") { before { model.showDeleteReview = true } }
          }
          if toHide > 0 {
            Button("Hide Archived") { before { Task { await model.hideArchived() } } }
              .disabled(model.busy)
          }
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }

  private func sentence(_ toDelete: Int, _ toHide: Int) -> String {
    var parts: [String] = []
    if toDelete > 0 { parts.append("\(toDelete.formatted()) marked To Delete") }
    if toHide > 0 { parts.append("\(toHide.formatted()) archived to hide") }
    return parts.joined(separator: " and ")
      + ". You look through the deletions first, and macOS asks before anything is deleted or hidden."
  }
}

// MARK: Today's summary

struct SummarySheet: View {
  @Environment(ReviewModel.self) private var model
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let day = model.todayReport
    let all = model.progressReport
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Today").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        Text(day.day.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.title2.bold())
        if let first = day.first, let last = day.last, day.tally.total > 0 {
          Text(
            "\(first.formatted(date: .omitted, time: .shortened)) to \(last.formatted(date: .omitted, time: .shortened)) · \(Wording.spent(day.activeSeconds)) of reviewing"
          )
          .foregroundStyle(.secondary)
        }
      }

      if day.tally.total == 0 {
        Text("Nothing reviewed yet today.").font(.title3).foregroundStyle(.secondary)
      } else {
        HStack(alignment: .lastTextBaseline, spacing: 24) {
          VStack(alignment: .leading, spacing: 0) {
            Text(day.tally.total.formatted())
              .font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
            Text(day.tally.total == 1 ? "photo reviewed" : "photos reviewed").foregroundStyle(.secondary)
          }
          if let pace = day.perMinute {
            VStack(alignment: .leading, spacing: 0) {
              Text("\(Wording.pace(pace)) a minute").font(.title2.weight(.semibold)).monospacedDigit()
              if let average = all.perMinute, all.days.count > 1 {
                Text("your average is \(Wording.pace(average))").foregroundStyle(.secondary)
              }
            }
          }
        }
        VStack(alignment: .leading, spacing: 8) {
          OutcomeBar(tally: day.tally)
          ForEach(OutcomeGroup.allCases) { group in
            let count = group.count(in: day.tally)
            if count > 0 || group != .other {
              OutcomeRow(group: group, count: count, total: day.tally.total, detail: group == .other ? otherDetail(day.tally) : nil)
            }
          }
        }
      }

      Divider()

      VStack(alignment: .leading, spacing: 4) {
        Text("Library reviewed").font(.headline)
        Text(librarySentence(all)).font(.title3)
        Text(remainingSentence(all)).foregroundStyle(.secondary)
        if let extras = Wording.extras(day.extras) {
          Text("Also today: \(extras).").foregroundStyle(.secondary).padding(.top, 4)
        }
      }

      WaitingInPhotos { next in model.openFromSummary(next) }

      HStack {
        Button("Copy Summary") { copy(day, all) }
        Button("Show Progress") {
          dismiss()
          model.openProgressWindow?()
        }
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(24)
    .frame(width: 540)
  }

  private func otherDetail(_ tally: OutcomeTally) -> String? {
    var parts: [String] = []
    if tally[.toRecords] > 0 { parts.append("\(tally[.toRecords]) to Records") }
    if tally[.lookLater] > 0 { parts.append("\(tally[.lookLater]) to look at later") }
    if tally[.undecided] > 0 { parts.append("\(tally[.undecided]) undecided") }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// The share of the library reviewed before today's first-time reviews, and now.
  private func before(_ all: ProgressReport) -> Double {
    guard all.libraryCount > 0 else { return 0 }
    return Double(max(all.reviewedInLibrary - model.firstReviewsToday, 0)) / Double(all.libraryCount)
  }

  private func librarySentence(_ all: ProgressReport) -> String {
    let was = Wording.percent(before(all))
    let now = Wording.percent(all.fractionReviewed)
    return was == now ? "\(now) so far" : "\(was) before today, \(now) now"
  }

  private func remainingSentence(_ all: ProgressReport) -> String {
    guard all.notReviewed > 0 else { return "Every photo in the library has been reviewed." }
    let togo = "\(Wording.photos(all.notReviewed)) to go."
    guard let left = all.secondsLeft else { return togo }
    return "\(togo) \(Wording.estimate(left).prefix(1).uppercased() + Wording.estimate(left).dropFirst()) at your pace."
  }

  private func copy(_ day: DayReport, _ all: ProgressReport) {
    var lines = ["PhotoDeFrigifier, \(day.day.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))"]
    if day.tally.total == 0 {
      lines.append("Nothing reviewed today.")
    } else {
      var first = "\(Wording.photos(day.tally.total)) reviewed"
      if day.activeSeconds >= 60 { first += " in \(Wording.spent(day.activeSeconds))" }
      if let pace = day.perMinute { first += " (\(Wording.pace(pace)) a minute)" }
      lines.append(first)
      lines.append(
        OutcomeGroup.allCases.map { ($0, $0.count(in: day.tally)) }.filter { $0.1 > 0 }
          .map { "\($0.0.title) \($0.1.formatted())" }.joined(separator: " · "))
    }
    lines.append(
      "Library reviewed: \(librarySentence(all)) (\(all.reviewedInLibrary.formatted()) of \(all.libraryCount.formatted()))")
    lines.append(remainingSentence(all))
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    model.flash("Summary copied.")
  }
}

// MARK: The Progress window

struct ProgressWindow: View {
  @Environment(ReviewModel.self) private var model

  var body: some View {
    let report = model.progressReport
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        hero(report)
        if report.tally.total > 0 {
          card("What you decided", Wording.photos(report.tally.total)) { decided(report) }
          card("Photos reviewed each day", nil) { DayChart(days: report.days, highlight: model.chartHighlight) }
          card("Day by day", nil) { DayTable(report: report) }
        }
        WaitingInPhotos { next in
          model.reviewWindow?.makeKeyAndOrderFront(nil)
          next()
        }
        afterTidying(report)
      }
      .padding(24)
      .frame(maxWidth: 1000, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .frame(minWidth: 620, minHeight: 480)
  }

  private func hero(_ report: ProgressReport) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .lastTextBaseline, spacing: 28) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Reviewed").font(.headline).foregroundStyle(.secondary)
          Text(Wording.percent(report.fractionReviewed))
            .font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
          Text("\(report.reviewedInLibrary.formatted()) of \(Wording.photos(report.libraryCount)) in your library")
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if report.notReviewed > 0 {
          VStack(alignment: .trailing, spacing: 2) {
            Text(report.notReviewed.formatted()).font(.title.weight(.semibold)).monospacedDigit()
            Text("still to review").foregroundStyle(.secondary)
            if let left = report.secondsLeft, let pace = report.perMinute {
              Text("\(Wording.estimate(left)) left, at your \(Wording.pace(pace)) a minute")
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      ProgressView(value: report.fractionReviewed)
        .accessibilityLabel("Library reviewed")
    }
  }

  private func card(_ title: String, _ note: String?, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        Text(title).font(.headline)
        if let note { Text(note).foregroundStyle(.secondary) }
      }
      content()
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func decided(_ report: ProgressReport) -> some View {
    let tally = report.tally
    let toHide = model.waiting.toHide
    let toDelete = model.waiting.toDelete
    var other: [String] = []
    if tally[.toRecords] > 0 { other.append("\(tally[.toRecords].formatted()) to save to Records") }
    if tally[.lookLater] > 0 { other.append("\(tally[.lookLater].formatted()) to look at later") }
    if tally[.undecided] > 0 { other.append("\(tally[.undecided].formatted()) undecided") }
    return VStack(alignment: .leading, spacing: 9) {
      OutcomeBar(tally: tally, height: 14)
      OutcomeRow(group: .kept, count: tally.kept, total: tally.total, detail: "Stay as they are")
      OutcomeRow(
        group: .archived, count: tally.archived, total: tally.total,
        detail: tally.archived == 0 ? nil : toHide > 0 ? "\(toHide.formatted()) still to hide" : "All hidden")
      OutcomeRow(
        group: .toDelete, count: tally.toDelete, total: tally.total,
        detail: tally.toDelete == 0
          ? nil : toDelete > 0 ? "\(toDelete.formatted()) still waiting in Photos" : "All moved to Recently Deleted")
      if tally.other > 0 {
        OutcomeRow(group: .other, count: tally.other, total: tally.total, detail: other.joined(separator: ", "))
      }
      Text(
        "Each photo counts once, under where it stands now."
          + (report.goneFromLibrary > 0
            ? " \(Wording.photos(report.goneFromLibrary)) reviewed earlier \(report.goneFromLibrary == 1 ? "is" : "are") no longer in the library."
            : "")
      )
      .font(.footnote).foregroundStyle(.secondary).padding(.top, 2)
    }
  }

  @ViewBuilder private func afterTidying(_ report: ProgressReport) -> some View {
    let toDelete = model.waiting.toDelete
    let toHide = model.waiting.toHide
    if toDelete + toHide > 0 {
      Text(
        "After that, about \(Wording.photos(max(report.libraryCount - toDelete - toHide, 0))) stay in view: \(report.libraryCount.formatted()) today, less \(toDelete.formatted()) to delete and \(toHide.formatted()) to hide."
      )
      .font(.footnote).foregroundStyle(.secondary)
    }
  }
}

/// Stacked columns: one per day with a review, split by outcome. Point at a column and the legend above
/// turns into that day's numbers, so nothing is ever drawn over the columns themselves.
struct DayChart: View {
  let days: [DayReport]
  /// A day to show the numbers of when the pointer isn't over the chart (the snapshot aid uses it).
  var highlight: Date?
  @State private var selected: String?

  private static let plotHeight: CGFloat = 240

  private struct Segment: Identifiable {
    let day: String
    let group: OutcomeGroup
    let count: Int
    let from: Double
    let to: Double
    let isTop: Bool
    var id: String { day + group.rawValue }
  }

  var body: some View {
    let top = Self.niceTop(days.map(\.tally.total).max() ?? 0)
    // Two points of window between stacked parts, in the chart's own units.
    let gap = Double(top) * 2 / Double(Self.plotHeight)
    let withYear = Wording.spanYears(days)
    let names = days.map { Wording.day($0.day, year: withYear) }
    let segments = Self.segments(days, names: names, gap: gap)
    let visible = 14
    let shown = selected ?? highlight.flatMap { date in
      days.firstIndex { Calendar.current.isDate($0.day, inSameDayAs: date) }.map { names[$0] }
    }
    let pointedAt = shown.flatMap { names.firstIndex(of: $0) }
    VStack(alignment: .leading, spacing: 8) {
      legend(pointedAt.map { days[$0] }, name: shown)
      Chart {
        if let shown, pointedAt != nil {
          // A soft band behind the column being pointed at.
          RectangleMark(x: .value("Day", shown))
            .foregroundStyle(Color.primary.opacity(0.07))
            .accessibilityHidden(true)
        }
        ForEach(segments) { s in
          BarMark(
            x: .value("Day", s.day), yStart: .value("From", s.from), yEnd: .value("To", s.to), width: .ratio(0.56)
          )
          .clipShape(
            UnevenRoundedRectangle(
              topLeadingRadius: s.isTop ? 4 : 0, bottomLeadingRadius: 0, bottomTrailingRadius: 0,
              topTrailingRadius: s.isTop ? 4 : 0, style: .continuous)
          )
          .foregroundStyle(s.group.color)
          .accessibilityLabel("\(s.day), \(s.group.title)")
          .accessibilityValue("\(s.count) photos")
        }
        ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
          // The day's total, written above its column.
          PointMark(x: .value("Day", names[index]), y: .value("Photos", day.tally.total))
            .symbolSize(0)
            .annotation(position: .top, spacing: 3) {
              Text(day.tally.total.formatted()).font(.caption.weight(.semibold)).monospacedDigit()
            }
        }
      }
      .chartYScale(domain: 0...Double(top))
      .chartXScale(domain: names)
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
          AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
          AxisValueLabel()
        }
      }
      .chartXAxis { AxisMarks { _ in AxisValueLabel() } }
      .chartLegend(.hidden)
      .chartXSelection(value: $selected)
      .modifier(ScrollsWhenLong(labels: names, visible: visible))
      .frame(height: Self.plotHeight)
      Text(
        days.count > visible
          ? "Only days with a review are shown. Scroll sideways for earlier days."
          : "Only days with a review are shown."
      )
      .font(.footnote).foregroundStyle(.secondary)
    }
  }

  /// The colour key. With a day pointed at, the same key carries that day's name, counts, time and pace.
  private func legend(_ day: DayReport?, name: String?) -> some View {
    ViewThatFits(in: .horizontal) {
      legendRow(day, name: name, withTime: true)
      legendRow(day, name: name, withTime: false)
    }
    .font(.callout)
    .lineLimit(1)
    .frame(height: 20, alignment: .leading)  // fixed, so pointing at a column never moves the chart
  }

  private func legendRow(_ day: DayReport?, name: String?, withTime: Bool) -> some View {
    HStack(spacing: 14) {
      if let name, day != nil { Text(name).fontWeight(.semibold) }
      ForEach(OutcomeGroup.allCases) { group in
        HStack(spacing: 5) {
          RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(group.color).frame(width: 10, height: 10)
          Text(group.title).foregroundStyle(.secondary)
          if let day { Text(group.count(in: day.tally).formatted()).fontWeight(.semibold).monospacedDigit() }
        }
      }
      if withTime, let day, day.activeSeconds >= 60 {
        Text(Wording.spent(day.activeSeconds) + (day.perMinute.map { " · \(Wording.pace($0)) a minute" } ?? ""))
          .foregroundStyle(.secondary)
      }
    }
    .fixedSize()
  }

  private static func segments(_ days: [DayReport], names: [String], gap: Double) -> [Segment] {
    var out: [Segment] = []
    for (day, name) in zip(days, names) {
      let parts = OutcomeGroup.allCases.map { ($0, $0.count(in: day.tally)) }.filter { $0.1 > 0 }
      var base = 0.0
      for (index, (group, count)) in parts.enumerated() {
        let end = base + Double(count)
        // Leave the gap out of parts too thin to spare it.
        let inset = index > 0 && Double(count) > gap * 2 ? gap : 0
        out.append(
          Segment(
            day: name, group: group, count: count, from: base + inset, to: end,
            isTop: index == parts.count - 1))
        base = end
      }
    }
    return out
  }

  /// A round number a little above the tallest column, so the axis ends on a clean tick with room for the label.
  static func niceTop(_ value: Int) -> Int {
    guard value > 0 else { return 10 }
    let target = Double(value) * 1.12
    let magnitude = pow(10, floor(log10(target)))
    for step in [1.0, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10] where step * magnitude >= target {
      return Int(step * magnitude)
    }
    return Int(10 * magnitude)
  }
}

/// Past `visible` columns the chart scrolls sideways, starting at the newest days.
private struct ScrollsWhenLong: ViewModifier {
  let labels: [String]
  let visible: Int

  func body(content: Content) -> some View {
    if labels.count > visible {
      content
        .chartScrollableAxes(.horizontal)
        .chartXVisibleDomain(length: visible)
        .chartScrollPosition(initialX: labels[labels.count - visible])
    } else {
      content
    }
  }
}

/// The same days as numbers: the table view of the chart.
struct DayTable: View {
  let report: ProgressReport

  var body: some View {
    let withYear = Wording.spanYears(report.days)
    VStack(alignment: .leading, spacing: 8) {
      Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
        // The headings stretch, so the columns share the card's width evenly and never squeeze their text.
        GridRow {
          Text("Day").fixedSize().frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
          heading("Active time")
          heading("Photos")
          ForEach(OutcomeGroup.allCases) { heading($0.title) }
          heading("A minute")
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Divider().gridCellUnsizedAxes(.horizontal)
        ForEach(report.days.reversed()) { day in
          GridRow {
            Text(Wording.day(day.day, year: withYear)).fixedSize()
            Text(day.activeSeconds >= 30 ? Wording.spent(day.activeSeconds) : "–")
            Text(day.tally.total.formatted()).fontWeight(.semibold)
            ForEach(OutcomeGroup.allCases) { Text($0.count(in: day.tally).formatted()) }
            Text(day.perMinute.map(Wording.pace) ?? "–")
          }
          .monospacedDigit()
        }
        if report.days.count > 1 {
          Divider().gridCellUnsizedAxes(.horizontal)
          GridRow {
            Text("All \(report.days.count) days")
            Text(Wording.spent(report.activeSeconds))
            Text(report.tally.total.formatted())
            ForEach(OutcomeGroup.allCases) { Text($0.count(in: report.tally).formatted()) }
            Text(report.perMinute.map(Wording.pace) ?? "–")
          }
          .fontWeight(.semibold).monospacedDigit()
        }
      }
      Text("Newest first. Other is To Records and Look at Later. Active time leaves out pauses longer than two minutes.")
        .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private func heading(_ text: String) -> some View {
    Text(text).fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
  }
}
