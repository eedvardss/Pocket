import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Mac Check: a read-only look at why the Mac is hot, slow or noisy.
///
/// Two process samples a few seconds apart give each program's real CPU use over that
/// window; helpers are grouped under the app they belong to, and a few rules turn the
/// numbers into one plain sentence. Nothing here changes the system or leaves the Mac.
public enum MacCheck {
    // MARK: - Processes

    /// One line of `ps`: a process and its total CPU time so far.
    public struct ProcessSample: Equatable, Sendable {
        public var pid: Int32
        public var ppid: Int32
        public var uid: UInt32
        /// Resident memory in bytes.
        public var memoryBytes: Int64
        /// User plus system CPU time since the process started, in seconds.
        public var cpuSeconds: Double
        /// Full path of the executable.
        public var path: String

        public init(pid: Int32, ppid: Int32, uid: UInt32, memoryBytes: Int64, cpuSeconds: Double, path: String) {
            self.pid = pid
            self.ppid = ppid
            self.uid = uid
            self.memoryBytes = memoryBytes
            self.cpuSeconds = cpuSeconds
            self.path = path
        }

        public var name: String { (path as NSString).lastPathComponent }
    }

    /// The `ps` arguments `parseProcessList` expects. `comm` comes last because paths contain spaces.
    public static let psArguments = ["-axo", "pid=,ppid=,uid=,rss=,time=,comm="]

    /// Lists every process (all users) with `/bin/ps`, which reads CPU time without special rights.
    public static func sampleProcesses() throws -> [ProcessSample] {
        let output = try Subprocess.run(URL(fileURLWithPath: "/bin/ps"), psArguments)
        guard output.status == 0 else { throw PocketError("Couldn’t list running programs.") }
        return parseProcessList(output.stdout)
    }

