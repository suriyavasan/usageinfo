import Foundation
import CoreServices

public enum LocalActivityEvent: Sendable, Hashable {
    case claudeFastBridge
    case claudeTranscript
    case codexTranscript
}

/// Real-time macOS FSEvents + atomic-file mtime watcher so menu bar limits update within ~0.25s–1.2s of AI activity.
public final class LocalActivityWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.usageinfo.activity-watcher", qos: .utility)
    private let onEvent: @Sendable (LocalActivityEvent) -> Void

    private var stream: FSEventStreamRef?
    private var fastStatTimer: DispatchSourceTimer?
    private var pendingWorkItems: [LocalActivityEvent: DispatchWorkItem] = [:]
    private var lastMtimes: [String: TimeInterval] = [:]
    private var isRunning = false

    private let bridgeDirURL: URL
    private let claudeDotJSONURL: URL
    private let claudeProjectsURL: URL
    private let claudeDesktopSessionsURL: URL
    private let codexSessionsURL: URL

    public init(
        bridgeDirURL: URL = UsageInfoPaths.configDirectory,
        claudeDotJSONURL: URL = UsageInfoPaths.claudeConfigFile,
        claudeProjectsURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".claude/projects", isDirectory: true),
        claudeDesktopSessionsURL: URL = UsageInfoPaths.claudeDesktopSupportDirectory.appendingPathComponent("claude-code-sessions", isDirectory: true),
        codexSessionsURL: URL = UsageInfoPaths.homeDirectory.appendingPathComponent(".codex/sessions", isDirectory: true),
        onEvent: @escaping @Sendable (LocalActivityEvent) -> Void
    ) {
        self.bridgeDirURL = bridgeDirURL.resolvingSymlinksInPath()
        self.claudeDotJSONURL = claudeDotJSONURL.resolvingSymlinksInPath()
        self.claudeProjectsURL = claudeProjectsURL.resolvingSymlinksInPath()
        self.claudeDesktopSessionsURL = claudeDesktopSessionsURL.resolvingSymlinksInPath()
        self.codexSessionsURL = codexSessionsURL.resolvingSymlinksInPath()
        self.onEvent = onEvent
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    public func stop() {
        queue.sync {
            stopOnQueue()
        }
    }

    private func startOnQueue() {
        guard !isRunning else { return }
        isRunning = true

        try? FileManager.default.createDirectory(at: bridgeDirURL, withIntermediateDirectories: true)
        primeAtomicFileMtimes()

        let candidateDirs = [
            bridgeDirURL.path,
            claudeProjectsURL.path,
            claudeDesktopSessionsURL.path,
            codexSessionsURL.path
        ].filter { FileManager.default.fileExists(atPath: $0) }

        if !candidateDirs.isEmpty {
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
                guard let info = clientCallBackInfo else { return }
                let watcher = Unmanaged<LocalActivityWatcher>.fromOpaque(info).takeUnretainedValue()
                guard let pathsCF = unsafeBitCast(eventPaths, to: CFArray?.self) as? [String] else { return }
                watcher.handlePaths(Array(pathsCF.prefix(numEvents)))
            }

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes |
                kFSEventStreamCreateFlagFileEvents |
                kFSEventStreamCreateFlagNoDefer
            )

            if let created = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                candidateDirs as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.25,
                flags
            ) {
                FSEventStreamSetDispatchQueue(created, queue)
                FSEventStreamStart(created)
                self.stream = created
            }
        }

        // Ultra-lightweight stat check (3 files, <0.02ms) catches atomic rename() writes to ~/.claude.json
        // without watching the entire $HOME directory recursively.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in
            self?.checkAtomicBridgeFiles()
        }
        timer.resume()
        self.fastStatTimer = timer
    }

    private func stopOnQueue() {
        guard isRunning else { return }
        isRunning = false

        for item in pendingWorkItems.values {
            item.cancel()
        }
        pendingWorkItems.removeAll()

        fastStatTimer?.cancel()
        fastStatTimer = nil

        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private var watchedAtomicFiles: [String] {
        [
            claudeDotJSONURL.path,
            bridgeDirURL.appendingPathComponent("claude-status.json").path,
            bridgeDirURL.appendingPathComponent("claude-usage-sync.json").path
        ]
    }

    private func primeAtomicFileMtimes() {
        for path in watchedAtomicFiles {
            if let mtime = modificationTime(of: path) {
                lastMtimes[path] = mtime
            }
        }
    }

    private func checkAtomicBridgeFiles() {
        var triggered = false
        for path in watchedAtomicFiles {
            guard let mtime = modificationTime(of: path) else { continue }
            let previous = lastMtimes[path]
            lastMtimes[path] = mtime
            if previous == nil || mtime > previous! {
                triggered = true
            }
        }
        if triggered {
            scheduleDebounced(.claudeFastBridge, delay: 0.20)
        }
    }

    private func modificationTime(of path: String) -> TimeInterval? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
    }

    private func handlePaths(_ paths: [String]) {
        let bridgePrefix = bridgeDirURL.path
        let claudeProjPrefix = claudeProjectsURL.path
        let claudeDesktopPrefix = claudeDesktopSessionsURL.path
        let codexPrefix = codexSessionsURL.path

        for path in paths {
            if path.hasPrefix(bridgePrefix) {
                if path.hasSuffix("claude-status.json") || path.hasSuffix("claude-usage-sync.json") {
                    if let mtime = modificationTime(of: path) {
                        lastMtimes[path] = mtime
                    }
                    scheduleDebounced(.claudeFastBridge, delay: 0.20)
                }
            } else if path.hasPrefix(claudeProjPrefix) || path.hasPrefix(claudeDesktopPrefix) {
                if path.hasSuffix(".jsonl") || path.hasSuffix(".json") {
                    scheduleDebounced(.claudeTranscript, delay: 1.25)
                }
            } else if path.hasPrefix(codexPrefix) {
                if path.hasSuffix(".jsonl") || path.hasSuffix(".json") {
                    scheduleDebounced(.codexTranscript, delay: 1.50)
                }
            }
        }
    }

    private func scheduleDebounced(_ event: LocalActivityEvent, delay: TimeInterval) {
        pendingWorkItems[event]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.pendingWorkItems[event] = nil
            self.onEvent(event)
        }
        pendingWorkItems[event] = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
