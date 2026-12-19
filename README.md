# Unity package template generator

A bash-only generator for repositories that develop one Unity package against
two editor generations:

- **Unity 7+ (CoreCLR)** — newest installed Unity 7 or newer editor (alpha,
  beta and final releases all count)
- **pre-6.7 (Mono)** — newest installed editor older than Unity 6.7, including
  Unity 6.0–6.6, 2022, 2021, etc. (on this machine that resolves to `6000.4.11f1`)

If no matching editor is installed locally, the script falls back to the newest
matching release from `unity releases` and asks for confirmation before
continuing. Project creation will then require installing that editor first
(`unity install <version>`).

## Requirements

- The new Unity CLI (`unity`) on `PATH`. The script checks for it and exits with
  an error if it is missing; it never installs the CLI itself.
- An interactive terminal for the arrow-key template picker. When stdin is not
  a TTY, the picker falls back to a simple numbered menu, so the script can also
  be driven by piped input.
- No `jq`, Python, or other JSON tooling — the CLI is used with `--format tsv`
  and `--format json`, and file patching is done with `awk`/`sed`/`tr`.

## Install

Install the generator as the `nup` (New Unity Project) command in `~/.local/bin`:

```bash
./install.sh
```

This creates a symlink, so edits to `generate.sh` take effect immediately. Use
`./install.sh --dir DIR` for a different directory, or `./install.sh --uninstall`
to remove the symlink. Set `NUP_INSTALL_DIR` to change the default destination.

## Usage

```bash
nup
```

The script can still be run directly with `./generate.sh`.

You will be asked for (most have defaults — press Enter to accept):

1. **Project name** and **company name** (the package id becomes
   `com.hamersoft.fancyproject`).
2. **Package metadata**: version, description, comma-separated keywords, git
   URI, author email and author URL.
3. **Optional package content**: `Samples~/Example`, the sample declaration in
   `package.json`, the Editor assembly, EditMode/PlayMode tests, and optional
   GitHub CI workflows (GameCI package tests + package release on merge to main).
4. **Repository details**: copyright holder and year, a license chosen from
   MIT / Apache-2.0 / BSD-3-Clause / Proprietary / None, application identifier,
   extra root `README.md` notes, and optional Git LFS rules.
5. **A template for the CoreCLR project** and **one for the Mono project**,
   chosen from the templates installed for each resolved editor.

Both template menus support Up/Down or `j`/`k` to cycle, a number key to jump
to an entry, Enter to select, and `q` to cancel. The template lists differ
between editor versions, so there is one prompt per project.

## Generated layout

Running with project `FancyProject` and company `Hamersoft` produces:

```text
FancyProject/
├── FancyProjectCoreCLR/   # Unity 7+ project; product name FancyProjectCoreCLR; own .gitignore
├── FancyProjectMono/      # pre-6.7 Mono project; product name FancyProjectMono; own .gitignore
├── README.md              # repository overview + prompted notes
├── LICENSE.md             # copy of the package license
├── FancyProjectPackage/   # UPM package com.hamersoft.fancyproject
│   ├── package.json       # prompted version/description/keywords/git URI/author
│   ├── README.md          # project name + prompted description
│   ├── CHANGELOG.md       # initial entry for the prompted version
│   ├── LICENSE.md         # full text for the selected license
│   ├── Runtime/           # runtime asmdef
│   ├── Editor/            # editor-only asmdef (optional)
│   ├── Tests/
│   │   ├── EditMode/      # EditMode asmdef + sample NUnit test (optional)
│   │   └── PlayMode/      # PlayMode asmdef + sample NUnit test (optional)
│   └── Samples~/Example/  # optional sample
├── Docs/                  # additional documentation
├── .github/workflows/    # optional GameCI test + package release workflows
├── .gitignore             # repository-level editor/OS ignores
└── .gitattributes         # only when Git LFS is enabled
```

The package is wired into both projects through a local file binding in each
`Packages/manifest.json`:

```json
"com.hamersoft.fancyproject": "file:../../FancyProjectPackage"
```

The relative path keeps the repository movable. The `unity` field in
`package.json` is set to `2019.4` as a conservative minimum; adjust it if your
package requires a newer API.

## Notes

- The script refuses to overwrite an existing target directory.
- Unity project folders and product names are `FancyProjectCoreCLR` /
  `FancyProjectMono`, so multiple generated repositories do not collide in the
  Unity Hub.
- The selected license is written to both `FancyProjectPackage/LICENSE.md` and
  the root `LICENSE.md`.
- The root `.gitignore` covers repository-level files; each Unity project also
  gets an in-project `.gitignore` for Unity-generated output.
- When Git LFS is enabled, `.gitattributes` covers common binaries and `.bytes`
  only. `.json` and `.md` are deliberately left as plain text so GitHub renders
  them and Unity can read UPM metadata (`package.json`, `manifest.json`,
  `packages-lock.json`) directly.
- Unity generates `.meta` files on first import, so they are not pre-created.
- For URP templates, the generator normalizes `URPProjectSettings.asset`'s
  `m_LastMaterialVersion` to the material upgrader count in the URP package the
  CLI resolved. This avoids the stale-template "URP Material upgrade" dialog on
  the first open of a freshly generated project.
- The two projects are registered with the Unity CLI/Hub by `unity projects new`,
  as with any project created through the CLI.
