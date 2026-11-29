import SwiftUI

/// The app the hosted tvOS and visionOS simulator tests run inside (HOSTED_SIMULATOR_TESTS in
/// scripts/modules.py). UIKit needs a running application to give windows a scene; this one shows
/// nothing of its own.
@main
struct TestHostApp: App {
    var body: some Scene {
        WindowGroup {
            EmptyView()
        }
    }
}
