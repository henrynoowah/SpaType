import Foundation
import SpaTypeCore
import WinSDK

/// Checks GitHub for a newer Windows release and installs it in place, like the Mac's `Updater`. Zip build only:
/// the Store updates its own package.
///
/// Network and file work run on a thread of their own; the outcome comes back to the main thread as
/// `Controller.Message.update` (its message loop is Win32's, so `DispatchQueue.main` never runs there).
///
/// Installing: download the release zip, unpack it with Windows' own tar.exe, then in the app's folder rename each
/// file being replaced to `*.old` (Windows allows renaming a running exe and its DLLs) and move the new one in,
/// rolling back on any failure. The new exe starts with `--updated-from <pid>`, waits for this one to quit, and
/// deletes the `*.old` files.
/// ponytail: Windows builds aren't signed yet, so (unlike the Mac) there's no same-signer check: the trust is the same
/// as downloading from the releases page by hand (HTTPS from GitHub). Once signed, check the new exe with
/// WinVerifyTrust against this one's signer before swapping.
enum Updater {
    struct Release {
        let version: String
        let zipURL: String
        /// Bytes, for the "downloading" notification.
        let size: Int
        let pageURL: String
    }

    enum Event: WPARAM {
        case checked = 0, installFailed, installed
    }

    static let releasesPage = "https://github.com/henrynoowah/SpaType/releases?q=windows&expanded=true"
    static var isSupported: Bool { !Package.isPackaged }

    private(set) static var available: Release?
    private(set) static var isChecking = false
    private(set) static var isInstalling = false
    /// The last check finished (with or without a newer release).
    private(set) static var hasChecked = false
    /// Set by main when started with `--updated-from`.
    static var justUpdated = false

    private static var userAsked = false
    private static var announced: String?
    private static let lock = NSLock()
    private static var outcome: (release: Release?, error: String?) = (nil, nil)

    // MARK: Checking

    /// Looks for a newer release. Asked from the menu (`userInitiated`), it also says when there's none.
    static func check(userInitiated: Bool) {
        guard isSupported, !isChecking, !isInstalling else { return }
        isChecking = true
        userAsked = userAsked || userInitiated
        SettingsWindow.refresh()
        Thread {
            let result = Updater.latestRelease()
            Updater.lock.lock()
            Updater.outcome = result
            Updater.lock.unlock()
            PostMessageW(controller.window, Controller.Message.update, Event.checked.rawValue, 0)
        }.start()
    }

