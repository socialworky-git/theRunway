import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Palette
// Same colors as the web app so it still reads as The Runway.

enum P {
    static let bg        = Color(hex: 0x0B0E14)
    static let surface   = Color(hex: 0x141A23)
    static let surface2  = Color(hex: 0x1B232F)
    static let line      = Color(hex: 0x26313F)
    static let lineSoft  = Color(hex: 0x1E2733)
    static let text      = Color(hex: 0xE7EEF7)
    static let muted     = Color(hex: 0x8598AE)
    static let dim       = Color(hex: 0x5C6C80)
    static let hot       = Color(hex: 0xFF3D7F)
    static let cool      = Color(hex: 0x35E0D0)
    static let warn      = Color(hex: 0xFFB627)
    static let good      = Color(hex: 0x5BD98A)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

let vendorColors: [String: Color] = [
    "Nintendo": Color(hex: 0xE4222E),
    "iam8bit": Color(hex: 0xFF3D7F),
    "Best Buy": Color(hex: 0xFFD400),
    "Target": Color(hex: 0xFF6B4A),
    "VGP": Color(hex: 0x6FA8FF),
    "Amazon": Color(hex: 0xFF9A2E),
    "Limited Run": Color(hex: 0x9B7BFF),
    "Play-Asia": Color(hex: 0x35E0D0),
]

let fallbackColors: [Color] = [
    Color(hex: 0x8FB4DC), Color(hex: 0x5BD98A), Color(hex: 0xC4A6FF),
    Color(hex: 0xFFB627), Color(hex: 0x68D8E8), Color(hex: 0xE88FB4),
]

func vendorColor(_ vendor: String) -> Color {
    if let c = vendorColors[vendor] { return c }
    guard !vendor.isEmpty else { return fallbackColors[0] }
    var h = 0
    for ch in vendor.unicodeScalars { h = (h &* 31 &+ Int(ch.value)) % 997 }
    return fallbackColors[h % fallbackColors.count]
}

// MARK: - Model
// Field names match the JSON the web app exports, so a backup imports as is.

struct Item: Identifiable, Hashable {
    var id: String = UUID().uuidString
    var title: String = ""
    var vendor: String = ""
    var type: String = "preorder"       // preorder | wishlist
    var price: Double? = nil
    var currency: String = "USD"        // USD | CAD
    var date: String = ""               // yyyy-MM-dd, or empty
    var dateNote: String = ""
    var orderNo: String = ""
    var status: String = "ordered"      // ordered | shipped | received | cancelled
    var link: String = ""
    var notes: String = ""
    var image: String = ""
    var dateLocked: Bool = false
    var dateSource: String = ""
    var confidence: String = ""
}

extension Item: Codable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String { (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil ?? "" }
        id = str(.id).isEmpty ? UUID().uuidString : str(.id)
        title = str(.title)
        vendor = str(.vendor)
        type = str(.type).isEmpty ? "preorder" : str(.type)
        price = (try? c.decodeIfPresent(Double.self, forKey: .price)) ?? nil
        currency = str(.currency).isEmpty ? "USD" : str(.currency)
        date = str(.date)
        dateNote = str(.dateNote)
        orderNo = str(.orderNo)
        status = str(.status).isEmpty ? "ordered" : str(.status)
        link = str(.link)
        notes = str(.notes)
        image = str(.image)
        dateLocked = ((try? c.decodeIfPresent(Bool.self, forKey: .dateLocked)) ?? nil) ?? false
        dateSource = str(.dateSource)
        confidence = str(.confidence)
    }
}

let dayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

extension Item {
    var parsedDate: Date? { date.isEmpty ? nil : dayFormatter.date(from: date) }

    var isOpen: Bool { type == "preorder" && status != "received" && status != "cancelled" }

    var isLate: Bool {
        guard isOpen, let d = parsedDate else { return false }
        return d < Calendar.current.startOfDay(for: .now)
    }

