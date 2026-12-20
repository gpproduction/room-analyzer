import SwiftUI
import AnalyzerEngine

/// ⌘, : Backstage, the RTA and launching at login.
struct SettingsView: View {
    @EnvironmentObject var a: Analyzer
    @State private var address = ""
    @State private var name = ""
    @State private var key = ""
    @State private var showKey = false

    var body: some View {
        Form {
            Section("Backstage") {
                TextField("Address", text: $address, prompt: Text("192.168.1.100:8080"))
                    .onSubmit(saveBackstage)
                HStack {
                    if showKey { TextField("Key", text: $key) } else { SecureField("Key", text: $key) }
                    Button(showKey ? "Hide" : "Show") { showKey.toggle() }
                }
                .onSubmit(saveBackstage)
                TextField("This Mac's name in Backstage", text: $name, prompt: Text("FOH Mac"))
                    .onSubmit(saveBackstage)
                HStack {
                    Text("Copy the key from Backstage: Admin → Settings → Room Analyzer → Copy key.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save", action: saveBackstage).keyboardShortcut(.defaultAction)
                }
                Text(ConnectionPanel.describe(a.connection)).font(.caption)
            }
            Section("Spectrum") {
                Picker("Bands", selection: rta(\.resolution)) {
                    Text("⅓ octave").tag(BandResolution.third)
                    Text("⅙ octave").tag(BandResolution.sixth)
                }
                Picker("FFT size", selection: rta(\.fftSize)) {
                    ForEach(Spectrum.sizes, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Averaging", selection: rta(\.averaging)) {
                    Text("Fast (0.3 s)").tag(Averaging.fast)
                    Text("Medium (1 s)").tag(Averaging.medium)
                    Text("Slow (3 s)").tag(Averaging.slow)
                }
                Text("Bigger FFTs show the low bands more finely but react more slowly. 16384 is a good default.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("This Mac") {
                Toggle("Open Room Analyzer at login", isOn: Binding(get: { a.launchAtLogin }, set: { a.setLaunchAtLogin($0) }))
                LabeledContent("Setup file") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([a.store.url]) }
                }
            }
            UpdateSettings()
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear {
            address = a.config.backstage
            name = a.config.deviceName
            key = a.key
        }
    }

    private func saveBackstage() {
        let addr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if key != a.key { a.setKey(key) }
        a.store.update { $0.backstage = addr; $0.deviceName = n }
    }

    private func rta<V>(_ kp: WritableKeyPath<RTASettings, V>) -> Binding<V> {
        Binding(get: { a.config.rta[keyPath: kp] }, set: { v in a.store.update { $0.rta[keyPath: kp] = v } })
    }
}
