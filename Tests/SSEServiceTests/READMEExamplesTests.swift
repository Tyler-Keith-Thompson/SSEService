// The README's examples, verbatim, so the README cannot drift from the code.

import SSEService
import Testing

@Suite("README examples")
struct READMEExamplesTests {
    @Test("Usage")
    func usage() {
        let event = Event(data: "hello")
        #expect(event.type == "message")
    }
}