    public static func parseProcessList(_ text: String) -> [ProcessSample] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard fields.count == 6,
                  let pid = Int32(fields[0]), let ppid = Int32(fields[1]), let uid = UInt32(fields[2]),
                  let rssKB = Int64(fields[3]), let cpu = parseCPUTime(String(fields[4])) else { return nil }
            let path = String(fields[5]).trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return nil }
            return ProcessSample(pid: pid, ppid: ppid, uid: uid, memoryBytes: rssKB * 1024, cpuSeconds: cpu, path: path)
        }
    }

    /// Reads `ps` CPU times: "0:01.64", "125:03.22", "1:02:03.50" or "2-01:02:03".
    public static func parseCPUTime(_ text: String) -> Double? {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        var days = 0.0
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            seconds = seconds * 60 + value
        }
        return days * 86_400 + seconds
    }

    // MARK: - Grouping

    /// A program as people know it: an app with all its helpers, or a named system service.
    public struct Culprit: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A program from an app bundle.
            case app
            /// Part of macOS.
            case system
            /// A command-line program (compilers, Node, Python…).
            case tool
        }

        /// Stable grouping key: the app's bundle path, or the service name.
        public var id: String
        public var name: String
        public var kind: Kind
        /// The `.app` bundle, when there is one.
        public var bundlePath: String?
        /// Share of one CPU core over the sample: 100 means one core fully busy.
        public var cpuPercent: Double
        public var memoryBytes: Int64
        public var processCount: Int
        /// The process to ask to quit: the one at the bundle's own executable, if running.
        public var mainPID: Int32?
        /// What this is and whether it's normal, for things people don't recognise.
        public var explanation: String?
        /// True for housekeeping that finishes by itself (indexing, backups, photo analysis).
        public var isTemporaryWork: Bool

        public init(id: String, name: String, kind: Kind, bundlePath: String? = nil, cpuPercent: Double, memoryBytes: Int64,
                    processCount: Int, mainPID: Int32? = nil, explanation: String? = nil, isTemporaryWork: Bool = false) {
            self.id = id
            self.name = name
            self.kind = kind
            self.bundlePath = bundlePath
            self.cpuPercent = cpuPercent
            self.memoryBytes = memoryBytes
            self.processCount = processCount
            self.mainPID = mainPID
            self.explanation = explanation
            self.isTemporaryWork = isTemporaryWork
        }

        /// Busy cores, e.g. 2.4.
        public var cores: Double { cpuPercent / 100 }
    }

    /// Things people see in Activity Monitor and don't recognise, by executable name.
    public struct KnownService: Sendable {
        public var name: String
        public var explanation: String
        public var temporary: Bool
    }

    public static let knownServices: [String: KnownService] = {
        let spotlight = KnownService(name: "Spotlight", explanation: "Indexing files so search can find them. It stops by itself.", temporary: true)
        let timeMachine = KnownService(name: "Time Machine", explanation: "Backing up. It stops when the backup is done.", temporary: true)
        let photos = KnownService(name: "Photos analysis", explanation: "Recognising faces and objects in your photos. It pauses when you’re busy.", temporary: true)
        let update = KnownService(name: "Software Update", explanation: "Checking for or preparing a macOS update.", temporary: true)
        let iCloud = KnownService(name: "iCloud sync", explanation: "Uploading or downloading iCloud Drive and Photos.", temporary: true)
        let security = KnownService(name: "Security scan", explanation: "macOS checking apps and downloads for malware.", temporary: true)
        var map: [String: KnownService] = [
            "kernel_task": KnownService(name: "macOS (kernel_task)",
                                        explanation: "macOS itself. When it’s high, it’s usually slowing other work down to keep the Mac cool.", temporary: false),
            "WindowServer": KnownService(name: "WindowServer", explanation: "Draws everything on screen. Busy with many windows, displays or animations.", temporary: false),
            "com.apple.Virtualization.VirtualMachine": KnownService(name: "Virtual machine",
                                                                   explanation: "A virtual machine, often Docker or a Linux VM.", temporary: false),
            "com.apple.WebKit.WebContent": KnownService(name: "Web pages",
                                                       explanation: "Open web pages in Safari or apps that show web content.", temporary: false),
            "coreaudiod": KnownService(name: "Audio", explanation: "Plays and records sound.", temporary: false),
            "logd": KnownService(name: "System log", explanation: "Writes the system log. High when some app logs a lot.", temporary: false),
            "replayd": KnownService(name: "Screen recording", explanation: "macOS recording or sharing the screen.", temporary: true),
            "ReportCrash": KnownService(name: "Crash reporter", explanation: "Writing a crash report after an app crashed.", temporary: true),
        ]
        for name in ["mds", "mds_stores", "mdworker", "mdworker_shared", "mdbulkimport", "mdsync", "corespotlightd", "Spotlight"] { map[name] = spotlight }
        for name in ["backupd", "backupd-helper"] { map[name] = timeMachine }
        for name in ["photoanalysisd", "mediaanalysisd", "photolibraryd"] { map[name] = photos }
        for name in ["softwareupdated", "suhelperd", "com.apple.MobileSoftwareUpdate.UpdateBrainService"] { map[name] = update }
        for name in ["bird", "cloudd", "fileproviderd", "cloudphotod"] { map[name] = iCloud }
        for name in ["XProtect", "XprotectService", "XProtectPluginService", "syspolicyd"] { map[name] = security }
        return map
    }()

    /// Command-line programs worth naming plainly.
    static let knownTools: [String: String] = [
        "node": "Node.js", "bun": "Bun", "deno": "Deno", "python3": "Python", "python": "Python", "ruby": "Ruby", "java": "Java",
        "swift-frontend": "Swift compiler", "swift-build": "Swift build", "clang": "C compiler", "ld": "Linker", "cargo": "Cargo",
        "rustc": "Rust compiler", "go": "Go", "ffmpeg": "FFmpeg", "git": "Git", "docker": "Docker", "codex": "Codex", "claude": "Claude Code",
    ]

    /// The outermost `.app` in a path, e.g. ".../Google Chrome.app" for one of Chrome's helper apps.
    public static func appBundle(for path: String) -> String? {
        if let range = path.range(of: ".app/") {
            return String(path[..<path.index(range.lowerBound, offsetBy: 4)])
        }
        return path.hasSuffix(".app") ? path : nil
    }

    /// Parts of macOS itself. Apps in /System/Applications (Notes, Music) and Safari's cryptex are ordinary apps.
    static func isSystemPath(_ path: String) -> Bool {
        path.hasPrefix("/System/Library/") || path.hasPrefix("/Library/Apple/") || path.hasPrefix("/System/iOSSupport/")
    }

    /// Joins two samples taken `seconds` apart into per-program CPU and memory use.
    /// Processes that started during the window count from zero; ones that ended are left out.
    public static func culprits(before: [ProcessSample], after: [ProcessSample], seconds: Double,
                                excluding excluded: Set<Int32> = []) -> [Culprit] {
        guard seconds > 0 else { return [] }
        var earlier: [Int32: ProcessSample] = [:]
        for sample in before { earlier[sample.pid] = sample }

        var groups: [String: Culprit] = [:]
        for sample in after where !excluded.contains(sample.pid) {
            var used = sample.cpuSeconds
            if let previous = earlier[sample.pid], previous.path == sample.path {
                used -= previous.cpuSeconds
            } else if earlier[sample.pid] != nil {
                // The pid was reused by a different program.
                used = 0
            }
            let cpu = max(0, used) / seconds * 100

            let key: String, name: String, kind: Culprit.Kind
            var bundle: String?, explanation: String?, temporary = false
            if let known = knownServices[sample.name] {
                key = "service:" + known.name
                name = known.name
                kind = .system
                explanation = known.explanation
                temporary = known.temporary
            } else if let app = appBundle(for: sample.path) {
                key = app
                bundle = app
                name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
                kind = isSystemPath(app) ? .system : .app
            } else if let tool = knownTools[sample.name] {
                key = "tool:" + tool
                name = tool
                kind = .tool
            } else {
                key = "process:" + sample.name
                name = sample.name
                kind = isSystemPath(sample.path) || sample.path.hasPrefix("/usr/") || sample.path.hasPrefix("/sbin/") ? .system : .tool
            }

            var group = groups[key] ?? Culprit(id: key, name: name, kind: kind, bundlePath: bundle, cpuPercent: 0, memoryBytes: 0,
                                               processCount: 0, explanation: explanation, isTemporaryWork: temporary)
            group.cpuPercent += cpu
            group.memoryBytes += sample.memoryBytes
            group.processCount += 1
            if let bundle, group.mainPID == nil, sample.path.hasPrefix(bundle + "/Contents/MacOS/") {
                group.mainPID = sample.pid
            }
            groups[key] = group
        }
        return groups.values.sorted {
            $0.cpuPercent != $1.cpuPercent ? $0.cpuPercent > $1.cpuPercent : $0.memoryBytes > $1.memoryBytes
        }
    }

    // MARK: - Heat, memory, battery, disk

    public enum Thermal: Int, Comparable, Sendable {
        case nominal, fair, serious, critical

        public init(_ state: ProcessInfo.ThermalState) {
            switch state {
            case .nominal: self = .nominal
            case .fair: self = .fair
            case .serious: self = .serious
            case .critical: self = .critical
            @unknown default: self = .fair
            }
        }

        public static func < (a: Thermal, b: Thermal) -> Bool { a.rawValue < b.rawValue }

        public var description: String {
            switch self {
            case .nominal: "Cool"
            case .fair: "Warm"
            case .serious: "Hot, slowing down to cool off"
            case .critical: "Very hot"
            }
        }
    }

    public struct Memory: Equatable, Sendable {
        public enum Pressure: Int, Comparable, Sendable {
            case normal, warning, critical

            /// From `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
            public init(sysctlLevel: Int) {
                switch sysctlLevel {
                case 4...: self = .critical
                case 2, 3: self = .warning
                default: self = .normal
                }
            }

            public static func < (a: Pressure, b: Pressure) -> Bool { a.rawValue < b.rawValue }
        }

        public var pressure: Pressure
        public var totalBytes: Int64
        public var usedBytes: Int64
        public var swapUsedBytes: Int64

        public init(pressure: Pressure, totalBytes: Int64, usedBytes: Int64, swapUsedBytes: Int64) {
            self.pressure = pressure
            self.totalBytes = totalBytes
            self.usedBytes = usedBytes
            self.swapUsedBytes = swapUsedBytes
        }
    }

    public struct Battery: Equatable, Sendable {
        public var percent: Int
        public var charging: Bool
        public var pluggedIn: Bool
        /// Minutes left on battery, when macOS has an estimate.
        public var minutesRemaining: Int?
        public var cycleCount: Int?
        /// Today's full charge as a share of the original, 0…100.
        public var healthPercent: Int?

        public init(percent: Int, charging: Bool, pluggedIn: Bool, minutesRemaining: Int? = nil, cycleCount: Int? = nil, healthPercent: Int? = nil) {
            self.percent = percent
            self.charging = charging
            self.pluggedIn = pluggedIn
            self.minutesRemaining = minutesRemaining
            self.cycleCount = cycleCount
            self.healthPercent = healthPercent
        }
    }

    public struct Disk: Equatable, Sendable {
        public var totalBytes: Int64
        public var availableBytes: Int64

        public init(totalBytes: Int64, availableBytes: Int64) {
            self.totalBytes = totalBytes
            self.availableBytes = availableBytes
        }

        public var freeFraction: Double { totalBytes > 0 ? Double(availableBytes) / Double(totalBytes) : 1 }
    }

    public static func readMemory() -> Memory {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var used: Int64 = 0
        if status == KERN_SUCCESS {
            let page = Int64(vm_kernel_page_size)
            // As Activity Monitor counts "Memory Used": app memory + wired + compressed.
            let app = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
            used = (max(0, app) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * page
        }
        return Memory(pressure: .init(sysctlLevel: Int(level)), totalBytes: total, usedBytes: min(used, total),
                      swapUsedBytes: Int64(swap.xsu_used))
    }

    public static func readDisk(at url: URL = URL(fileURLWithPath: "/")) -> Disk? {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return Disk(totalBytes: Int64(total), availableBytes: available)
    }

    /// The battery, or nil on Macs without one.
    public static func readBattery() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        var details: [String: Any]?
        for source in list {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
               description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType {
                details = description
            }
        }
        guard let details else { return nil }

        var registry: [String: Any] = [:]
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dictionary = properties?.takeRetainedValue() as? [String: Any] {
                registry = dictionary
            }
            IOObjectRelease(service)
        }
        return battery(powerSource: details, registry: registry)
    }

    /// Builds the battery summary from the power-source description and the AppleSmartBattery registry entry.
    public static func battery(powerSource: [String: Any], registry: [String: Any]) -> Battery {
        func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }
        let current = int(powerSource[kIOPSCurrentCapacityKey]) ?? 0
        let maximum = max(1, int(powerSource[kIOPSMaxCapacityKey]) ?? 100)
        let pluggedIn = powerSource[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let charging = powerSource[kIOPSIsChargingKey] as? Bool ?? false
        var minutes = int(powerSource[kIOPSTimeToEmptyKey])
        if pluggedIn || (minutes ?? -1) <= 0 { minutes = nil }

        // Apple silicon keeps the capacities in BatteryData; older Macs at the top level.
        let data = registry["BatteryData"] as? [String: Any] ?? [:]
        let design = int(data["DesignCapacity"]) ?? int(registry["DesignCapacity"])
        let full = int(data["NominalChargeCapacity"]) ?? int(registry["NominalChargeCapacity"])
            ?? int(registry["AppleRawMaxCapacity"]) ?? int(data["FullChargeCapacity"])
        var health: Int?
        if let design, design > 0, let full, full > 0 {
            health = min(100, Int((Double(full) / Double(design) * 100).rounded()))
        }
        return Battery(percent: Int((Double(current) / Double(maximum) * 100).rounded()), charging: charging, pluggedIn: pluggedIn,
                       minutesRemaining: minutes, cycleCount: int(registry["CycleCount"]), healthPercent: health)
    }

    // MARK: - The answer

    public struct Snapshot: Sendable {
        public var culprits: [Culprit]
        public var thermal: Thermal
        public var memory: Memory
        public var battery: Battery?
        public var disk: Disk?
        public var coreCount: Int
        public var date: Date

        public init(culprits: [Culprit], thermal: Thermal, memory: Memory, battery: Battery?, disk: Disk?, coreCount: Int, date: Date = Date()) {
            self.culprits = culprits
            self.thermal = thermal
            self.memory = memory
            self.battery = battery
            self.disk = disk
            self.coreCount = coreCount
            self.date = date
        }

        /// The busiest few, leaving out the near-idle.
        public var topCulprits: [Culprit] {
            Array(culprits.filter { $0.cpuPercent >= 5 }.prefix(3))
        }

        /// The biggest users of memory.
        public var memoryHogs: [Culprit] {
            Array(culprits.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(3))
        }
    }

    public struct Verdict: Equatable, Sendable {
        public enum Tone: Equatable, Sendable { case good, note, warning }

        public var tone: Tone
        public var headline: String
        public var detail: String
        /// Which part of the Mac the verdict is about, for the icon.
        public var topic: Topic

        public enum Topic: Equatable, Sendable { case calm, heat, cpu, memory, disk, battery }
    }

    /// Thresholds, in share of one core.
    static let busyPercent = 80.0
    static let heavyPercent = 150.0

    /// One plain sentence about the most important thing right now.
    public static func verdict(for snapshot: Snapshot) -> Verdict {
        let top = snapshot.culprits.first
        let topIsKernel = top?.name == "macOS (kernel_task)"
        // The busiest thing that isn't macOS cooling itself.
        let worker = snapshot.culprits.first { $0.name != "macOS (kernel_task)" }

        if snapshot.thermal >= .serious {
            if let worker, worker.cpuPercent >= busyPercent {
                return Verdict(tone: .warning, headline: "Your Mac is running hot because \(worker.name) is working hard.",
                               detail: "\(worker.name) is using about \(coresText(worker.cores)). macOS is slowing things down to cool off.",
                               topic: .heat)
            }
            return Verdict(tone: .warning, headline: "Your Mac is running hot.",
                           detail: topIsKernel ? "macOS is slowing other work down to cool off. Check for blocked vents or a hot room."
                                               : "Nothing stands out right now. Heat can linger after heavy work, or come from a warm room or blocked vents.",
                           topic: .heat)
        }

        if snapshot.memory.pressure == .critical {
            let hog = snapshot.memoryHogs.first
            return Verdict(tone: .warning, headline: "Memory is nearly full, which slows everything down.",
                           detail: hog.map { "\($0.name) uses the most, \(memoryText($0.memoryBytes)). Quitting it would help most." }
                               ?? "Quitting apps you aren’t using will help.",
                           topic: .memory)
        }

        if let worker, worker.cpuPercent >= heavyPercent || (worker.cpuPercent >= busyPercent && snapshot.thermal == .fair) {
            if worker.isTemporaryWork {
                return Verdict(tone: .note, headline: "\(worker.name) is busy. That’s normal.",
                               detail: (worker.explanation ?? "It finishes by itself.") + " The fans may run until it’s done.",
                               topic: .cpu)
            }
            return Verdict(tone: .warning, headline: "\(worker.name) is using about \(coresText(worker.cores)).",
                           detail: "That’s what is warming your Mac and spinning the fans. Quit it if you don’t need it right now.",
                           topic: .cpu)
        }

        if let disk = snapshot.disk, disk.freeFraction < 0.08 || disk.availableBytes < 15_000_000_000 {
            return Verdict(tone: .warning, headline: "Your disk is almost full: \(bytes(disk.availableBytes)) left.",
                           detail: "A nearly full disk makes macOS slow. Use Find Big Stuff below to see what takes the space.",
                           topic: .disk)
        }

        if snapshot.memory.pressure == .warning {
            let hog = snapshot.memoryHogs.first
            return Verdict(tone: .note, headline: "Memory is getting tight.",
                           detail: hog.map { "\($0.name) uses the most, \(memoryText($0.memoryBytes))." } ?? "Quitting unused apps will help.",
                           topic: .memory)
        }

        if let worker, worker.cpuPercent >= busyPercent {
            return Verdict(tone: .note, headline: "\(worker.name) is busy, but your Mac is coping fine.",
                           detail: "It’s using about \(coresText(worker.cores)) and the Mac is still cool.", topic: .cpu)
        }

        if let battery = snapshot.battery, let health = battery.healthPercent, health < 80 {
            return Verdict(tone: .note, headline: "Your battery holds \(health)% of its original charge.",
                           detail: "That’s worn enough to notice shorter battery life. Everything else looks fine.", topic: .battery)
        }

        let busiest = worker.flatMap { $0.cpuPercent >= 20 ? $0 : nil }
        return Verdict(tone: .good, headline: "Nothing unusual. Your Mac is running cool and calm.",
                       detail: busiest.map { "The busiest program is \($0.name), at about \(coresText($0.cores))." }
                           ?? "No program is working hard right now.",
                       topic: .calm)
    }

    /// "half a core", "1 core", "2.4 cores".
    public static func coresText(_ cores: Double) -> String {
        if cores < 0.15 { return "a sliver of one core" }
        if cores < 0.35 { return "a quarter of one core" }
        if cores < 0.75 { return "half a core" }
        if cores < 1.25 { return "1 core" }
        let rounded = (cores * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded)) cores"
            : rounded.formatted(.number.precision(.fractionLength(1))) + " cores"
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func memoryText(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }
}

