import BackfetchCore
import SwiftUI

/// The setup window: one step at a time.
struct SetupView: View {
    @Bindable var model: SetupModel
    var close: () -> Void
    /// Some pictures show more of it.
    var height = 640.0

    /// Where the window scrolls to.
    private enum Target { case top, problem }

    var body: some View {
        ScrollViewReader { scroll in
            PanelWindow(
                title: model.title, heading: LocalizedStringKey(heading),
                note: model.opensExisting ? "Restore from an existing backup" : nil,
                step: stepNumber, dogHasFile: dogHasFile
            ) {
                VStack(alignment: .leading, spacing: 18) { step }.id(Target.top)
                if let problem = model.problem { ProblemText(problem).id(Target.problem) }
            } footer: {
                footer
            }
            // A page can come by itself, and the comparison with the disk changes with the list below it.
            .onChange(of: [heading, model.diskResult ?? ""]) { _, new in
                AccessibilityNotification.Announcement(new.joined(separator: ". ")).post()
            }
            .onChange(of: model.step) { scroll.scrollTo(Target.top, anchor: .top) }
            // It may be further down than the window reaches.
            .onChange(of: model.problem) {
                if model.problem != nil { scroll.scrollTo(Target.problem, anchor: .bottom) }
            }
        }
        .frame(width: 820, height: height)
    }

    /// The last page is no step any more.
    private var stepNumber: (number: Int, count: Int)? {
        guard !model.opensExisting, model.step != .done,
            let index = model.steps.firstIndex(of: model.step)
        else { return nil }
        return (index + 1, model.steps.count - 1)
    }

    /// Not while Backfetch waits for something from the user.
    private var dogHasFile: Bool {
        switch model.step {
        case .destination: !model.opensExisting
        case .files, .sheet: true
        case .space: !model.isDiskTooSmall
        case .folders, .check: false
        case .done: model.problem == nil
        }
    }

    private var heading: String {
        switch model.step {
        case .destination:
            if model.opensExisting {
                "Where is your backup?"
            } else {
                model.isFurther
                    ? "Where else should your backups go?" : "Where should your backups go?"
            }
        case .files: "What should be backed up?"
        case .folders: "Let Backfetch open your folders"
        case .space:
            if model.kind != .disk {
                "How much space may the backups use?"
            } else {
                model.isDiskTooSmall
                    ? "The disk looks too small"
                    : model.isDiskLargeEnough
                        ? "The disk looks large enough" : "Is the disk large enough?"
            }
        case .sheet: "Print your recovery sheet"
        case .check: "Do you have the sheet?"
        case .done:
            if model.problem == nil {
                model.isFurther
                    ? "The first backup there is starting" : "Your first backup is starting"
            } else {
                model.isFurther ? "The new location is set up" : "Backfetch is set up"
            }
        }
    }

    @ViewBuilder private var step: some View {
        switch model.step {
        case .destination: DestinationStep(model: model)
        case .files: FilesStep(model: model)
        case .folders: FoldersStep(model: model)
        case .space where model.kind == .disk: DiskStep(model: model)
        case .space:
            SizeLimitFields(
                form: $model.sizeLimit, isMeasuring: model.isMeasuring,
                note: "You can change this later, in Settings."
            ) {
                model.start { await $0.suggestSizeLimit() }
            }
        case .sheet: SheetStep(model: model)
        case .check: CheckStep(model: model)
        case .done:
            if model.problem == nil {
                DoneStep(
                    isFurther: model.isFurther, text: model.firstBackupText,
                    choice: model.choiceText)
            }
            if let reminder = model.reminder { ProblemText(reminder) }
        }
    }

