#!/bin/bash
# macOS / Bash 3.2. Use system JXA for JSON and NSTask, without Python or PATH lookup.
set -u
fail() {
    printf '{"passed":false,"code":"%s","fallback":"manual"}\n' "$1"
    exit 2
}

action= cli= explicit=no
while (($#)); do
    [[ $# -ge 2 && -n $2 ]] || fail invalid_arguments
    case "$1" in
        --action) [[ -z $action ]] || fail invalid_arguments; action=$2 ;;
        --cli)    [[ $explicit == no ]] || fail invalid_arguments; explicit=yes; cli=$2 ;;
        *) fail invalid_arguments ;;
    esac
    shift 2
done
[[ -n $action ]] || fail invalid_arguments
[[ -x /usr/bin/osascript ]] || fail runtime_unavailable

# Pass paths as arguments, never interpolate them into the script or a shell command.
result=$(/usr/bin/osascript -l JavaScript - "$action" "$cli" "${HOME-}" <<'JXA'
ObjC.import("Foundation")
const fm = $.NSFileManager.defaultManager

function absolute(path) {
    return typeof path === "string" && /^\/[^/]/.test(path) &&
           !/[\x00-\x1f\x7f]/.test(path) && !path.split("/").includes("..")
}

function decode(bytes) {
    return ObjC.unwrap($.NSString.alloc.initWithDataEncoding(bytes, $.NSUTF8StringEncoding))
}

function link(path) {
    return ObjC.unwrap(fm.destinationOfSymbolicLinkAtPathError(path, null))
}

function regular(path) {
    const resolved = $(path).stringByResolvingSymlinksInPath
    const info = fm.attributesOfItemAtPathError(resolved, null)
    return !info.isNil() && ObjC.unwrap(info.fileType) === "NSFileTypeRegular"
}

function probe(path) {
    const task = $.NSTask.new, pipe = $.NSPipe.pipe
    task.launchPath = path
    task.currentDirectoryPath = ObjC.unwrap($(path).stringByDeletingLastPathComponent)
    task.arguments = ["--json", "capabilities"]
    task.standardInput = $.NSFileHandle.fileHandleWithNullDevice
    task.standardError = $.NSFileHandle.fileHandleWithNullDevice
    task.standardOutput = pipe
    task.launch
    const deadline = Date.now() + 15000
    while (task.running && Date.now() < deadline) $.NSThread.sleepForTimeInterval(0.05)
    if (task.running) {
        task.terminate
        return null
    }
    if (task.terminationStatus !== 0) return null
    return decode(pipe.fileHandleForReading.readDataToEndOfFile)
}

function run([action, cli, home]) {
    let source = cli ? "explicit" : "config"
    const fail = code => JSON.stringify({passed: false, code, source, action, fallback: "manual"})
    if (!/^[a-z][a-z0-9_.]*$/.test(action)) return fail("invalid_arguments")
    if (!cli) {
        if (!absolute(home)) return fail("invalid_path")
        const file = home + "/.dst-wiki/config.json"
        let config = {}
        if (fm.fileExistsAtPath(file) || link(file)) {
            if (!regular(file)) return fail("invalid_config")
            try {
                config = JSON.parse(decode($.NSData.dataWithContentsOfFile(file)))
                if (!config || Array.isArray(config) || typeof config !== "object") return fail("invalid_config")
            } catch (_) { return fail("invalid_config") }
        }
        if (Object.prototype.hasOwnProperty.call(config, "toolbox_cli")) {
            cli = config.toolbox_cli
        } else {
            source = "default"
            const root = home + "/.local/share/dst-toolbox"
            cli = root + "/current/dst-toolbox"
            const target = link(root + "/current")
            if (target && !/^releases\/[0-9a-f]{64}$/.test(target)) return fail("invalid_path")
            const parents = [home + "/.local", home + "/.local/share", root, cli]
            if (target) parents.push(root + "/releases", root + "/" + target)
            if (parents.some(link)) return fail("invalid_path")
        }
    }
    if (!absolute(cli)) return fail("invalid_path")
    if (!fm.isExecutableFileAtPath(cli) || !regular(cli)) return fail("cli_missing")
    let output, report
    try { output = probe(cli) } catch (_) { return fail("probe_failed") }
    if (output === null) return fail("probe_failed")
    if (!/^[^\r\n]+(?:\r?\n)?$/.test(output)) return fail("invalid_report")
    try { report = JSON.parse(output) } catch (_) { return fail("invalid_report") }
    if (!report || report.command !== "capabilities" || report.passed !== true ||
        report.code !== "ok" || report.report_version !== 1 ||
        !report.data || !Array.isArray(report.data.actions)) return fail("invalid_report")
    const version = report.cli_version
    if (typeof version !== "string" || !/^\d+\.\d+\.\d+$/.test(version) ||
        (+version.split(".")[0] === 0 && +version.split(".")[1] < 6)) return fail("incompatible_version")
    if (!report.data.actions.includes(action)) return fail("action_unavailable")
    return JSON.stringify({passed: true, code: "ok", cli, source, action, cli_version: version, report_version: 1})
}
JXA
) || fail runtime_unavailable
[[ -n $result ]] || fail runtime_unavailable
printf '%s\n' "$result"
[[ $result == '{"passed":true,'* ]] || exit 2
