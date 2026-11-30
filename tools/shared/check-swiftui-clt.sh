#!/bin/bash
# Keep standalone Swift Command Line Tools builds free of SDK-only macros.
set -eu
pattern='^[[:space:]]*@(State|Bindable|Observable)([^[:alnum:]_]|$)'
if [ "$#" -eq 0 ]; then
    echo 'Usage: check-swiftui-clt.sh source.swift ...' >&2
    exit 2
fi
# Check the guard itself, including standalone annotations and safe wrappers.
if ! printf '%s\n' '@State' '@State var value = 0' '@Observable final class Model {}' '@Bindable(model)' | grep -Eq "$pattern"; then
    echo 'SwiftUI compatibility guard self-check failed' >&2
    exit 2
fi
if printf '%s\n' '@StateObject var model: Model' '@ObservedObject var model: Model' '@Published var value = 0' | grep -Eq "$pattern"; then
    echo 'SwiftUI compatibility guard matched a supported wrapper' >&2
    exit 2
fi
if grep -nE "$pattern" "$@"; then
    echo 'SwiftUI compatibility check failed: use Combine observation, not SDK-dependent macros.' >&2
    exit 1
else
    status=$?
    if [ "$status" -ne 1 ]; then
        echo 'SwiftUI compatibility check could not run' >&2
        exit "$status"
    fi
fi
echo 'SwiftUI Command Line Tools compatibility check passed'
