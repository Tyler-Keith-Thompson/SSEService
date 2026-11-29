"""A runner for `ios_unit_test`, `watchos_unit_test`, `tvos_unit_test` and `visionos_unit_test` that runs a test bundle in the simulator.

rules_apple's own watchOS, tvOS and visionOS runners only fail (its xctestrunner hard-codes iOS),
and its iOS runner hands a `--test_filter` to XCTest alone, so the generated simulator tests
(SIMULATOR_TESTS, IOS_MODULES' tests, WATCH_SIMULATOR_TESTS, TVOS_SIMULATOR_TESTS and
VISIONOS_SIMULATOR_TESTS in scripts/modules.py) take this one. In a simulator of `device_type`,
made the first time and kept for later runs (test_runner.template.sh), it runs a hosted bundle
inside its host app through an xctestrun file and `xcodebuild test-without-building`, and a
hostless one with the simulator's `xctest` agent through `simctl spawn`. Either way Swift Testing's
tests run, and filter, as well as XCTest's.
"""

load("@build_bazel_apple_support//xcode:providers.bzl", "XcodeVersionInfo", "XcodeVersionPropertiesInfo")
load("@rules_apple//apple:providers.bzl", "apple_provider")

# What differs between the platforms: the name `simctl` lists runtimes under, the runtime
# identifier's prefix (visionOS's is xrOS), the simulator platform's directory in Xcode, and the
# name `xcodebuild -downloadPlatform` takes.
PLATFORMS = {
    "ios": struct(name = "iOS", runtime = "iOS", directory = "iPhoneSimulator"),
    "tvos": struct(name = "tvOS", runtime = "tvOS", directory = "AppleTVSimulator"),
    "visionos": struct(name = "visionOS", runtime = "xrOS", directory = "XRSimulator"),
    "watchos": struct(name = "watchOS", runtime = "watchOS", directory = "WatchSimulator"),
}

def _apple_simulator_test_runner_impl(ctx):
    platform = PLATFORMS[ctx.attr.platform]
    xcode_config = ctx.attr._xcode_config
    xcode_version = str(xcode_config[XcodeVersionInfo].xcode_version())
    if not xcode_version:
        fail("No Xcode version in the build's Xcode configuration: is Xcode installed and selected (xcode-select -p)?")

    # The SDK the bundle builds against names the runtime it runs on, so a new Xcode moves both. iOS
    # takes --ios_simulator_version and --ios_simulator_device first, as rules_apple's runner does,
    # so `just run` and the tests share the device .bazelrc names.
    properties = xcode_config[XcodeVersionPropertiesInfo]
    objc = ctx.fragments.objc
    os_version = str(
        (ctx.attr.platform == "ios" and objc.ios_simulator_version) or
        getattr(properties, "default_{}_sdk_version".format(ctx.attr.platform)) or
        "",
    )
    device_type = ctx.attr.device_type or (ctx.attr.platform == "ios" and objc.ios_simulator_device) or ""
    if not device_type:
        fail("{} names no device_type, and no --ios_simulator_device gives one".format(ctx.label))
    if not os_version:
        fail("Xcode {} names no {} SDK: install its {} platform (Settings > Components)".format(
            xcode_version,
            platform.name,
            platform.name,
        ))

    # The test rule fills the template's other placeholders (the bundle, the environment) with its
    # own expand_template, so only the simulator's are filled here.
    ctx.actions.expand_template(
        template = ctx.file._template,
        output = ctx.outputs.test_runner_template,
        substitutions = {
            "%(device_type)s": device_type,
            "%(os_version)s": os_version,
            "%(platform)s": ctx.attr.platform,
            "%(platform_name)s": platform.name,
            "%(runtime_prefix)s": platform.runtime,
            "%(simulator_directory)s": platform.directory,
        },
    )
    return [
        apple_provider.make_apple_test_runner_info(
            test_runner_template = ctx.outputs.test_runner_template,
            # As rules_apple's own runners do: the test's cache key and `xcrun` follow the Xcode the
            # build used, rather than whichever is selected when the test runs.
            execution_environment = {"XCODE_VERSION_OVERRIDE": xcode_version},
            execution_requirements = {"requires-darwin": ""},
        ),
        DefaultInfo(),
    ]

apple_simulator_test_runner = rule(
    implementation = _apple_simulator_test_runner_impl,
    doc = "Runs an iOS, watchOS, tvOS or visionOS unit test bundle, hosted or not, in a simulator of `device_type` on the runtime of Xcode's SDK for `platform` (iOS: `--ios_simulator_device` and `--ios_simulator_version` when given).",
    attrs = {
        "device_type": attr.string(
            doc = "The simulator's device type, as `xcrun simctl list devicetypes` names it. " +
                  "For iOS, empty takes `--ios_simulator_device`.",
        ),
        "platform": attr.string(
            mandatory = True,
            values = sorted(PLATFORMS),
            doc = "The platform the bundle is built for: `ios`, `watchos`, `tvos` or `visionos`.",
        ),
        "_template": attr.label(
            default = Label("//tools/apple_simulator:test_runner.template.sh"),
            allow_single_file = True,
        ),
        "_xcode_config": attr.label(
            default = configuration_field(name = "xcode_config_label", fragment = "apple"),
        ),
    },
    fragments = ["apple", "objc"],
    outputs = {"test_runner_template": "%{name}.sh"},
)
