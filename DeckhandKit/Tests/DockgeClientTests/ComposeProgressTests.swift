import Testing
@testable import DockgeClient

/// Fixtures follow docker compose v2's TTY output as Dockge's PTY delivers it: each redraw
/// moves the cursor up over the previous block (ESC[nA ESC[0G) and rewrites it, lines are
/// padded to the terminal width with the elapsed time at the end, and the cursor is hidden
/// while drawing.
@Suite struct ComposeProgressTests {
    static let esc = "\u{1B}"

    /// Renders frames the way compose's TTY writer does.
    static func tty(_ frames: [[String]]) -> String {
        var output = ""
        var previous = 0
        for frame in frames {
            output += "\(esc)[?25l"
            if previous > 0 { output += "\(esc)[\(previous)A\(esc)[0G" }
            for line in frame {
                let padded = line.count < 70 ? line + String(repeating: " ", count: 70 - line.count) + "0.4s " : line
                output += "\(esc)[2K" + padded + "\r\n"
            }
            previous = frame.count
            output += "\(esc)[?25h"
        }
        return output
    }

    func track(_ plan: ComposeProgress.Plan, _ chunks: String...) -> ComposeProgressTracker {
        var tracker = ComposeProgressTracker(plan: plan)
        for chunk in chunks { tracker.feed(chunk) }
        return tracker
    }

    // MARK: Pull

    static let pullStart = [
        "[+] Pulling 0/4",
        " ⠋ redis Pulling",
        " ⠋ database Pulling",
        " ⠋ immich-machine-learning Pulling",
        " ⠋ immich-server Pulling",
    ]

    static let pullDownloading = [
        "[+] Pulling 2/4",
        " ✔ redis Pulled",
        " ✔ database Pulled",
        " ⠙ immich-machine-learning [⣿⣿⣄⠀⠀⠀] 120.5MB/400MB Pulling",
        "   ✔ 2d429b9e73a6 Already exists",
        "   ⠙ 1a2b3c4d5e6f Downloading [=====>                   ]  100MB/200MB",
        "   ⠙ 9abc12345678 Downloading [=>                       ]  20.5MB/200MB",
        " ⠙ immich-server Pulling",
    ]

    static let pullExtracting = [
        "[+] Pulling 3/4",
        " ✔ redis Pulled",
        " ✔ database Pulled",
        " ⠹ immich-machine-learning Pulling",
        "   ✔ 2d429b9e73a6 Already exists",
        "   ⠹ 1a2b3c4d5e6f Extracting [=============>           ]  100MB/200MB",
        "   ✔ 9abc12345678 Pull complete",
        " ✔ immich-server Pulled",
    ]

    static let pullDone = [
        "[+] Pulling 4/4",
        " ✔ redis Pulled",
        " ✔ database Pulled",
        " ✔ immich-machine-learning Pulled",
        "   ✔ 2d429b9e73a6 Already exists",
        "   ✔ 1a2b3c4d5e6f Pull complete",
        "   ✔ 9abc12345678 Pull complete",
        " ✔ immich-server Pulled",
    ]

    @Test func nothingYet() {
        let tracker = track(.pull, "$ docker compose pull\r\n")
        #expect(tracker.progress == ComposeProgress())
    }

    @Test func pullStarting() {
        let progress = track(.pull, Self.tty([Self.pullStart])).progress
        #expect(progress.phase == .pulling)
        #expect(progress.completed == 0)
        #expect(progress.total == 4)
        #expect(progress.fraction == 0)
    }

    @Test func pullDownloadingLayers() {
        let progress = track(.pull, Self.tty([Self.pullStart, Self.pullDownloading])).progress
        #expect(progress.phase == .downloading)
        #expect(progress.completed == 2)
        #expect(progress.total == 4)
        // Layers: 1 (exists), 0.5, 0.1025 of their download.
        let download = try! #require(progress.downloadFraction)
        #expect(abs(download - (1 + 0.5 + 0.1025) / 3) < 0.001)
        // Two images done, the third partly downloaded, the fourth not started.
        #expect(progress.fraction > 0.5 && progress.fraction < 0.75)
    }

    @Test func pullExtracting() {
        let progress = track(.pull, Self.tty([Self.pullStart, Self.pullDownloading, Self.pullExtracting])).progress
        #expect(progress.phase == .extracting)
        #expect(progress.completed == 3)
        #expect(progress.fraction > 0.75 && progress.fraction < 1)
    }

