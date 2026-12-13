import AgentSpeedCore
import Foundation

/// Only numeric data is kept in RAM. One point per second, last observation wins.
struct RateHistory {
    struct Point: Equatable {
        let date: Date
        let rates: [SourceKind: Double]
    }
    private(set) var points: [Point] = []
    mutating func record(at date: Date, rates: [SourceKind: Double]) {
        let second = date.timeIntervalSinceReferenceDate.rounded(.down)
        if let last = points.last {
            let previous = last.date.timeIntervalSinceReferenceDate.rounded(.down)
            if second < previous {
                points.removeAll(keepingCapacity: true)
            } else if second == previous {
                points.removeLast()
            }
        }
        points.removeAll { date.timeIntervalSince($0.date) > 60 }
        let valid = rates.filter { $0.value.isFinite && $0.value > 0 }
        // A single empty observation cuts the line during tool calls or idle gaps.
        if valid.isEmpty && points.last?.rates.isEmpty != false { return }
        points.append(Point(date: date, rates: valid))
    }
}
