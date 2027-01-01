/// How the rows of a photographed page run across the picture.
///
/// A tilted phone gives every row the same slope. A phone held to the side makes the rows fan out, so the slope changes from
/// the top to the bottom. On a can or a soft pack they bend, so it changes from left to right. All of it moves a price or a
/// value next to the name in another row. `Double` appears here for picture coordinates only.
struct PageSlant: Sendable {
    /// Slope of a row at the top edge, at places spread evenly from the left edge to the right.
    private var slopes = [Double](repeating: 0, count: Self.places)
    /// What is added to it at each place down to the bottom edge.
    private var changes = [Double](repeating: 0, count: Self.places)
    /// How sure these numbers are, as the inverse of the equations they solve.
    private var doubt: [[Double]] = []
    /// What the lines themselves say against such a page, as a slope.
    private var disagreement = 0.0

    private static let places = 11

    /// The lines of a picture with their boxes on a straight one. Without measured slopes they stay as they are.
    static func leveled(_ image: RecognizedImage) -> (lines: [RecognizedLine], slant: PageSlant?) {
        let upright = image.upright().lines
        guard let slant = PageSlant(measuredIn: upright) else { return (upright, nil) }
        return (upright.map(slant.leveled), slant)
    }

    /// True when a value may belong to the row above it as well as to the one below: it stands about halfway, or nobody can
    /// say how far off it is.
    static func isBetween(_ above: Double, _ value: Double, _ below: Double, uncertainty: Double = 0) -> Bool {
        let step = below - above
        return abs((value - above) / step - 0.5) < max(0.18, 2 * uncertainty / step)
    }

    /// `nil` when nobody measured a slope.
    private init?(measuredIn lines: [RecognizedLine]) {
        let measured = lines.compactMap { line in line.slope.flatMap { line.box.width > 0 ? (box: line.box, slope: $0) : nil } }
        guard !measured.isEmpty else { return nil }
        // The ends of a line are found within a pixel. That is a degree in a short word, and nothing in a long line.
        let errors = measured.map { 0.001 / $0.box.width + 0.001 }
        let shares = measured.map { Self.shares(of: $0.box) }
        func miss(_ index: Int) -> Double {
            let (box, slope) = measured[index], level = level(box.midX, box.midY)
            return slope - Self.sum(shares[index], slopes) - level * Self.sum(shares[index], changes)
        }
        var creases = 0.03 * 0.03, twists = 0.02 * 0.02
        for round in 0..<12 {
            // Least squares: every line gives one equation.
            var sums = Self.smoothness(creases, twists), right = [Double](repeating: 0, count: sums.count)
            for index in measured.indices {
                let box = measured[index].box, level = level(box.midX, box.midY), terms = shares[index] + shares[index].map { $0 * level }
                // A line that disagrees with all others counts less, once there is something to disagree with.
                let doubts = round == 0 ? 0 : miss(index) / (3 * errors[index])
                let weight = 1 / (errors[index] * errors[index] * (1 + doubts * doubts * doubts * doubts))
                for row in terms.indices where terms[row] != 0 {
                    right[row] += weight * terms[row] * measured[index].slope
                    for column in terms.indices where terms[column] != 0 { sums[row][column] += weight * terms[row] * terms[column] }
                }
            }
            doubt = Self.inverse(of: sums)
            let solution = doubt.map { Self.sum($0, right) }
            (slopes, changes) = (Array(solution[..<Self.places]), Array(solution[Self.places...]))
            // How creased the page is, it says itself: a flat one is flat between its columns too, and on a creased one nobody
            // knows how the rows run where nothing is printed.
            creases = variance(of: (1..<Self.places - 1).map { [($0 - 1, 1), ($0, -2), ($0 + 1, 1)] }, solution, before: creases)
            twists = variance(of: (1..<Self.places).map { [(Self.places + $0 - 1, -1), (Self.places + $0, 1)] }, solution, before: twists)
        }
        let misses = measured.indices.map { max(abs(miss($0)) - errors[$0], 0) }.sorted()
        disagreement = misses[misses.count / 2]
    }

    /// How far off a row may still be between two places at this height, as a part of the height of the picture.
    func uncertainty(from left: Double, to right: Double, at height: Double) -> Double {
        let areas = zip(Self.areas(upTo: right), Self.areas(upTo: left)).map(-), terms = areas + areas.map { $0 * height }
        let variance = Self.sum(terms, doubt.map { Self.sum($0, terms) })
        return max(variance, 0).squareRoot() + 2 * disagreement * abs(right - left)
    }

    // MARK: Equations

    private typealias Term = (place: Int, factor: Double)