    @ViewBuilder private var footer: some View {
        if model.canGoBack {
            Button("Back") { model.start { await $0.back() } }.buttonStyle(.secondary)
        } else if model.step == .destination && !model.isBusy {
            Button("Restore from an Existing Backup…") { model.chooseExisting(true) }
                .buttonStyle(.secondary)
        }
        Spacer(minLength: 0)
        if model.isBusy {
            Spinner().accessibilityLabel("Please wait")
        }
        if model.canStop {
            Button("Cancel", action: model.stop)
                .isCancelButton()
        }
        if model.step == .done {
            Button("Done", action: close).isDefaultButton()
        } else {
            Button(continueTitle) { model.start { await $0.next() } }
                .isDefaultButton()
                .disabled(!model.canContinue)
        }
    }

    private var continueTitle: LocalizedStringKey {
        if model.opensExisting { return "Open Backup" }
        if model.step == .space, model.isDiskTooSmall { return "Continue Anyway" }
        return model.step == .check ? "Start First Backup" : "Continue"
    }
}

private struct DestinationStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        SegmentedChoice(
            "Backups go to", selection: $model.kind,
            options: [
                (.disk, "Disk"), (.server, "Server (SFTP)"), (.s3, "Cloud storage (S3)"),
            ]
        )
        .disabled(model.isBusy)
        Group {
            switch model.kind {
            case .disk: disk
            case .server: server
            case .s3: s3
            }
            if model.opensExisting {
                // Below its name, so that the whole key can be seen and compared.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recovery key").textStyle(.body).accessibilityHidden(true)
                    InputField(
                        "Recovery key", text: $model.typedKey,
                        placeholder: "From your recovery sheet", style: .code(14, lineHeight: 20))
                }
            }
            if !notes.isEmpty { Notes(notes) }
        }
        .disabled(model.isBusy)
    }

    /// So that all fields below each other begin at the same place. Nil for a single one.
    private var labelWidth: CGFloat? {
        switch model.kind {
        case .disk: nil
        case .server: 80
        case .s3: 124
        }
    }

    private var notes: [LocalizedStringKey] {
        if model.opensExisting {
            return [
                "If you have several recovery sheets, any one of them is enough.",
                "Backfetch does not save the key, and changes nothing in this backup.",
                "Your files come back into a new folder. Nothing is overwritten.",
            ]
        }
        var notes: [LocalizedStringKey] = []
        if model.kind == .disk {
            notes = [
                "Your backups are encrypted. Nobody can read them without your recovery key.",
                "Other files on the disk are not touched.",
                "If macOS asks whether Backfetch may open the disk, click “Allow”.",
            ]
        }
        if model.kind == .disk {
            notes.append("Connect this disk at least once a week, or Backfetch reminds you.")
        } else if model.isFurther {
            notes.append(
                "Best is a server or provider that you do not use for another backup location.")
        }
        return notes
    }

    @ViewBuilder private var disk: some View {
        Text(
            model.opensExisting
                ? "Connect the disk with your backup, and choose the backup folder on it. Its name is “Backfetch”, unless you chose another one."
                : "Choose a disk that you connect to this Mac, for example with USB. Backfetch makes a folder of its own on it."
        )
        .textStyle(.body)
        LinedGroup {
            HStack(spacing: 12) {
                DiskSymbol()
                Group {
                    if let place = model.place {
                        Text(
                            model.short(
                                (place.path(percentEncoded: false) as NSString).standardizingPath)
                        )
                        .textStyle(.body)
                    } else {
                        Text(model.opensExisting ? "No folder chosen yet" : "No disk chosen yet")
                            .textStyle(.body).foregroundStyle(Palette.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(
                    model.opensExisting ? "Choose Folder…" : "Choose Disk…",
                    action: model.pickFolder
                )
                .buttonStyle(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(minHeight: 56)
        }
        if !model.opensExisting && model.place != nil {
            field("Name of the folder", "Backfetch", $model.folderName)
        }
    }

    @ViewBuilder private var server: some View {
        Text(
            model.opensExisting
                ? "These details are on your recovery sheet."
                : "Your server or storage provider tells you these details. If you can, use an account that can only reach the backup folder."
        )
        .textStyle(.body)
        VStack(spacing: 8) {
            field("Server", "backup.example.com", $model.server.host, labelWidth: labelWidth)
            field("Port", "22", $model.server.port, labelWidth: labelWidth)
            field("User name", nil, $model.server.user, labelWidth: labelWidth)
            field("Folder", "backups/mac", $model.server.path, labelWidth: labelWidth)
        }
        if let keys = model.sshKeys {
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "1. Add this line to the file “authorized_keys” on the server, or paste it on your provider’s page for SSH keys:"
                )
                .textStyle(.body)
                HStack(spacing: 12) {
                    // “Copy” takes all of it.
                    Text(keys.ours).textStyle(.code(12, lineHeight: 17))
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy") { model.copyOurKey() }
                        .buttonStyle(.small).accessibilityLabel("Copy the line")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "2. Compare this fingerprint with the one that your server or provider shows. Only then is it really your server:"
                )
                .textStyle(.body)
                Text(keys.server.fingerprint).textStyle(.code(12, lineHeight: 17))
                    .textSelection(.enabled)
            }
            Toggle(isOn: $model.isServerConfirmed) {
                Text("I have added the line, and the fingerprint is the same").textStyle(.body)
            }
            .toggleStyle(.tickBox)
        } else {
            Button("Connect") { model.start { await $0.connect() } }
                .buttonStyle(.secondary).disabled(!model.server.isFilled)
        }
    }

    @ViewBuilder private var s3: some View {
        Text(
            model.opensExisting
                ? "These details are on your recovery sheet, except for the two access keys. You get those from your storage provider."
                : "Your storage provider tells you these details. If you can, use keys that only work for this one bucket."
        )
        .textStyle(.body)
        VStack(spacing: 10) {
            field("Address", "https://s3.example.com", $model.s3.endpoint, labelWidth: labelWidth)
            field("Region", "eu-central-1", $model.s3.region, labelWidth: labelWidth)
            field("Bucket", nil, $model.s3.bucket, labelWidth: labelWidth)
            field("Folder (optional)", nil, $model.s3.folder, labelWidth: labelWidth)
            field("Access key", nil, $model.s3.keyID, labelWidth: labelWidth)
            field("Secret key", nil, $model.s3.secret, labelWidth: labelWidth, isSecret: true)
        }
    }

    private func field(
        _ name: LocalizedStringKey, _ example: String?, _ text: Binding<String>,
        labelWidth: CGFloat? = nil, isSecret: Bool = false
    ) -> some View {
        HStack(spacing: 12) {
            Text(name).textStyle(.body).frame(width: labelWidth, alignment: .leading)
                .accessibilityHidden(true)
            InputField(name, text: text, placeholder: example, isSecret: isSecret)
        }
    }
}

private struct FilesStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        LinedGroup { BackupChoices(appData: $model.includesAppData) }
        LeaveOutSection(
            model: model,
            remark: "What is in this list is not backed up. You can change it later, in Settings.")
        Notes(
            "Not included yet: photos that are only in iCloud, other disks, and other cloud services such as Dropbox."
        )
    }
}