// MARK: - Startup items

public extension MacCheck {
    /// A launch agent or daemon: something that starts by itself at login or startup.
    struct StartupItem: Identifiable, Equatable, Sendable {
        public enum Scope: String, Sendable { case user = "You", allUsers = "All users", system = "System service" }

        public var id: String { url.path }
        public var label: String
        /// A readable name: the app it belongs to, or the label.
        public var name: String
        public var scope: Scope
        public var url: URL
        public var runsAtLoad: Bool
        public var disabled: Bool

        public init(label: String, name: String, scope: Scope, url: URL, runsAtLoad: Bool, disabled: Bool) {
            self.label = label
            self.name = name
            self.scope = scope
            self.url = url
            self.runsAtLoad = runsAtLoad
            self.disabled = disabled
        }
    }

    static func startupFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [(URL, StartupItem.Scope)] {
        [(home.appendingPathComponent("Library/LaunchAgents"), .user),
         (URL(fileURLWithPath: "/Library/LaunchAgents"), .allUsers),
         (URL(fileURLWithPath: "/Library/LaunchDaemons"), .system)]
    }

    /// Reads the launch agents and daemons third parties installed (macOS's own live elsewhere).
    static func readStartupItems(folders: [(URL, StartupItem.Scope)] = startupFolders()) -> [StartupItem] {
        var items: [StartupItem] = []
        for (folder, scope) in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: file),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
                items.append(startupItem(plist: plist, url: file, scope: scope))
            }
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func startupItem(plist: [String: Any], url: URL, scope: StartupItem.Scope) -> StartupItem {
        let label = plist["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
        let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
        var name = label
        if let program, let app = appBundle(for: program) {
            name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        } else {
            name = readableName(label: label)
        }
        let keepAlive = plist["KeepAlive"] as? Bool ?? (plist["KeepAlive"] is [String: Any])
        return StartupItem(label: label, name: name, scope: scope, url: url,
                           runsAtLoad: (plist["RunAtLoad"] as? Bool ?? false) || keepAlive,
                           disabled: plist["Disabled"] as? Bool ?? false)
    }

    /// "com.google.keystone.agent" → "Google Keystone Agent".
    static func readableName(label: String) -> String {
        var parts = label.split(separator: ".").map(String.init)
        if parts.count > 2, ["com", "org", "net", "io", "us", "lv", "local", "dev", "app", "co"].contains(parts[0]) {
            parts.removeFirst()
        }
        return parts.map { part in
            part.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
                .split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }.joined(separator: " ")
    }
}

