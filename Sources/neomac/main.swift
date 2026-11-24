import AppKit
import CLIProtocol

// The neomac command-line tool (SPEC.md section 14.3). It lives inside the app, at
// NeoMac.app/Contents/Resources/bin/neomac, and is used through a symbolic link on the
// user's PATH. What it does is in CLIClient; this file finds the app and launches it.

let started = ContinuousClock.now

/// The app this tool is inside, found from the tool's own real path.
func enclosingApp() -> URL? {
  var size: UInt32 = 0
  _NSGetExecutablePath(nil, &size)
  var buffer = [CChar](repeating: 0, count: Int(size) + 1)
  guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else {
    return nil
  }
  defer { free(real) }
  // <app>/Contents/Resources/bin/neomac
  var url = URL(fileURLWithFileSystemRepresentation: real, isDirectory: false, relativeTo: nil)
  for _ in 0..<4 { url.deleteLastPathComponent() }
  return url.pathExtension == "app" ? url : nil
}

let app = enclosingApp()

var socketPath = CLISocket.defaultPath
// Tests, the self-test and measurement runs point the tool at a socket of their own, so
// that they never reach a NeoMac the user has running. The variable is the caller's own
// environment: it says where this user's tool connects, and gives access to nothing.
if let override = ProcessInfo.processInfo.environment["NEOMAC_CLI_SOCKET"], !override.isEmpty {
  socketPath = override
}

let client = CLIClient(
  socketPath: socketPath,
  launchApp: {
    guard let app else {
      return "this tool is not inside NeoMac.app, so it cannot start NeoMac"
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = [LaunchArguments.launchedByCLI]
    let failure = LaunchFailure()
    let done = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
      failure.set(error?.localizedDescription)
      done.signal()
    }
    // Launch Services answers quickly; if it does not, the accept deadline decides.
    _ = done.wait(timeout: .now() + 5)
    return failure.get().map { "NeoMac could not be started: \($0)" }
  },
  appVersion: {
    guard let app, let bundle = Bundle(url: app),
      let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    else { return "(unknown version)" }
    return version
  })

exit(
  client.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    cwd: FileManager.default.currentDirectoryPath,
    environment: ProcessInfo.processInfo.environment, started: started))

/// The launch's error, handed from the completion handler to the thread that waits.
final class LaunchFailure: @unchecked Sendable {
  private let lock = NSLock()
  private var text: String?

  func set(_ value: String?) {
    lock.lock()
    text = value
    lock.unlock()
  }

  func get() -> String? {
    lock.lock()
    defer { lock.unlock() }
    return text
  }
}
