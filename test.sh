#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/common.sh

suites=(store workspace queue features credentials approvals parsers exec edge files backups merge touch recycle performance worker)
usage() {
    echo 'Usage: ./test.sh [all | SUITE ... | performance --window]'
    echo "Suites: ${suites[*]}"
}
case ${1:-all} in
    -h|--help|--list) usage; exit 0 ;;
    all) set -- "${suites[@]}" ;;
esac
window=no
if [[ $# == 2 && $1 == performance && $2 == --window ]]; then
    window=yes
    set -- performance
fi
for suite in "$@"; do
    case " ${suites[*]} " in
        *" $suite "*) ;;
        *) usage >&2; exit 2 ;;
    esac
done

prepare_worker
# Node permission checks use physical paths. On macOS /tmp is a symlink.
dir=$(mktemp -d /tmp/CoveTests.XXXXXXXX)
dir=$(cd "$dir" && pwd -P)
trap 'rm -rf "$dir"' EXIT
stage_worker "$dir/worker"
cp Resources/public_suffix_list.dat "$dir/"
worker="$dir/worker/vault.cjs"

run_swift() {
    local name=$1 binary="$dir/$1"
    local flags=(-j 4 -D TESTING)
    local sources=("${core_sources[@]}")
    case "$name" in
        QuitTests|WindowTests) sources+=("${app_sources[@]}") ;;
    esac
    case "$name" in
        PerformanceTests|WindowTests|WorkspaceTests) flags+=(-O) ;;
    esac
    swiftc "${flags[@]}" "${sources[@]}" "Tests/Swift/$name.swift" -o "$binary"
    case "$name" in
        ApprovalTests|BackupTests|BridgeTests|ExecTests|FileTests)
            codesign -fs - --options runtime "$binary" ;;
    esac
    case "$name" in
        BridgeTests|PerformanceTests|WindowTests) "$binary" ;;
        QuitTests)
            "$binary" "$dir" "$worker"
            "$binary" "$dir" "$worker" verify ;;
        *) "$binary" "$worker" ;;
    esac
}

for suite in "$@"; do
    echo "== $suite =="
    case "$suite" in
        store)       run_swift StoreTests ;;
        workspace)   run_swift WorkspaceTests ;;
        queue)       run_swift QueueTests ;;
        features)    run_swift FeaturesTests ;;
        credentials) run_swift CredentialTests ;;
        parsers)     run_swift ParserTests ;;
        approvals)   run_swift ApprovalTests ;;
        exec)        run_swift ExecTests ;;
        files)       run_swift FileTests ;;
        backups)     run_swift BackupTests ;;
        merge)       run_swift MergeTests ;;
        touch)       run_swift TouchTests ;;
        edge)
            "$node_bin" Tests/Edge/EdgeTests.cjs
            "$node_bin" Tests/Edge/SaveTests.cjs
            run_swift BridgeTests
            run_swift SessionTests ;;
        recycle)
            run_swift RecycleTests
            run_swift QuitTests ;;
        performance)
            run_swift PerformanceTests
            if [[ $window == yes ]]; then run_swift WindowTests; fi ;;
        worker)
            for test_file in Tests/Worker/test-*.cjs; do
                "$node_bin" "$test_file"
            done ;;
        *) usage >&2; exit 2 ;;
    esac
done
