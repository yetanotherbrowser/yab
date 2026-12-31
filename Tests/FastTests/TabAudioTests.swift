import JavaScriptCore
import Testing
@testable import Fast

// tab-audio.js on a mock Web Audio graph: what the tap passes on to the
// speakers while it sends a tab's sound to Yab.
@MainActor struct TabAudioTests {
    private func run(_ context: JSContext, _ script: String) throws -> JSValue {
        context.exception = nil
        let value = context.evaluateScript(script)
        try #require(context.exception == nil, "JavaScript threw: \(context.exception?.toString() ?? "unknown")")
        return try #require(value)
    }

    /// The page's sound through a capture's tap, as one block of it is
    /// heard: what the tap sends on to the speakers, and what went to Yab.
    private func heard(loud: Bool) throws -> (passed: [Double], toYab: Int, call: [Double]) {
        let context = try #require(JSContext())
        _ = try run(context, Self.fixture)
        try arm(context, "capture-1", on: true, loud: loud)
        try tone(context)
        let block = try play(context)
        return (block.passed, block.toYab.count, block.call)
    }

    /// The page plays a tone, once the tap is in.
    private func tone(_ context: JSContext) throws {
        _ = try run(context, "var page = new AudioContext(), tone = page.createOscillator(); tone.connect(page.destination);")
    }

    /// What Yab does to start or stop capture `id` in the tab's frame.
    private func arm(_ context: JSContext, _ id: String, on: Bool, loud: Bool) throws {
        _ = try run(context, "(function (id, on, loud) { \(ExtensionTabAudio.tap) })('\(id)', \(on), \(loud));")
    }

    /// One block heard by each tap: what went on to the speakers, the ids
    /// it went to Yab under, and what a call's voices passed on.
    private func play(_ context: JSContext, armed: Bool = true) throws -> (passed: [Double], toYab: [String], call: [Double]) {
        _ = try run(context, """
        var through = processors[0], listen = processors[1];
        var block = function () { return new Buffer([new Float32Array([0.5, -0.5]), new Float32Array([0.25, 0])]); };
        var passed = new Buffer([new Float32Array(2), new Float32Array(2)]), call = new Buffer([new Float32Array(2), new Float32Array(2)]);
        sent = [];
        through.onaudioprocess({ inputBuffer: block(), outputBuffer: passed });
        listen.onaudioprocess({ inputBuffer: block(), outputBuffer: call });
        """)
        let passed = try run(context, "Array.from(passed.getChannelData(0)).concat(Array.from(passed.getChannelData(1)))").toArray() as? [Double] ?? []
        let call = try run(context, "Array.from(call.getChannelData(0)).concat(Array.from(call.getChannelData(1)))").toArray() as? [Double] ?? []
        let toYab = try run(context, "sent.map(function (e) { return JSON.parse(e.detail); }).filter(function (m) { return m.kind === 'tap'; }).map(function (m) { return m.id; })").toArray() as? [String] ?? []
        #expect(try run(context, "tone.links[0] === (\(armed) ? through : page.destination)").toBool())
        return (passed, toYab, call)
    }

    /// A tab a page shares is still heard, as Chrome leaves it: the tap
    /// sends what the page plays to Yab and on to the speakers. A call's
    /// voices the tap only listens to, as their element plays them.
    @Test func aSharedTabIsStillHeard() throws {
        let tab = try heard(loud: true)
        #expect(tab.passed == [0.5, -0.5, 0.25, 0])
        #expect(tab.toYab == 2)
        #expect(tab.call == [0, 0, 0, 0])
    }

    /// A tab an extension captures is kept from the speakers, as Chrome
    /// mutes it: the extension plays it back if it wants it heard.
    @Test func aTabAnExtensionCapturesIsMuted() throws {
        let tab = try heard(loud: false)
        #expect(tab.passed == [0, 0, 0, 0])
        #expect(tab.toYab == 2)
        #expect(tab.call == [0, 0, 0, 0])
    }

    /// A tab an extension captures and a page then shares: both get its
    /// sound, the tab stays muted while the extension's capture lasts, and
    /// ending one capture leaves the other going.
    @Test func twoCapturesOfOneTabEachGetItsSound() throws {
        let context = try #require(JSContext())
        _ = try run(context, Self.fixture)
        try arm(context, "extension", on: true, loud: false)
        try tone(context)
        try arm(context, "share", on: true, loud: true)
        let both = try play(context)
        #expect(both.passed == [0, 0, 0, 0])
        #expect(both.toYab.sorted() == ["extension", "extension", "share", "share"])

        try arm(context, "extension", on: false, loud: false)
        let shared = try play(context)
        #expect(shared.passed == [0.5, -0.5, 0.25, 0])
        #expect(shared.toYab == ["share", "share"])

        try arm(context, "share", on: false, loud: false)
        // The last capture over, the page's sound goes straight to the
        // speakers again and nothing goes to Yab.
        let neither = try play(context, armed: false)
        #expect(neither.toYab.isEmpty)
    }

    private static let fixture = #"""
    var window = this, sent = [], processors = [];
    function CustomEvent(type, options) { this.type = type; this.detail = options.detail; }
    window.dispatchEvent = function (event) { sent.push(event); return true; };
    window.addEventListener = function () {};
    function btoa() { return 'AQID'; }
    function AudioNode() {}
    AudioNode.prototype.connect = function (target) { (this.links || (this.links = [])).push(target); return target; };
    AudioNode.prototype.disconnect = function () { this.links = []; };
    function AudioDestinationNode() {}
    AudioDestinationNode.prototype = Object.create(AudioNode.prototype);
    function Buffer(channels) { this.channels = channels; this.numberOfChannels = channels.length; this.length = channels[0].length; }
    Buffer.prototype.getChannelData = function (channel) { return this.channels[channel]; };
    function AudioContext() {
      this.sampleRate = 48000; this.state = 'running';
      this.destination = new AudioDestinationNode(); this.destination.context = this;
    }
    AudioContext.prototype.createScriptProcessor = function () { var node = new AudioNode(); node.context = this; processors.push(node); return node; };
    AudioContext.prototype.createOscillator = function () { var node = new AudioNode(); node.context = this; return node; };
    AudioContext.prototype.resume = function () { return Promise.resolve(); };
    function HTMLMediaElement() {}
    HTMLMediaElement.prototype.play = function () {};
    var document = { querySelector: function () { return null; }, querySelectorAll: function () { return []; }, addEventListener: function () {} };
    """#
}
