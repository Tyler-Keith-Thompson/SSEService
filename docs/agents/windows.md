# Windows

SwiftPM builds and tests the package on Windows in CI: `.github/workflows/Windows.yml`, a job CI
runs on every branch but main and Release runs before it releases. It installs swift.org's Windows
toolchain of `SWIFT_TOOLCHAIN` (`scripts/modules.py`), a point release of `SWIFT` (swift.org
publishes no Windows build of `SWIFT` itself), and runs `swift test`. The installer sometimes
fails because another install holds the runner (exit 1618), so the job tries it once more after
a minute. When it fails twice, the runner is at fault: rerun the job with
`gh run rerun <run id> --failed`. Bazel never builds for
Windows: rules_swift's Windows support doesn't cover what the Bazel graph uses (the DocC rules,
the mocks' build settings, the test runners), so the published package's SwiftPM build is the
only check Windows gets.

## From a Mac or Linux

Code under `#if os(Windows)` compiles nowhere else, so run the job before landing it:

```sh
just windows
```

It pushes the committed HEAD to a `windows-check/<commit>` branch, which runs the Windows job
alone, waits for it, prints the failed steps' log if it fails, and deletes the branch. It refuses
uncommitted changes, since only the commit is tested. Run again on the same commit, it waits
for the run its own push starts and ignores the earlier ones. It needs `gh` signed in. A pass
there and `just test` here together cover both sides of a `#if os(Windows)`.

## Child processes

A test that runs one of the project's executables (`TEST_EXECUTABLES`,
`docs/agents/module-graph.md`) needs three things on Windows:

- SwiftPM builds the executable as `<Name>.exe`. Bazel never runs on Windows, so the test finds
  no variable naming the path: look for `<Name>.exe` with `FileManager.fileExists(atPath:)` in
  the test bundle's directory (`Bundle(for:)` of a class in the test target) and in its parent.
- Foundation's `Process` can't start a child in a process group of its own, and a console-control
  event reaches every process in a group, the test runner too. To send the child Ctrl-Break, start
  it with `CreateProcessW` and `CREATE_NEW_PROCESS_GROUP` in its creation flags, then call
  `GenerateConsoleCtrlEvent(DWORD(CTRL_BREAK_EVENT), processInformation.dwProcessId)`.
- WinSDK functions that return `BOOL` import as `Bool` (`if !CreateProcessW(…)`). A C callback's
  `BOOL` result, such as the `PHANDLER_ROUTINE` that `SetConsoleCtrlHandler` takes, stays
  `WindowsBool`, and `TRUE` and `FALSE` aren't imported: return `true` or `false`, which
  `WindowsBool` takes as literals.

## Leaving something out

Two tables in `scripts/modules.py` say what Windows doesn't build. `just modules` writes them
into `Package.swift`; neither changes a `BUILD.bazel`.

- `NON_WINDOWS_PACKAGES`: packages, by identity, whose products every platform but Windows links
  (`.when(platforms:)`). The code that uses one goes under `#if canImport(<Module>)`.
- `NON_WINDOWS_TARGETS`: modules, executables and test targets, by name, that the manifest leaves
  out when it's evaluated on Windows, with their products and performance tests. The umbrella
  imports a listed module under `#if !os(Windows)`. Anything that depends on a listed target must
  be listed too, and `just modules` refuses a name Package.swift doesn't declare.

Leave something out only when it can't work on Windows (it wraps an Apple framework, or a package
it uses doesn't build there), and say why in a comment beside the row.