    @Test func pullFinished() {
        let tracker = track(.pull, Self.tty([Self.pullStart, Self.pullDownloading, Self.pullExtracting, Self.pullDone]))
        #expect(tracker.progress.phase == .pulling)
        #expect(tracker.progress.completed == 4)
        #expect(tracker.progress.fraction == 1)
        // The rendered text holds only the final state of the redrawn block.
        #expect(tracker.screen.lines.count == Self.pullDone.count)
        #expect(tracker.screen.lines.first?.hasPrefix("[+] Pulling 4/4") == true)
    }

    @Test func splitAcrossArbitraryChunks() {
        let output = Self.tty([Self.pullStart, Self.pullDownloading])
        var tracker = ComposeProgressTracker(plan: .pull)
        var index = output.startIndex
        while index < output.endIndex {
            let end = output.index(index, offsetBy: 7, limitedBy: output.endIndex) ?? output.endIndex
            tracker.feed(String(output[index..<end]))
            index = end
        }
        let whole = track(.pull, output).progress
        #expect(tracker.progress == whole, "\(tracker.progress) vs \(whole)")
    }

    @Test func imagesAlreadyUpToDate() {
        let progress = track(.pull, Self.tty([[
            "[+] Pulling 2/2",
            " ✔ web Skipped - Image is already being pulled by worker",
            " ✔ worker Pulled",
        ]])).progress
        #expect(progress.completed == 2)
        #expect(progress.fraction == 1)
    }

    // MARK: Update (pull, then up)

    static let upRecreating = [
        "[+] Running 1/5",
        " ✔ Network immich_default                    Created",
        " ⠿ Container immich_redis                    Recreate",
        " ⠿ Container immich_postgres                 Recreate",
        " ⠿ Container immich_machine_learning         Recreate",
        " ⠿ Container immich_server                   Recreate",
    ]

    static let upStarting = [
        "[+] Running 3/5",
        " ✔ Network immich_default                    Created",
        " ✔ Container immich_redis                    Started",
        " ✔ Container immich_postgres                 Started",
        " ⠿ Container immich_machine_learning         Starting",
        " ⠿ Container immich_server                   Recreated",
    ]

    static let upDone = [
        "[+] Running 5/5",
        " ✔ Network immich_default                    Created",
        " ✔ Container immich_redis                    Started",
        " ✔ Container immich_postgres                 Started",
        " ✔ Container immich_machine_learning         Started",
        " ✔ Container immich_server                   Started",
    ]

    @Test func updateWeightsPullHeavily() {
        let pulled = track(.pullThenApply, Self.tty([Self.pullDone]))
        #expect(abs(pulled.progress.fraction - 0.8) < 0.001)

        let recreating = track(.pullThenApply, Self.tty([Self.pullDone]), Self.tty([Self.upRecreating]))
        #expect(recreating.progress.phase == .recreating)
        #expect(recreating.progress.containers == 4)
        #expect(abs(recreating.progress.fraction - (0.8 + 0.2 * 1 / 5)) < 0.001)

        let starting = track(.pullThenApply, Self.tty([Self.pullDone]), Self.tty([Self.upRecreating, Self.upStarting]))
        #expect(starting.progress.phase == .starting)
        #expect(starting.progress.completed == 3)

        let done = track(.pullThenApply, Self.tty([Self.pullDone]), Self.tty([Self.upRecreating, Self.upStarting, Self.upDone]))
        #expect(done.progress.fraction == 1)
        #expect(done.progress.containers == 4)
    }

    @Test func updateOfStoppedStackOnlyPulls() {
        let progress = track(.pull, Self.tty([Self.pullStart, Self.pullDone])).progress
        #expect(progress.fraction == 1)
    }

    // MARK: Single commands

    @Test func stop() {
        let progress = track(.apply, Self.tty([[
            "[+] Stopping 1/2",
            " ✔ Container web-1   Stopped",
            " ⠋ Container db-1    Stopping",
        ]])).progress
        #expect(progress.phase == .stopping)
        #expect(progress.completed == 1)
        #expect(progress.total == 2)
        #expect(progress.fraction == 0.5)
    }

    @Test func restart() {
        let progress = track(.apply, Self.tty([
            ["[+] Restarting 0/1", " ⠋ Container jellyfin  Restarting"],
            ["[+] Restarting 1/1", " ✔ Container jellyfin  Started"],
        ])).progress
        #expect(progress.phase == .starting)
        #expect(progress.fraction == 1)
    }

