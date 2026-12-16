import Foundation

enum WebSkillDocument {
    static func render(host: String, token: String, grant: WebAccessGrant) -> String {
        let document = """
        ---
        name: maco-management
        description: Manage this Mac through Maco's authenticated local API.
        ---
        # Maco management skill

        Base URL: http://\(host)/api/v1
        Authentication: `Authorization: Bearer \(token)`
        Granted permissions: \(grant.permissions.map(\.rawValue).sorted().joined(separator: ", "))
        Expires: \(ISO8601DateFormatter().string(from: grant.expiresAt))

        This is a capability for this Mac. Keep it private. Do not echo the token, commit it, or send it to third parties. All JSON dates are ISO 8601. Send `Content-Type: application/json` for writes. Use the Authorization header, never append the token to API query strings. HTTP errors have an `error` string. A 401 means expired/revoked; 403 means insufficient permission; 409 means busy/stale plan; 503 means native Maco or its background service is unavailable. Retry reads with backoff. Never blindly repeat a write after a timeout; inspect job state first.

        ## Read
        - GET /session — current permissions and expiry.
        - GET /system — CPU counters, memory, internal/external disk capacity and IO counters. Poll at most once per 2 seconds; compute deltas between samples.
        - GET /usage — cached ChatGPT/OpenAI API/DeepSeek quota records. No account credentials are returned. Timestamps distinguish cached data from fresh data.
        - GET /automations — jobs, next runs, running IDs and recent results.
        - GET /logs — bounded background audit events (not raw credentials or file contents).
        - GET /files — detected migration candidates, disks, rebuildable caches and cleanup command reference. Native Maco must be running; missing filesystem access must be granted in the Maco window.

        ## Automations (requires automation)
        - POST /automations with {"name":"Disk check","kind":"diskSpace","interval":300,"enabled":true}.
        - PUT /automations/{id} with {"name":"Disk check","interval":300,"enabled":false}.
        - DELETE /automations/{id} with {}.
        - POST /automations/{id}/run with {}. This only starts a job; poll GET /automations for completion.
        Kinds for new jobs: systemSnapshot, diskSpace, chatGPTUsage, openAIAPIBalance, deepSeekBalance. Intervals: 60–86400 seconds. Existing network jobs may be enabled or run, but this API cannot introduce arbitrary network targets.

        ## Files (writes require files)
        All requests use POST /files/command. Only detected item IDs, mounted-disk IDs, existing migration record UUIDs and server-issued job IDs are accepted. Never supply source paths, bookmarks or shell commands.
        1. {"action":"catalog"} or {"action":"history"} or {"action":"jobs"} to inspect state.
        2. {"action":"prepareMigration","itemID":"<candidate id>","targetID":"<disk id>","method":"direct"} or method sevenZip. Preparation is asynchronous; poll jobs until state ready. Result describes source, destination, bytes, transfer method and process-stop/cleanup rules.
        3. Restore: {"action":"prepareRestore","itemID":"<migration record UUID>"}. Cleanup: {"action":"prepareCleanup","itemID":"<rebuildable candidate id>"}. Cleanup runs Maco's supported cache-cleaning strategy; command-reference rows are documentation only.
        4. Explain the exact prepared plan and risks to the user. Then {"action":"commit","jobID":"<ready job UUID>","confirmed":true}. Confirmation is bound to that plan and the issuing token, expires after 10 minutes and is single use. Existing checks, process shutdown, filesystem format verification, original retention and rollback remain enforced. Do not claim application validation based only on copied bytes. Validation-dependent originals remain retained for native confirmation.
        5. Poll jobs for phase, progress, result or actionable failure reason. Pause/resume/cancel: {"action":"pause|resume|cancel","jobID":"<job UUID>"}. No API can bypass protected-directory permission or force arbitrary process termination.

        File work runs in the native Maco engine. Keep Maco open while using these operations; other Web monitoring and scheduled tasks continue after closing Maco. Existing durable migration journals retain interruption recovery. Web preflight approvals expire after an app restart; inspect existing history before creating another migration.

        ## Containers
        First inspect engine connectivity. Not running, missing directory authorization, and macOS refusing a Unix socket connection are distinct states. Never change daemon network exposure or filesystem permissions to bypass a failure. A successful snapshot is required before offering a lifecycle operation.
        POST /containers/query with JSON. Requires containersRead (or administrator) for reads, containersManage (or administrator) for lifecycle changes. Existing read/files/automation permissions do not grant container access. Logs may contain business-sensitive information; share them only as requested.
        - {"action":"environments"} discovers Docker Desktop / OrbStack connections. Remote contexts are identified but not connected in this version. This never changes the terminal's current context.
        - {"action":"snapshot","environmentID":"<id>","includeMetrics":true} returns containers, Compose project/service names, ports, health, exit codes, mounts, CPU and memory. Poll no faster than once per 5 seconds. A truncated snapshot must not be used to approve a whole-project operation.
        - {"action":"logs","environmentID":"<id>","containerID":"<64-char id>"} returns the last 1000 lines, bounded to 256 KiB. It does not read environment variables or exec into a container.
        - {"action":"space","environmentID":"<id>"} returns engine categories and host disk image logical/allocated size when available. Reclaimable estimates can share layers and do not equal immediate host free space.
        - {"action":"cleanupPreview","environmentID":"<id>"} lists candidates and retained volumes. This version has no cleanup execution or delete API.
        - {"action":"lifecycle","environmentID":"<id>","containerIDs":["<full id>"],"lifecycle":"start|stop|restart","operationID":"<new UUID>","confirmed":true} starts a durable asynchronous job. First explain the exact engine and containers to the user. Stop/restart interrupts those services. Use the SAME operationID only when retrying the same request after uncertainty; conflicting reuse is rejected. A project operation additionally supplies project and the complete reviewed containerIDs; changed membership requires a new review. Maximum 50 containers. No arbitrary commands, Docker API proxy, shell, image pulls, deletion, or volume deletion is exposed.
        - {"action":"jobs"} returns up to 20 recent jobs and per-container results. Completed jobs remain visible. Interrupted work is not automatically replayed; inspect real container states before issuing another action. Container services remain available through the background agent after quitting Maco.
        """
        return document
    }
}