    var isDone: Bool { status == "received" || status == "cancelled" }
}

func money(_ amount: Double?, _ currency: String) -> String {
    guard let amount else { return "" }
    return (currency == "CAD" ? "CA$" : "$") + String(format: "%.2f", amount)
}

func totalsLine(_ items: [Item]) -> String {
    var sums: [String: Double] = [:]
    for i in items { if let p = i.price { sums[i.currency, default: 0] += p } }
    guard !sums.isEmpty else { return "$0.00" }
    // USD first, like the web app, then the rest alphabetically.
    let order = sums.keys.sorted { a, b in
        if a == b { return false }
        if a == "USD" { return true }
        if b == "USD" { return false }
        return a < b
    }
    return order.map { money(sums[$0], $0) }.joined(separator: " + ")
}

// MARK: - Store

@MainActor
@Observable
final class Store {
    var items: [Item] = []
    var query: String = ""
    var tab: Tab = .runway
    var vendorFilter: String? = nil
    var message: String = ""

    enum Tab: String, CaseIterable, Identifiable {
        case runway = "Runway"
        case wishlist = "Wishlist"
        case received = "Received"
        var id: String { rawValue }
    }

    static var storeURL: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("The Runway", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("items.json")
    }

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: Self.storeURL) else { return }
        if let decoded = try? JSONDecoder().decode([Item].self, from: data) {
            items = decoded
        }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: Self.storeURL, options: .atomic)
    }

    /// Reads a runway-backup.json exported from the web app.
    func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a runway-backup.json exported from the web app"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            items = try JSONDecoder().decode([Item].self, from: data)
            save()
            message = "Imported \(items.count) items"
        } catch {
            message = "That file is not a Runway backup"
        }
    }

    var vendors: [String] {
        Array(Set(items.map(\.vendor).filter { !$0.isEmpty })).sorted()
    }

    func matches(_ item: Item) -> Bool {
        if let v = vendorFilter, item.vendor != v { return false }
        guard !query.isEmpty else { return true }
        let q = query.lowercased()
        return [item.title, item.vendor, item.orderNo, item.notes]
            .contains { $0.lowercased().contains(q) }
    }

    var visible: [Item] {
        switch tab {
        case .runway:   return items.filter { $0.isOpen && matches($0) }
        case .wishlist: return items.filter { $0.type == "wishlist" && matches($0) }
        case .received: return items.filter { $0.isDone && matches($0) }
        }
    }

    // Ledger
    var openItems: [Item] { items.filter(\.isOpen) }
    var lateCount: Int { openItems.filter(\.isLate).count }
    var soonCount: Int {
        let today = Calendar.current.startOfDay(for: .now)
        guard let horizon = Calendar.current.date(byAdding: .day, value: 30, to: today) else { return 0 }
        return openItems.filter {
            guard let d = $0.parsedDate else { return false }
            return d >= today && d <= horizon
        }.count
    }
}

// MARK: - Month grouping

struct Band: Identifiable {
    var id: String
    var title: String
    var items: [Item]
    var isNow: Bool
    var isLate: Bool
}

func bands(for list: [Item]) -> [Band] {
    let cal = Calendar.current
    let dated = list.filter { $0.parsedDate != nil }
        .sorted { ($0.parsedDate ?? .distantFuture) < ($1.parsedDate ?? .distantFuture) }
    let undated = list.filter { $0.parsedDate == nil }
        .sorted { $0.vendor.localizedCompare($1.vendor) == .orderedAscending }

    let monthTitle = DateFormatter()
    monthTitle.dateFormat = "LLLL yyyy"

    var order: [String] = []
    var groups: [String: [Item]] = [:]
    for item in dated {
        guard let d = item.parsedDate else { continue }
        let key = String(format: "%04d-%02d", cal.component(.year, from: d), cal.component(.month, from: d))
        if groups[key] == nil { order.append(key) }
        groups[key, default: []].append(item)
    }

    let nowKey = String(format: "%04d-%02d",
                        cal.component(.year, from: .now),
                        cal.component(.month, from: .now))

    var result: [Band] = order.map { key in
        let rows = groups[key] ?? []
        let title = rows.first?.parsedDate.map { monthTitle.string(from: $0).uppercased() } ?? key
        return Band(id: key, title: title, items: rows,
                    isNow: key == nowKey, isLate: rows.contains(where: \.isLate))
    }
    if !undated.isEmpty {
        result.append(Band(id: "tbd", title: "NO DATE YET", items: undated, isNow: false, isLate: false))
    }
    return result
}

