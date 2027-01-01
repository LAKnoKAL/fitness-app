import Foundation

/// evaluate FOLDER: compares what the app reads in photos with what a person says is printed.
/// evaluate --drawn: the same with labels and menus drawn by the computer.
let arguments = Array(CommandLine.arguments.dropFirst())
let drawn = FileManager.default.temporaryDirectory.appending(path: "evaluate-" + UUID().uuidString, directoryHint: .isDirectory)
guard arguments.count == 1, arguments[0] == "--drawn" || !arguments[0].hasPrefix("-") else {
    print("Usage: evaluate FOLDER | --drawn\nThe folder holds one folder per case with its photos and case.json. See docs/EVALUATION.md.")
    exit(2)
}

/// Exit code 1 when something happened that never may, 2 when a case could not be read.
func run() async -> Int32 {
    let isDrawn = arguments[0] == "--drawn", folder = isDrawn ? drawn : URL(filePath: arguments[0], directoryHint: .isDirectory)
    defer { if isDrawn { try? FileManager.default.removeItem(at: drawn) } }
    do {
        if isDrawn { try Drawn.write(to: drawn) }
        let places = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: "case.json").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !places.isEmpty else {
            print("No case.json below \(folder.path)")
            return 2
        }
        var scores: [(item: Case, score: Score)] = []
        for place in places {
            let name = place.lastPathComponent
            do {
                let item = try JSONDecoder().decode(Case.self, from: Data(contentsOf: place.appending(path: "case.json")))
                scores.append((item, Score(item, named: name, try await Reading(item, in: place))))
            } catch {
                print("\(name) cannot be used: \(error)")
                return 2
            }
        }
        print(Report.text(scores))
        return scores.contains { $0.score.hasForbidden } ? 1 : 0
    } catch {
        print("\(folder.path) cannot be used: \(error)")
        return 2
    }
}

exit(await run())
