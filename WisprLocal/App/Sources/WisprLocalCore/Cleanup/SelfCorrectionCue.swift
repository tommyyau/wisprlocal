/// A correction that may still need model cleanup after the deterministic passes.
/// Measured acceptance was about 10% for immediate repeats and 1% for repeats at a
/// distance. This rule skipped 92% of historical model calls.
enum SelfCorrectionCue {
    private static let retractions = [
        ["i", "mean"], ["i", "meant"], ["or", "rather"],
        ["no", "wait"], ["wait", "no"], ["scratch", "that"],
    ]
    private static let minimumRun = 2
    private static let maximumGap = 0

    static func isPresent(in floor: PlanTokens) -> Bool {
        let words = floor.keys
        for start in words.indices {
            if retractions.contains(where: { words[start...].starts(with: $0) }) { return true }
            let longestRun = (words.count - start) / 2
            guard longestRun >= minimumRun else { continue }
            for length in minimumRun...longestRun {
                let run = words[start..<(start + length)]
                for gap in 0...maximumGap {
                    let next = start + length + gap
                    guard next + length <= words.count else { break }
                    if run.elementsEqual(words[next..<(next + length)]),
                       run.contains(where: { $0 != words[start] }) { return true }
                }
            }
        }
        return false
    }
}
