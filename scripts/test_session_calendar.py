#!/usr/bin/env python3
"""Exercise the shared calendar owner with real native notifications and an isolated clock."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
products = root / ".derivedData-mac/Build/Products/Debug"
APP_MODEL_STUB = """\
import Foundation

@MainActor
final class AppModel {
    private(set) var client: RemoteClient? = nil
    private(set) var connectedHostID: String? = nil

    init() {}

    static func loadCachedRuntimes(for hostID: String) -> [RuntimeEntry]? { nil }
    static func saveCachedRuntimes(_ runtimes: [RuntimeEntry], for hostID: String) {}

    func selectHost(_ host: HostInfo) {
        connectedHostID = host.hostID
    }

    func isConnected(to host: HostInfo) -> Bool {
        connectedHostID == host.hostID && client?.state == .ready
    }

    func connect(to host: HostInfo) async {}

    func disconnect() {
        client = nil
        connectedHostID = nil
    }
}
"""
with tempfile.TemporaryDirectory(prefix="corral-session-calendar-") as directory:
    binary = str(Path(directory) / "probe")
    app_model_stub = Path(directory) / "AppModelStub.swift"
    app_model_stub.write_text(APP_MODEL_STUB)
    plugin_bootstraps = {"ProAccountPluginBootstrap.swift", "ProVoicePluginBootstrap.swift"}
    sources = [path for path in sorted((root / "Shared/Core").rglob("*.swift"))
               if path.name not in plugin_bootstraps]
    sources += [root / "Shared/UI/Sessions/HostSessionFeed.swift", app_model_stub,
                root / "scripts/session-calendar/Probe.swift"]
    dependencies = []
    for name in ("SubswapQuotaCore.o", "IrohLib.o", "libiroh_ffi.a"):
        copied = Path(directory) / name
        shutil.copy2(products / name, copied)
        dependencies.append(copied)
    subprocess.run([
        "swiftc", "-D", "DEBUG", "-swift-version", "6", "-default-isolation", "MainActor",
        "-parse-as-library",
        "-I", str(products), "-I", str(products / "include"),
        *map(str, sources),
        *map(str, dependencies),
        "-framework", "SystemConfiguration",
        "-o", binary,
    ], check=True)
    subprocess.run([binary], check=True, timeout=30)
