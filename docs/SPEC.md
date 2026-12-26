# 📝 totally-legal-bro Spec Sheet (The Blueprint)

## 🤙 1. Overall Architecture Vibe

The tool runs off the CLI. It's gotta be super fast, so we aren't doing any crazy database stuff. The entire vibe is built around three core principles:

Use the Git index to select header candidates. A failed listing stops the scan. An empty index selects no files.

**The Target Vibe (Config)**: Every check relies on a single, minimal config file: `.legalbro.json`.

**The Fix is Automatic**: If the check fails, `fix` should be able to solve, like, 90% of the common screw-ups (missing headers, missing files).

## ⚙️ 2. The Target Vibe: `.legalbro.json`

This file defines what the legal sitch should be. It lives at the root of the repo.

| Field | Type | Description |
|-------|------|-------------|
| `requiredLicense` | string | MANDATORY. The SPDX ID for the main repo license (e.g., "MIT", "Apache-2.0"). Used to check the LICENSE file and headers. |
| `ownerName` | string | MANDATORY. The copyright holder's name for new headers (e.g., "The Totally Legal Bro Team"). |
| `headerTemplate` | string | OPTIONAL. A custom template string for SPDX headers if the default isn't chill enough. |
| `headerExcludes` | array<string> | Optional literal repository-relative file and directory paths excluded from header checks and repairs. |
| `dependencyPolicy` | array<string> | OPTIONAL. A list of APPROVED SPDX licenses for external dependencies. If a dependency license isn't on this list, check fails. |

### Example Config (`.legalbro.json`):

```json
{
  "requiredLicense": "MIT",
  "ownerName": "Totally Legal Bro Enterprises",
  "dependencyPolicy": [
    "MIT",
    "Apache-2.0",
    "BSD-3-Clause"
  ]
}
```

## 💻 3. Command Logic (What Each Command Does, Bro)

### `totally-legal-bro check`

**Repo File Check**:
- Find and validate existence of LICENSE file. Compare its SPDX against `requiredLicense` in config.
- Check for NOTICE file presence.
- Check README.md for a license section that mentions `requiredLicense`.

**Artifact Header Check**:
- Use `git ls-files` to get every tracked file.
- Skip untracked files, symlinks, unsupported extensions and configured exclusions. Include `.mts`, `.jq` and `.sql`.
- Check the first 20 lines of every source file for the complete SPDX identifier and Copyright line matching `ownerName`. Allow an optional `WITH` exception. Group read failures under `headers.unreadable` and exclude them from both valid and missing counts.

**Dependency Check (The External Sitch)**:
- Check npm manifests under the adjacent `node_modules`. A package with no declared dependencies needs no installation. Missing required direct dependency evidence fails the check. Check optional dependencies and optional peers when installed. An optional dependency can also be listed as a peer. Reject linked npm metadata and links in its installation path even without a license allowlist.
- Run locked offline Cargo metadata outside the checkout with an absolute manifest path. Exclude workspace members. Unavailable metadata fails the check.
- Require exact license string matches under a configured policy. Warn about absent policy where needed, unsupported Go and Python scans, npm workspaces and bundles.

### `totally-legal-bro fix` (The Wizard Mode)

- If LICENSE is missing, create a template using `requiredLicense`.
- If NOTICE is missing, create an empty boilerplate.
- If README.md is missing the license section, append the legal boilerplate.
- Skip unreadable sources and report failure after processing the remaining files. Generate each replacement in a temporary sibling before applying the original mode and renaming it. Preserve the shebang, file mode and access control list on supported filesystems. Reapplying default headers leaves the bytes unchanged.
- For any file identified by `check` as missing a header, inject the correct SPDX header using the configured `requiredLicense` and `ownerName` at the top of the file, respecting the file's comment style (e.g., `#` for Python, `//` for JS, `/* */` for C).

### `totally-legal-bro init` (Getting Wired Up)

