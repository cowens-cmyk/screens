import CoreImage
import CoreImage.CIFilterBuiltins
import LocalAPI
import SwiftUI

extension APIScope {
    var label: String {
        switch self {
        case .view: "Watch"
        case .control: "Operate"
        case .edit: "Manage"
        }
    }

    var explanation: String {
        switch self {
        case .view:
            "Read-only. See what's live and read the library, except stream presets that may contain credentials. Can't change anything on the glass. For dashboards and status displays."
        case .control:
            "Everything Watch sees, plus running the show: fire slides, clear, alerts, music and video transport. Can't create or edit content. The usual pick for a remote or Stream Deck."
        case .edit:
            "Everything Watch and Operate can do, plus create, edit, and delete presentations and services. The full-access level — give it only to trusted automation."
        }
    }
}

struct LocalAPIEnableToggle: View {
    @Bindable var api: LocalAPIController

    var body: some View {
        Toggle("", isOn: Binding(
            get: { api.enabled },
            set: { api.enabled = $0 }
        ))
        .settingsToggle()
    }
}

struct LocalAPIPortField: View {
    let api: LocalAPIController
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .focused($focused)
            .onAppear { text = "\(api.port)" }
            .onSubmit(commit)
            // Leaving the field or the pane keeps the port too, not only Return.
            .onChange(of: focused) { _, now in if !now { commit() } }
            .onDisappear(perform: commit)
    }

    private func commit() {
        if let value = UInt16(text), value >= 1024 {
            api.setPort(value)
        } else {
            text = "\(api.port)"
        }
    }
}

struct LocalAPIAddressRow: View {
    let api: LocalAPIController

    private var copyValue: String {
        api.lanAddress ?? "localhost:\(api.port)"
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 8) {
                if let error = api.lastError {
                    Text("Couldn't start: \(error)")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let address = api.lanAddress {
                    Text(verbatim: address)
                        .font(.system(size: 11).monospaced())
                        .textSelection(.enabled)
                } else if api.running {
                    Text("Serving on port \(String(api.port)) — this Mac isn't on a network yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Turn on the Local API to connect")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                CopyGlyphButton(value: copyValue)
            }

            if api.running, let secret = api.defaultKeySecret {
                HStack(spacing: 8) {
                    Text("Default key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: secret)
                        .font(.system(size: 11).monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .trailing)
                    CopyGlyphButton(value: secret)
                }
            }
        }
    }
}

/// The phone remote's address as a QR code, so a phone on the same Wi-Fi
/// opens it with the camera. With the default key the code carries it
/// (`?token=`, which the page moves out of the address bar), so the phone
/// connects without typing anything; the caption says so.
struct LocalAPIRemoteQRRow: View {
    let api: LocalAPIController

    static func remoteURL(address: String, token: String?) -> String {
        guard let token, let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#")))
        else { return "http://\(address)/remote" }
        return "http://\(address)/remote?token=\(encoded)"
    }

