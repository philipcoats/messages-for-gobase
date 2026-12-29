import SwiftUI

/// Setup: three numbered steps, one row each (number, title, ⓘ, status, buttons), the card's status, then options.
struct SetupPage: View {
    @EnvironmentObject private var model: MessagesModel
    @AppStorage(AppSettings.showTextKey) private var showText = false
    @AppStorage(AppSettings.showUnknownKey) private var showUnknown = false
    @AppStorage(AppSettings.lookBackKey) private var lookBack = 14
    @AppStorage(AppSettings.checkEveryKey) private var checkEvery = 5
    @AppStorage(AppSettings.menuBarIconKey) private var menuBarIcon = true
    @AppStorage(AppSettings.dockIconKey) private var dockIcon = true
    @State private var editingKey = false
    @State private var pastedKey = ""
    @State private var keyError: String?
    @State private var confirmingDisconnect = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Text("Setup").font(.title2.bold())
                    InfoButton("Puts your unanswered Messages conversations on a GoBase card. It only reads, on this Mac, and never sends or changes anything. The card reaches GoBase on your iPad through iCloud.")
                }

                VStack(spacing: 8) {
                    fullDiskAccessStep
                    contactsStep
                    keyStep
                }

                cardStatus

                if let problem = model.problem {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(problem).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }

                Divider()
                options
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        // The one step left, as an alert whose button does it.
        .alert("Finish Connecting to GoBase", isPresented: $model.finishConnecting) {
            Button("Choose GoBase Folder…") { model.link() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("The key from GoBase is saved. Choose GoBase’s folder in iCloud Drive so Messages for GoBase can write its card there.")
        }
        .alert("GoBase Key Not Saved", isPresented: Binding(get: { model.keyNotSaved != nil },
                                                             set: { if !$0 { model.keyNotSaved = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.keyNotSaved ?? "")
        }
    }

    // MARK: Steps

    // Step 1: choosing the Messages folder, with Full Disk Access only if that doesn't work.
    private var fullDiskAccessStep: some View {
        StepRow(index: 0, current: model.currentStep, done: model.fdaAllowed, title: "Allow Reading Messages",
                info: Text("A folder dialog opens at your Messages folder: just click **Choose**. macOS then lets Messages for GoBase read that folder, on this Mac only. It never sends, changes or deletes anything, and nothing leaves this Mac except the encrypted card. macOS remembers the folder you chose; it isn’t listed in System Settings. If choosing the folder doesn’t work on your Mac, this step offers **Full Disk Access** instead."),
                doneStatus: "Allowed", todoStatus: "Not Allowed",
                detail: Group {
                    if model.folderChoiceFailed {
                        HStack(spacing: 10) {
                            AppIconDrag()
                            Text("macOS didn’t allow it this way. Use **Full Disk Access** instead: drag this icon into the list, or turn on **Messages for GoBase** there.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("Only reads your Messages, on this Mac. Never sends, changes or deletes anything.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }) {
            if !model.fdaAllowed {
                if model.folderChoiceFailed {
                    Button("Open System Settings…") { model.openFullDiskAccessSettings() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Choose Messages Folder…") { model.chooseMessagesFolder() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        // Turns green on its own (Full Disk Access turned on in System Settings): check every 2 seconds while waiting.
        .task(id: model.fdaAllowed) {
            while !model.fdaAllowed, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                model.recheckPermissions()
            }
        }
    }

    private var contactsStep: some View {
        StepRow(index: 1, current: model.currentStep, done: model.contactsAllowed, title: "Allow Contacts",
                info: Text("Shows names instead of phone numbers and email addresses, and marks people who aren’t in Contacts as **Unknown sender**, like Messages does. Names are looked up on this Mac only."),
                doneStatus: "Allowed", todoStatus: "Not Allowed",
                detail: Text("Shows names instead of phone numbers on the card. Looked up on this Mac only.")
                    .font(.callout).foregroundStyle(.secondary)) {
            if !model.contactsAllowed {
                Button("Continue…") { model.allowContacts() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var keyStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            StepRow(index: 2, current: model.currentStep, done: model.hasKey && model.folderPath != nil, title: "Connect to GoBase",
                    info: Text("In GoBase on this Mac, add the **Messages** card (**Add Card…** › **Take66**) and click **Connect**, or use **Send Key Again** in the card’s settings. GoBase sends this app a key, and the card is encrypted with it: only your GoBase can read the card, and no other app can fake it. The key stays in this Mac’s Keychain. The card goes to GoBase’s folder in iCloud Drive, which the app finds by itself. **Add Key…** is for pasting a key you already have."),
                    doneStatus: "Connected", todoStatus: "Not Connected", framed: false,
                    detail: model.hasKey ? nil : Text("In GoBase, click **Connect** on the Messages card.")
                        .font(.callout).foregroundStyle(.secondary)) {
                if model.hasKey {
                    Button("Disconnect…") { confirmingDisconnect = true }
                        .confirmationDialog("Disconnect from GoBase?", isPresented: $confirmingDisconnect) {
                            Button("Disconnect", role: .destructive) {
                                // After this dialog has closed: disconnect() can ask a question of its own.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.disconnect() }
                            }
                        } message: {
                            Text("GoBase stops getting your card until you connect again.")
                        }
                } else if !editingKey {
                    Button("Add Key…") {
                        pastedKey = ""
                        keyError = nil
                        editingKey = true
                    }
                    Button("Open GoBase") { model.openGoBase() }
                        .buttonStyle(.borderedProminent)
                }
            }
            if editingKey && !model.hasKey {
                HStack(spacing: 8) {
                    Text("Key").foregroundStyle(.secondary)
                    SecureField("gobase-key-1:…", text: $pastedKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit(save)
                    Button("Cancel") {
                        editingKey = false
                        pastedKey = ""
                        keyError = nil
                    }
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(pastedKey.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.leading, 34)
                if let keyError {
                    Text(keyError).foregroundStyle(.red).font(.callout).padding(.leading, 34)
                }
            }
            // Never a state without its reason, with the one fix as a button when there is one.
            if let reason = model.waitingReason {
                HStack(spacing: 8) {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if model.hasKey, model.folderPath == nil || reason.hasPrefix("GoBase’s folder") {
                        Button("Choose GoBase Folder…") { model.link() }
                    } else if model.keyRemovedByGoBase || (!model.hasKey && GoBaseKey.legacyUnreadable) {
                        Button("Open GoBase") { model.openGoBase() }
                    }
                }
                .padding(.leading, 34)
            }
        }
        .stepFrame(highlighted: model.currentStep == 2, dimmed: false)
    }

    private func save() {
        if let error = model.saveKey(pastedKey) {
            keyError = error
        } else {
            editingKey = false
            pastedKey = ""
            keyError = nil
        }
    }

    // MARK: Card status

    private var cardStatus: some View {
        let live = model.isLive
        let accepted = live && model.deliveryNote == nil
        let rejected = model.gobaseRejection != nil && live
        let color: Color = accepted ? .green : (rejected ? .orange : .secondary)
        let count = model.conversations.count
        return HStack(spacing: 10) {
            Image(systemName: "bubble.left").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(accepted ? "Your card is live in GoBase" : (live ? "Card sent to GoBase" : "Not writing yet"))
                    .fontWeight(.semibold)
                    .foregroundStyle(color)
                if let note = model.deliveryNote {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            InfoButton(live
                       ? "Checks every few minutes and whenever Messages changes. GoBase reads the card from iCloud Drive and shows it on your Mac and iPad; it says here once GoBase has read it."
                       : "Nothing from Messages leaves this Mac until you connect to GoBase. Until then GoBase sees only an empty card.")
            Spacer()
            if rejected {
                Button("Open GoBase") { model.openGoBase() }
            }
            if live, let write = model.lastWrite {
                Text((model.readState == .good ? "\(count) unread · updated " : "Updated ") + RelativeTime.short(write))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Update Now") { model.refresh(force: true) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .background(accepted ? Color.green.opacity(0.08) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accepted ? Color.green.opacity(0.35) : Color.primary.opacity(0.1)))
    }

    // MARK: Options

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Options").font(.headline)
            HStack(alignment: .top, spacing: 16) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text("Message text").gridColumnAlignment(.trailing)
                        HStack(spacing: 8) {
                            Toggle("Message text", isOn: $showText).toggleStyle(.switch).labelsHidden()
                            Text(showText ? "Shown" : "Hidden").foregroundStyle(.secondary).font(.callout).fixedSize()
                            InfoButton(Text("Off by default: the card shows only who wrote and when. Turn on **Message text** to add a short preview of each latest message. It’s encrypted for GoBase either way."))
                        }
                    }
                    GridRow {
                        Text("Unknown senders").gridColumnAlignment(.trailing)
                        HStack(spacing: 8) {
                            Toggle("Unknown senders", isOn: $showUnknown).toggleStyle(.switch).labelsHidden()
                            Text(showUnknown ? "Shown" : "Hidden").foregroundStyle(.secondary).font(.callout).fixedSize()
                            InfoButton(Text("Hidden by default: conversations with someone who isn’t in your Contacts, like Messages’ **Unknown Senders** filter, are left out of the card and its count. Group chats always show. Needs Contacts access (step 2)."))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text("Look back").gridColumnAlignment(.trailing)
                        Picker("Look back", selection: $lookBack) {
                            Text("7 days").tag(7)
                            Text("14 days").tag(14)
                            Text("30 days").tag(30)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    GridRow {
                        Text("Check every")
                        Picker("Check every", selection: $checkEvery) {
                            Text("2 minutes").tag(2)
                            Text("5 minutes").tag(5)
                            Text("15 minutes").tag(15)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text("Open at login").gridColumnAlignment(.trailing)
                        Toggle("Open at login", isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) }))
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    GridRow {
                        Text("Menu bar icon")
                        Toggle("Menu bar icon", isOn: $menuBarIcon)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    GridRow {
                        Text("Dock icon")
                        Toggle("Dock icon", isOn: $dockIcon)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: showText) { model.optionsChanged() }
        .onChange(of: showUnknown) { model.optionsChanged() }
        .onChange(of: lookBack) { model.optionsChanged() }
        .onChange(of: checkEvery) { model.optionsChanged() }
        .onChange(of: dockIcon) {
            AppSettings.applyDockIcon()
            // When the app leaves the Dock, macOS brings another app forward a moment later. The user is using this
            // window, so it comes back in front after that; a plain activate() is refused by then.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                NSApp.activate(ignoringOtherApps: true)
                model.showWindow()
            }
        }
    }
}

/// One setup step on one row. Done = green check; current = blue number; later = greyed, no buttons.
private struct StepRow<Detail: View, Buttons: View>: View {
    let index: Int
    let current: Int
    let done: Bool
    let title: String
    let info: Text
    let doneStatus: String
    let todoStatus: String
    var framed = true
    /// Shown under the row only while this is the step to do.
    let detail: Detail?
    @ViewBuilder let buttons: () -> Buttons

    init(index: Int, current: Int, done: Bool, title: String, info: Text, doneStatus: String, todoStatus: String,
         framed: Bool = true, detail: Detail? = nil, @ViewBuilder buttons: @escaping () -> Buttons) {
        self.index = index; self.current = current; self.done = done; self.title = title; self.info = info
        self.doneStatus = doneStatus; self.todoStatus = todoStatus; self.framed = framed; self.detail = detail
        self.buttons = buttons
    }

    private var isCurrent: Bool { index == current && !done }
    private var isLater: Bool { index > current && !done }

    var body: some View {
        let row = HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(done ? Color.green : (isCurrent ? Color.accentColor : Color.clear))
                if !done && !isCurrent { Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.5) }
                if done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .accessibilityLabel("Done")
                } else {
                    Text("\(index + 1)").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                }
            }
            .frame(width: 24, height: 24)
            Text(title).font(.system(size: 14, weight: .semibold))
            InfoButton(info)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(done ? doneStatus : todoStatus)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }
            .frame(width: 112, alignment: .leading)
            HStack(spacing: 8) {
                if !isLater { buttons() }
            }
            .frame(width: 290, alignment: .trailing)
        }
        .frame(minHeight: 30)
        .opacity(isLater ? 0.55 : 1)
        let content = VStack(alignment: .leading, spacing: 8) {
            row
            if isCurrent, let detail { detail.padding(.leading, 34) }
        }

        if framed {
            content.stepFrame(highlighted: isCurrent, dimmed: isLater)
        } else {
            content
        }
    }

    private var statusColor: Color {
        if done { return .green }
        return isCurrent ? .red : .secondary
    }
}

private extension StepRow where Detail == EmptyView {
    init(index: Int, current: Int, done: Bool, title: String, info: Text, doneStatus: String, todoStatus: String,
         framed: Bool = true, @ViewBuilder buttons: @escaping () -> Buttons) {
        self.init(index: index, current: current, done: done, title: title, info: info, doneStatus: doneStatus,
                  todoStatus: todoStatus, framed: framed, detail: nil, buttons: buttons)
    }
}

/// The app's icon, to drag into System Settings' Full Disk Access list (a file URL to this copy of the app).
private struct AppIconDrag: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 36, height: 36)
            .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
            .help("Drag into the Full Disk Access list")
            .accessibilityLabel("Messages for GoBase icon, drag into the Full Disk Access list")
    }
}

private extension View {
    func stepFrame(highlighted: Bool, dimmed: Bool) -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(highlighted ? Color.accentColor.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
    }
}
