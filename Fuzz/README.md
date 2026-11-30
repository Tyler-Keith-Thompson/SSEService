# Fuzzing

Coverage-guided fuzz targets for [libFuzzer](https://llvm.org/docs/LibFuzzer.html), one per
module, in their own package so the library never links the fuzzer runtime.

| Target | Checks against |
|---|---|
| `FuzzEventStream` | Sequences of field changes (strings from a small alphabet with combining accents, an emoji and line feeds; IDs and retries set and cleared): every field matches the model after every change; an earlier copy unchanged; equality and hashing with an event rebuilt from the model. Streams built from fragments that hit every parsing rule, fed to `EventStreamParser` in fuzz-chosen chunks: after every chunk, the events dispatched so far match `ParserModel` on the bytes so far; after `finish()`, the events, last event ID and reconnection time match |
| `FuzzServerSentEvents` | Lists of events whose data joins fragments of valid, mistyped, truncated and non-JSON text, decoded by a `JSONDecoder` with default or snake-case keys, sometimes followed by an upstream failure. Every `next()` of `DecodedEventSourceSequence` matches a model that decodes each event on its own: the value, `undecodableData` at the first event it can't decode, the upstream error unchanged, then `nil`. The sequence is iterated twice |

Each target reads its input as a sequence of small choices (`FuzzInput`): an operation and its
arguments. Every byte string decodes, and a mutation of one byte changes one choice, so libFuzzer
explores operation sequences rather than parse errors.

## Running

| Command | Does |
|---|---|
| `just fuzz` | Every target for 60 s, all at once, splitting the cores between them |
| `just fuzz FuzzEventStream -t 600 -j 16` | One target for 10 minutes on 16 workers |
| `just fuzz-regress` | Replays every seed and corpus input once (seconds); run after changing a fuzzed module |
| `just fuzz-repro <target> <crash file>` | Replays a crash and writes a minimized copy beside it |

A run is bounded by wall time. New inputs that add coverage are merged into `Fuzz/Corpus/<target>/`
(local, not committed), so the next run resumes from there. Crashes are written to
`Fuzz/Crashes/<target>/`; each one becomes a test in the module's suite, and then the file is
deleted.

`Fuzz/Seeds/<target>/` holds hand-picked inputs for a target, and it is committed. A run reads
them along with the corpus, but writes new inputs only to `Fuzz/Corpus/<target>/`, which stays a
local cache. `just fuzz-regress` replays the seeds too, so it has something to check on a fresh
clone.

## Toolchain

Xcode's toolchain does not include the libFuzzer runtime (`libclang_rt.fuzzer_osx.a`); the
swift.org toolchains do. The scripts build with `swiftly run swift build +6.4.3` (override with
`<PROJECT>_FUZZ_SWIFT`, the project's name in capitals), so install it once with
`swiftly install 6.4.3`. The build may print `unknown argument: '-target-arch-variant'` while
reading a newer SDK's interfaces, then falls back and succeeds; the scripts hide it.

Targets are built in release mode with AddressSanitizer: preconditions stay on, and unsafe buffer
code is checked for out-of-bounds access.

SwiftPM links each executable against its own `main`, which conflicts with libFuzzer's, so each
target has an `@main` that calls `runFuzzer`, which starts libFuzzer through
`LLVMFuzzerRunDriver`.

## Adding a target

Add a directory `Sources/Fuzz<Module>/` with an `@main` enum calling `runFuzzer`, a line in
`Package.swift` naming the modules it imports (their SwiftPM products), and a row in the table
above. Check against a model simple enough to be obviously right, check after every operation,
keep values small so collisions and ties are common, and include a snapshot copy to catch
copy-on-write bugs.
