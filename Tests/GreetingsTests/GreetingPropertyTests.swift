// Property tests against a naive reference: what the text must contain, whatever the inputs.
// Each test is self-contained; see GreetingTests.swift.

import Generators
import Greetings
import SSEServiceTestSupport
import PropertyBased
import Sampling
import Testing

@Suite("Greeting: properties")
struct GreetingPropertyTests {
    @Test("The text is the salutation, a comma and a space, the name, then the punctuation", .tags(.randomized))
    func textShape() async {
        let name = Gen.letter.array(of: 1 ... 12).map { String($0) }
        let formal = Gen.bool()
        let punctuate = Gen.bool()
        let mark = Gen.element(of: ["!", "?", "."] as [Character]).map { $0! }
        await propertyCheck(count: 500, input: name, formal, punctuate, mark) { name, formal, punctuate, mark in
            var greeting = try Greeting(name: name)
            if formal { greeting = greeting.formal() }
            if punctuate { greeting = greeting.punctuated(with: mark) }
            let salutation = formal ? "Good day" : "Hi"
            let expected = "\(salutation), \(name)" + (punctuate ? String(mark) : "")
            #expect(greeting.text == expected)
        }
    }

    @Test("formal() and casual() are idempotent and inverse", .tags(.randomized))
    func registerLaws() async {
        let name = Gen.letter.array(of: 1 ... 12).map { String($0) }
        await propertyCheck(count: 200, input: name) { name in
            let greeting = try Greeting(name: name)
            #expect(greeting.formal().formal() == greeting.formal())
            #expect(greeting.casual().casual() == greeting.casual())
            #expect(greeting.formal().casual() == greeting)
        }
    }

    @Test("A seeded generator reproduces the same names", .tags(.randomized))
    func seededReproducibility() throws {
        var first = Xoshiro256StarStar(seed: 42)
        var second = Xoshiro256StarStar(seed: 42)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        let firstNames = (0 ..< 20).map { _ in String(alphabet[first.integer(in: 0 ..< alphabet.count)]) }
        let secondNames = (0 ..< 20).map { _ in String(alphabet[second.integer(in: 0 ..< alphabet.count)]) }
        let expected = firstNames.map { "Hi, \($0)" }
        let actual = try firstNames.map { try Greeting(name: $0).text }
        #expect(firstNames == secondNames)
        #expect(actual == expected)
    }
}