- Read one literal line per answer. Require a nonblank license and owner. A blank policy line ends the list. Ask before replacing a configuration.
- Offer the pre-commit hook and workflow separately. Both prompts default to yes and accept single letters or full words.
- Back up an existing regular hook with its mode before appending the check. Use `pre-commit.bak`, then numbered backups. Leave configured hooks alone. Refuse a linked hook.
- Offer to generate `.github/workflows/legal-bro.yml` without replacing an existing file.

### `totally-legal-bro report`

- Re-runs all checks.
- Outputs a structured, human-readable report listing:
  - The required license (from config).
  - Status (PASS/FAIL) for all repo files.
  - List of files missing headers.
  - List of dependency licenses found and those that violate `dependencyPolicy`.

---

## Regression coverage

The cases in [mixed.bats](../test/mixed.bats) run in temporary Git checkouts. Run `PATH="$PWD:$PATH" bats test/mixed.bats` from the repository root.

| Behavior | Bats case |
| --- | --- |
| Header scope | `sources: check, report and fix agree on tracked files and literal exclusions` |
| Empty index | `sources: an empty index never enables filesystem traversal` |
| Git failure | `sources: a failed Git listing cannot pass or rewrite untracked files` |
| Invalid exclusion | `sources: reject exclusions outside the checkout` |
| Repeated repairs | `sources: shebang, mode and bytes survive repeated fixes` |
| Path framing | `sources: Git filenames with newlines remain single paths` |
| Empty dependency set | `npm: a package without dependencies needs no installation or allowlist` |
| Installed packages | `npm: require evidence for declared dependencies beside each manifest` |
| Optional packages | `npm: optional dependencies and optional peers may be absent but installed licenses count` |
| Locked resolution | `cargo: enforce locked offline metadata and exclude workspace members` |
| Cargo working directory | `cargo: read nested manifests from outside the checkout` |
| Evidence failure | `cargo: missing and invalid metadata fail closed` |

_Table 1. The Cargo fixture checks invocation and metadata handling without requiring a network connection._

The [header and dependency regressions](../test/review.bats) cover these edge cases.

| Behavior | Bats case |
| --- | --- |
| Peer precedence | `npm: optional overrides peers without relaxing required peers or dev dependencies` |
| Linked metadata | `npm: linked evidence cannot satisfy a manifest-relative license check` |
| Filename length | `fix: valid long source basenames leave room for a temporary sibling` |
| Mode restoration | `fix: preserve read-only mode and continue to the next source` |
| Read errors | `headers: read errors stay distinct from missing headers and do not halt repairs` |
| SPDX matching | `headers: a compound expression cannot pass on its first identifier` |
| Failure cleanup | `fix: a failed write leaves the original and no temporary sibling` |
| Linked evidence without a policy | `npm: an empty policy still rejects linked package evidence in report` |
| Access control | `fix: read-only replacements retain access control entries` |

_Table 2. Header repair tests cover successful and interrupted replacements._

The [installer tests](../test/install.bats) run the checkout installer under temporary homes. The [initialization tests](../test/init-preservation.bats) use fresh Git repositories.

| Area | Bats case |
| --- | --- |
| Installation | `install: copy a runnable CLI, libraries and license templates` |
| Installation | `install: add one PATH entry to both existing profiles across repeat installs` |
| Installation | `install: declining overwrite preserves the installed command and profiles` |
| Installation | `install: confirming overwrite refreshes the installed command` |
| Initialization | `init: preserve backslashes and reject blank required answers` |
| Initialization | `init: keep hook and workflow answers independent` |
| Initialization | `init: back up the original hook once and keep repeat setup byte-identical` |
| Initialization | `init: preserve an older backup when a different hook needs a new one` |
| Initialization | `init: leave an already configured hook alone` |
| Initialization | `init: refuse to append through a linked hook` |
| Initialization | `init: full yes and no answers apply only to the requested action` |

_Table 3. Installation and setup regressions adapted from PR #2._
