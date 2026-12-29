/// Which consecutive rows of thinking and tool calls fold into one line, once a reply is done.
public enum ToolRuns {
    /// `foldable` says of each block whether it may go into a fold. A lone one stays as it is.
    public static func runs(_ foldable: [Bool]) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        var start: Int?
        for (index, folds) in (foldable + [false]).enumerated() {
            if folds { if start == nil { start = index } }
            else if let first = start {
                if index - first > 1 { out.append(first...(index - 1)) }
                start = nil
            }
        }
        return out
    }
}
