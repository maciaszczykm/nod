# Build and test a private copy without replacing an installed app.
app := justfile_directory() / ".build/app/Nod.app"
bin := app / "Contents/MacOS/Nod"

default:
    @just --list --unsorted

# Build a signed app for this Mac
build:
    ./build.sh .build/app

# Open the local reviewer
run: build
    open "{{ app }}"

# Open a separate instance with fictional requests
preview: build
    open -n "{{ app }}" --args --demo

# Run the Swift and CLI tests
test *args:
    scripts/test {{ args }}

format:
    swift format --in-place --recursive Sources Tests Package.swift scripts

lint:
    swift format lint --strict --recursive Sources Tests Package.swift scripts

security *args:
    scripts/security.sh {{ args }}

# Check the signed bundle, offline interface and client
smoke: build
    codesign --verify --strict "{{ app }}"
    "{{ app }}/Contents/Resources/nod" --version
    "{{ bin }}" --smoke-test

snapshot file *args: build
    "{{ bin }}" --snapshot "{{ file }}" {{ args }}

snapshot-label file *args: build
    "{{ bin }}" --snapshot-label "{{ file }}" {{ args }}

screenshot: build
    "{{ bin }}" --snapshot assets/screenshot.png --sample

menubar: build
    "{{ bin }}" --snapshot-label assets/menubar.png --sample

demo: screenshot
    "{{ bin }}" --snapshot .build/partial.png --partial
    "{{ bin }}" --snapshot .build/waiting.png --partial --waiting
    swift -module-cache-path .build/modules scripts/demo.swift assets/demo.png assets/screenshot.png .build/partial.png .build/waiting.png

social: screenshot
    swift -module-cache-path .build/modules scripts/social.swift

# Redraw public images from sample data
assets: demo menubar social

notes version="Unreleased":
    @./notes.sh "{{ version }}"

check-notes:
    @./notes.sh --check

# Prepare a release locally. No tagging or publishing.
release version: lint test
    ./scripts/package.sh "{{ version }}" .build/distribution
