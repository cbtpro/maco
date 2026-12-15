import Foundation

/// Terminal-facing commands. Copying never authorizes or executes a cleanup.
enum MigrationCleanupCommand {
    static func quote(_ value: String) -> String { ShellArgument.quote(value) }
    static func script(for candidate: MigrationCandidate) -> String? {
        guard candidate.state == .ready, candidate.profile.rebuildableCachePaths != nil else { return nil }
        let source = quote(candidate.sourcePath)
        switch candidate.profile {
        case .npmCache:
            // Use a subshell so failure/temporary variables cannot alter the user's shell session.
            let program = """
            set -eu
            maco_cache=$1
            [ -d "$maco_cache" ] && [ ! -L "$maco_cache" ]
            for maco_child in _cacache _npx _prebuilds; do
              [ ! -L "$maco_cache/$maco_child" ] || exit 72
              [ ! -e "$maco_cache/$maco_child" ] || [ -d "$maco_cache/$maco_child" ] || exit 72
            done
            maco_npm() { command npm --cache="$maco_cache" --ignore-scripts --offline --no-audit --no-fund --logs-max=0 --color=false "$@"; }
            maco_help=$(maco_npm cache --help)
            case "$maco_help" in *"npm cache clean"*) ;; *) exit 72 ;; esac
            maco_npm cache clean --force
            case "$maco_help" in
              *"npm cache npx rm"*) maco_npm cache npx rm --force ;;
              *) /bin/rm -rf -- "$maco_cache/_npx" ;;
            esac
            /bin/rm -rf -- "$maco_cache/_prebuilds"
            """
            return "/bin/bash --noprofile --norc -c " + quote(program) + " maco-cache-clean " + source + "\n"
        case .nvmCache:
            let root = URL(fileURLWithPath: candidate.sourcePath).deletingLastPathComponent().path
            let program = """
            maco_script=$1
            if [ ! -f "$maco_script" ]; then
              for maco_candidate in /opt/homebrew/opt/nvm/nvm.sh /usr/local/opt/nvm/nvm.sh; do
                if [ -f "$maco_candidate" ]; then maco_script=$maco_candidate; break; fi
              done
            fi
            . "$maco_script" --no-use || exit $?
            [ "$(nvm cache dir)" = "$2" ] || exit 72
            nvm cache clear
            """
            return "NVM_DIR=" + quote(root) + " /bin/bash --noprofile --norc -c " + quote(program) + " maco-cache-clean " + quote(root + "/nvm.sh") + " " + source + "\n"
        case .xcodeDerivedData:
            // Xcode has no global command for all DerivedData. Keep the root and delete its children.
            return "# Close Xcode/build tasks first. DerivedData has no global cleanup command.\n" +
                "[ ! -L " + source + " ] && [ -d " + source + " ] && /usr/bin/find " + source + " -mindepth 1 -maxdepth 1 -exec /bin/rm -rf -- {} +\n"
        default: return nil
        }
    }
}