// MARK: - Views

@MainActor
struct ContentView: View {
    @State private var store = Store()

    var body: some View {
        VStack(spacing: 0) {
            Masthead(store: store)
            Controls(store: store)
            Divider().overlay(P.line)
            listBody
        }
        .background(P.bg)
        .searchable(text: $store.query, placement: .toolbar, prompt: "Search titles, vendors, order numbers")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Import Backup", systemImage: "square.and.arrow.down") {
                    store.importBackup()
                }
            }
        }
        .overlay(alignment: .bottom) { toast }
    }

    @ViewBuilder
    private var listBody: some View {
        let rows = store.visible
        if rows.isEmpty {
            EmptyStateView(tab: store.tab, hasAny: !store.items.isEmpty) {
                store.importBackup()
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(bands(for: rows)) { band in
                        Section {
                            ForEach(band.items) { item in
                                RowView(item: item)
                                Divider().overlay(P.lineSoft)
                            }
                        } header: {
                            BandHeader(band: band)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
    }

    @ViewBuilder
    private var toast: some View {
        if !store.message.isEmpty {
            Text(store.message)
                .font(.system(size: 12.5))
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(P.surface2, in: Capsule())
                .overlay(Capsule().stroke(P.line))
                .padding(.bottom, 22)
                .task {
                    try? await Task.sleep(for: .seconds(2.5))
                    store.message = ""
                }
        }
    }
}

struct Masthead: View {
    let store: Store

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    Text("THE ").foregroundStyle(P.text)
                    Text("RUNWAY").foregroundStyle(P.hot)
                }
                .font(.system(size: 34, weight: .bold, design: .default))
                Text("What's ordered, what's coming, and what it costs.")
                    .font(.system(size: 12))
                    .foregroundStyle(P.dim)
            }
            Spacer()
            HStack(spacing: 26) {
                Ledger(value: "\(store.openItems.count)", label: "Open", color: P.text)
                Ledger(value: "\(store.soonCount)", label: "Next 30 days", color: P.warn)
                Ledger(value: "\(store.lateCount)", label: "Past due",
                       color: store.lateCount > 0 ? P.hot : P.dim)
                Ledger(value: totalsLine(store.openItems), label: "Committed", color: P.text, small: true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .background(P.surface.opacity(0.5))
    }
}

struct Ledger: View {
    let value: String
    let label: String
    let color: Color
    var small: Bool = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(value)
                .font(.system(size: small ? 16 : 21, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(1)
                .foregroundStyle(P.dim)
        }
    }
}

struct Controls: View {
    @Bindable var store: Store

    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: $store.tab) {
                ForEach(Store.Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)

            if !store.vendors.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.vendors, id: \.self) { vendor in
                            VendorChip(vendor: vendor, selected: store.vendorFilter == vendor) {
                                store.vendorFilter = store.vendorFilter == vendor ? nil : vendor
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

struct VendorChip: View {
    let vendor: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(vendorColor(vendor))
                    .frame(width: 7, height: 7)
                Text(vendor)
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(selected ? P.surface : .clear, in: Capsule())
            .overlay(Capsule().stroke(selected ? P.dim : P.line))
            .foregroundStyle(selected ? P.text : P.muted)
        }
        .buttonStyle(.plain)
    }
}

struct BandHeader: View {
    let band: Band

    private var color: Color {
        if band.isLate { return P.hot }
        if band.isNow { return P.warn }
        return band.id == "tbd" ? P.dim : P.text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(band.title)
                .font(.system(size: 14, weight: .bold))
                .tracking(1.3)
                .foregroundStyle(color)
            Spacer()
            Text("\(band.items.count) item\(band.items.count == 1 ? "" : "s") · \(totalsLine(band.items))")
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(P.dim)
        }
        .padding(.top, 26).padding(.bottom, 7)
        .background(P.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(P.line).frame(height: 1) }
    }
}

struct RowView: View {
    let item: Item

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 2)
                .fill(vendorColor(item.vendor))
                .frame(width: 4, height: 34)

            Thumb(item: item)

            DateCell(item: item)
                .frame(width: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(item.status == "received" ? P.muted : P.text)
                    .strikethrough(item.status == "received", color: P.dim)
                    .lineLimit(1)
                subline
            }

            Spacer(minLength: 12)

            Text(money(item.price, item.currency))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(P.text)

            StatusPill(item: item)
                .frame(width: 78, alignment: .trailing)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private var subline: some View {
        HStack(spacing: 8) {
            if !item.vendor.isEmpty {
                Text(item.vendor)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(vendorColor(item.vendor))
            }
            if !item.orderNo.isEmpty {
                Text(item.orderNo).foregroundStyle(P.dim)
            }
            if !item.dateNote.isEmpty {
                Text(item.dateNote).foregroundStyle(P.dim).lineLimit(1)
            }
        }
        .font(.system(size: 11))
    }
}

