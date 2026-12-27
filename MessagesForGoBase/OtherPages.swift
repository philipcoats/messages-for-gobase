import SwiftUI

/// Card Preview: what GoBase gets, as GoBase would list it.
struct CardPreviewPage: View {
    @EnvironmentObject private var model: MessagesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Card Preview").font(.title2.bold())
                InfoButton("What your GoBase card shows: one line per conversation with unread messages or reactions you haven’t answered, newest first. In GoBase each one can be dismissed, and its button opens the conversation in Messages (Messages itself, for a group).")
                Spacer()
                if model.fdaAllowed {
                    Button("Update Now") { model.refresh(force: true) }
                }
            }
            if !model.hasKey {
                Label("GoBase gets an empty card until the encryption key is saved.", systemImage: "lock.open")
                    .foregroundStyle(.secondary)
            }
            if !model.fdaAllowed {
                Text("Allow reading Messages in Setup, step 1.")
                    .foregroundStyle(.secondary)
            } else if !model.contactsAllowed {
                // Same as the card: without Contacts it asks for them, and shows no numbers in place of names.
                Text("Allow Contacts in Setup, step 2.")
                    .foregroundStyle(.secondary)
            } else if case .failed(let message) = model.readState {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            } else if model.readState == .notYet {
                Text("Reading Messages…")
                    .foregroundStyle(.secondary)
            } else if model.conversations.isEmpty {
                Text("No unanswered messages")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(model.conversations) { conversation in
                    PreviewRow(conversation: conversation)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }
}

private struct PreviewRow: View {
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: conversation.isGroup ? "person.2.fill" : (conversation.unknown ? "questionmark.bubble" : "message"))
                .foregroundStyle(conversation.unknown ? Color.secondary : Color.accentColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.name).fontWeight(.semibold)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text(RelativeTime.short(conversation.latest)).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private var detail: String? {
        var parts: [String] = []
        if conversation.unknown { parts.append("Unknown sender") }
        if conversation.unread > 1 { parts.append("\(conversation.unread) unread") }
        if let text = conversation.text { parts.append(text) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Activity Log: what happened since the app started (newest first).
struct ActivityLogPage: View {
    @EnvironmentObject private var model: MessagesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Activity Log").font(.title2.bold())
                InfoButton("What Messages for GoBase did since it started: reads, card updates, GoBase’s answers and any problems. Counts and events only; never message text.")
            }
            if model.entries.isEmpty {
                Text("Nothing yet").foregroundStyle(.secondary)
            } else {
                List(model.entries) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        Text(entry.date.formatted(date: .omitted, time: .standard))
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if entry.isProblem {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text(entry.text).textSelection(.enabled)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }
}

/// Developer: versions, paths and GoBase's last answer.
struct DeveloperPage: View {
    @EnvironmentObject private var model: MessagesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Developer").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                row("Version", MessagesModel.versionString)
                if let commit = MessagesModel.sourceCommit {
                    GridRow {
                        Text("Source").foregroundStyle(.secondary)
                        if let url = MessagesModel.sourceURL {
                            Link("Commit \(commit)", destination: url)
                        } else {
                            Text("Commit \(commit)").textSelection(.enabled)
                        }
                    }
                }
                row("Bundle ID", Bundle.main.bundleIdentifier ?? "?")
                row("App", Bundle.main.bundlePath)
                row("Messages database", ChatDB.path)
                row("GoBase folder", model.folderPath ?? "Not linked")
                row("Module id", MessagesModule.moduleID)
                row("Encrypted", model.hasKey ? "Yes" : "No")
                row("Last read", model.lastRead.map { RelativeTime.short($0) } ?? "Never")
                row("Last written", model.lastWrite.map { RelativeTime.short($0) } ?? "Never")
                row("GoBase says", model.gobaseVerdict ?? "No answer yet")
            }
            HStack {
                Button("Update Now") { model.refresh(force: true) }
                Button("Show Card File") { model.revealModuleFile() }
                    .disabled(model.folderPath == nil)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(2)
        }
    }
}