/// The list of what is left out, under its own title. Only one line as long as nothing is.
private struct LeaveOutSection: View {
    var model: SetupModel
    var remark: LocalizedStringKey?

    var body: some View {
        if model.selection.leftOut.isEmpty {
            LinedGroup {
                GroupLine("Leave out", detail: "Nothing is left out.") {
                    Button("Choose…") { model.start { await $0.pickItemsToLeaveOut() } }
                        .buttonStyle(.small)
                        .accessibilityLabel("Choose files and folders to leave out")
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                model.start { await $0.leaveOut(files) }
                return !files.isEmpty
            }
            .disabled(model.isBusy)
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Leave out").textStyle(.sectionTitle).accessibilityAddTraits(.isHeader)
            LeaveOutList(
                paths: model.selection.leftOut, short: model.short,
                add: { model.start { await $0.pickItemsToLeaveOut() } },
                drop: { files in model.start { await $0.leaveOut(files) } },
                include: { paths in model.start { await $0.include(paths) } },
                canInclude: model.canInclude)
            if let remark {
                Text(remark).textStyle(.small).foregroundStyle(Palette.secondaryText)
            }
        }
        .disabled(model.isBusy)
    }
}

/// Whether everything fits on the disk, and what could be left out.
private struct DiskStep: View {
    var model: SetupModel