struct Thumb: View {
    let item: Item

    var body: some View {
        AsyncImage(url: URL(string: item.image)) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .fill(vendorColor(item.vendor).opacity(0.55))
                    .frame(width: 10, height: 10)
            }
        }
        .frame(width: 44, height: 44)
        .background(P.surface2)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(P.lineSoft))
    }
}

struct DateCell: View {
    let item: Item

    var body: some View {
        if let d = item.parsedDate {
            VStack(spacing: 3) {
                Text(d.formatted(.dateTime.day()))
                    .font(.system(size: 20, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(P.text)
                Text(d.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.system(size: 9, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(P.dim)
            }
        } else {
            Text("TBD")
                .font(.system(size: 12, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(P.dim)
        }
    }
}

struct StatusPill: View {
    let item: Item

    private var label: String { item.isLate ? "Past due" : item.status }

    private var colors: (Color, Color) {
        if item.isLate { return (Color(hex: 0x35131F), P.hot) }
        switch item.status {
        case "shipped":   return (Color(hex: 0x12312C), P.cool)
        case "received":  return (Color(hex: 0x17301F), P.good)
        case "cancelled": return (Color(hex: 0x2A1B22), Color(hex: 0xC4798F))
        default:          return (Color(hex: 0x1E2A3A), Color(hex: 0x8FB4DC))
        }
    }

    var body: some View {
        Text(label.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.6)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(colors.0, in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(colors.1)
    }
}

struct EmptyStateView: View {
    let tab: Store.Tab
    let hasAny: Bool
    let onImport: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Text(hasAny ? "Nothing here" : "No items yet")
                .font(.system(size: 16, weight: .bold))
                .tracking(1)
                .foregroundStyle(P.text)
            Text(hasAny
                 ? "Clear the search or vendor filter to see what is already here."
                 : "Export a backup from the web app, then import it here.")
                .font(.system(size: 12.5))
                .foregroundStyle(P.muted)
            if !hasAny {
                Button("Import Backup", action: onImport)
                    .padding(.top, 6)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

#Preview {
    ContentView()
        .frame(width: 1000, height: 700)
        .preferredColorScheme(.dark)
}
