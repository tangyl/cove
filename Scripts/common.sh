# Sourced from the repository root by build.sh and test.sh (macOS Bash 3.2).
# Tests link the same sources as the app, with the real entry point disabled.
node_bin=/opt/homebrew/bin/node
core_sources=(Sources/{Browser,CLI,CLI/Parsers,Library,Security,Vault}/*.swift)
app_sources=(Sources/{App,UI}/*.swift)

prepare_worker() {
    "$node_bin" Scripts/verify-final.cjs
}

stage_worker() {
    # VaultSession limits Node's file access to the worker's directory. Recreate
    # that same layout in test runs rather than relaxing the process permissions.
    local resources=$1
    mkdir -p "$resources"
    cp Worker/vault.cjs Resources/public_suffix_list.dat "$resources/"
    ditto Worker/lib "$resources/lib"
    ditto node_modules "$resources/node_modules"
    rm -f "$resources/node_modules/.bin/yaml"
}
