import AppKit

/// Asks before anything may go online. 问 AI, DD助手, the companion, the menu and the settings
/// all ask with these words.
@MainActor
enum OnlineConsent {
    /// Shows what a feature sends and turns it on when the reader agrees. With `offersOff`, a
    /// reader who had agreed to only a part of the AI features can also withdraw that here.
    static func ask(_ feature: OnlineFeature, _ access: OnlineAccess = .shared, offersOff: Bool = false) -> Bool {
        let partly = feature == .ai && access.allowsPartOfAI
        let alert = NSAlert()
        alert.messageText = tr("打开「\(feature.title)」？")
        alert.informativeText = (partly ? tr("你以前只允许过其中一部分，那部分照旧能用。这次同意后，全部 AI 功能都能用，不再分开问。\n\n") : "")
            + feature.consent + tr("\n\n可以随时在「DD Reader › 联网功能」里关掉。")
        alert.addButton(withTitle: tr("打开", "开关"))
        alert.addButton(withTitle: tr("取消"))
        if partly, offersOff { alert.addButton(withTitle: tr("全部关掉")) }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            access.setEnabled(feature, true)
        case .alertThirdButtonReturn:
            access.setEnabled(feature, false)
            return false
        default:
            return false
        }
        if access.lastSaveFailed {
            let warning = NSAlert()
            warning.messageText = tr("设置没能保存")
            warning.informativeText = tr("这次打开仍然有效，但重启后会恢复为关闭。")
            warning.runModal()
        }
        return true
    }

    /// How a feature is marked in the menu and in the settings: a dash when only a part is allowed.
    static func mark(_ feature: OnlineFeature, _ access: OnlineAccess = .shared) -> NSControl.StateValue {
        if access.isEnabled(feature) { return .on }
        return feature == .ai && access.allowsPartOfAI ? .mixed : .off
    }
}