// MARK: - Find big stuff

public extension MacCheck {
    /// A place on disk and how much it holds.
    struct SpaceItem: Identifiable, Equatable, Sendable {
        public enum Status: Equatable, Sendable {
            /// Fully measured.
            case measured
            /// Stopped at the time limit: the size is at least this much.
            case partial
            /// macOS didn't allow reading it.
            case noAccess
        }

        public var id: String { url.path }
        public var name: String
        public var url: URL
        public var bytes: Int64
        public var status: Status
        /// A hint about what it is, e.g. "Xcode makes these again when needed".
        public var note: String?

        public init(name: String, url: URL, bytes: Int64, status: Status, note: String? = nil) {
            self.name = name
            self.url = url
            self.bytes = bytes
            self.status = status
            self.note = note
        }
    }

    struct SpaceLocation: Sendable {
        public var name: String
        public var url: URL
        public var note: String?
        /// Leave out Apple's own folders inside (com.apple.*): some, like Music's, make macOS ask for permission.
        public var skipsAppleFolders: Bool

        public init(name: String, url: URL, note: String? = nil, skipsAppleFolders: Bool = false) {
            self.name = name
            self.url = url
            self.note = note
            self.skipsAppleFolders = skipsAppleFolders
        }
    }

    /// Home folders macOS asks permission for, so reading them would pop up a prompt. They're not checked.
    static let permissionFolders: Set<String> = ["Desktop", "Documents", "Downloads"]
    /// Home folders measured piece by piece instead (Library) or holding protected libraries (Pictures, Music, Movies).
    static let skippedHomeFolders: Set<String> = permissionFolders.union(["Library", "Pictures", "Music", "Movies"])

