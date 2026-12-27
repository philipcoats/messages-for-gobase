import SwiftUI

/// The window: a fixed sidebar (Setup; Card Preview, Activity Log; Developer; Take66) and the page to its right.
struct ContentView: View {
    @EnvironmentObject private var model: MessagesModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // The standard Mac sidebar: full height under the window buttons, the title over the page. Always visible and
        // a fixed width, with no sidebar toggle.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            Sidebar()
                .frame(width: Sidebar.width)
                .navigationSplitViewColumnWidth(min: Sidebar.width, ideal: Sidebar.width, max: Sidebar.width)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch model.page {
                case .setup: SetupPage()
                case .preview: CardPreviewPage()
                case .log: ActivityLogPage()
                case .developer: DeveloperPage()
                }
            }
            .frame(minWidth: 770, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle("Messages for GoBase — \(model.page.title)")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { HeaderStatus() }
        }
        .onAppear {
            model.openWindowAction = openWindow
            model.recheckPermissions()
        }
    }
}

struct Sidebar: View {
    static let width: CGFloat = 230  // every row and the version on one line
    @EnvironmentObject private var model: MessagesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel("Settings")
            SidebarRow(page: .setup, warning: !model.setupComplete || model.problem != nil)
            SectionLabel("Card").padding(.top, 10)
            SidebarRow(page: .preview)
            SidebarRow(page: .log)
            Spacer()
            SidebarRow(page: .developer)
            Divider().padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 2) {
                Text("TAKE66")
                    .font(.system(size: 14, weight: .heavy))
                    .tracking(1.2)
                Text("A GoBase plug-in · \(MessagesModel.versionString)")
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }
}

private struct SidebarRow: View {
    @EnvironmentObject private var model: MessagesModel
    let page: Page
    var warning = false

    var body: some View {
        Button {
            model.page = page
        } label: {
            HStack(spacing: 8) {
                Image(systemName: page.symbol)
                    .frame(width: 18)
                Text(page.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if warning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Needs attention")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(Rectangle())
            .background(model.page == page ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}

/// The title bar's status as one icon: a warning when it isn't set up
/// or needs attention, a check when it's writing. Hover shows the words; click for details.
struct HeaderStatus: View {
    @EnvironmentObject private var model: MessagesModel
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .imageScale(.large)
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel(text)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.setupComplete {
                    HStack {
                        Button("Update Now") { model.refresh(force: true) }
                        Button("Open GoBase") { model.openGoBase() }
                    }
                }
            }
            .padding(14)
            .frame(width: 290)
        }
    }

    private var symbol: String {
        if model.problem != nil || !model.setupComplete { return "exclamationmark.triangle.fill" }
        return model.isLive ? "checkmark.circle.fill" : "clock"
    }

    private var color: Color {
        if model.problem != nil || !model.setupComplete { return .orange }
        return model.isLive ? .green : .secondary
    }

    private var text: String {
        if model.problem != nil { return "Needs attention" }
        guard model.setupComplete else { return "Not set up" }
        guard let write = model.lastWrite else { return "Starting" }
        return "Updated " + RelativeTime.short(write)
    }

    private var detail: String {
        if let problem = model.problem { return problem }
        guard model.setupComplete else { return "Finish the setup steps to start writing your Messages card." }
        guard model.readState == .good else { return "Reading Messages…" }
        let count = model.conversations.count
        return "\(count) unanswered conversation\(count == 1 ? "" : "s"). Checks every \(AppSettings.checkEveryMinutes) minutes and whenever Messages changes."
    }
}

// MARK: - Shared pieces

/// ⓘ: opens a short explanation on click (never hover-only).
struct InfoButton: View {
    let text: Text
    @State private var showing = false

    init(_ text: Text) { self.text = text }
    init(_ string: String) { self.text = Text(string) }

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More information")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            text
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(width: 300, alignment: .leading)
        }
    }
}

enum RelativeTime {
    /// "less than a minute ago", "12 min ago", "6:15 PM", "Yesterday at 9:34 PM", "Oct 29".
    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "less than a minute ago" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInYesterday(date) { return "Yesterday at \(time)" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