    @Test func restartInProgress() {
        let progress = track(.apply, Self.tty([["[+] Restarting 0/1", " ⠋ Container jellyfin  Restarting"]])).progress
        #expect(progress.phase == .restarting)
        #expect(progress.fraction == 0)
    }

    @Test func down() {
        let progress = track(.apply, Self.tty([[
            "[+] Running 2/3",
            " ✔ Container paperless-webserver-1  Removed",
            " ✔ Container paperless-broker-1     Removed",
            " ⠋ Network paperless_default        Removing",
        ]])).progress
        #expect(progress.phase == .removing)
        #expect(progress.containers == 2)
        #expect(abs(progress.fraction - 2.0 / 3) < 0.001)
    }

    @Test func deployThatPullsFirstSharesTheBar() {
        let pulling = track(.apply, Self.tty([["[+] Pulling 1/2", " ✔ web Pulled", " ⠋ db Pulling"]])).progress
        #expect(pulling.phase == .pulling)
        #expect(pulling.fraction == 0.25)

        let starting = track(.apply,
                             Self.tty([["[+] Pulling 2/2", " ✔ web Pulled", " ✔ db Pulled"]]),
                             Self.tty([["[+] Running 1/3", " ✔ Network app_default  Created", " ⠋ Container app-web-1  Creating", " ⠋ Container app-db-1  Creating"]])).progress
        #expect(starting.phase == .creating)
        #expect(abs(starting.fraction - (0.5 + 0.5 / 3)) < 0.001)
    }

    // MARK: Plain progress (no TTY)

    @Test func plainOutput() {
        let output = """
        redis Pulling\r
        redis Pulled\r
         Container immich_redis  Recreate\r
         Container immich_redis  Recreated\r
         Container immich_redis  Starting\r

        """
        let progress = track(.pullThenApply, output).progress
        #expect(progress.phase == .starting)
        #expect(progress.containers == 1)
        #expect(abs(progress.fraction - 0.8) < 0.001)
    }

    @Test func ignoresErrorsAndCommandEcho() {
        let progress = track(.apply, "$ docker compose up -d --remove-orphans\r\nError response from daemon: simulated failure\r\n").progress
        #expect(progress.phase == .waiting)
    }

    @Test func waitsForTheEndOfARedraw() {
        var tracker = ComposeProgressTracker(plan: .pull)
        tracker.feed(Self.tty([Self.pullStart]))
        // Halfway through the next frame: header and two lines rewritten, the rest still old.
        tracker.feed("\(Self.esc)[?25l\(Self.esc)[5A\(Self.esc)[0G[+] Pulling 2/4\r\n ✔ redis Pulled\r\n ✔ database Pulled\r\n")
        #expect(tracker.progress.completed == 0)
        tracker.feed(" ⠙ immich-machine-learning Pulling\r\n ⠙ immich-server Pulling\r\n\(Self.esc)[?2")
        tracker.feed("5h")
        #expect(tracker.progress.completed == 2)
    }

    @Test func neverGoesBackwards() {
        var tracker = ComposeProgressTracker(plan: .pull)
        tracker.feed(Self.tty([["[+] Pulling 1/2", " ✔ web Pulled", " ⠋ db Pulling"]]))
        let before = tracker.progress.fraction
        // Compose discovers another image: the total grows.
        tracker.feed("\(Self.esc)[3A\(Self.esc)[0G" + Self.tty([["[+] Pulling 1/3", " ✔ web Pulled", " ⠋ db Pulling", " ⠋ cache Pulling"]]))
        #expect(tracker.progress.total == 3)
        #expect(tracker.progress.fraction >= before)
    }

    // MARK: Line parsing

    @Test func parsesLines() {
        #expect(ComposeOutput.header("[+] Pulling 2/4")?.total == 4)
        #expect(ComposeOutput.header("[+] Building 0.0s (0/0)")?.verb == "Building")
        let layer = ComposeOutput.entry("   ⠋ 1a2b3c4d5e6f Downloading [==>    ]  10.5MB/40MB   2.1s ")
        #expect(layer?.kind == "Layer")
        #expect(layer?.entry.status == "Downloading")
        #expect(layer?.entry.bytes?.current == 10_500_000)
        let container = ComposeOutput.entry(" ✔ Container immich-redis-1  Started   1.2s ")
        #expect(container?.kind == "Container")
        #expect(container?.entry.name == "immich-redis-1")
        #expect(container?.entry.status == "Started")
        #expect(ComposeOutput.entry("hello") == nil)
    }
}