    /// Between lines the slope goes on smoothly. The numbers say how much a page may bend, and keep a few lines close
    /// together from deciding about all of it.
    private static func smoothness(_ creases: Double, _ twists: Double) -> [[Double]] {
        var sums = [[Double]](repeating: [Double](repeating: 0, count: 2 * places), count: 2 * places)
        func add(_ terms: [Term], _ weight: Double) {
            for a in terms { for b in terms { sums[a.place][b.place] += weight * a.factor * b.factor } }
        }
        for place in 1..<places {
            add([(place - 1, -1), (place, 1)], 100)
            add([(places + place - 1, -1), (places + place, 1)], 1 / twists)
        }
        for place in 1..<places - 1 { add([(place - 1, 1), (place, -2), (place + 1, 1)], 1 / creases) }
        for place in 0..<places { add([(places + place, 1)], 25 / Double(places)) }
        return sums
    }

    /// How large such differences are on this page. Places without a line nearby say nothing about it.
    private func variance(of differences: [[Term]], _ solution: [Double], before: Double) -> Double {
        var squares = 0.0, known = 0.0
        for terms in differences {
            let value = terms.map { $0.factor * solution[$0.place] }.reduce(0, +)
            let open = terms.flatMap { a in terms.map { a.factor * $0.factor * doubt[a.place][$0.place] } }.reduce(0, +)
            squares += value * value
            known += max(1 - open / before, 0)
        }
        return known < 0.5 ? before : max(squares / known, 0.003 * 0.003)
    }

    private static func sum(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map(*).reduce(0, +) }

    private static func inverse(of matrix: [[Double]]) -> [[Double]] {
        var left = matrix, right = matrix.indices.map { row in matrix.indices.map { $0 == row ? 1.0 : 0 } }
        for pivot in left.indices {
            let scale = 1 / left[pivot][pivot]
            for column in left.indices { (left[pivot][column], right[pivot][column]) = (left[pivot][column] * scale, right[pivot][column] * scale) }
            for row in left.indices where row != pivot && left[row][pivot] != 0 {
                let factor = left[row][pivot]
                for column in left.indices {
                    left[row][column] -= factor * left[pivot][column]
                    right[row][column] -= factor * right[pivot][column]
                }
            }
        }
        return right
    }

    /// What each place has to do with the slope of a line. The middle of a line says more about it than its ends.
    private static func shares(of box: NormalizedRect) -> [Double] {
        var shares = [Double](repeating: 0, count: places)
        for (part, weight) in [(0.2, 0.28), (0.5, 0.44), (0.8, 0.28)] {
            let (place, rest) = position(box.x + box.width * part)
            shares[place] += weight * (1 - rest)
            shares[place + 1] += weight * rest
        }
        return shares
    }

    private static func position(_ x: Double) -> (place: Int, rest: Double) {
        let along = min(max(x, 0), 1) * Double(places - 1), place = min(Int(along), places - 2)
        return (place, along - Double(place))
    }

    /// What each place adds to the height a row has climbed from the left edge to here.
    private static func areas(upTo x: Double) -> [Double] {
        var areas = [Double](repeating: 0, count: places)
        let (last, rest) = position(x), step = 1 / Double(places - 1)
        for place in 0..<last {
            areas[place] += step / 2
            areas[place + 1] += step / 2
        }
        areas[last] += step * (rest - rest * rest / 2)
        areas[last + 1] += step * rest * rest / 2
        return areas
    }

    // MARK: Putting lines straight

    /// How far rows have climbed on the way from the middle of the picture: the one at the top edge, and what is added to it
    /// down to the bottom edge.
    private func climb(to x: Double) -> (top: Double, added: Double) {
        let areas = zip(Self.areas(upTo: x), Self.areas(upTo: 0.5)).map(-)
        return (Self.sum(areas, slopes), Self.sum(areas, changes))
    }

    /// Height at which the row through this point crosses the middle of the picture.
    private func level(_ x: Double, _ y: Double) -> Double {
        let climb = climb(to: x)
        return (y - climb.top) / max(1 + climb.added, 0.2)
    }

    private func leveled(_ line: RecognizedLine) -> RecognizedLine {
        var line = line
        let box = line.box
        var middle = level(box.midX, box.midY)
        // The box of a bent line reaches from its highest to its lowest point, and neither has to be in the middle.
        let along = (0...4).map { step in
            let climb = climb(to: box.x + box.width * Double(step) / 4)
            return middle * (1 + climb.added) + climb.top
        }
        let highest = along.min() ?? box.midY, lowest = along.max() ?? box.midY
        middle = level(box.midX, box.midY + along[2] - (highest + lowest) / 2)
        // The same rise makes it taller than its letters.
        let height = max(box.height - (lowest - highest), box.height / 4) / max(1 + climb(to: box.midX).added, 0.2)
        line.box = NormalizedRect(x: box.x, y: middle - height / 2, width: box.width, height: height)
        line.slope = 0
        return line
    }
}
