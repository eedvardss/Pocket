import Foundation
import XCTest
@testable import PocketCore

final class MacCheckTests: XCTestCase {
    // MARK: Parsing ps

    func testParsesCPUTimes() {
        XCTAssertEqual(MacCheck.parseCPUTime("0:01.64"), 1.64)
        XCTAssertEqual(MacCheck.parseCPUTime("125:03.22") ?? 0, 125 * 60 + 3.22, accuracy: 0.001)
        XCTAssertEqual(MacCheck.parseCPUTime("1:02:03.50") ?? 0, 3600 + 123.5, accuracy: 0.001)
        XCTAssertEqual(MacCheck.parseCPUTime("2-01:02:03") ?? 0, 2 * 86_400 + 3723, accuracy: 0.001)
        XCTAssertNil(MacCheck.parseCPUTime("abc"))
        XCTAssertNil(MacCheck.parseCPUTime("1:2:3:4"))
    }

    func testParsesProcessListWithSpacesInPaths() {
        let text = """
            1     0     0  35120   2:23.72 /sbin/launchd
          812     1   501 412000   0:10.00 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
          bad line
          900   812   501  20480   0:01.00 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)
        """
        let samples = MacCheck.parseProcessList(text)
        XCTAssertEqual(samples.count, 3)
        XCTAssertEqual(samples[1].path, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        XCTAssertEqual(samples[1].memoryBytes, 412000 * 1024)
        XCTAssertEqual(samples[1].uid, 501)
        XCTAssertEqual(samples[2].name, "Google Chrome Helper (Renderer)")
    }

    func testFindsTheOutermostApp() {
        XCTAssertEqual(MacCheck.appBundle(for: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Helper.app/Contents/MacOS/Helper"),
                       "/Applications/Google Chrome.app")
        XCTAssertEqual(MacCheck.appBundle(for: "/Applications/Xcode.app"), "/Applications/Xcode.app")
        XCTAssertNil(MacCheck.appBundle(for: "/usr/libexec/logd"))
    }

    func testRealProcessListIsReadable() throws {
        let samples = try MacCheck.sampleProcesses()
        XCTAssertGreaterThan(samples.count, 20)
        XCTAssertTrue(samples.contains { $0.pid == ProcessInfo.processInfo.processIdentifier })
    }

    // MARK: Grouping

    private func sample(_ pid: Int32, _ path: String, cpu: Double, memoryMB: Int64 = 100) -> MacCheck.ProcessSample {
        MacCheck.ProcessSample(pid: pid, ppid: 1, uid: 501, memoryBytes: memoryMB * 1_048_576, cpuSeconds: cpu, path: path)
    }

    func testGroupsHelpersUnderTheirApp() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/F.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        let before = [sample(10, chrome, cpu: 100), sample(11, helper, cpu: 50), sample(12, helper, cpu: 20), sample(20, "/usr/bin/true", cpu: 1)]
        let after = [sample(10, chrome, cpu: 101), sample(11, helper, cpu: 55), sample(12, helper, cpu: 22), sample(20, "/usr/bin/true", cpu: 1)]
        let groups = MacCheck.culprits(before: before, after: after, seconds: 5)
        let top = try! XCTUnwrap(groups.first)
        XCTAssertEqual(top.name, "Google Chrome")
        XCTAssertEqual(top.kind, .app)
        XCTAssertEqual(top.processCount, 3)
        XCTAssertEqual(top.cpuPercent, (1 + 5 + 2) / 5 * 100, accuracy: 0.01)
        XCTAssertEqual(top.mainPID, 10, "Quit goes to the app's own process, not a helper")
        XCTAssertEqual(top.memoryBytes, 300 * 1_048_576)
    }

    func testMergesSystemServicesAndExplainsThem() {
        let before = [sample(1, "/System/Library/Frameworks/CoreServices.framework/Support/mds_stores", cpu: 10),
                      sample(2, "/System/Library/Frameworks/CoreServices.framework/Support/mdworker_shared", cpu: 0)]
        let after = [sample(1, "/System/Library/Frameworks/CoreServices.framework/Support/mds_stores", cpu: 14),
                     sample(2, "/System/Library/Frameworks/CoreServices.framework/Support/mdworker_shared", cpu: 3)]
        let spotlight = MacCheck.culprits(before: before, after: after, seconds: 5)[0]
        XCTAssertEqual(spotlight.name, "Spotlight")
        XCTAssertEqual(spotlight.kind, .system)
        XCTAssertEqual(spotlight.processCount, 2)
        XCTAssertEqual(spotlight.cpuPercent, 140, accuracy: 0.01)
        XCTAssertTrue(spotlight.isTemporaryWork)
        XCTAssertNotNil(spotlight.explanation)
    }

    func testNewEndedReusedAndExcludedProcesses() {
        let before = [sample(1, "/usr/local/bin/node", cpu: 50), sample(2, "/bin/ended", cpu: 9), sample(3, "/bin/old", cpu: 100),
                      sample(4, "/Applications/Pocket.app/Contents/MacOS/Pocket", cpu: 1)]
        let after = [sample(1, "/usr/local/bin/node", cpu: 52), sample(5, "/usr/local/bin/node", cpu: 1),
                     sample(3, "/bin/reused", cpu: 0.5), sample(4, "/Applications/Pocket.app/Contents/MacOS/Pocket", cpu: 9)]
        let groups = MacCheck.culprits(before: before, after: after, seconds: 2, excluding: [4])
        let node = try! XCTUnwrap(groups.first { $0.name == "Node.js" })
        XCTAssertEqual(node.cpuPercent, 150, accuracy: 0.01, "a process that started mid-sample counts from zero")
        XCTAssertEqual(node.kind, .tool)
        XCTAssertNil(groups.first { $0.name == "ended" }, "ended processes are left out")
        XCTAssertEqual(groups.first { $0.name == "reused" }?.cpuPercent, 0, "a reused pid doesn't inherit the old CPU time")
        XCTAssertNil(groups.first { $0.name == "Pocket" }, "Pocket leaves itself out")
        XCTAssertTrue(MacCheck.culprits(before: before, after: after, seconds: 0).isEmpty)
    }

    // MARK: Verdicts

    private func culprit(_ name: String, cpu: Double, memoryGB: Double = 0.5, temporary: Bool = false,
                         explanation: String? = nil) -> MacCheck.Culprit {
        MacCheck.Culprit(id: name, name: name, kind: temporary ? .system : .app, cpuPercent: cpu,
                         memoryBytes: Int64(memoryGB * 1_073_741_824), processCount: 1, explanation: explanation, isTemporaryWork: temporary)
    }

    private func snapshot(_ culprits: [MacCheck.Culprit], thermal: MacCheck.Thermal = .nominal,
                          pressure: MacCheck.Memory.Pressure = .normal, freeGB: Double = 300,
                          batteryHealth: Int? = 95) -> MacCheck.Snapshot {
        MacCheck.Snapshot(culprits: culprits.sorted { $0.cpuPercent > $1.cpuPercent }, thermal: thermal,
                          memory: MacCheck.Memory(pressure: pressure, totalBytes: 48 << 30, usedBytes: 20 << 30, swapUsedBytes: 0),
                          battery: MacCheck.Battery(percent: 80, charging: false, pluggedIn: false, healthPercent: batteryHealth),
                          disk: MacCheck.Disk(totalBytes: 2_000_000_000_000, availableBytes: Int64(freeGB * 1_000_000_000)),
                          coreCount: 18)
    }

    func testIdleMacIsCalm() {
        let verdict = MacCheck.verdict(for: snapshot([culprit("Safari", cpu: 12), culprit("Music", cpu: 2)]))
        XCTAssertEqual(verdict.tone, .good)
        XCTAssertEqual(verdict.topic, .calm)
        XCTAssertTrue(verdict.headline.contains("Nothing unusual"))
    }

    func testOneHogIsNamed() {
        let verdict = MacCheck.verdict(for: snapshot([culprit("Codex", cpu: 290), culprit("Safari", cpu: 20)]))
        XCTAssertEqual(verdict.tone, .warning)
        XCTAssertEqual(verdict.topic, .cpu)
        XCTAssertEqual(verdict.headline, "Codex is using about \(MacCheck.coresText(2.9)).")
        XCTAssertTrue(verdict.headline.hasSuffix("9 cores."))
    }

    func testHousekeepingIsCalledNormal() {
        let spotlight = culprit("Spotlight", cpu: 220, temporary: true, explanation: "Indexing files so search can find them. It stops by itself.")
        let verdict = MacCheck.verdict(for: snapshot([spotlight]))
        XCTAssertEqual(verdict.tone, .note)
        XCTAssertEqual(verdict.headline, "Spotlight is busy. That’s normal.")
    }

    func testHeatNamesTheWorkerNotTheKernel() {
        let kernel = culprit("macOS (kernel_task)", cpu: 300, temporary: false)
        let verdict = MacCheck.verdict(for: snapshot([kernel, culprit("Godot", cpu: 180)], thermal: .serious))
        XCTAssertEqual(verdict.topic, .heat)
        XCTAssertTrue(verdict.headline.contains("Godot"), verdict.headline)

        let coolingOnly = MacCheck.verdict(for: snapshot([kernel], thermal: .critical))
        XCTAssertEqual(coolingOnly.headline, "Your Mac is running hot.")
        XCTAssertTrue(coolingOnly.detail.contains("cool off"))
    }

    func testMemoryDiskAndBatteryRules() {
        let memory = MacCheck.verdict(for: snapshot([culprit("Xcode", cpu: 30, memoryGB: 9), culprit("Safari", cpu: 10, memoryGB: 3)],
                                                    pressure: .critical))
        XCTAssertEqual(memory.topic, .memory)
        XCTAssertTrue(memory.detail.contains("Xcode"))

        let disk = MacCheck.verdict(for: snapshot([culprit("Safari", cpu: 5)], freeGB: 9))
        XCTAssertEqual(disk.topic, .disk)
        XCTAssertTrue(disk.headline.contains("almost full"))

        let battery = MacCheck.verdict(for: snapshot([culprit("Safari", cpu: 5)], batteryHealth: 72))
        XCTAssertEqual(battery.topic, .battery)
        XCTAssertTrue(battery.headline.contains("72%"))
    }

    func testCoresText() {
        XCTAssertEqual(MacCheck.coresText(0.5), "half a core")
        XCTAssertEqual(MacCheck.coresText(1.0), "1 core")
        XCTAssertEqual(MacCheck.coresText(2.0), "2 cores")
        XCTAssertEqual(MacCheck.coresText(2.43), 2.4.formatted(.number.precision(.fractionLength(1))) + " cores")
    }

    func testMemoryPressureLevels() {
        XCTAssertEqual(MacCheck.Memory.Pressure(sysctlLevel: 1), .normal)
        XCTAssertEqual(MacCheck.Memory.Pressure(sysctlLevel: 2), .warning)
        XCTAssertEqual(MacCheck.Memory.Pressure(sysctlLevel: 4), .critical)
        let live = MacCheck.readMemory()
        XCTAssertGreaterThan(live.totalBytes, 0)
        XCTAssertLessThanOrEqual(live.usedBytes, live.totalBytes)
    }

    // MARK: Battery

    func testBatteryHealthFromRegistry() {
        let source: [String: Any] = ["Current Capacity": 46, "Max Capacity": 100, "Power Source State": "Battery Power",
                                     "Is Charging": false, "Time to Empty": 96]
        let appleSilicon: [String: Any] = ["CycleCount": 202, "BatteryData": ["DesignCapacity": 6249, "NominalChargeCapacity": 5805]]
        let battery = MacCheck.battery(powerSource: source, registry: appleSilicon)
        XCTAssertEqual(battery.percent, 46)
        XCTAssertEqual(battery.healthPercent, 93)
        XCTAssertEqual(battery.cycleCount, 202)
        XCTAssertEqual(battery.minutesRemaining, 96)
        XCTAssertFalse(battery.pluggedIn)

        let plugged = MacCheck.battery(powerSource: ["Current Capacity": 100, "Max Capacity": 100, "Power Source State": "AC Power",
                                                     "Is Charging": true, "Time to Empty": 0], registry: [:])
        XCTAssertTrue(plugged.pluggedIn)
        XCTAssertTrue(plugged.charging)
        XCTAssertNil(plugged.minutesRemaining, "no time left is shown while plugged in")
        XCTAssertNil(plugged.healthPercent)
    }

    // MARK: Startup items

    func testStartupItems() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-startup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let inApp: [String: Any] = ["Label": "com.example.helper",
                                    "ProgramArguments": ["/Applications/Example.app/Contents/Library/LoginItems/Helper.app/Contents/MacOS/Helper"],
                                    "RunAtLoad": true]
        let plain: [String: Any] = ["Label": "com.google.keystone.agent", "Program": "/Users/me/Library/Google/keystone", "Disabled": true]
        try PropertyListSerialization.data(fromPropertyList: inApp, format: .xml, options: 0).write(to: folder.appendingPathComponent("a.plist"))
        try PropertyListSerialization.data(fromPropertyList: plain, format: .xml, options: 0).write(to: folder.appendingPathComponent("b.plist"))
        try Data("not a plist".utf8).write(to: folder.appendingPathComponent("c.plist"))

        let items = MacCheck.readStartupItems(folders: [(folder, .user)])
        XCTAssertEqual(items.map(\.name), ["Example", "Google Keystone Agent"])
        XCTAssertTrue(items[0].runsAtLoad)
        XCTAssertTrue(items[1].disabled)
        XCTAssertEqual(items[0].scope, .user)
    }

