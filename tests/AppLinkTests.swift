import Foundation

// Run: swiftc ClipboardPortal/AppLink.swift tests/AppLinkTests.swift -o /tmp/clipboardportal-link-tests && /tmp/clipboardportal-link-tests
@main
struct AppLinkTests {
    @MainActor
    static func main() async throws {
        func check(_ condition: @autoclosure () throws -> Bool) rethrows {
            let passed = try condition()
            assert(passed)
        }
        func parse(_ string: String) throws -> AppLinkAction {
            try AppLinkAction(url: URL(string: string)!)
        }
        try check(try parse("clipboardportal://paste?content=hello%20%26%20world") == .pasteText("hello & world"))
        let file = URL(fileURLWithPath: "/Users/paul/Desktop/Bild #1 100%.png")
        var link = URLComponents(string: "clipboardportal://paste")!
        link.queryItems = [URLQueryItem(name: "type", value: "file"), URLQueryItem(name: "content", value: file.absoluteString)]
        try check(try AppLinkAction(url: link.url!) == .pasteFile(file, isCollection: false))
        try check(try parse("clipboardportal://paste?type=file&content=%2Ftmp%2Fbericht.pdf") == .pasteFile(URL(fileURLWithPath: "/tmp/bericht.pdf"), isCollection: false))
        try check(try parse("clipboardportal://paste?type=fileCollection&content=file%3A%2F%2F%2Ftmp%2Fbundle.zip") == .pasteFile(URL(fileURLWithPath: "/tmp/bundle.zip"), isCollection: true))
        try check(try parse("clipboardportal://recover?regex=%5Ehttps%3A") == .recover("^https:"))
        for invalid in [
            "https://paste?content=test", "clipboardportal://unknown?content=test",
            "clipboardportal://paste", "clipboardportal://paste?type=invalid&content=test",
            "clipboardportal://paste?type=file&content=https%3A%2F%2Fexample.com%2Ffile.png",
            "clipboardportal://paste?type=file&content=file%3A%2F%2Fotherhost%2Ffile.png"
        ] {
            do {
                _ = try parse(invalid)
                fatalError("Accepted invalid link: \(invalid)")
            } catch is AppLinkError { }
        }

        var loads = 0
        var ready = false
        let startup = AppStartup {
            loads += 1
            await Task.yield() // Simulate user/settings loading during a cold launch.
            ready = true
        }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask { @MainActor in
                    await startup.waitUntilReady()
                    assert(ready, "A link ran before persisted state was loaded")
                }
            }
        }
        await startup.waitUntilReady()
        assert(loads == 1, "Concurrent links or reopening must not reload persisted state")
        print("App link parsing and concurrent cold-launch tests passed")
    }
}
