# Vendor Bundle Handlers

Proprietary plugin formats that don't follow the standard `.vst3`/`.component`/`.clap` bundle structure.

## Waves Bundle Handler

Waves splits each plugin into a per-plugin payload (`Name.bundle`) loaded by a shell plugin (`WaveShell*.vst3`), so payloads sit outside standard scan paths and must be found explicitly.

### On-Disk Layout

Payloads live in a **versioned** directory under `/Applications/Waves`:

```unknown
/Applications/Waves/Plug-Ins V16/Brauer Motion.bundle
/Applications/Waves/Plug-Ins V16/WavesLib1_16.7.33.framework
/Applications/Waves/WaveShells V16/WaveShell1-VST3 16.7.vst3
```

The legacy `/Library/Application Support/Waves/Plug-Ins V{n}/` root is also probed. Versions `V1`–`V30` are checked and only those that exist on disk are used, newest first.

Bundles sit **directly** inside `Plug-Ins V{n}/` on current installs. Very old installs (V10 and below) shipped them in nested `audiounits/`, `vst3/`, `vst/`, `strikes/` subdirectories; those are probed only for those versions.

### Waves Installation Helper

Both implementations route layout knowledge through one helper so the two handlers cannot drift:

| Concept | Swift | Rust |
| --- | --- | --- |
| Versioned directories | `WavesInstallation.versionDirectories` | `waves_installation::version_directories()` |
| Bundles in a version dir | `WavesInstallation.bundles(in:)` | `waves_installation::bundles()` |
| Read bundle Info.plist | `WavesInstallation.readInfoPlist(in:)` | `WavesBundleHandler::read_metadata()` |

Consumers: `WavesDirectoryHandler.scan()` (Swift CLI) and `WavesBundleHandler::scan()` (Rust core).

### Identifier Convention

Waves bundles **do** ship `Contents/Info.plist`, e.g.:

```
CFBundleIdentifier          = com.WavesAudio.Brauer Motion.16.7.33
CFBundleShortVersionString  = 16.7.33
```

The handler uses the real identifier, version, and category detection via `PluginCategory.detect`. Only a bundle with no Info.plist falls back to `com.waves.{name}` and `"—"`.

### Toggle

