import Foundation
import Testing
@testable import Fast

@MainActor struct SharePickerHintsTests {
    private func picker(audio: Bool = false, _ body: [String: Any]) -> SharePicker {
        let picker = SharePicker(token: "t", frame: nil, host: "example.com", audio: audio)
        picker.take(body)
        return picker
    }

    @Test func aNamedSurfaceOpensItsDoor() {
        #expect(picker(["surface": "browser"]).preferred == .tabs)
        #expect(picker(["surface": "window"]).preferred == .windows)
        #expect(picker(["surface": "monitor"]).preferred == .screens)
        #expect(picker(["surface": ""]).preferred == nil)
    }

    @Test func thePageSaysWhatIsOffered() {
        #expect(picker(["own": "include"]).offersCaller)
        #expect(!picker(["own": "exclude"]).offersCaller)
        #expect(!picker([:]).offersCaller)
        let first = picker(["current": true])
        #expect(first.offersCaller && first.callerFirst)
        #expect(!picker(["screens": "exclude"]).kinds.contains(.screens))
    }

    @Test func soundComesAsChromeOffersIt() {
        let asked = picker(audio: true, [:])
        #expect(asked.hears(.tab(UUID())))
        #expect(!asked.hears(.window(1)))
        #expect(!picker(audio: false, [:]).hears(.tab(UUID())))
    }

    @Test func theSwitchSaysWhatSoundComes() {
        // A screen's sound waits for the switch, as Chrome's does.
        let asked = picker(audio: true, [:])
        #expect(!asked.hears(.display(1)))
        asked.silenced.remove(.screens)
        #expect(asked.hears(.display(1)))
        // A tab's comes until the switch is turned off.
        asked.silenced.insert(.tabs)
        #expect(!asked.hears(.tab(UUID())))
        // The switch never brings sound the page didn't ask for.
        let excluded = picker(audio: true, ["system": "exclude"])
        excluded.silenced = []
        #expect(!excluded.hears(.display(1)))
        #expect(excluded.hears(.tab(UUID())))
        let silent = picker(audio: false, [:])
        silent.silenced = []
        #expect(!silent.hears(.display(1)) && !silent.hears(.tab(UUID())))
    }

    @Test func theSwitchShowsWhereChromeHasIt() {
        let asked = picker(audio: true, [:])
        #expect(asked.offersSound(.tabs))
        #expect(!asked.offersSound(.windows))
        #expect(!picker(audio: false, [:]).offersSound(.tabs))
        #expect(!picker(audio: true, ["system": "exclude"]).offersSound(.screens))
        // Where macOS's picker takes the screens, no sound comes to switch.
        #expect(asked.offersSound(.screens) == asked.sees)
    }
}
