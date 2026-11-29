#!/bin/bash
# Runs an iOS, watchOS, tvOS or visionOS test bundle in the simulator
# (tools/apple_simulator/test_runner.bzl): inside its host app when the test names a `test_host`
# (every iOS simulator test, and HOSTED_SIMULATOR_TESTS in scripts/modules.py), else with the
# simulator's xctest agent. The placeholders are filled twice: the simulator's by the runner rule,
# the rest by the ios_unit_test, watchos_unit_test, tvos_unit_test or visionos_unit_test.
set -euo pipefail

device_type="%(device_type)s"
os_version="%(os_version)s"
platform="%(platform)s"
platform_name="%(platform_name)s"
runtime_prefix="%(runtime_prefix)s"
simulator_directory="%(simulator_directory)s"
test_bundle_path="%(test_bundle_path)s"
test_host_path="%(test_host_path)s"
test_env="%(test_env)s"
test_env_inherit=%(test_env_inherit)s
test_filter="%(test_filter)s"

work="$(mktemp -d "${TEST_TMPDIR:-${TMPDIR:-/tmp}}/${platform}_test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Copies a bundle Bazel built (a directory, or a zip of one; an app's sits under Payload/) into the
# work directory and prints its path. Writable: Bazel's outputs are read-only, and the agent and
# xcodebuild write beside the bundle.
unpack() {
  local path="$1" extension="$2"
  local into="$work/unpacked-$extension"
  mkdir "$into"
  if [[ "$path" == *."$extension" ]]; then
    cp -cRL "$path" "$into"
  else
    unzip -qq -d "$into" "$path"
  fi
  local bundle
  bundle="$(find "$into" -maxdepth 2 -name "*.$extension" -type d -print -quit)"
  mv "$bundle" "$work"
  bundle="$work/$(basename "$bundle")"
  chmod -R u+w "$bundle"
  echo "$bundle"
}
bundle="$(unpack "$test_bundle_path" xctest)"
bundle_name="$(basename "$bundle" .xctest)"
host=""
if [[ -n "$test_host_path" ]]; then
  host="$(unpack "$test_host_path" app)"
fi

runtime="com.apple.CoreSimulator.SimRuntime.${runtime_prefix}-${os_version//./-}"
if ! xcrun simctl list runtimes | grep -qF "$runtime"; then
  echo "error: the $platform_name $os_version simulator runtime, which Xcode's $platform_name SDK needs, isn't installed." >&2
  echo "Install it with \`xcodebuild -downloadPlatform $platform_name\`, or in Xcode's Settings > Components." >&2
  exit 1
fi

# One simulator per device type and version, made the first time and kept, so later runs only boot
# it. Named after both, so a new Xcode makes a new one rather than reusing the old. Every Bazel
# server on the Mac (each worktree's, a mutation run's copy) shares it: it is never shut down here,
# as another server's test may be running in it, and finding, creating and booting it happen under
# one lock, so two servers don't make two of the same name or boot it twice.
name="bazel-${platform}-test-${device_type//[^A-Za-z0-9]/-}-${os_version}"
lock="/tmp/${name}.lock"
/usr/bin/perl -MFcntl=:flock -e '
  my ($lock, $name, $device_type, $runtime, $platform_name, $os_version, $out) = @ARGV;
  open(my $handle, ">>", $lock) or die "error: cannot open the simulator lock $lock: $!\n";
  flock($handle, LOCK_EX) or die "error: cannot lock $lock: $!\n";
  my ($udid) = `xcrun simctl list devices "$platform_name $os_version"` =~ /^\s+\Q$name\E \(([0-9A-F-]{36})\)/m;
  if (!$udid) {
    chomp($udid = `xcrun simctl create "$name" "$device_type" "$runtime"`);
    die "error: xcrun simctl create \"$name\" \"$device_type\" $runtime failed\n" if $? or !$udid;
  }
  system("xcrun simctl bootstatus $udid -b >/dev/null") == 0
    or die "error: the simulator $name ($udid) did not boot\n";
  open(my $result, ">", $out) or die "error: cannot write $out: $!\n";
  print $result $udid;
' "$lock" "$name" "$device_type" "$runtime" "$platform_name" "$os_version" "$work/udid"
udid="$(cat "$work/udid")"

# The test's environment: the test rule's `env` and the variables `env_inherit` names that are set.
# But for PRODUCT_MODULE_NAME, which is the runner's: the Swift module the bundle's tests are in,
# which Xcode matches a filter's Swift Testing suites against (the bundle's name, the default,
# matches none). scripts/modules.py's generated tests set it.
environment=()
module="$bundle_name"
if [[ -n "$test_env" ]]; then
  IFS=',' read -r -a pairs <<<"$test_env"
  for pair in "${pairs[@]}"; do
    if [[ "$pair" == PRODUCT_MODULE_NAME=* ]]; then
      module="${pair#*=}"
    else
      environment+=("$pair")
    fi
  done
fi
for variable in "${test_env_inherit[@]:-}"; do
  if [[ -n "$variable" && -n "${!variable+set}" ]]; then
    environment+=("$variable=${!variable}")
  fi
done
# Bazel's own, as rules_apple's iOS runner passes them: a test writes what it leaves for the
# developer (a failed snapshot) to TEST_UNDECLARED_OUTPUTS_DIR.
for variable in TEST_UNDECLARED_OUTPUTS_DIR TEST_SRCDIR TEST_PREMATURE_EXIT_FILE XML_OUTPUT_FILE; do
  if [[ -n "${!variable:-}" ]]; then
    environment+=("$variable=${!variable}")
  fi
done

# `--test_filter` (TESTBRIDGE_TEST_ONLY) and the test rule's `test_filter`: a comma-separated list of
# `Suite`, `Suite/test()` or an XCTest `Class/test`, each optionally after `<Module>.`; in a hosted
# run, a `-` before an entry skips it.
filters=()
for list in "${TESTBRIDGE_TEST_ONLY:-}" "$test_filter"; do
  if [[ -n "$list" ]]; then
    IFS=',' read -r -a entries <<<"$list"
    filters+=("${entries[@]}")
  fi
done

developer="${DEVELOPER_DIR:-$(xcode-select -p)}/Platforms/$simulator_directory.platform/Developer"
log="$work/test.log"
status=0
if [[ -n "$host" ]]; then
  # Hosted: xcodebuild installs the host, launches it with the bundle injected
  # (libXCTestBundleInject), and runs the tests inside it, where UIKit has an application and
  # scenes. The xctestrun file carries the environment and the filter: Xcode filters Swift
  # Testing's tests only through its OnlyTestingIdentifiers and SkipTestingIdentifiers, with each
  # entry's functions grouped under its suite.
  host_name="$(basename "$host" .app)"
  /usr/bin/perl -e '
    my ($out, $bundle_name, $module, $host_name, $simulator_directory, $developer, $filters, @environment) = @ARGV;
    sub escape { my $s = shift; $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; return $s }
    my $variables = "";
    for my $pair (@environment) {
      my ($key, $value) = split(/=/, $pair, 2);
      $variables .= "<key>" . escape($key) . "</key><string>" . escape($value) . "</string>";
    }
    # Suite name => [functions], in the order first named; an empty list selects the whole suite.
    my (%only, @only_order, %skip, @skip_order);
    for my $entry (split(/,/, $filters)) {
      my $skipping = $entry =~ s/^-//;
      # Xcode names a test <Suite>/<test>, with no module.
      $entry =~ s/^[^\/]*?\.// if $entry =~ m{^[^/]*\.};
      next if $entry eq "";
      my ($suite, $function) = split(m{/}, $entry, 2);
      my ($table, $order) = $skipping ? (\%skip, \@skip_order) : (\%only, \@only_order);
      push(@$order, $suite) unless exists $table->{$suite};
      $table->{$suite} //= [];
      push(@{$table->{$suite}}, $function) if defined $function;
    }
    sub identifiers {
      my ($key, $table, $order) = @_;
      return "" unless @$order;
      my ($suites, $classes) = ("", "");
      for my $suite (@$order) {
        my @functions = map { "<string>" . escape($_) . "</string>" } @{$table->{$suite}};
        my $name = "<key>name</key><string>" . escape($suite) . "</string>";
        $suites .= "<dict>$name" . (@functions ? "<key>testFunctions</key><array>@functions</array>" : "") . "</dict>";
        $classes .= "<dict>$name" . (@functions ? "<key>xctestMethods</key><array>@functions</array>" : "") . "</dict>";
      }
      # A Swift Testing suite and an XCTest class per entry: the one that does not match the
      # test framework selects nothing.
      return "<key>$key</key><dict><key>suites</key><array>$suites</array><key>xctestClasses</key><array>$classes</array></dict>";
    }
    my $selection = identifiers("OnlyTestingIdentifiers", \%only, \@only_order)
      . identifiers("SkipTestingIdentifiers", \%skip, \@skip_order);
    my $inject = escape("__TESTHOST__/$host_name.app/$host_name");
    open(my $file, ">", $out) or die "error: cannot write $out: $!\n";
    print $file <<"EOF";
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>$bundle_name</key>
  <dict>
    <key>ProductModuleName</key><string>$module</string>
    <key>TestBundlePath</key><string>__TESTROOT__/$bundle_name.xctest</string>
    <key>TestHostPath</key><string>__TESTROOT__/$host_name.app</string>
    <key>IsAppHostedTestBundle</key><true/>
    <key>TestingEnvironmentVariables</key>
    <dict>
      <key>DYLD_INSERT_LIBRARIES</key><string>__PLATFORMS__/$simulator_directory.platform/Developer/usr/lib/libXCTestBundleInject.dylib</string>
      <key>DYLD_LIBRARY_PATH</key><string>__PLATFORMS__/$simulator_directory.platform/Developer/usr/lib</string>
      <key>DYLD_FRAMEWORK_PATH</key><string>$developer/Library/Frameworks</string>
      <key>XCInjectBundleInto</key><string>$inject</string>
      $variables
    </dict>
    $selection
  </dict>
  <key>__xctestrun_metadata__</key>
  <dict><key>FormatVersion</key><integer>1</integer></dict>
</dict>
</plist>
EOF
  ' "$work/tests.xctestrun" "$bundle_name" "$module" "$host_name" "$simulator_directory" "$developer" \
    "$(IFS=','; echo "${filters[*]+"${filters[*]}"}")" "${environment[@]+"${environment[@]}"}"
  arguments=(-xctestrun "$work/tests.xctestrun" -destination "id=$udid" -derivedDataPath "$work/derived_data")
  # The result bundle goes with the test's outputs, for Xcode to open after a failure.
  if [[ -n "${TEST_UNDECLARED_OUTPUTS_DIR:-}" ]]; then
    rm -rf "$TEST_UNDECLARED_OUTPUTS_DIR/$bundle_name.xcresult"
    arguments+=(-resultBundlePath "$TEST_UNDECLARED_OUTPUTS_DIR/$bundle_name.xcresult")
  fi
  # One hosted run per simulator at a time, held for the whole run: each installs and launches its
  # host, and two Bazel servers' runs would reinstall the same host under each other. The wait
  # leaves a minute of the test's timeout for the run to say so, rather than be killed silently.
  wait=$(( ${TEST_TIMEOUT:-300} > 120 ? ${TEST_TIMEOUT:-300} - 60 : ${TEST_TIMEOUT:-300} / 2 ))
  # pipefail: xcodebuild's status, not tee's.
  /usr/bin/perl -MFcntl=:flock -e '
    my ($lock, $wait, @command) = @ARGV;
    open(my $handle, ">>", $lock) or die "error: cannot open the simulator lock $lock: $!\n";
    my $deadline = time + $wait;
    until (flock($handle, LOCK_EX | LOCK_NB)) {
      die "error: waited ${wait}s for $lock: another hosted run holds the simulator\n" if time >= $deadline;
      sleep 1;
    }
    system(@command);
    exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
  ' "/tmp/${name}.run.lock" "$wait" xcodebuild test-without-building "${arguments[@]}" 2>&1 | tee "$log" || status=$?
else
  # Hostless: the agent, whose `-XCTest` selector Swift Testing honours too. It can't skip, so a
  # `-` entry is left out, with a note. The environment reaches the process in the simulator as
  # SIMCTL_CHILD_ variables.
  only=()
  for entry in "${filters[@]+"${filters[@]}"}"; do
    if [[ "$entry" == -* ]]; then
      echo "note: a hostless bundle can't skip tests; ignoring --test_filter's $entry" >&2
    elif [[ -n "$entry" ]]; then
      only+=("$entry")
    fi
  done
  selector="All"
  if (( ${#only[@]} )); then
    selector="$(IFS=','; echo "${only[*]}")"
  fi
  child_env=()
  for pair in "${environment[@]+"${environment[@]}"}"; do
    child_env+=("SIMCTL_CHILD_$pair")
  done
  # pipefail: the agent's status, not tee's.
  env "${child_env[@]+"${child_env[@]}"}" \
    SIMCTL_CHILD_DYLD_LIBRARY_PATH="$developer/usr/lib" \
    SIMCTL_CHILD_DYLD_FALLBACK_FRAMEWORK_PATH="$developer/Library/Frameworks" \
    xcrun simctl spawn "$udid" "$developer/Library/Xcode/Agents/xctest" -XCTest "$selector" "$bundle" \
    2>&1 | tee "$log" || status=$?
fi
if [[ "$status" -ne 0 ]]; then
  echo "error: the tests exited with $status" >&2
  exit "$status"
fi

# The agent can exit 0 though a test failed: Swift Testing's failures don't reach its status. So the
# log decides, after the status.
if grep -qE 'Test run with [0-9]+ tests?.* failed|Executed [0-9]+ tests?, with [1-9][0-9]* failures?' "$log"; then
  echo "error: tests failed" >&2
  exit 1
fi
# A bundle that ran nothing passes the agent, as does a crash after the last test finished.
if ! grep -qE 'Test run with [1-9][0-9]* tests?|Executed [1-9][0-9]* tests?' "$log"; then
  echo "error: no tests ran; is the bundle empty, or every test left out?" >&2
  exit 1
fi
if grep -qE '(^|: )Fatal error:|^libc\+\+abi(\.dylib)?: terminating' "$log"; then
  echo "error: the log holds a crash after the tests reported" >&2
  exit 1
fi
