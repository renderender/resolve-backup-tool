# Resolve Backup Tool

English · [Deutsch](README.de.md)

<img src="Assets/DiskBackup.png" alt="Resolve Backup Tool app icon" width="96">

> [!WARNING]
> **Use at your own risk.** The software is provided as is, without warranties to the extent permitted by law. To the fullest extent permitted by applicable law, the authors and contributors accept no liability for data loss, corruption, overwritten files, downtime or other damage arising from use of the software.
>
> This exclusion does not apply to intent, gross negligence, injury to life, body or health, or any liability that cannot legally be excluded.
>
> Keep an independent backup and test restoration before relying on a copy or replacing existing data.

Resolve Backup Tool is a native macOS app for two jobs in a video-editing workflow:

1. **Back up DaVinci Resolve and move it to another Mac.** Save a local project library and optionally include user preferences, system preferences, and keyboard mappings. Keep multiple versions and choose what to restore.
2. **Back up media drives and folders with rsync.** Drag sources into the app, choose a destination drive, and run the queue. Later runs copy new or changed files. Optional checksum verification also compares the contents of unchanged files.

A Resolve project library contains projects, timelines, and references to media. Back up the source media separately using the drive and folder workflow. If the media paths change on the destination Mac, relink the clips in Resolve.

## Screenshots

Anonymized screenshots with example paths.

<img src="docs/images/main-window.jpg" alt="Resolve Backup Tool main window showing the drive and Resolve backup destinations" width="640">

<img src="docs/images/settings.jpg" alt="Settings for language, verification, exclusions, and Resolve backups" width="480">

## Installation

Requires **Apple silicon and macOS 13 or later**. Build the setup using the instructions below, open **Install Resolve Backup Tool.app**, and click **Install** or **Update**.

For a new installation, setup uses `/Applications` if writable and otherwise uses `~/Applications`. It finds existing copies in either folder by bundle ID, including renamed copies. If it finds more than one, choose the copy to update. Updates replace the chosen app in place and preserve its settings.

Setup is locally signed and is not notarized by Apple. The app starts in English. To switch to German, open **Settings → Language**.

## Back up media drives and folders

1. Drag drives and folders from Finder into the drop area.
2. In **Drives / Folders**, click **Backup destination** and select the target drive.
3. **Compare** lists new, changed, and unchanged files. **Start backup** processes the sources in order. Each job card shows the file count, the current source path, and progress by data transferred. The overall bar estimates remaining copy time when enough data is available.
4. Open **Log…** to review or save the results.

With a destination named `BACKUP`, the contents of `/Volumes/FOOTAGE/` go to `/Volumes/BACKUP/FOOTAGE/`. The folder structure is preserved. Files already on the destination can be updated when they have the same relative path. Files found only on the destination are kept. Source and destination must be on different drives.

For incremental backups, the app uses the current run’s comparison to copy changed entries directly when the list is small relative to the unchanged files. An incomplete comparison or an unusable list triggers a full rsync pass. If nothing changed, the app can skip copying. Enabled checksum verification still checks the full source. Keep the source and destination stable during a run. Files added or changed after comparison may need another run. The log shows comparison and copy times separately.

During full verification of a queued backup, rsync first checks the file list and sizes. The app then compares SHA-256 checksums of matching blocks on both drives. The progress bar counts each matching block once, including blocks of large files still in progress. The file counter advances after a whole file passes. The rate shows verified bytes per second. A mismatch stops the job and identifies the affected path in the log.

The standard comparison uses file size and modification time. In **Settings**, you can enable full verification after each copy. If full verification is off, the app suggests a one-time verification after ten successful drive or folder backup runs. Full verification reads unchanged files on both sides and can take time with large media collections.

The Spotlight index and macOS and Windows trash folders at a source drive’s root are excluded by default. Each exclusion can be changed individually and applies to comparison, copying, and verification. Ejecting external drives and putting the Mac to sleep after a successful run are optional. The app can direct you to System Settings if macOS denies access. Some locations also require the appropriate file permissions for your account.

## Back up and transfer DaVinci Resolve

### On the source Mac

1. Quit Resolve. In the Resolve row, click **Backup destination** and select the folder in which the app will create `DR_Backup`.
2. In **Settings**, select any user preferences, system preferences, or keyboard mappings you want to include. Under **Version retention**, choose to keep 1, 5, 10, or all versions.
3. Click **Database & preferences** to back up Resolve immediately. To include it once in the next regular backup run, select **Backup** in the Resolve row.
4. The app looks for `Resolve Project Library` and `Resolve Disk Database` under both `~/Library/Application Support/Blackmagic Design/DaVinci Resolve` and `/Library/Application Support/Blackmagic Design/DaVinci Resolve`. When it finds multiple libraries, their paths, project counts, and project names help you choose.

### On the destination Mac

1. Quit Resolve if you are replacing an existing library or restoring preferences. Open **Tools → Restore Resolve database…** and select `DR_Backup` or its parent folder.
2. Choose a version by timestamp. Review the project previews for the backup and the destination. If multiple destination libraries are found, select the one you intend to replace.
3. Select the project library, user preferences, system preferences, and keyboard mappings individually. You can restore preferences on their own. Check system preferences for media paths and connected hardware that may differ on this Mac.
4. Restoring to the active Resolve location replaces the entire selected library. By default, the app offers to create a verified backup of the existing library at a destination you choose. You can also save the library separately and connect it in Resolve via **Project Libraries → Connect**.

Automatic discovery covers local libraries at the standard locations above. The app does not automate transfers of libraries in custom locations or network or cloud libraries. Restore does not import separately stored media, the registry of other Resolve libraries, or bin views as a separate preference category. Use Resolve’s project export or project archive workflow to transfer individual projects.

## Development

Requires macOS and the Xcode Command Line Tools.

| Command | Result |
|---|---|
| `./build-app.sh` | App at `build/Resolve Backup Tool.app` |
| `./build-setup.sh` | GUI installer at `build/Install Resolve Backup Tool.app` |
| `./test-backup.sh` | Regression tests using temporary folders and the available rsync |

Quit Resolve before running the regression tests. They cover copying, verification, stopping jobs, version retention, library discovery, and restores with test data. Open `Package.swift` in Xcode to browse the Swift code. The app uses Homebrew rsync when available at a standard Homebrew path and falls back to the version shipped with macOS.

`Sources/DiskBackup/` contains the app and backup/restore logic. `Setup/` contains the installer. `Tests/` contains the regression tests. Build output, installed apps, user settings, and backup archives are kept outside the repository.