    var body: some View {
        if !api.running {
            Text("Turn on the Local API to show the code")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let address = api.lanAddress {
            let token = api.defaultKeySecret
            let url = Self.remoteURL(address: address, token: token)
            HStack(alignment: .top, spacing: 14) {
                QRCodeTile(url: url)
                VStack(alignment: .leading, spacing: 6) {
                    Text("On this Mac\u{2019}s network").font(.headline)
                    // The usual reason it never loads: the phone is on
                    // guest Wi-Fi, another network or cellular.
                    Text("Fastest, but only for a phone on the same network as this Mac\(NetworkInfo.networkHint().map { " (\($0))" } ?? ""). On other Wi-Fi or cellular it won\u{2019}t load: use Anywhere.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(verbatim: "http://\(address)/remote")
                            .font(.system(size: 11).monospaced())
                            .textSelection(.enabled)
                        CopyGlyphButton(value: "http://\(address)/remote")
                    }
                    if token != nil {
                        Label("This code contains the access code. Anyone who scans it can run the slides — don't show it on a screen the room can see.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("No default key, so the phone asks for an access code from Manage Keys.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("On iPhone: Share › Add to Home Screen keeps it as an app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Text("This Mac isn't on a network yet")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// A QR code on white, the size a phone camera reads from across a desk.
struct QRCodeTile: View {
    let url: String

    var body: some View {
        if let image = QRCode.image(for: url) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: 148, height: 148)
                .padding(8)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

/// The CMS's phone remote: works on any Wi-Fi or cellular, through the
/// church library's link, after signing in. Says whether this Mac follows
/// it now, and why not when it doesn't.
struct PhoneRemoteAnywhereRow: View {
    @State private var sync = CloudSync.shared
    @HotDefault(PhoneRemoteController.enabledKey) private var takesCommands = true
    @HotDefault(ServiceStation.runsServiceKey) private var runsHere = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            QRCodeTile(url: PhoneRemoteController.cmsURL)
            VStack(alignment: .leading, spacing: 6) {
                Text("Anywhere").font(.headline)
                Text("Any Wi-Fi or cellular. Sign in with a CMS account the first time; the phone remembers it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(verbatim: PhoneRemoteController.cmsURL)
                        .font(.system(size: 11).monospaced())
                        .textSelection(.enabled)
                    CopyGlyphButton(value: PhoneRemoteController.cmsURL)
                }
                Label(state.text, systemImage: state.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(state.ok ? .green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Take commands from the CMS on this Mac", isOn: $takesCommands)
                    .font(.caption)
            }
        }
    }

    private var state: (ok: Bool, text: String) {
        if !sync.isLinked {
            return (false, "This Mac isn\u{2019}t linked to the church library (Integrations \u{203A} Sync), so the CMS can\u{2019}t reach it.")
        }
        if !takesCommands {
            return (false, "Off on this Mac.")
        }
        switch sync.status {
        case .live, .catchingUp:
            return runsHere
                ? (true, "This Mac follows it now.")
                : (true, "This Mac follows it when it\u{2019}s picked in the remote\u{2019}s list of Macs. The remote starts on the Mac running the service.")
        default:
            return (false, "Not connected to the CMS right now. It follows again as soon as it reconnects.")
        }
    }
}

enum QRCode {
    /// A crisp black-on-white code, one pixel per module; scale it up with
    /// `.interpolation(.none)`.
    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent)
    }
}

struct CopyGlyphButton: View {
    let value: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 10))
        }
        .buttonStyle(.plain)
        .help("Copy \(value)")
    }
}

struct LocalAPIContractRow: View {
    let api: LocalAPIController

    var body: some View {
        HStack(spacing: 8) {
            Button("Open API Reference") {
                if let url = URL(string: api.docsURL) {
                    NSWorkspace.shared.open(url)
                }
            }
            .disabled(!api.running)
            CopyGlyphButton(value: api.docsURL)
        }
    }
}

struct LocalAPITokensButton: View {
    let api: LocalAPIController
    @State private var managing = false

    var body: some View {
        HStack(spacing: 10) {
            if !api.hasAnyKey {
                Text("No keys yet")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button("Manage Keys…") { managing = true }
        }
        .sheet(isPresented: $managing) {
            LocalAPITokensSheet(api: api)
        }
    }
}

struct LocalAPITokensSheet: View {
    let api: LocalAPIController
    @Environment(\.dismiss) private var dismiss
    @HotDefault("app.appearance") private var appearanceRaw = AppAppearance.dark.rawValue

    private var tokens: [APIToken] { api.allKeys }
    @State private var newName = ""
    @State private var newScope: APIScope = .control
    @State private var mintedSecret: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Access Keys")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    
                    .keyboardShortcut(.defaultAction)
            }
            Text("Give each device its own key. The access level decides what that device is allowed to do — a higher level includes everything below it.")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)

            if let mintedSecret {
                mintedBanner(mintedSecret)
            }

            if tokens.isEmpty {
                Text("No keys yet — nothing can connect until you create one.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(tokens) { token in
                        tokenRow(token)
                        if token.id != tokens.last?.id {
                            Divider().padding(.leading, 10)
                        }
                    }
                }
                .background(
                    Color.cardSurface,
                    in: RoundedRectangle.standard(CornerStandard.element)
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Name this device (e.g. Companion, Stream Deck)", text: $newName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(6)
                        .background(
                            Color.primary.opacity(0.05),
                            in: RoundedRectangle.standard(CornerStandard.element)
                        )
                    QuietMenuChip(title: newScope.label) {
                        ForEach(APIScope.allCases, id: \.self) { scope in
                            Button(scope.label) { newScope = scope }
                        }
                    }
                    Button("Create") {
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty else { return }
                        let minted = api.tokens.create(name: name, scope: newScope)
                        mintedSecret = minted.secret
                        copied = false
                        newName = ""
                        api.keysDidChange()
                    }
                    
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text(newScope.explanation)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 480)
        .background(Color.basePlane)
        .preferredColorScheme((AppAppearance(rawValue: appearanceRaw) ?? .dark).colorScheme)
    }

    private func mintedBanner(_ secret: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Copy this key now — it won't be shown again.")
                .font(.caption.weight(.semibold))
            HStack(spacing: 8) {
                Text(secret)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(secret, forType: .string)
                    copied = true
                }
                .controlSize(.mini)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.green.opacity(0.12),
            in: RoundedRectangle.standard(CornerStandard.element)
        )
    }

    private func tokenRow(_ token: APIToken) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(token.name)
                    .font(.system(size: 11, weight: .medium))
                Text("\(token.prefix)…  ·  created \(token.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Text(token.scope.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
            Button {

                api.revokeKey(id: token.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Revoke — a device using this key loses access immediately")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}
