import SwiftUI

struct TrendPoint: Identifiable {
    let key: String
    let date: Date
    let value: Double

    var id: String { key }

    init?(key: String, value: Double) {
        guard let date = DayKey.date(from: key) else { return nil }
        self.key = key
        self.date = date
        self.value = value
    }
}

func trendPoints(_ pairs: [(key: String, value: Double)]) -> [TrendPoint] {
    pairs.compactMap { TrendPoint(key: $0.key, value: $0.value) }
}
