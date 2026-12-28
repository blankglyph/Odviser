#!/usr/bin/env sh
set -eu
cd "$(dirname "$0")"
task_mode=release
task_test=false
task_verbose=false
task_package=false
task_mermaid=true
task_explicit_release=false
for task_argument in "$@"; do
    case "$task_argument" in
        debug|--debug) task_mode=debug ;;
        release|--release) task_explicit_release=true ;;
        test|--test) task_test=true ;;
        verbose|--verbose) task_verbose=true ;;
        package|--package) task_package=true ;;
        --basic-markdown) task_mermaid=false ;;
        *) printf 'Unknown build option: %s\n' "$task_argument" >&2; exit 2 ;;
    esac
done
if [ "$task_mode" = debug ] && [ "$task_explicit_release" = true ]; then
    printf 'Choose either release or debug\n' >&2
    exit 2
fi
if [ "$task_package" = true ]; then
    if [ "$task_mode" = debug ]; then
        printf '%s\n' 'Use --package without --debug to build the optimized distribution' >&2
        exit 2
    fi
    if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
        printf '%s\n' 'The Linux package must be built on Linux x64' >&2
        exit 2
    fi
    command -v readelf >/dev/null || { echo 'Linux packaging requires readelf (binutils)' >&2; exit 2; }
    task_renderer=mermaid
    if [ "$task_mermaid" = false ]; then task_renderer=basic; fi
    task_source_digest=$(python3 tools/release/package_info.py --renderer "$task_renderer")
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
if [ "$task_mermaid" = true ]; then
    if command -v cargo >/dev/null 2>&1; then
        printf '%s\n' 'Building the offline Mermaid renderer...'
        cargo build --locked --manifest-path tools/mermaid/Cargo.toml --target-dir build/mermaid --release
        cp tools/mermaid/NOTICES.txt build/licenses/Mermaid.txt
    elif [ "$task_package" = true ]; then
        printf '%s\n' 'Cargo is required for a Mermaid package. Use --basic-markdown for a basic package.' >&2
        exit 1
    else
        printf '%s\n' 'Cargo unavailable. Building with basic Markdown diagrams only.' >&2
        task_mermaid=false
    fi
fi
task_output=build/Odviser
task_flags=-o:speed
if [ "$task_mode" = debug ]; then
    task_output=build/Odviser-debug
    task_flags=-debug
fi
set -- "$task_flags" "-define:ODVISER_MERMAID=$task_mermaid"
if [ "$task_verbose" = true ]; then
    set -- "$@" -show-debug-messages
fi
if [ "$task_package" = true ]; then
    task_package_work=$(mktemp -d "$TMPDIR/package.XXXXXX")
    trap 'rm -rf -- "$task_package_work"' 0
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    task_package_name=Odviser-linux-x64
    task_package_dir="$task_package_work/$task_package_name"
    mkdir -p "$task_package_dir"
    printf '%s\n' "$task_source_digest" > "$task_package_dir/SOURCE.sha256"
    task_output="$task_package_dir/Odviser"
    task_mode='portable Linux x64'
    set -- "$@" -target:linux_amd64 -define:ODVISER_PORTABLE=true '-extra-linker-flags:-Wl,-s,-rpath,$ORIGIN/lib'
else
    set -- "$@" "-define:ODVISER_HOME=$PWD"
    if [ "$task_mermaid" = true ] && [ "$task_mode" = release ] && [ "$(uname -s)" = Linux ]; then
        set -- "$@" '-extra-linker-flags:-Wl,-s'
    fi
fi
printf 'Compiling and linking %s (%s)...\n' "$task_output" "$task_mode"
odin build src/app "-out:$task_output" "$@"
printf 'Built %s\n' "$task_output"
if [ "$task_test" = true ]; then
    unset TMPDIR
    printf '%s\n' 'Running acceptance tests...'
    odin test tests -out:build/acceptance-tests
    printf '%s\n' 'Running app tests...'
    odin test src/app -out:build/app-tests "-define:ODVISER_MERMAID=$task_mermaid"
    if [ "$task_mermaid" = true ]; then
        cargo test --locked --manifest-path tools/mermaid/Cargo.toml --target-dir build/mermaid --release
    fi
    printf '%s\n' 'Running ui tests...'
    odin test src/ui -out:build/ui-tests
    printf '%s\n' 'Running desktop tests...'
    odin test src/desktop -out:build/desktop-tests
    printf '%s\n' 'Checking static foreign contracts and running Memory semantic tests...'
    odin check tests/fixtures/memory_semantic_foreign -no-entry-point
    odin test tools/memory_semantics -out:build/memory-semantics
    printf '%s\n' 'All test suites passed. Review any XFAIL lines for known Memory discrepancies.'
fi
if [ "$task_package" = true ]; then
    printf '%s\n' 'Assembling the Linux x64 archive...'
    mkdir -p "$task_package_dir/lib" "$task_package_dir/licenses" "$task_package_dir/examples/demo"

    # Copy the libraries selected by the loader under the names the executable needs.
    task_dependencies=$(ldd "$task_output")
    for task_library in libSDL3 libSDL3_ttf; do
        task_entry=$(printf '%s\n' "$task_dependencies" | awk -v stem="$task_library.so" '
            $1 == stem || index($1, stem ".") == 1 {
                sub(/^[[:space:]]+/, "")
                print
                exit
            }')
        task_soname=${task_entry%%[[:space:]]*}
        task_library_path=${task_entry#* => }
        task_library_path=${task_library_path% (0x*}
        if [ ! -f "$task_library_path" ]; then
            printf 'Could not resolve the shared library %s\n' "$task_library" >&2
            exit 1
        fi
        cp -L -- "$task_library_path" "$task_package_dir/lib/$task_soname"
    done

    task_sdl_root=$(odin root)/vendor/sdl3
    cp LICENSE "$task_package_dir/"
    if [ "$task_mermaid" = true ]; then
        cp build/licenses/Mermaid.txt "$task_package_dir/licenses/"
    fi
    cp src/desktop/fonts/OFL.txt "$task_package_dir/licenses/NotoSans.txt"
    cp "$task_sdl_root/LICENSE.txt" "$task_package_dir/licenses/SDL3.txt"
    cp "$task_sdl_root/ttf"/LICENSE*.txt "$task_package_dir/licenses/"
    cp examples/demo/helpers.odin examples/demo/odviser_generated.odin "$task_package_dir/examples/demo/"
    cat > "$task_package_dir/README.txt" <<'EOF'
Odviser for Linux x64

Extract the archive into a writable folder and run ./Odviser. The bundled
demo opens on first launch. Each project saves its data in its .odviser
folder. App preferences and Open Recent live in the OS user settings directory.
The archive includes SDL3 and SDL3_ttf. Use a glibc-based Linux system with
its desktop and graphics libraries installed.

All projects open read-only while authoring is disabled.
EOF
    printf '\nMarkdown renderer is %s.\n' "$task_renderer" >> "$task_package_dir/README.txt"
    python3 tools/release/package_info.py "$task_package_dir" >> "$task_package_dir/README.txt"
    task_archive="$task_package_name.tar.gz"
    tar -czf "$task_package_work/$task_archive" -C "$task_package_work" "$task_package_name"
    if [ "$task_test" = true ]; then
        python3 tools/release/verify_package.py "$task_package_work/$task_archive" --renderer "$task_renderer"
    fi
    mv -f -- "$task_package_work/$task_archive" "build/$task_archive"
    printf 'Packaged build/%s\n' "$task_archive"
fi
