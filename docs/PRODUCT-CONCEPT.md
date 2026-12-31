# Orbit product concept

Orbit is a small Mac utility for people who want to complete a task without learning how the underlying system works. The main window is the place to set up a tool, understand its effects, preview a consequential action, and inspect its result. The Orbit menu gives quick access to status and frequently used actions; it is not the only place to reach a feature. Settings controls Orbit itself, such as startup, notifications, and menu visibility.

## Interaction principles

- Say what turning a switch on actually starts. Manual actions should remain available when an automatic schedule is off, where safe.
- Use familiar labels, short explanations next to consequential choices, and system controls that work with keyboard and VoiceOver. Avoid icons that require a tooltip to understand their purpose.
- Give each destructive action an accurate scope and outcome before it runs. A preview is an estimate if it cannot predict the exact result. Do not promise Trash, retention periods, or skipped applications unless the implementation enforces them for every selected target.
- Keep an explicit action to open each tool in the main window. Hiding a tool from the menu must not stop it.
- Background updates need a known source and a version that can be pinned. Explain when a manual update can install a newer version than the one checked; a successful command alone does not establish which version was installed.
- A Cleaner scan must not present the size of an entire cache as the amount that will be removed. A cancelled scan is partial and must not approve a later cleanup. Native commands may have different retention or recovery behavior and cannot inherit the promises made for direct file cleanup.
- Keep system power changes separate from temporary Keep Awake. Explain that fixed suggested values are not a restoration of the previous settings.

## Organizing capabilities

Present an ongoing service as something a person can turn on or off; present a one-time change as an action with its own explanation and confirmation. A system setting that persists after Orbit quits belongs with the related task, clearly separated from temporary behavior. Keep the underlying implementations modular so an action need not be represented as a permanently enabled tool. Do not expose a generic command runner as a shortcut for adding capabilities: each action needs a clear purpose, permissions, preview where practical, and a known recovery path.

## Sync safety

Cloud Sync transfers files between a Google Drive folder and a local iCloud Drive folder. Sign-in grants access to the Google account's Drive, not just the selected folder. Sync can replace files and is not a backup. People should begin with a small pair of folders and a separate backup.

A missing file is not proof of a deletion. Automatic deletion requires a persistent, per-folder-pair record of successful syncs, explicit evidence of removal, safe handling of unavailable or excluded files, and a review of large or ambiguous changes. Until that exists, destination-only files must be kept. In both-way mode this means a deleted file can return.

The implementation should prevent transfers from overwriting edits made while work is in progress. The current local rechecks reduce this risk but are not atomic with replacement; they do not detect a concurrent remote edit during upload. A versioned, snapshot-based design and real-device tests are needed for stronger guarantees. Ambiguous names, partial listings, inaccessible files, and uncertain state should pause or skip the affected work with an understandable result; they must not be interpreted as deletions. Capture the change cursor before scanning and commit it only after a successful sync, so changes that arrive during the scan remain visible to the next check. Cancellation must reach in-flight work.

The older Drive Sync prototype in the supplied archive uses snapshots and rechecks files during transfers. Its approach is useful reference material, but adopting it wholesale needs migration, conflict, interrupted-transfer, and deletion tests. Timestamp and size comparisons alone cannot reliably detect concurrent edits; the current conflict-copy heuristic is not a complete conflict-resolution system.

## Verification before release

Run the unit and build checks on macOS and exercise first launch, settings, keyboard navigation, VoiceOver, light and dark appearance, sign-in failure, cancellation, and cleanup confirmation. Test sync with disposable Drive and iCloud folders: first sync with different contents, edits during transfer, duplicate names, offline or cloud-only files, interruptions, and changes arriving while a sync is running. Confirm the result and both copies after each case. Test that old Cleaner selections cannot re-enable unsupported actions, and that an update released after a check cannot bypass the automatic waiting period. Linux checks cover portable policy code and repository hygiene, not the native app or real cloud behavior.