    var body: some View {
        if model.isMeasuring {
            Text(
                "Backfetch is adding up the size of your files. This can take a few minutes. It does not read or download them."
            )
            .textStyle(.body)
            Text(
                "If you do not want to wait, click “Cancel”. You can then continue without the size."
            )
            .textStyle(.body).foregroundStyle(Palette.secondaryText)
        } else {
            result
            Text(
                model.isFurther
                    ? "What you leave out is no longer backed up at any of your backup locations."
                    : "What you leave out is not backed up. You can change it later, in Settings."
            )
            .textStyle(.body)
            if !model.largestFolders.isEmpty { largest }
            LeaveOutSection(
                model: model,
                remark: model.isFurther
                    ? "What you add counts as soon as this location is set up. Older backups keep what is in them."
                    : nil)
            Button("Measure Again") { model.start { await $0.checkDisk(isNew: true) } }
                .buttonStyle(.secondary).disabled(model.isBusy)
        }
    }

    @ViewBuilder private var result: some View {
        if let result = model.diskResult {
            if model.isDiskTooSmall {
                ProblemText(result)
            } else {
                Text(result).textStyle(.body)
            }
        }
        if let unmeasured = model.filesSize?.unmeasured, !unmeasured.isEmpty {
            Text(
                "It can be more, because Backfetch could not measure everything, such as folders that are only in iCloud. Not measured: \(names(unmeasured))."
            )
            .textStyle(.body)
        }
        if model.isDiskTooSmall {
            Text(
                "You can also continue anyway. Backfetch compresses files, so they may still fit. If not, the backup fails and Backfetch tells you. Nothing happens to the files on your Mac."
            )
            .textStyle(.body)
        } else if !model.isDiskLargeEnough {
            Text(
                "If you think that all your files fit, just continue. If they do not, the backup fails and Backfetch tells you. Nothing happens to the files on your Mac."
            )
            .textStyle(.body)
        }
    }

    private var largest: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Largest folders").textStyle(.sectionTitle).accessibilityAddTraits(.isHeader)
            LinedGroup {
                ForEach(model.largestFolders, id: \.path) { row($0) }
            }
        }
    }

    private func row(_ folder: FilesSize.Folder) -> some View {
        let name = model.short(folder.path)
        let isLeftOut = model.isLeftOut(folder)
        return GroupLine(name, isDense: true) {
            // Not as a value, which would make room for a long name. The size is what people decide by.
            Text((isLeftOut ? "Left out, " : "") + folder.bytes.bytesInEnglish())
                .textStyle(.small).foregroundStyle(Palette.secondaryText).fixedSize()
            Button(isLeftOut ? "Include" : "Leave Out") {
                if Self.isSecondClick { return }
                model.start {
                    if isLeftOut {
                        await $0.include([folder.path])
                    } else {
                        await $0.leaveOut(paths: [folder.path])
                    }
                }
            }
            .buttonStyle(.small)
            .disabled(model.isBusy || isLeftOut && !model.canInclude(folder.path))
            .accessibilityLabel(isLeftOut ? "Back up \(name) again" : "Leave out \(name)")
            // Both words fit, so that all sizes end below each other.
            .fixedSize().frame(width: 96, alignment: .trailing)
        }
        .lineLimit(1).truncationMode(.middle)
        .help(name)
    }

    /// Of a double click, which must not take back at once what the first click did.
    private static var isSecondClick: Bool {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp else { return false }
        return event.clickCount > 1
    }

    private func names(_ paths: [String]) -> String {
        let names = paths.prefix(3).map { "“\(model.short($0))”" }.joined(separator: ", ")
        return paths.count > 3 ? "\(names) and \(paths.count - 3) more" : names
    }
}