    /// The usual places space goes, plus every other folder in your home folder.
    /// `includeHomeFolders` adds every other folder in the home folder (left out for screen recordings).
    static func spaceLocations(home: URL = FileManager.default.homeDirectoryForCurrentUser, includeHomeFolders: Bool = true) -> [SpaceLocation] {
        let library = home.appendingPathComponent("Library")
        var locations: [SpaceLocation] = [
            SpaceLocation(name: "Xcode build files", url: library.appendingPathComponent("Developer/Xcode/DerivedData"),
                          note: "Xcode makes these again when needed"),
            SpaceLocation(name: "iPhone simulators", url: library.appendingPathComponent("Developer/CoreSimulator"),
                          note: "Remove old ones in Xcode › Settings › Components"),
            SpaceLocation(name: "Xcode device support", url: library.appendingPathComponent("Developer/Xcode/iOS DeviceSupport"),
                          note: "Downloaded again when you connect a device"),
            SpaceLocation(name: "Xcode archives", url: library.appendingPathComponent("Developer/Xcode/Archives")),
            SpaceLocation(name: "App caches", url: library.appendingPathComponent("Caches"), note: "Apps make these again when needed",
                          skipsAppleFolders: true),
            SpaceLocation(name: "Logs", url: library.appendingPathComponent("Logs"), skipsAppleFolders: true),
            SpaceLocation(name: "npm cache", url: home.appendingPathComponent(".npm"), note: "Safe to clear with npm cache clean"),
            SpaceLocation(name: "Developer caches", url: home.appendingPathComponent(".cache")),
            SpaceLocation(name: "Bun", url: home.appendingPathComponent(".bun")),
            SpaceLocation(name: "Gradle", url: home.appendingPathComponent(".gradle")),
            SpaceLocation(name: "Rust toolchains", url: home.appendingPathComponent(".rustup")),
            SpaceLocation(name: "Cargo", url: home.appendingPathComponent(".cargo")),
            SpaceLocation(name: "Ollama models", url: home.appendingPathComponent(".ollama")),
            SpaceLocation(name: "Trash", url: home.appendingPathComponent(".Trash"), note: "Empty it from the Dock"),
            SpaceLocation(name: "Applications", url: URL(fileURLWithPath: "/Applications"), note: "Apps installed for everyone"),
        ]
        let children = !includeHomeFolders ? [] : (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isDirectoryKey],
                                                                                                 options: [.skipsHiddenFiles])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && !skippedHomeFolders.contains(child.lastPathComponent) {
            locations.append(SpaceLocation(name: child.lastPathComponent, url: child))
        }
        return locations.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Sizes each location, biggest first. Each gets at most `timeLimit` seconds; anything cut short is `.partial`.
    /// `progress` is called as each finishes. Checks for task cancellation between files.
    static func measure(_ locations: [SpaceLocation], timeLimit: TimeInterval = 8,
                        progress: (@Sendable (SpaceItem) -> Void)? = nil) async -> [SpaceItem] {
        await withTaskGroup(of: SpaceItem.self) { group in
            for location in locations {
                group.addTask {
                    let (bytes, status) = folderSize(location.url, timeLimit: timeLimit, skipsAppleFolders: location.skipsAppleFolders)
                    let item = SpaceItem(name: location.name, url: location.url, bytes: bytes, status: status, note: location.note)
                    progress?(item)
                    return item
                }
            }
            var items: [SpaceItem] = []
            for await item in group { items.append(item) }
            return items.sorted { $0.bytes > $1.bytes }
        }
    }

    /// Allocated size of a folder (or file). Reports `.noAccess` when the folder itself can't be read.
    static func folderSize(_ url: URL, timeLimit: TimeInterval, skipsAppleFolders: Bool = false) -> (Int64, SpaceItem.Status) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        if let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
            return (Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0), .measured)
        }
        // Reading the folder's own listing tells us whether we're allowed in at all.
        if (try? FileManager.default.contentsOfDirectory(atPath: url.path)) == nil {
            return (0, .noAccess)
        }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                              errorHandler: { _, _ in true }) else { return (0, .noAccess) }
        let deadline = Date().addingTimeInterval(timeLimit)
        var total: Int64 = 0
        var count = 0
        while let item = enumerator.nextObject() as? URL {
            if skipsAppleFolders, enumerator.level == 1, item.lastPathComponent.hasPrefix("com.apple.") {
                enumerator.skipDescendants()
                continue
            }
            count += 1
            if count % 512 == 0, Task.isCancelled || Date() > deadline { return (total, .partial) }
            guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return (total, .measured)
    }
}
