import Foundation

/// A tiny test runner: `swift run EFMeshKitSelfTest` (no XCTest, Command Line Tools only).
final class Harness: @unchecked Sendable {
    static let shared = Harness()
    var passed = 0
    var failed: [String] = []
    var section = ""

    func begin(_ s: String) { section = s; print("== \(s)") }

    func check(_ cond: Bool, _ what: String, _ detail: @autoclosure () -> String = "", file: StaticString = #fileID, line: UInt = #line) {
        if cond { passed += 1 }
        else {
            let d = detail()
            failed.append("\(section): \(what)\(d.isEmpty ? "" : " — \(d)") (\(file):\(line))")
            print("  FAIL \(what)\(d.isEmpty ? "" : " — \(d)")")
        }
    }

    func eq<T: Equatable>(_ a: T, _ b: T, _ what: String, file: StaticString = #fileID, line: UInt = #line) {
        check(a == b, what, "got \(a), want \(b)", file: file, line: line)
    }

    func finish() -> Int32 {
        print("\n\(passed) passed, \(failed.count) failed")
        for f in failed { print("  FAIL \(f)") }
        return failed.isEmpty ? 0 : 1
    }
}

func check(_ c: Bool, _ w: String, _ d: @autoclosure () -> String = "", file: StaticString = #fileID, line: UInt = #line) {
    Harness.shared.check(c, w, d(), file: file, line: line)
}
func eq<T: Equatable>(_ a: T, _ b: T, _ w: String, file: StaticString = #fileID, line: UInt = #line) {
    Harness.shared.eq(a, b, w, file: file, line: line)
}
func section(_ s: String) { Harness.shared.begin(s) }

/// Await with a deadline.
func within<T: Sendable>(_ seconds: Double, _ what: String, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await op() }
        g.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            throw NSError(domain: "timeout", code: 1, userInfo: [NSLocalizedDescriptionKey: "timed out: \(what)"])
        }
        let r = try await g.next()!
        g.cancelAll()
        return r
    }
}
