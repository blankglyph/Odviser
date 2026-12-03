#!/usr/bin/env sh
set -eu
cd "$(dirname "$0")"
task_mode=release
task_test=false
task_verbose=false
task_explicit_release=false
for task_argument in "$@"; do
    case "$task_argument" in
        debug|--debug) task_mode=debug ;;
        release|--release) task_explicit_release=true ;;
        test|--test) task_test=true ;;
        verbose|--verbose) task_verbose=true ;;
        *) printf 'Unknown build option: %s\n' "$task_argument" >&2; exit 2 ;;
    esac
done
if [ "$task_mode" = debug ] && [ "$task_explicit_release" = true ]; then
    printf 'Choose either release or debug\n' >&2
    exit 2
fi
task_odin_version=$(odin version)
printf 'Using %s\n' "$task_odin_version"
case "$task_odin_version" in
    *' version dev-2026-10'|*' version dev-2026-10:'*|*' version dev-2026-10-'*)
        printf '%s\n' 'Warning: Odin dev-2026-10 is the minimum supported version. Support for it will be removed in a future Odviser release.' >&2
        ;;
esac
printf '%s\n' 'Preparing build files...'
mkdir -p build/temp build/licenses
export TMPDIR="$PWD/build/temp"
cp src/desktop/fonts/OFL.txt build/licenses/NotoSans.txt
task_output=build/Odviser
task_flags=-o:speed
if [ "$task_mode" = debug ]; then
    task_output=build/Odviser-debug
    task_flags=-debug
fi
set -- "$task_flags"
if [ "$task_verbose" = true ]; then
    set -- "$@" -show-debug-messages
fi
printf 'Compiling and linking %s (%s)...\n' "$task_output" "$task_mode"
odin build src/app "-out:$task_output" "-define:ODVISER_HOME=$PWD" "$@"
printf 'Built %s\n' "$task_output"
if [ "$task_test" = true ]; then
    printf '%s\n' 'Running acceptance tests...'
    odin test tests -out:build/acceptance-tests
    printf '%s\n' 'Running app tests...'
    odin test src/app -out:build/app-tests
    printf '%s\n' 'Running ui tests...'
    odin test src/ui -out:build/ui-tests
    printf '%s\n' 'Running desktop tests...'
    odin test src/desktop -out:build/desktop-tests
    printf '%s\n' 'All test suites passed.'
fi
