import AppKit
import Foundation
import Security

/// Keeps the app up to date from the project's GitHub releases.
///
/// An update is only installed when the download is signed by the same Apple
/// developer team as the running app and has been notarised by Apple. A copy
/// built locally (ad-hoc signed) never replaces itself; it only reports that a
/// newer release exists.
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case downloading(String)
        case restarting(String)
        case failed(String)
    }

    static let autoUpdateKey = "WattMeter.autoUpdate"
    private static let teamID = "U6BWZBGR82"
    private static let bundleID = "com.greenmars.wattmeter"
    private static let latestReleaseURL = "https://api.github.com/repos/GreenMars-Puffin/watt-meter/releases/latest"
    static let releasesPage = URL(string: "https://github.com/GreenMars-Puffin/watt-meter/releases/latest")!

    @Published private(set) var state: State = .idle {
        didSet {
            if state != oldValue { NSLog("WattMeter updater: %@", String(describing: state)) }
        }
    }
    @Published private(set) var lastChecked: Date?

    /// Set by the app: false while the popover or a window is open, so an
    /// automatic restart does not interrupt the user.
    var canRestartQuietly: () -> Bool = { true }
    /// Called just before the app quits to relaunch, to save state.
    var willRestart: () -> Void = {}

    private var timer: Timer?
    private var pending: (version: String, zipURL: URL)?
    private let session = URLSession(configuration: .ephemeral)

    let currentVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"

    var autoUpdateEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.autoUpdateKey) as? Bool ?? true
    }

    /// True for a release build signed by the project's team; false for a local build.
    lazy var isReleaseBuild: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return (dict[kSecCodeInfoTeamIdentifier as String] as? String) == Self.teamID
    }()

    private var feedURL: URL {
        // A different feed can be supplied for testing. The signature check still applies.
        if let override = ProcessInfo.processInfo.environment["WATTMETER_UPDATE_FEED"], let url = URL(string: override) {
            return url
        }
        return URL(string: Self.latestReleaseURL)!
    }

    // MARK: - Scheduling

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.check(userInitiated: false)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
        timer?.tolerance = 600
    }

    /// Looks for a newer release. When asked by the user, or when automatic
    /// updates are on, a newer release is downloaded and installed.
    func check(userInitiated: Bool) {
        switch state {
        case .checking, .downloading, .restarting: return
        default: break
        }
        state = .checking
        var request = URLRequest(url: feedURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("WattMeter-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        session.dataTask(with: request) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastChecked = Date()
                guard let data, error == nil,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String else {
                    self.state = userInitiated ? .failed("Could not reach the releases page") : .idle
                    return
                }
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard Self.isVersion(version, newerThan: self.currentVersion) else {
                    self.pending = nil
                    self.state = .upToDate
                    return
                }
                let assets = (json["assets"] as? [[String: Any]]) ?? []
                let zip = assets.first { ($0["name"] as? String)?.hasSuffix(".zip") == true }
                guard let urlString = zip?["browser_download_url"] as? String, let zipURL = URL(string: urlString) else {
                    self.state = .failed("Release \(version) has no download")
                    return
                }
                self.pending = (version, zipURL)
                self.state = .available(version)
                let auto = self.autoUpdateEnabled
                let release = self.isReleaseBuild
                let quiet = self.canRestartQuietly()
                if userInitiated || (auto && release && quiet) {
                    self.installPending()
                } else {
                    NSLog("WattMeter updater: not installing yet (automatic %d, release build %d, nothing open %d)", auto ? 1 : 0, release ? 1 : 0, quiet ? 1 : 0)
                }
            }
        }.resume()
    }

    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: - Installing

    /// Downloads the pending release, checks it, replaces this app and relaunches.
    func installPending() {
        guard let pending else { return }
        guard isReleaseBuild else {
            // A local build should be rebuilt from source, not replaced.
            NSWorkspace.shared.open(Self.releasesPage)
            return
        }
        let appURL = Bundle.main.bundleURL
        guard !appURL.path.contains("/AppTranslocation/") else {
            state = .failed("Move WattMeter to the Applications folder, then try again")
            return
        }
        state = .downloading(pending.version)
        session.downloadTask(with: pending.zipURL) { [weak self] location, _, error in
            guard let self else { return }
            let result: Result<URL, UpdateError>
            if let location, error == nil {
                result = self.prepare(downloadedZip: location, expecting: pending.version)
            } else {
                result = .failure(.message("Download failed"))
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let newApp):
                    self.swapAndRelaunch(newApp: newApp, version: pending.version)
                case .failure(let failure):
                    self.state = .failed(failure.text)
                }
            }
        }.resume()
    }

    private enum UpdateError: Error {
        case message(String)
        var text: String {
            switch self { case .message(let text): return text }
        }
    }

    /// Unpacks the download and returns the app inside it once it has passed every check.
    private func prepare(downloadedZip: URL, expecting version: String) -> Result<URL, UpdateError> {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("WattMeterUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return .failure(.message("Could not create a temporary folder"))
        }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", downloadedZip.path, work.path]
        do {
            try unzip.run()
            unzip.waitUntilExit()
        } catch {
            return .failure(.message("Could not unpack the download"))
        }
        guard unzip.terminationStatus == 0 else { return .failure(.message("Could not unpack the download")) }

        let newApp = work.appendingPathComponent("WattMeter.app", isDirectory: true)
        guard fm.fileExists(atPath: newApp.path) else { return .failure(.message("The download does not contain WattMeter")) }

        // Must be this app, signed by the same team, and notarised by Apple.
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(newApp as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return .failure(.message("The download could not be checked"))
        }
        let rule = "anchor apple generic and identifier \"\(Self.bundleID)\" and certificate leaf[subject.OU] = \"\(Self.teamID)\" and notarized"
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return .failure(.message("The download could not be checked"))
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidityWithErrors(staticCode, flags, requirement, nil) == errSecSuccess else {
            return .failure(.message("The download is not a genuine WattMeter release"))
        }

        let plist = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        let found = (plist?["CFBundleShortVersionString"] as? String) ?? "0"
        guard Self.isVersion(found, newerThan: currentVersion) else {
            return .failure(.message("The download is not newer than this version"))
        }
        return .success(newApp)
    }

    private func swapAndRelaunch(newApp: URL, version: String) {
        let appURL = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(appURL, withItemAt: newApp)
        } catch {
            state = .failed("Could not replace the app in \(appURL.deletingLastPathComponent().path)")
            return
        }
        state = .restarting(version)
        willRestart()

        // Reopen once this process has gone.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        let pid = ProcessInfo.processInfo.processIdentifier
        relaunch.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; sleep 0.3; /usr/bin/open \"$0\"", appURL.path]
        try? relaunch.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApp.terminate(nil)
        }
    }

    // MARK: - Text for the popover

    var statusText: String {
        switch state {
        case .idle, .upToDate: return "Version \(currentVersion)"
        case .checking: return "Checking for updates…"
        case .available(let v): return "Version \(v) is available"
        case .downloading(let v): return "Downloading \(v)…"
        case .restarting(let v): return "Restarting into \(v)…"
        case .failed(let message): return message
        }
    }
}
