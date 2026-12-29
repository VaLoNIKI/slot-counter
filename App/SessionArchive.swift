import Foundation
import Observation

// MARK: - 課金の準備

/// 将来、有料にするかもしれない機能。
/// 課金を入れるときは FeatureAccess.isUnlocked の中身だけを StoreKit の購入状態に差し替える。
enum PremiumFeature {
    /// 実戦の履歴を保存・閲覧する
    case sessionHistory
    /// スペック表との比較（近い設定の表示）
    case specComparison
    /// 設定推測
    case settingEstimate
}

enum FeatureAccess {
    /// 今は全機能を無料で使える
    static func isUnlocked(_ feature: PremiumFeature) -> Bool {
        true
    }
}

// MARK: - 集計

/// 1機種ぶんのデータから、画面に出す数字を計算する（実戦中と履歴の両方で使う）
struct PlayStats {
    let machine: Machine
    let data: CounterData

    var games: Int { data.games }

    var jugglerModel: JugglerModel? {
        machine == .juggler ? (data.jugglerModel ?? .defaultModel) : nil
    }

    var bonuses: [BonusRecord] { data.bonuses ?? [] }

    func count(_ role: Role) -> Int {
        data.counts[role.rawValue, default: 0]
    }

    func bonusCount(_ kind: Role, _ overlap: BonusOverlap) -> Int {
        bonuses.filter { $0.kind == kind && $0.overlap == overlap }.count
    }

    var bonusTotal: Int { count(.big) + count(.reg) }

    func probability(_ count: Int) -> String {
        Probability.text(games: games, count: count)
    }

    /// スペック表で一番近い設定（ジャグラーのみ）
    func nearest(_ metric: SpecMetric, count: Int) -> String? {
        guard FeatureAccess.isUnlocked(.specComparison),
              let model = jugglerModel, games > 0, count > 0,
              model.hasSettingDifference(metric)
        else { return nil }
        let observed = Double(games) / Double(count)
        let label = JugglerModel.settingsLabel(model.nearestSettings(metric, observed: observed))
        return label.isEmpty ? nil : label
    }

    /// 小役の行に出す「設定N付近」（ぶどう・チェリーのみ。設定差がない機種は出さない）
    func nearest(for role: Role) -> String? {
        switch role {
        case .grape: nearest(.grape, count: count(.grape))
        case .cherry: nearest(.cherry, count: count(.cherry))
        default: nil
        }
    }

    /// 各ボーナスの、前のボーナス（最初は打ち始め）からのG数
    var gamesBetweenBonuses: [UUID: Int] {
        var result: [UUID: Int] = [:]
        var previous = data.startTotal
        for record in bonuses {
            if let total = record.totalGames, let previous {
                result[record.id] = max(0, total - previous)
            }
            previous = record.totalGames
        }
        return result
    }
}

// MARK: - 実戦の履歴

/// 保存した1回ぶんの実戦
struct SessionRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var savedAt: Date
    var storeName: String
    /// 台番（文字で持つ。「123」「A-12」など）
    var machineNumber: String
    var machine: Machine
    var data: CounterData

    var stats: PlayStats { PlayStats(machine: machine, data: data) }

    var machineTitle: String {
        if machine == .juggler {
            return (data.jugglerModel ?? .defaultModel).label
        }
        return machine.label
    }
}

/// 実戦の履歴の保存先（Application Support/sessions.json）
@MainActor
@Observable
final class SessionArchive {
    static let shared = SessionArchive()

    private static let lastStoreKey = "sessionArchive.lastStoreName"

    /// 新しい順
    private(set) var sessions: [SessionRecord] = []

    var lastStoreName: String {
        get { UserDefaults.standard.string(forKey: Self.lastStoreKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastStoreKey) }
    }

    private init() {
        load()
    }

    func add(_ record: SessionRecord) {
        sessions.insert(record, at: 0)
        lastStoreName = record.storeName
        save()
    }

    func delete(_ ids: [UUID]) {
        sessions.removeAll { ids.contains($0.id) }
        save()
    }

    /// 履歴を CSV 文字列（Excel 向け UTF-8 BOM 付き）に変換する
    func exportCSV() -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let header = "日時,店名,台番,機種,G数,BIG,REG,合算,ぶどう,チェリー,単独BIG,重複BIG,単独REG,重複REG"
        let rows = sessions.map { record -> String in
            let stats = record.stats
            let fields: [String] = [
                formatter.string(from: record.savedAt),
                record.storeName,
                record.machineNumber,
                record.machineTitle,
                "\(stats.games)",
                "\(stats.count(.big))",
                "\(stats.count(.reg))",
                stats.probability(stats.bonusTotal),
                "\(stats.count(.grape))",
                "\(stats.count(.cherry))",
                "\(stats.bonusCount(.big, .alone))",
                "\(stats.bonusCount(.big, .cherry))",
                "\(stats.bonusCount(.reg, .alone))",
                "\(stats.bonusCount(.reg, .cherry))",
            ]
            return fields.map(Self.csvEscape).joined(separator: ",")
        }
        let body = ([header] + rows).joined(separator: "\n") + "\n"
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(body.utf8))
        return data
    }

    /// 履歴を JSON 文字列に変換する（バックアップ用）
    func exportJSON() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(sessions)) ?? Data("[]".utf8)
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "sessions.json")
    }

    private func load() {
        guard
            let stored = try? Data(contentsOf: Self.fileURL),
            let decoded = try? JSONDecoder().decode([SessionRecord].self, from: stored)
        else { return }
        sessions = decoded
    }

    private func save() {
        guard let encoded = try? JSONEncoder().encode(sessions) else { return }
        try? FileManager.default.createDirectory(
            at: URL.applicationSupportDirectory,
            withIntermediateDirectories: true
        )
        try? encoded.write(
            to: Self.fileURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}