Waves bundles use the same [[toggle#Toggle Contract]] — `togglePluginState` moves them to the centralized [[toggle#Disabled Directory]].

Disabled bundles live at `<Disabled>/Applications/Waves/Plug-Ins V{n}/Name.bundle`. `WavesDirectoryHandler.scan()` also walks that mirror and re-emits each bundle at its **original** path with `unusedPath` set, so a disabled plugin stays visible in the library.

### Known Limitations

Waves payloads lack previews and are only partly togglable.

- No thumbnail discovery — Waves `Contents/Resources/` holds XML/PNG component assets, not a `snapshot.png`-style preview. See [[thumbnails#Format-Specific Behavior]].
- Only the per-plugin payload is togglable. Disabling one payload does not unload the `WaveShell`, and Waves licensing is validated at load time — verify DAW behaviour per plugin.
- `WaveShell*` bundles also appear as ordinary `.vst3`/`.component` entries from the standard scan; they are not deduplicated against payloads because they are different files.

### Vendors Without a Custom Handler

UJAM, Arturia, iZotope, and NI install plain `.vst3`/`.component` bundles the standard scan already finds.

## Manual Installation Support

Whether a vendor's plugins can be installed without its manager app, and therefore be fully managed by Pluginizer:

| Vendor | Manual install | Manager-free activation | Notes |
| --- | --- | --- | --- |
| **UJAM** | Yes | Yes (in-plugin login / app sync) | Direct `.pkg` links via unauthenticated delivery API. Packages are split per format (`…vst3.pkg`, `…au.pkg`), so a single format can be installed. |
| **Arturia** | Yes | Yes (offline activation file) | Per-product `.pkg` served from `dl.arturia.net`. Offline: Save Request File → upload → Load Activation File. |
| **iZotope** | Yes | Yes (in-plugin serial entry) | Product Portal retired; direct installers are the only supported path. Legacy versions on the legacy-products page. |
| **Native Instruments** | Yes (installer) | **No** | Direct ISO/ZIP installers exist, but offline activation was discontinued in 2017 — one online Native Access run is required. |
| **Waves** | Partial | Yes (USB license) | Offline installer ships *all* plugins at once; per-plugin selection happens afterwards in Waves Central. |
| **Softube** | Yes | iLok License Manager only | Direct + legacy installers on the public installers page (owned-product list needs a login). *All* activation goes through iLok — Softube Central is not a licensing component. |
| **UVI** | Portal only (for soundware) | iLok License Manager only | The Portal `.dmg` is public (`/download-portal/mac`), but product/soundware downloads are account-gated. Licensing is iLok, so the Portal is pure delivery. |
| **Crow Hill** | Content delivered by app | — | Plugin `.vst3` and content (`/Library/Application Support/Crow Hill/*.blob`) are separate installs; plugin code and content both come from the app. |
| **8dio / Soundpaint** | Content delivered by app | — | Soundpaint is a free engine; sample libraries are pulled by the Downloader app. Plugin and content separate. |

**Validated:** UVI (`content-type: application/x-apple-diskimage`) and UJAM (unauthenticated `302` → `.pkg`) download links were fetched successfully in this repo's research.

Two distinct axes matter, and conflating them produces bad plans:

- **Manager-free install** — can the plugin binary be obtained without the app? Softube yes, UVI no (soundware), Crow Hill/8dio no.
- **Manager-free *licensing*** — can it be authorized without the app? Softube and UVI are **iLok-only**, so their managers are removable once installs are done. Crow Hill and 8dio fold check their own content.

Consequence: UJAM, Arturia, iZotope, and Softube are viable for fully independent install + Pluginizer management. UVI is manager-free after install because activation never depended on the Portal. Native Instruments can be installed independently but not activated; Waves can be activated independently but not installed per-plugin. Crow Hill and 8dio are *content* vendors — adopting their plugin is not the same as adopting their libraries, and Pluginizer's library view should not imply otherwise.

## Vendor Detection and Adoption

Vendor attribution and adoption are the first implementation milestone of the migration plan. They are pure bookkeeping: no plugin file is ever moved.

### Attribution

`VendorDetector` maps a scanned plugin to a `VendorID` in two passes:

1. **Identifier prefixes** (authoritative) — case-insensitive match on `VendorID.identifierPrefixes`, e.g. `com.wavesaudio.` and `com.thecrowhillcompany.`.
2. **Install path** (fallback) — matches vendor directory markers such as `/applications/waves/` or `/application support/crow hill/`.

The path fallback exists because Waves payloads sit under `/Applications/Waves`, which is outside Application Support. Crow Hill and Spitfire share an architecture but not a prefix, so both are listed explicitly rather than inferred from an installed app.

`VendorDetector.detectManagers()` finds vendor apps by **bundle identifier**, not folder name, so renamed or localised `.app` bundles are still detected.

### Capability flags

Each `VendorID` declares whether its manager is removable (`requiresManagerAfterInstall`), whether it ships external content (`hasExternalContent`), and how far Pluginizer may go installing it (`installSupport`).

Softube and UVI report `requiresManagerAfterInstall == false` because licensing is iLok-only — their managers are pure file delivery. Content vendors (`crowHill`, `spitfire`, `eightDio`) report `hasExternalContent == true` and `installSupport == .notSupported`.

### Adoption Moves Zero Files

`ManagedPluginStore.planAdoption(of:vendor:existing:)` is a **pure function**: it takes the scan result and the existing records and returns an `AdoptionPlan` of `additions`, `unchanged`, and `unattributed`. Nothing touches the filesystem.

This is a hard invariant, verified by a live-machine test that snapshots the plugin tree before and after adopting every vendor: file counts and sizes must be identical.

Vendor managers expect plugins at their original paths and repair or overwrite them, so ownership here means state, inventory, and provenance — not location. Relocating an adopted bundle would break vendor updates and Waves licensing.

### Provenance

`PluginProvenance` records how a plugin got there: `pluginizerInstall` (safe to uninstall), `vendorManager` (read-mostly — toggle yes, delete no), or `preExisting`.

`ManagedPluginStore.staleRecords(in:currentPlugins:)` flags records whose on-disk version no longer matches the adoption record. A mismatch usually means the vendor manager reinstalled the plugin, which also silently undoes a disabled state.

### Persistence

Adoption records live in `~/Library/Application Support/Pluginizer/ManagedPlugins.json`, keyed by `identifierRoot|format` to line up with `PluginFamily`.

Re-planning an already-adopted plugin preserves its original `adoptedAt` and `provenance` while refreshing path and version.

### Vendor Management UI

The **Vendors** sidebar item opens `VendorManagementView`, which lists every attributed vendor with its plugin count, manager-app status, and adopt/release actions.

Rows surface the capability flags directly: content vendors show "content libraries not managed", and vendors whose manager is removable (Softube, UVI) show a "manager removable" badge. Adopting is idempotent; re-adopting reports `no-op`.

### Integrity Check

`ManagedPluginStore.integrityFindings(in:currentPlugins:)` compares each adoption record against the current scan and reports three issue kinds:

| Issue | Blocking | Meaning |
| --- | --- | --- |
| `missing` | yes | Plugin no longer on disk |
| `versionChanged` | no | Vendor app updated/reinstalled it |
| `relocated` | no | Plugin moved to a different path |

A version change almost always means the vendor manager reinstalled the plugin, which silently re-enables a plugin the user had disabled — hence it is shown in the UI rather than auto-corrected.

`reconcile(_:in:currentPlugins:)` refreshes path and version for reviewed findings but **never** rewrites `provenance` or `adoptedAt`, so Pluginizer cannot silently claim ownership of a vendor-installed plugin.

## Assisted Install Pipeline

Milestone 3 implements the install half of the migration: Pluginizer drives the vendor's **own** installer rather than reimplementing it, so vendor scripts and receipts stay authoritative.

### Stages

`InstallJob` owns ordering and cancellation; `InstallerRunner` owns the filesystem mechanics. Splitting them keeps the risky work testable without the state machine.

| Stage | Tool | Purpose |
| --- | --- | --- |
| resolve | `InstallerDownloader` | Only unauthenticated links (UJAM, Arturia) |
| download | `URLSession` | Into `~/Library/Caches/Pluginizer/Downloads/` |
| verify | `spctl -a -vv --type install` | Reject unsigned/invalid packages |
| inspect | `pkgutil --expand`, `--pkg-info`, `--files` | Every destination path, before installing |
| awaitingConfirmation | — | User approves; hard gate |
| install | `installer -pkg … -target /` | Or `--expand-full` for selected sub-packages |
| verifyInstalled | — | Expected bundles present, else roll back |
| record | `ManagedPluginStore` | Provenance `.pluginizerInstall` |

The confirmation gate is enforced structurally: `prepare()` runs only up to inspection and `install()` is a separate call. A test asserts `.awaitingConfirmation` precedes `.install` in `executionOrder`.

### Path Resolution

`pkgutil --files` lists paths relative to `pkgutil --pkg-info`'s `location:`. Real receipts on this machine show two dialects:

- UJAM: `location: Library/Audio/Plug-Ins/VST3` + relative `UFX-REVERB.vst3`
- Arturia: `location:` **empty** + already-absolute `/Library/Audio/Plug-Ins/VST3/…`

`absolutePaths(files:location:)` handles both and never double-prefixes.

### Per-Format Install

UJAM and Arturia ship each format as a separate receipt, e.g. `com.ujam.ufx.vst3.pkg` and `com.Arturia.ARP2600V3.au`.

Selecting a subset and installing only those components gives exactly the formats the user asked for, without extracting plugin binaries from a larger payload.

### Rollback Safety

`InventorySnapshot` records every path under the affected roots plus installed receipts. Rollback deletes **only** paths that did not exist before, so a failed install cannot remove a plugin the user already had.

Snapshot roots are deliberately bounded. Arturia payloads install absolute paths with an empty `location`, so a naive "first path component" rule would snapshot all of `/Library` (43,000+ files for one product). Plugin bundles contribute their parent directory; other paths are capped at three components.

Plugin bundles are recorded as single units and not descended into, which keeps the snapshot fast; ordinary directories are walked normally so files added inside an existing preset directory are still tracked.

### Credentials

Pluginizer never holds vendor credentials. iZotope, Native Instruments, UVI, and Softube report `notCatalogDriven` and route to a user-supplied installer file; Waves, Crow Hill, Spitfire, and 8dio have no resolver at all.

## Vendor Catalog

`VendorCatalog` ships a curated product list **in-repo and versioned** rather than fetching it at runtime. A vendor HTML change then degrades to "catalog stale, use a manual installer file" instead of silently breaking installs.

Only catalog-driven vendors appear: UJAM (verified SKUs) and Arturia (product slugs). `CatalogStore` caches refreshes and **merges built-in products into a stale cache**, so an old cache can never hide a product we ship.

## Catalog Freshness

Per-vendor download resolution notes, and the two traps found in the live Arturia site.

### UJAM

`GET https://www.ujam.com/api/delivery/product?sku={SKU}&os=osx` answers unauthenticated with a `302` to `delivery.ujam.com`. Verified SKUs include `UFX-REVERB` and `BM-BERSERK`.

### Arturia

There is **no stable "latest" URL**: the package filename embeds the version, e.g.
`/api/download/products/mini-v/soft/Mini_V4__4_0_4_6366.pkg`. The product download page is scraped for the current macOS `.pkg`.

Two traps, both verified against the live site:

- `www.arturia.com` answers **HEAD with 404/405** but `GET` with `302`. The redirect must be read from a GET.
- The API answers `404` for a bare `/soft/mac` path; the versioned filename is required.

## Privilege Handling

Installing into `/Library/Audio/Plug-Ins` needs root. `PrivilegedInstaller` uses `AuthorizationCreate` + `AuthorizationExecuteWithPrivileges`, so **macOS owns the credentials prompt** and Pluginizer never sees a password.

That API is deprecated but functional; it keeps the app free of a privileged-helper daemon for now. `InstallerRunner.install` takes `requiresPrivilege` so a user-writable target installs without escalating.

Replacing this with an `SMAppService.daemon` privileged helper remains the pre-release task tracked in the migration plan.

## User-Supplied Installers

Vendors whose installers are login-gated (iZotope, Native Instruments, UVI, Softube) publish no unauthenticated download.

`InstallSheet` shows a large drop target instead: the user downloads the installer themselves and drops it in, or clicks to choose a file.

The dropped file is **copied into the cache** before use. Sandbox security scope for a dropped URL can expire while a long install runs, so holding the original path is unsafe.

Either way the file goes through the same verify → inspect → approve → install → rollback pipeline. Pluginizer never asks for a vendor password.

## Sub-Package Installation

Selecting a subset of formats installs only those components. Two rules keep this correct:

- **Locate defensively.** `pkgutil --expand-full` may place components at the top level or under `Packages/`, with or without the `.pkg` suffix. All four shapes are probed.
- **Never report a silent no-op.** When no component can be located, installation throws rather than returning success for an install that wrote nothing.

When nothing was deselected the archive installs unmodified — expanding first would need a second full copy on disk (1.9 GB for an Arturia product) and the vendor's scripts expect the original package.

## Manager Apps Sidebar

The **Managers** sidebar item lists every official vendor manager app with its installed version and a link to the vendor's own download page. Vendors that have plugins on the machine but no manager app appear under "Manager Not Installed".

Detection matches on **bundle identifier**, not app name, so renamed and localised bundles still resolve. Two real-world details:

- Bundle IDs frequently ignore their vendor's reverse-DNS pattern: Softube is `org.softube.com.softubecentral`, UVI is `net.uvi.UVIPortal`, Crow Hill is `com.crowhill.crowhillapp`, Native Access is `com.native-instruments.nativeaccess2`.
- Apps are not always at the top level. Arturia installs its Software Center inside `/Applications/Arturia/`, so detection recurses a few levels with `.skipsPackageDescendants`.

Verified on this machine: **all 10 managers detected**.

## Manager Update Detection

`ManagerUpdateChecker` reads each vendor's public version source and badges only a genuinely newer build.

| Vendor | Source | Notes |
| --- | --- | --- |
| Arturia | ASC package filename | `Arturia_Software_Center__2_13_0_3440.pkg` → `2.13.0` (trailing number is a build, not the version) |
| UJAM | `<p>v1.2.12</p>` on the app page | Page is stale relative to released builds |

Everything else reports `.unknown` and never badges.

### Never badge on a stale or unparsed page

Two guards keep false badges out:

- **Numeric comparison.** `1.10 > 1.9`; a page publishing an older version than what is installed resolves to `upToDate`.
- **Anchored parsing.** A first attempt took the highest `x.y.z` anywhere on the UJAM page and got `88.11.88` from image timestamps and IDs — a guaranteed false "update available". The parser now anchors on the paragraph markup.