    // MARK: Find big stuff

    func testMeasuresFoldersAndReportsNoAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-space-\(UUID().uuidString)")
        let big = root.appendingPathComponent("big"), small = root.appendingPathComponent("small"), locked = root.appendingPathComponent("locked")
        for folder in [big, small, locked] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        try Data(count: 3_000_000).write(to: big.appendingPathComponent("a.bin"))
        try FileManager.default.createDirectory(at: big.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(count: 1_000_000).write(to: big.appendingPathComponent("nested/b.bin"))
        try Data(count: 10_000).write(to: small.appendingPathComponent("c.bin"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let items = await MacCheck.measure([
            MacCheck.SpaceLocation(name: "Small", url: small),
            MacCheck.SpaceLocation(name: "Big", url: big, note: "hint"),
            MacCheck.SpaceLocation(name: "Locked", url: locked),
        ])
        XCTAssertEqual(items.map(\.name), ["Big", "Small", "Locked"], "biggest first")
        XCTAssertGreaterThanOrEqual(items[0].bytes, 4_000_000)
        XCTAssertEqual(items[0].status, .measured)
        XCTAssertEqual(items[0].note, "hint")
        XCTAssertEqual(items[2].status, .noAccess)
    }

    func testSpaceLocationsSkipFoldersThatNeedPermission() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["Desktop", "Documents", "Downloads", "Library/Caches", "Projects", ".npm"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let names = MacCheck.spaceLocations(home: home).map(\.name)
        XCTAssertTrue(names.contains("Projects"))
        XCTAssertTrue(names.contains("App caches"))
        XCTAssertTrue(names.contains("npm cache"))
        XCTAssertFalse(names.contains("Desktop"))
        XCTAssertFalse(names.contains("Downloads"))
        XCTAssertFalse(names.contains("Library"))
        XCTAssertFalse(names.contains("Xcode build files"), "missing places aren't listed")
        XCTAssertFalse(MacCheck.spaceLocations(home: home, includeHomeFolders: false).map(\.name).contains("Projects"))
        XCTAssertEqual(MacCheck.spaceLocations(home: home).first { $0.name == "App caches" }?.skipsAppleFolders, true)
    }

    func testSkipsApplesOwnFoldersWhenAsked() throws {
        let caches = FileManager.default.temporaryDirectory.appendingPathComponent("pocket-caches-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: caches) }
        for name in ["com.apple.Music", "com.example.app"] {
            try FileManager.default.createDirectory(at: caches.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data(count: 1_000_000).write(to: caches.appendingPathComponent(name).appendingPathComponent("data"))
        }
        let all = MacCheck.folderSize(caches, timeLimit: 5).0
        let skipping = MacCheck.folderSize(caches, timeLimit: 5, skipsAppleFolders: true).0
        XCTAssertGreaterThanOrEqual(all, 2_000_000)
        XCTAssertLessThan(skipping, 1_500_000)
        XCTAssertGreaterThanOrEqual(skipping, 1_000_000)
    }
}
