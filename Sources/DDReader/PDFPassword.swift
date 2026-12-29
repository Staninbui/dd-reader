import AppKit
import PDFKit

/// The password of the open file. A copy written of it must ask for the same one, and the file is
/// opened again for that, so the password is held while the file is open. It lives in memory only and
/// goes with the file: nothing here can be saved, and printing it shows no password.
struct PDFProtection: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let password: String
    /// Opened with the owner's password, which may change everything about the file.
    private let isOwner: Bool
    /// What the file lets a reader do, such as printing. A copy says the same.
    private let permissions: UInt

    /// `document` was just unlocked with `password`.
    init(_ document: PDFDocument, password: String) {
        self.password = password
        isOwner = document.permissionsStatus == .owner
        permissions = UInt(document.accessPermissions.rawValue)
    }

    var description: String { "PDFProtection" }
    var debugDescription: String { description }

    /// Unlocks `document` with the held password without exposing it.
    func unlock(_ document: PDFDocument) -> Bool {
        guard document.isLocked else { return true }
        return document.unlock(withPassword: password)
    }

    /// Opens `url` again. Nil when it can't be read, or asks for another password.
    static func document(at url: URL, _ protection: PDFProtection?) -> PDFDocument? {
        guard let document = PDFDocument(url: url) else { return nil }
        if document.isLocked {
            guard let protection, protection.unlock(document) else { return nil }
        }
        return document
    }

    /// For the file's own readers the copy keeps its limits: whoever knows only the password they
    /// typed doesn't become its owner.
    var writeOptions: [PDFDocumentWriteOption: Any] {
        [.userPasswordOption: password,
         // Older kinds of protection stop at 32 characters.
         .ownerPasswordOption: isOwner ? password : String(UUID().uuidString.prefix(30)),
         .accessPermissionsOption: NSNumber(value: permissions)]
    }

    /// A written file stays closed without the password and opens with it.
    func isKept(in file: URL) -> Bool {
        guard let copy = PDFDocument(url: file), copy.isLocked else { return false }
        return copy.unlock(withPassword: password)
    }
}

/// Asks for a file's password: once when it is opened, and again after a wrong one.
@MainActor
final class PasswordPrompt: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))

    init(fileName: String, again: Bool) {
        super.init()
        alert.messageText = again ? tr("密码不对，再试一次") : tr("「\(fileName)」有密码")
        alert.informativeText = again
            ? tr("「\(fileName)」还没有打开。看看大小写对不对，再输一次。")
            : tr("输入密码就能读。密码只用来打开这个文件，不会保存。你做的高亮、笔记和便签，还有查过的词和它所在的句子，照常存在这台 Mac 上，它们没有密码保护。")
        alert.addButton(withTitle: tr("打开"))
        alert.addButton(withTitle: tr("取消"))
        field.placeholderString = tr("密码")
        field.setAccessibilityLabel(tr("密码"))
        field.delegate = self
        alert.accessoryView = field
        typed()
    }

    func controlTextDidChange(_ notification: Notification) { typed() }

    /// Nothing typed, nothing to try.
    func typed() { alert.buttons[0].isEnabled = !field.stringValue.isEmpty }

    /// `then` gets what was typed; cancelling leaves everything as it was.
    static func ask(in window: NSWindow, fileName: String, again: Bool,
                    then: @escaping @MainActor (String) -> Void,
                    onCancel: (@MainActor () -> Void)? = nil) {
        let prompt = PasswordPrompt(fileName: fileName, again: again)
        prompt.alert.layout()
        prompt.alert.window.initialFirstResponder = prompt.field
        prompt.alert.beginSheetModal(for: window) { response in
            let password = prompt.field.stringValue
            prompt.field.stringValue = ""
            guard response == .alertFirstButtonReturn, !password.isEmpty else {
                if let onCancel {
                    DispatchQueue.main.async { MainActor.assumeIsolated { onCancel() } }
                }
                return
            }
            // This sheet must be gone before the next one, after a wrong password, can show.
            DispatchQueue.main.async { MainActor.assumeIsolated { then(password) } }
        }
    }
}
