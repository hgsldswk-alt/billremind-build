import Foundation

struct WidgetSnapshot: Codable {
    static let group = "group.com.hgsldswk.billremind"
    static let kind = "BillRemindWidget"

    struct Line: Codable, Identifiable {
        var id: String { currency }
        var currency: String
        var balance: Int64
    }

    var month: BillDay
    var lines: [Line]
    var next: BillDay?

    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("bill-summary.json")
    }

    static func load() -> Self? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
