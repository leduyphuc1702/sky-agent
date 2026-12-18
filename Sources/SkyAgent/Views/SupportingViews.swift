import AppKit
import SwiftUI

// MARK: - Notes window

struct NotesView: View {
    enum Section: String, CaseIterable, Identifiable {
        case permanent
        case current

        var id: String { rawValue }
    }

    @ObservedObject var model: AppModel
    @State private var selection: Section? = .permanent
    @AppStorage("skydive.permanentMemoryText") private var permanentMemory = ""
    @AppStorage("skydive.permanentMemoryWords") private var permanentMemoryWords = 1500.0

    private var wordCount: Int {
        permanentMemory.split { $0.isWhitespace || $0.isNewline }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 214)
            Divider()
            Group {
                if selection == .permanent {
                    permanentPane
                } else {
                    currentNotesPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
        }
        .frame(minWidth: 620, minHeight: 460)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                SwiftUI.Section("Permanent") {
                    Label("Permanent memory", systemImage: "brain")
                        .tag(Section.permanent)
                }
                SwiftUI.Section("Current Task") {
                    Label(model.isReconnecting ? "Notes Unavailable" : "No Current Notes", systemImage: "note.text")
                        .tag(Section.current)
                }
            }
            .listStyle(.sidebar)

            Divider()

            Toggle(isOn: Binding(
                get: { model.settings.notesAlwaysOnTop },
                set: { model.settings.notesAlwaysOnTop = $0 }
            )) {
                Label("Keeping Notes Window on Top", systemImage: "pin")
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(12)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }

    private var permanentPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Permanent memory")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.primary)
                    Text("SkyAgent remembers this across tasks.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Image(systemName: "brain")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.skyAccent)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.skyAccent.opacity(0.10)))
                }
            }
            .padding(22)

            ZStack(alignment: .topLeading) {
                if permanentMemory.isEmpty {
                    Text("Add preferences, people, places, and anything else SkyAgent should remember.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.secondary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $permanentMemory)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
            .padding(.horizontal, 22)
            .padding(.bottom, 10)

            HStack {
                Text("\(wordCount) / \(Int(permanentMemoryWords)) words")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(wordCount > Int(permanentMemoryWords) ? Color.red : Color.secondary)
                Spacer()
                Button("Clear") {
                    permanentMemory = ""
                }
                .disabled(permanentMemory.isEmpty)
                .controlSize(.small)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
    }

    private var currentNotesPane: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.skyAccent.opacity(0.08))
                    .frame(width: 78, height: 78)
                Image(systemName: model.isReconnecting ? "wifi.exclamationmark" : "note.text")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.skyAccent.opacity(0.85))
            }
            Text(model.isReconnecting ? "Notes Unavailable" : "No Current Notes")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.primary)
            Text(model.isReconnecting
                 ? "Notes will be available again when the connection is restored."
                 : "SkyAgent writes notes while it works on a task. Start a task from the composer and they’ll show up here.")
                .font(.system(size: 13))
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            if let task = model.tasks.last, !model.isReconnecting {
                Text(task.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.055)))
                    .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Connection Log window

struct ConnectionLogView: View {
    @ObservedObject var model: AppModel
    @State private var selectedChannel: LogEntry.Channel?
    @State private var searchText = ""

    private var filtered: [LogEntry] {
        model.logs.filter { entry in
            let matchesChannel = selectedChannel == nil || entry.channel == selectedChannel
            let matchesSearch = searchText.isEmpty || entry.text.localizedCaseInsensitiveContains(searchText)
            return matchesChannel && matchesSearch
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            channelBar
            Divider()
            content
        }
        .frame(minWidth: 720, minHeight: 460)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.skyAccent.opacity(0.12))
                    .frame(width: 34, height: 34)
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.skyAccent)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Connection Log")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Text("Live view of model, client, and command events")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill((model.composer.voiceInput.isLive || model.isWorking) ? Color(red: 0.16, green: 0.72, blue: 0.44) : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(model.isWorking ? "Working" : (model.composer.voiceInput.isLive ? "Live" : "Idle"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }

    private var channelBar: some View {
        HStack(spacing: 8) {
            channelChip(title: "All", channel: nil)
            ForEach(LogEntry.Channel.allCases, id: \.rawValue) { channel in
                channelChip(title: channel.rawValue, channel: channel)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.secondary)
                TextField("Filter", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 110)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
    }

    private func channelChip(title: String, channel: LogEntry.Channel?) -> some View {
        let selected = selectedChannel == channel
        return Button {
            selectedChannel = channel
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? Color.skyAccent : Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        if filtered.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Color.secondary.opacity(0.65))
                Text("No events yet")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Text("Run a task or use the composer to see model thinking, network events, response progress, and acknowledged commands here.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button("Run Demo Task") {
                    model.startTask(title: "Make a prop plane animation", demoSequence: true)
                }
                .controlSize(.regular)
                .padding(.top, 4)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filtered) { entry in
                        logRow(entry)
                        Divider().opacity(0.5)
                    }
                }
                .padding(.vertical, 4)
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
        }
    }

    private func logRow(_ entry: LogEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(channelColor(entry.channel))
                .frame(width: 7, height: 7)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(entry.channel.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(channelColor(entry.channel))
                    Text(entry.time, format: .dateTime.hour().minute().second())
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Color.secondary.opacity(0.75))
                }
                Text(entry.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }

    private func channelColor(_ channel: LogEntry.Channel) -> Color {
        switch channel {
        case .thinking: Color(red: 0.46, green: 0.36, blue: 0.92)
        case .client: Color(red: 0.12, green: 0.56, blue: 0.86)
        case .progress: Color.skyAccent
        case .commands: Color(red: 0.14, green: 0.64, blue: 0.40)
        }
    }
}

