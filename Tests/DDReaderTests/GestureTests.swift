import AppKit
import Testing
@testable import DDReader

@MainActor
struct GestureTests {
    @Test func hoverKeyMustBeHeldAlone() {
        #expect(HoverModifier.option.isHeld(in: .option))
        #expect(HoverModifier.option.isHeld(in: [.option, .capsLock]))
        #expect(!HoverModifier.option.isHeld(in: [.option, .command]))
        #expect(!HoverModifier.option.isHeld(in: [.option, .shift]))
        #expect(!HoverModifier.option.isHeld(in: []))
        #expect(HoverModifier.control.isHeld(in: .control))
        #expect(!HoverModifier.control.isHeld(in: .option))
        #expect(HoverModifier.option.isHeld(in: [.option, .function]))
        #expect(HoverModifier.function.isHeld(in: .function))
        #expect(!HoverModifier.function.isHeld(in: [.function, .command]))
        #expect(!HoverModifier.function.isHeld(in: .option))
        #expect(!HoverModifier.off.isHeld(in: .option))
        #expect(!HoverModifier.off.isHeld(in: []))
    }

    @Test func onlyReadableDragsAreLookedUp() {
        #expect(LookupGestures.worthLookingUp("levels off"))
        #expect(LookupGestures.worthLookingUp("x"))
        #expect(!LookupGestures.worthLookingUp(nil))
        #expect(!LookupGestures.worthLookingUp(""))
        #expect(!LookupGestures.worthLookingUp("  \n"))
        #expect(!LookupGestures.worthLookingUp("3.14 (2)"))
    }

    @Test func choicesPersistAndDefaultSafely() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ddreader-gestures-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let fresh = LookupGestures(storageURL: url)
        #expect(fresh.hoverModifier == .option)
        #expect(fresh.lookUpAfterDrag)
        var calls = 0
        fresh.addObserver { calls += 1 }
        fresh.setHoverModifier(.control)
        fresh.setLookUpAfterDrag(false)
        fresh.setLookUpAfterDrag(false)
        #expect(calls == 2)
        #expect(!fresh.lastSaveFailed)
        let reloaded = LookupGestures(storageURL: url)
        #expect(reloaded.hoverModifier == .control)
        #expect(!reloaded.lookUpAfterDrag)

        try Data("not json".utf8).write(to: url)
        let broken = LookupGestures(storageURL: url)
        #expect(broken.hoverModifier == .option)
        #expect(broken.lookUpAfterDrag)
    }

    @Test func defaultStorageHonorsOverride() {
        let custom = LookupGestures.defaultStorageURL(environment: ["DDREADER_LOOKUP_GESTURES_PATH": "/tmp/g.json"])
        #expect(custom.path == "/tmp/g.json")
        let standard = LookupGestures.defaultStorageURL(environment: [:])
        #expect(standard.path.hasSuffix("DDReader/lookup-gestures.json"))
    }
}