private struct FoldersStep: View {
    var model: SetupModel

    private var needsFullDiskAccess: Bool { model.includesAppData }
    /// Without Full Disk Access, macOS can refuse hundreds of them. Then one switch helps, and not one for each folder.
    private var shownFolders: Int { needsFullDiskAccess ? 3 : 8 }

    var body: some View {
        if needsFullDiskAccess { fullDiskAccess } else { explanation }
        // Above the answers, or a long list would push them out of the window.
        if !model.isAskingForFolders || needsFullDiskAccess { buttons }
        if model.isAskingForFolders {
            Text(
                "Please answer the questions of macOS. They appear one after the other. If you cancel, you can start again here."
            )
            .textStyle(.body)
        } else {
            answers
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if needsFullDiskAccess {
                Button("Open System Settings", action: model.openFullDiskAccess)
            }
            if !model.isAskingForFolders {
                Button(checkTitle) { model.start { await $0.askForFolders() } }
                    .disabled(model.isBusy)
            }
        }
        .buttonStyle(.secondary)
    }

    private var checkTitle: String {
        if model.access != nil { return "Check Again" }
        return needsFullDiskAccess ? "Check Now" : "Ask Me Now"
    }

    @ViewBuilder private var explanation: some View {
        Text(
            "macOS protects your files and asks you about them, one place after the other. Allow access each time."
        )
        .textStyle(.body)
        // Lower when the answers come below it.
        let isDense = model.access != nil
        LinedGroup {
            GroupLine("Desktop, Documents and Downloads", isDense: isDense)
            GroupLine("iCloud Drive and the files that apps keep in iCloud", isDense: isDense)
            GroupLine("Music, movies and pictures", isDense: isDense)
        }
        remark("Backfetch only opens the folders now. It does not read or download any files yet.")
    }

    @ViewBuilder private var fullDiskAccess: some View {
        Text("For “App data”, Backfetch needs Full Disk Access:").textStyle(.body)
        LinedGroup {
            GroupLine("1. Open System Settings with the button below.")
            GroupLine(
                "2. Turn on Backfetch in the list. macOS may ask for Touch ID or your password.",
                detail:
                    "If macOS lets you choose, give access to everything, not only to some folders. If Backfetch is not in the list, click “\(checkTitle)” first, or add it with +."
            )
            GroupLine(
                "3. Come back here and click “\(checkTitle)”.")
        }
        remark(
            "macOS may want to reopen Backfetch. Setup then begins again, but your choice of what to back up is kept."
        )
    }

    @ViewBuilder private var answers: some View {
        if !model.blocked.isEmpty {
            ProblemText(
                """
                Backfetch cannot open everything yet. Allow it in System Settings under “Privacy & \
                Security”, or leave the folder out. Otherwise no backup would be complete.
                """)
            LinedGroup {
                ForEach(model.blocked.prefix(shownFolders), id: \.path) { folder in
                    GroupLine(
                        model.short(folder.path),
                        detail: folder.answer == .refused ? "Not allowed" : "Not answered yet",
                        isDense: true
                    ) {
                        Button("Leave Out") { model.start { await $0.leaveOut(folder) } }
                            .buttonStyle(.small)
                            .disabled(model.isBusy)
                            .accessibilityLabel("Leave out \(model.short(folder.path))")
                    }
                }
                if model.blocked.count > shownFolders {
                    GroupLine(
                        "And \(model.blocked.count - shownFolders) more",
                        detail: model.includesAppData
                            ? "To back up without the data of apps, go back and turn off “App data”."
                            : nil, isDense: true)
                }
            }
        }
        if !model.selection.leftOut.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(model.selection.leftOut, id: \.self) { path in
                    remark("Left out: \(model.short(path))")
                }
            }
        }
    }

    private func remark(_ text: LocalizedStringKey) -> some View {
        Text(text).textStyle(.body).foregroundStyle(Palette.secondaryText)
    }
}

private struct SheetStep: View {
    var model: SetupModel