// MARK: - Feedback window

struct FeedbackView: View {
    @ObservedObject var model: AppModel
    @State private var rating: Int?
    @State private var note = ""
    @State private var sessionID: String = ""
    @State private var includeDiagnostics = true
    @State private var submitted = false
    @AppStorage("skydive.lastFeedbackAt") private var lastFeedbackAt = 0.0

    private var cooldownRemainingMinutes: Int {
        let elapsed = Date().timeIntervalSince1970 - lastFeedbackAt
        let remaining = 15 * 60 - elapsed
        guard remaining > 0 else { return 0 }
        return Int(ceil(remaining / 60))
    }

    private var canSubmit: Bool {
        (rating != nil || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && cooldownRemainingMinutes == 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                ratingPicker
                noteEditor
                sessionPicker
                diagnostics
                submitArea
            }
            .padding(28)
        }
        .frame(minWidth: 520, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.skyAccent.opacity(0.12))
                    .frame(width: 46, height: 46)
                BrandMarkView(size: 26, tint: .skyAccent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Feedback for SkyAgent")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Text("Tell us what worked and what didn’t.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.secondary)
            }
            Spacer()
        }
    }

    private var ratingPicker: some View {
        HStack(spacing: 12) {
            ratingButton(value: 1, symbol: "hand.thumbsup.fill", label: "Good")
            ratingButton(value: -1, symbol: "hand.thumbsdown.fill", label: "Bad")
            Spacer()
            if let rating {
                Text(rating > 0 ? "Thanks — glad it helped." : "Thanks — we’ll take a look.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    private func ratingButton(value: Int, symbol: String, label: String) -> some View {
        let selected = rating == value
        return Button {
            rating = selected ? nil : value
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                Text(label)
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.skyAccent : Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(selected ? Color.clear : Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
            }
        }
        .buttonStyle(.plain)
    }

    private var noteEditor: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Note")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary)
            ZStack(alignment: .topLeading) {
                if note.isEmpty {
                    Text("What happened? What did you expect?")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary.opacity(0.75))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $note)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(6)
            }
            .frame(minHeight: 130)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
    }

    private var sessionPicker: some View {
        HStack {
            Text("Session")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary)
            Spacer()
            Picker("Session", selection: $sessionID) {
                Text("No session").tag("")
                ForEach(model.tasks) { task in
                    Text(task.title).tag(String(task.id))
                }
            }
            .labelsHidden()
            .frame(width: 240)
        }
    }

    private var diagnostics: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Include diagnostics", isOn: $includeDiagnostics)
                    .font(.system(size: 12.5))
                if includeDiagnostics {
                    Text("SkyAgent \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0") · macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · Composer: \(model.composer.form.debugName) · Reasoning: \(model.composer.reasoning.title) · Events: \(model.logs.count)")
                        .font(.system(size: 11.5).monospaced())
                        .foregroundStyle(Color.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 8)
        } label: {
            Text("Diagnostics")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private var submitArea: some View {
        if submitted {
            HStack(spacing: 9) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(red: 0.12, green: 0.65, blue: 0.40))
                Text("Thanks for your feedback.")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Spacer()
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(red: 0.12, green: 0.65, blue: 0.40).opacity(0.09))
            )
        }

        VStack(alignment: .leading, spacing: 8) {
            Button {
                submit()
            } label: {
                Text("Send Feedback")
                    .font(SkyTypography.button)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(canSubmit ? Color.skyAccent : Color.skyAccent.opacity(0.35))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)

            if cooldownRemainingMinutes > 0 {
                Text(submitted
                     ? "You can send more feedback in \(cooldownRemainingMinutes) minute\(cooldownRemainingMinutes == 1 ? "" : "s")."
                     : "You can send feedback again in \(cooldownRemainingMinutes) minute\(cooldownRemainingMinutes == 1 ? "" : "s").")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.secondary)
            } else {
                Text("Feedback is limited to once every 15 minutes. Diagnostics are only shared when the toggle is on.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        lastFeedbackAt = Date().timeIntervalSince1970
        submitted = true
        note = ""
    }
}
