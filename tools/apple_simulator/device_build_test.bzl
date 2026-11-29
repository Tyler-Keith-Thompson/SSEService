"""A test that test bundles build and link for a watchOS, tvOS or visionOS device.

`apple_device_build_test` builds `targets`, unit test bundles of `platform`, for its devices: the
transition names the device's architecture (watchOS's `arm64_32`, a 32-bit `Int`; `arm64` for tvOS
and visionOS) in that platform's `--<platform>_cpus`, which rules_apple's bundling rules turn into
the platform, for this test's targets alone. It passes once they have built: no simulator runs code
for a device, so the build is the test. Building a test bundle links it, so a symbol only the
device SDK lacks fails here, where a library built alone would only compile. rules_apple's
`<platform>_build_test` takes its architectures from `--<platform>_cpus` on the command line, which
would move every target of that platform in the build (the simulator tests among them) to the
device.
"""

# The device architecture of each platform, and the apple_support platform it names.
_DEVICES = {
    "tvos": "arm64",
    "visionos": "arm64",
    "watchos": "arm64_32",
}

def _device_impl(_settings, attr):
    cpu = _DEVICES[attr.platform]
    return {
        "//command_line_option:platforms": [str(Label("@build_bazel_apple_support//platforms:{}_{}".format(attr.platform, cpu)))],
        "//command_line_option:tvos_cpus": [cpu] if attr.platform == "tvos" else [],
        "//command_line_option:visionos_cpus": [cpu] if attr.platform == "visionos" else [],
        "//command_line_option:watchos_cpus": [cpu] if attr.platform == "watchos" else [],
    }

_device = transition(
    implementation = _device_impl,
    inputs = [],
    outputs = [
        "//command_line_option:platforms",
        "//command_line_option:tvos_cpus",
        "//command_line_option:visionos_cpus",
        "//command_line_option:watchos_cpus",
    ],
)

def _apple_device_build_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(script, "#!/bin/sh\n# The targets built and linked for the device; that is the test.\nexit 0\n", is_executable = True)

    # The built bundles as runfiles, so the test depends on building and linking every target.
    built = depset(transitive = [target[DefaultInfo].files for target in ctx.attr.targets])
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles(transitive_files = built))]

apple_device_build_test = rule(
    implementation = _apple_device_build_test_impl,
    doc = "Passes once `targets`, unit test bundles of `platform`, have built and linked for its devices.",
    attrs = {
        "platform": attr.string(
            mandatory = True,
            values = sorted(_DEVICES),
            doc = "The platform the bundles are built for: `watchos`, `tvos` or `visionos`.",
        ),
        "targets": attr.label_list(
            mandatory = True,
            allow_empty = False,
            cfg = _device,
            doc = "The unit tests to build for the device, at their own `minimum_os_version`.",
        ),
    },
    test = True,
)