    var body: some View {
        Text(
            "If this Mac is lost or broken, you need this sheet to get your files back. Without the key on it, nobody can open your backups. We do not have a copy."
        )
        .textStyle(.body)
        if let sheet = model.sheet { SheetCard(sheet: sheet) }
        if model.isFurther {
            Text(
                "The key is the same for all your backup locations, but each sheet says where its backup is. Keep all of them."
            )
            .textStyle(.body)
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Keep this somewhere other than on this Mac.").textStyle(.smallTitle)
            Text(
                "Do not save it as a file on this Mac or in iCloud Drive. You can also put the key into a password manager that you can open without this Mac."
            )
            .textStyle(.body).foregroundStyle(Palette.secondaryText)
        }
        HStack(spacing: 10) {
            Button("Print…") { model.start { await $0.printSheet() } }.buttonStyle(.primary)
            Button("Copy Key", action: model.copyKey).buttonStyle(.secondary)
        }
        .disabled(model.sheet == nil)
    }
}

/// The lines of the recovery sheet that matter most.
struct SheetCard: View {
    var sheet: RecoverySheet

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            part("Recovery key") {
                ViewThatFits(in: .horizontal) {
                    key(sheet.key.text).fixedSize()
                    key(onTwoLines)
                }
            }
            part("Where the backup is") {
                Text(place).textStyle(.code(13, lineHeight: 19)).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func part(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View)
        -> some View
    {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).textStyle(.smallTitle)
            content()
        }
    }

    /// Not selectable: only "Copy Key" keeps it from other devices and from clipboard managers.
    private func key(_ text: String) -> some View {
        Text(text).tracking(-0.15).textStyle(.code(15, lineHeight: 22))
    }

    private var place: String {
        sheet.place.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
    }

    /// Broken between the groups.
    private var onTwoLines: String {
        let groups = sheet.key.groups
        let half = groups.count / 2
        return groups.prefix(half).joined(separator: "-") + "-\n"
            + groups.dropFirst(half).joined(separator: "-")
    }
}

private struct CheckStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        Text(
            "The recovery key on your sheet has \(RecoveryKey.groupCount) groups of \(RecoveryKey.groupLength) characters. Type in these three. This makes sure that the sheet is there and can be read."
        )
        .textStyle(.body)
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(1...RecoveryKey.groupCount, id: \.self) { group($0) }
        }
        .disabled(model.isBusy)
        Text(
            "Count the groups from the left. The first backup starts after this. To print the sheet again, go back."
        )
        .textStyle(.body).foregroundStyle(Palette.secondaryText)
    }

    private static let style = TextStyle.code(16, lineHeight: 21)

    /// Four beside each other, or fewer if the groups are long.
    private var columns: [GridItem] {
        // A character of this font is not wider than 10 points, and a field has a margin.
        let needed = Double(RecoveryKey.groupLength) * 10 + 24
        return [GridItem(.adaptive(minimum: max(100, needed)), spacing: 10)]
    }

    /// Without a text of the key, it has to be typed in.
    @ViewBuilder private func group(_ number: Int) -> some View {
        if let text = model.shownGroups[number] {
            Text(text).textStyle(Self.style)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("Group \(number): \(text)")
                .speechSpellsOutCharacters()
        } else {
            InputField(
                "Group \(number)",
                text: Binding(
                    get: { model.typed[number] ?? "" }, set: { model.typed[number] = $0 }),
                style: Self.style, height: 40, alignment: .center
            )
            .autocorrectionDisabled()
        }
    }
}

private struct DoneStep: View {
    var isFurther: Bool
    var text: String
    /// What is backed up and what is not.
    var choice: String

    var body: some View {
        Text(text).textStyle(.body)
        Notes(
            isFurther
                ? "Backfetch backs up to one location after the other. If another backup is running, this one waits for its turn."
                : "After that, Backfetch backs up every hour by itself.",
            LocalizedStringKey(choice),
            "The dog in the menu bar shows how things are. It asks for you if something is wrong.")
    }
}