    /// The newest windows-v* release, if newer than this one. Windows releases are never marked latest, so `/latest`
    /// (which skips them) won't do.
    private static func latestRelease() -> (release: Release?, error: String?) {
        struct Payload: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: String
                let size: Int?
            }
            let tag_name: String
            let html_url: String
            let draft: Bool
            let assets: [Asset]
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("spatype-releases.json")
        defer { try? FileManager.default.removeItem(at: file) }
        // The time stamp keeps Windows' download cache from answering with an old list.
        let url = "https://api.github.com/repos/henrynoowah/SpaType/releases?per_page=30&_=\(Int(Date().timeIntervalSince1970))"
        guard fetch(url, to: file.path), let data = try? Data(contentsOf: file),
              let releases = try? JSONDecoder().decode([Payload].self, from: data)
        else { return (nil, L("GitHub에 연결하지 못했어요.", "GitHub に接続できませんでした。")) }
        // The newest by version, not the first listed: GitHub's list isn't in release order (beta.9 came before beta.10).
        let candidates: [Release] = releases.compactMap { release in
            guard !release.draft, release.tag_name.hasPrefix("windows-v"),
                  let zip = release.assets.first(where: { $0.name.hasPrefix("SpaType-Windows") && $0.name.hasSuffix(".zip") })
            else { return nil }
            return Release(version: String(release.tag_name.dropFirst("windows-v".count)), zipURL: zip.browser_download_url,
                           size: zip.size ?? 0, pageURL: release.html_url)
        }
        guard let latest = newest(candidates), ReleaseVersion.isNewer(latest.version, than: version) else { return (nil, nil) }
        return (latest, nil)
    }

    /// The release with the highest version.
    static func newest(_ releases: [Release]) -> Release? {
        releases.reduce(nil) { best, release in
            best.map { ReleaseVersion.isNewer(release.version, than: $0.version) ? release : $0 } ?? release
        }
    }

    // MARK: Installing

    /// Asks, then installs and restarts.
    static func promptInstall() {
        guard let release = available, !isInstalling else { return }
        let text = L("SpaType \(release.version)을(를) 받아 설치하고 다시 실행해요.\n지금은 \(version)이에요.", "SpaType \(release.version) をダウンロードしてインストールし、再起動します。\n現在のバージョンは \(version) です。")
        // MB_OKCANCEL | MB_ICONINFORMATION | MB_SETFOREGROUND | MB_TOPMOST
        guard MessageBoxW(nil, wide(text), wide(L("SpaType 업데이트", "SpaType の更新")), UINT(0x1 | 0x40 | 0x1_0000 | 0x4_0000)) == 1 else { return }  // IDOK
        install(release)
    }

    private static func install(_ release: Release) {
        isInstalling = true
        // The download takes a while (25 MB or so) and nothing else shows it: say so now.
        let megabytes = release.size > 0 ? " (\(max(1, release.size / 1_000_000)) MB)" : ""
        Tray.notify(L("SpaType \(release.version) 받는 중\(megabytes)", "SpaType \(release.version) をダウンロード中\(megabytes)"), L("다 받으면 알아서 다시 실행해요. 그동안 SpaType은 그대로 쓸 수 있어요.", "ダウンロードが終わると自動的に再起動します。その間も SpaType はそのまま使用できます。"))
        Tray.setTip(L("SpaType \(version) · \(release.version) 받는 중…", "SpaType \(version) · \(release.version) をダウンロード中…"))
        SettingsWindow.refresh()
        Diagnostics.log("installing \(release.version)")
        Thread {
            let error = Updater.download(release)
            Updater.lock.lock()
            Updater.outcome = (release, error)
            Updater.lock.unlock()
            PostMessageW(controller.window, Controller.Message.update, (error == nil ? Event.installed : Event.installFailed).rawValue, 0)
        }.start()
    }

    /// Downloads, unpacks and swaps in `release`. Returns what went wrong, or nil.
    private static func download(_ release: Release) -> String? {
        let manager = FileManager.default
        let work = manager.temporaryDirectory.appendingPathComponent("SpaType-update-\(release.version)")
        defer { try? manager.removeItem(at: work) }
        try? manager.removeItem(at: work)
        guard (try? manager.createDirectory(at: work, withIntermediateDirectories: true)) != nil else { return L("임시 폴더를 만들지 못했어요.", "一時フォルダーを作成できませんでした。") }
        let zip = work.appendingPathComponent("update.zip")
        guard fetch(release.zipURL, to: zip.path) else { return L("새 버전을 받지 못했어요.", "新しいバージョンをダウンロードできませんでした。") }
        Diagnostics.log("downloaded \(release.version)")
        let tar = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\tar.exe"
        guard run("\"\(tar)\" -xf \"\(zip.path)\" -C \"\(work.path)\"") else { return L("압축을 풀지 못했어요.", "ファイルを展開できませんでした。") }
        let source = work.appendingPathComponent("SpaTypeWin")
        guard manager.fileExists(atPath: source.appendingPathComponent("SpaTypeWin.exe").path),
              let names = try? manager.contentsOfDirectory(atPath: source.path)
        else { return L("받은 파일에 SpaTypeWin.exe가 없어요.", "ダウンロードしたファイルに SpaTypeWin.exe が含まれていません。") }
        if let error = swap(names, from: source.path, into: App.folder) { return error }
        Diagnostics.log("swapped \(names.count) files in \(App.folder)")
        return nil
    }

    /// Replaces each file in `folder` with the one from `source`, keeping the old one as `*.old`. All or nothing.
    private static func swap(_ names: [String], from source: String, into folder: String) -> String? {
        let replace = DWORD(0x1), copyAllowed = DWORD(0x2)  // MOVEFILE_REPLACE_EXISTING, MOVEFILE_COPY_ALLOWED
        var done: [(target: String, backup: String?)] = []
        func rollBack() {
            for (target, backup) in done.reversed() {
                if let backup { MoveFileExW(wide(backup), wide(target), replace) } else { DeleteFileW(wide(target)) }
            }
        }
        for name in names {
            let target = folder + "\\" + name, backup = target + ".old"
            let existed = GetFileAttributesW(wide(target)) != DWORD(bitPattern: -1)  // INVALID_FILE_ATTRIBUTES
            if existed, !MoveFileExW(wide(target), wide(backup), replace) {
                let code = GetLastError()
                rollBack()
                return code == 5  // ERROR_ACCESS_DENIED
                    ? L("이 폴더에 쓸 수 없어요: \(folder)\nSpaType 폴더를 문서나 바탕 화면처럼 쓸 수 있는 곳으로 옮겨 주세요.", "このフォルダーに書き込めません: \(folder)\nSpaType フォルダーを、ドキュメントやデスクトップなど書き込み可能な場所に移動してください。")
                    : L("\(name)을(를) 바꾸지 못했어요 (오류 \(code)).", "\(name) を置き換えられませんでした (エラー \(code))。")
            }
            if !MoveFileExW(wide(source + "\\" + name), wide(target), replace | copyAllowed) {
                let code = GetLastError()
                if existed { MoveFileExW(wide(backup), wide(target), replace) }
                rollBack()
                return L("\(name)을(를) 옮기지 못했어요 (오류 \(code)).", "\(name) を移動できませんでした (エラー \(code))。")
            }
            done.append((target, existed ? backup : nil))
        }
        return nil
    }

    /// Starts the new exe, then ends this process at once. The new one waits for this one to be gone (it holds the
    /// single-instance mutex) before it does anything, so the two never both watch the keyboard.
    /// Ending with TerminateProcess rather than returning from main: a normal exit unloads every DLL first, and a
    /// process that hangs there (UI Automation's threads were seen to) keeps the mutex, so the new copy gave up.
    private static func relaunch() {
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        var command = wide("\"\(App.folder)\\SpaTypeWin.exe\" --updated-from \(GetCurrentProcessId())")
        guard CreateProcessW(nil, &command, nil, nil, false, 0, nil, wide(App.folder), &startup, &info) else {
            let code = GetLastError()
            Diagnostics.log("couldn't start the new version: \(code)")
            isInstalling = false
            available = nil
            Tray.setTip("SpaType \(version)")
            Tray.refreshIcon()
            let text = L("새 버전은 설치했지만 다시 실행하지 못했어요 (오류 \(code)).\nSpaType을 종료한 뒤 SpaTypeWin.exe를 다시 실행해 주세요.", "新しいバージョンをインストールしましたが、再起動できませんでした (エラー \(code))。\nSpaType を終了してから、SpaTypeWin.exe をもう一度実行してください。")
            MessageBoxW(nil, wide(text), wide(L("SpaType 업데이트", "SpaType の更新")), UINT(0x30 | 0x1_0000))  // MB_ICONWARNING, MB_SETFOREGROUND
            SettingsWindow.refresh()
            return
        }
        Diagnostics.log("started the new version (pid \(info.dwProcessId)), quitting")
        CloseHandle(info.hThread)
        CloseHandle(info.hProcess)
        Tray.remove(controller.window)
        App.quitNow()
    }

    /// `*.old` files a previous update left behind (in use by the old process until it quit).
    static func removeLeftovers() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: App.folder) else { return }
        for name in names where name.hasSuffix(".old") {
            DeleteFileW(wide(App.folder + "\\" + name))
        }
    }

    // MARK: Main thread

    /// The worker finished.
    static func handle(_ event: WPARAM) {
        lock.lock()
        let (release, error) = outcome
        lock.unlock()
        switch Event(rawValue: event) {
        case .checked:
            isChecking = false
            hasChecked = error == nil
            let asked = userAsked
            userAsked = false
            available = release
            Tray.setTip(release.map { L("SpaType \(version) · \($0.version) 업데이트 있음", "SpaType \(version) · 更新あり (\($0.version))") } ?? "SpaType \(version)")
            Tray.refreshIcon()  // the dot, as on the Mac
            if let release {
                Diagnostics.log("update \(release.version) available")
                if asked {
                    promptInstall()
                } else if announced != release.version {
                    announced = release.version
                    Tray.notify(L("SpaType \(release.version)이(가) 나왔어요", "SpaType \(release.version) が公開されました"), L("클릭하면 설치하고 다시 실행해요.", "クリックするとインストールして再起動します。"), onClick: promptInstall)
                }
            } else if asked {
                let text = error ?? L("SpaType \(version)이 최신 버전이에요.", "SpaType \(version) は最新バージョンです。")
                MessageBoxW(nil, wide(text), wide(L("SpaType 업데이트", "SpaType の更新")), UINT((error == nil ? 0x40 : 0x30) | 0x1_0000))  // MB_ICONINFORMATION / MB_ICONWARNING, MB_SETFOREGROUND
            }
        case .installFailed:
            isInstalling = false
            let text = (error ?? L("알 수 없는 오류예요.", "不明なエラーです。")) + L("\n\n릴리스 페이지에서 직접 받을까요?", "\n\nリリース ページから直接ダウンロードしますか?")
            Diagnostics.log("update failed: \(error ?? "")")
            // MB_YESNO | MB_ICONWARNING | MB_SETFOREGROUND
            if MessageBoxW(nil, wide(text), wide(L("업데이트하지 못했어요", "更新できませんでした")), UINT(0x4 | 0x30 | 0x1_0000)) == 6 {  // IDYES
                Tray.open(release?.pageURL ?? releasesPage)
            }
        case .installed:
            Diagnostics.log("update installed, restarting")
            relaunch()
        case nil: break
        }
        SettingsWindow.refresh()
    }

    // MARK: Helpers

    /// urlmon's URLDownloadToFileW (loaded at runtime): the system's proxy and TLS, no extra DLL to ship.
    private static func fetch(_ url: String, to path: String) -> Bool {
        typealias Download = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<WCHAR>, UnsafePointer<WCHAR>, DWORD, UnsafeMutableRawPointer?) -> HRESULT
        guard let download = VTable.function("urlmon.dll", "URLDownloadToFileW", Download.self) else { return false }
        let result = download(nil, wide(url), wide(path), 0, nil)
        if result != 0 { Diagnostics.log("download failed: \(String(UInt32(bitPattern: result), radix: 16))") }
        return result == 0
    }

    /// Runs a console tool without a console window flashing up; true when it exits with 0.
    private static func run(_ commandLine: String) -> Bool {
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        var command = wide(commandLine)
        guard CreateProcessW(nil, &command, nil, nil, false, DWORD(0x0800_0000), nil, nil, &startup, &info) else {  // CREATE_NO_WINDOW
            Diagnostics.log("couldn't start: \(commandLine) (\(GetLastError()))")
            return false
        }
        defer {
            CloseHandle(info.hThread)
            CloseHandle(info.hProcess)
        }
        WaitForSingleObject(info.hProcess, 120_000)
        var code: DWORD = 1
        GetExitCodeProcess(info.hProcess, &code)
        return code == 0
    }
}

/// Where SpaTypeWin.exe and its DLLs are.
enum App {
    /// Ends the process right away, without unloading DLLs (see `Updater.relaunch`). Everything worth keeping is
    /// already on disk: settings are written as they change, the log is closed after every line.
    static func quitNow() -> Never {
        TerminateProcess(GetCurrentProcess(), 0)
        exit(0)
    }

    static let folder: String = {
        var buffer = [WCHAR](repeating: 0, count: 1024)
        let length = Int(GetModuleFileNameW(nil, &buffer, DWORD(buffer.count)))
        let exe = String(decoding: buffer.prefix(length), as: UTF16.self)
        return String(exe[..<(exe.lastIndex(of: "\\") ?? exe.endIndex)])
    }()
}
