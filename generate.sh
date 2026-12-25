#!/usr/bin/env bash
#
# generate.sh - scaffold a multi-version Unity package development repository.
#
# Creates, in the current directory:
#   <Project>/
#     <Project>CoreCLR/  Unity 7+ (CoreCLR) project, product name <Project>CoreCLR
#     <Project>Mono/     pre-6.7 (Mono) project, product name <Project>Mono
#     <Project>Package/  UPM package com.<company>.<project> (display name <Project>Package)
#     README.md       repository overview (with prompted notes)
#     Docs/           additional documentation
#
# Both Unity projects bind <Project>Package/ through a relative local file reference:
#   "com.<company>.<project>": "file:../../<Project>Package"
#
# Requires the new Unity CLI (`unity`) on PATH. This script never installs it.

set -euo pipefail
export LC_ALL=C

PROGRAM=${0##*/}

die() {
    printf '\nError: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'Usage: %s\n\n' "$PROGRAM"
    cat <<'EOF'
Interactive generator for a Unity package development repository.

Prompts for:
  - project name and company name
  - package version, description, keywords, git URI, author email/URL
  - copyright holder/year and a license (MIT, Apache-2.0, BSD-3-Clause,
    Proprietary or none)
  - application identifier and optional Git LFS setup
  - whether to include samples, tests, the Editor assembly, and sample entry
  - notes for the generated root README
  - a template for the Unity 7+ project (from installed templates)
  - a template for the pre-6.7 Mono project (from installed templates)

Most prompts have defaults: press Enter to accept them.

Editor versions are resolved automatically: the newest installed Unity 7 or
newer, and the newest installed editor older than Unity 6.7 (6.6 and below,
including 2022/2021), are used. If none match locally, the newest matching
release from `unity releases` is offered instead and must be confirmed.

Options:
  -h, --help    Show this help and exit.

Requires the Unity CLI (`unity`) on PATH. It is never installed by this script.
EOF
}

if (( $# > 1 )); then
    die "Too many arguments. Try '$PROGRAM --help'."
fi
case ${1:-} in
    -h|--help)
        usage
        exit 0
        ;;
    '')
        ;;
    *)
        die "Unknown argument '$1'. Try '$PROGRAM --help'."
        ;;
esac

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

command -v unity >/dev/null 2>&1 || die "The Unity CLI ('unity') is not installed or not on PATH. Install it first; this script will not install it."
unity --version >/dev/null 2>&1 || die "The Unity CLI was found but could not be executed ('unity --version' failed)."

# ---------------------------------------------------------------------------
# Small pure-bash helpers (no jq / python dependency)
# ---------------------------------------------------------------------------

to_lower() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

to_upper() {
    printf '%s' "$1" | tr '[:lower:]' '[:upper:]'
}

# Read a value with a default. Result is placed in the variable named by $3.
ask_value() {
    local prompt=$1 default=$2 var=$3 answer
    read -r -p "$prompt [$default]: " answer
    printf -v "$var" '%s' "${answer:-$default}"
}

# Yes/no question. Default 'y' returns 0, default 'n' returns 1.
ask_yes_no() {
    local prompt=$1 default=$2 answer
    if [[ $default == y ]]; then
        read -r -p "$prompt [Y/n] " answer
    else
        read -r -p "$prompt [y/N] " answer
    fi
    case ${answer:-$default} in
        [yY]*) return 0 ;;
        *) return 1 ;;
    esac
}

declare -a LICENSE_CHOICES=(MIT Apache-2.0 BSD-3-Clause Proprietary None)
LICENSE_CHOICE=""

choose_license() {
    local i answer
    printf '\nLicense:\n'
    for ((i = 0; i < ${#LICENSE_CHOICES[@]}; i++)); do
        printf '  %d) %s\n' "$((i + 1))" "${LICENSE_CHOICES[$i]}"
    done
    while :; do
        read -r -p "Selection [1-${#LICENSE_CHOICES[@]}] (default 1): " answer
        if [[ -z $answer ]]; then
            answer=1
        fi
        if [[ $answer =~ ^[0-9]+$ ]] && (( answer >= 1 && answer <= ${#LICENSE_CHOICES[@]} )); then
            LICENSE_CHOICE=${LICENSE_CHOICES[$((answer - 1))]}
            return 0
        fi
        printf 'Please enter a number between 1 and %d.\n' "${#LICENSE_CHOICES[@]}" >&2
    done
}

# Turn "fancy project" or "fancy-project" into "FancyProject".
pascal_case() {
    local raw=$1 cleaned part first out=""
    cleaned=$(printf '%s' "$raw" | tr -cd '[:alnum:] ')
    for part in $cleaned; do
        first=$(to_upper "${part:0:1}")
        out+="$first${part:1}"
    done
    printf '%s' "$out"
}

# Tokenize a version into lines: 0<digits> for numbers, 1<letters> for letters.
_nat_tokens() {
    local s=$1 token
    while [[ -n $s ]]; do
        if [[ $s =~ ^[0-9] ]]; then
            token=""
            while [[ -n $s && $s =~ ^[0-9] ]]; do
                token+="${s:0:1}"
                s=${s:1}
            done
            printf '0%s\n' "$token"
        elif [[ $s =~ ^[a-zA-Z] ]]; then
            token=""
            while [[ -n $s && $s =~ ^[a-zA-Z] ]]; do
                token+="${s:0:1}"
                s=${s:1}
            done
            printf '1%s\n' "$token"
        else
            s=${s:1}
        fi
    done
}

# Return 0 when version "$1" sorts after version "$2" (natural ordering).
version_gt() {
    local -a av=() bv=()
    local line
    while IFS= read -r line; do
        av+=("$line")
    done < <(_nat_tokens "$1")
    while IFS= read -r line; do
        bv+=("$line")
    done < <(_nat_tokens "$2")

    local i max=${#av[@]} x y tx ty vx vy
    (( ${#bv[@]} > max )) && max=${#bv[@]}

    for ((i = 0; i < max; i++)); do
        x=${av[$i]:-}
        y=${bv[$i]:-}
        [[ -z $x ]] && return 1
        [[ -z $y ]] && return 0

        tx=${x:0:1}
        ty=${y:0:1}
        vx=${x:1}
        vy=${y:1}

        if [[ $tx == 0 && $ty == 0 ]]; then
            (( ${#vx} > ${#vy} )) && return 0
            (( ${#vx} < ${#vy} )) && return 1
        elif [[ $tx != $ty ]]; then
            [[ $tx > $ty ]] && return 0 || return 1
        fi
        [[ $vx > $vy ]] && return 0
        [[ $vx < $vy ]] && return 1
    done
    return 1
}

# ---------------------------------------------------------------------------
# Interactive template chooser (arrow keys, fallback to numbered menu)
# ---------------------------------------------------------------------------

declare -a TEMPLATE_IDS=()
declare -a TEMPLATE_NAMES=()
SELECTED_TEMPLATE=""
KEY=""

read_key() {
    local c c2 c3
    IFS= read -r -n1 c || { KEY=""; return; }
    if [[ $c == $'\033' ]]; then
        c2=""
        c3=""
        IFS= read -r -n1 c2 || true
        IFS= read -r -n1 c3 || true
        if [[ $c2 == '[' ]]; then
            KEY=$c3
        else
            KEY='ESC'
        fi
    else
        KEY=$c
    fi
}

load_templates() {
    local version=$1 package name type tversion status lower_status out
    TEMPLATE_IDS=()
    TEMPLATE_NAMES=()

    out=$(unity templates list --editor "$version" --installed --format tsv) || die "Could not list templates for Unity $version."
    while IFS=$'\t' read -r package name type tversion status; do
        [[ $package == Package || -z $package ]] && continue
        lower_status=$(printf '%s' "${status:-}" | tr '[:upper:]' '[:lower:]')
        [[ $lower_status == ready ]] || continue
        TEMPLATE_IDS+=("$package")
        TEMPLATE_NAMES+=("${name:-$package}")
    done <<< "$out"

    ((${#TEMPLATE_IDS[@]} > 0)) || die "No installed templates found for Unity $version. Install a template or pass a different editor version."
}

choose_template() {
    local label=$1 prompt idx=0 n=${#TEMPLATE_IDS[@]} i answer saved
    prompt="Select a project template for $label:"

    # Print the list once. Only the single selection line below is ever redrawn,
    # which keeps terminal output stable across shells and emulators.
    printf '%s\n' "$prompt"
    for ((i = 0; i < n; i++)); do
        printf '  %d) %s  [%s]\n' "$((i + 1))" "${TEMPLATE_NAMES[$i]}" "${TEMPLATE_IDS[$i]}"
    done

    if [[ -t 0 ]]; then
        saved=$(stty -g)
        restore_tty() { stty "$saved" 2>/dev/null || true; }
        abort_selection() { restore_tty; exit 130; }
        trap abort_selection INT TERM HUP
        # Disable echo + canonical input and keep ICRNL off so Enter arrives as
        # CR ('\r') instead of LF, which `read -n1` would swallow as a delimiter.
        # Output processing (ONLCR) stays on, so '\n' still prints correctly.
        stty -echo -icanon -icrnl min 1 time 0

        draw_selection() {
            printf '\r\033[K> %d) %s  [%s]' "$((idx + 1))" "${TEMPLATE_NAMES[$idx]}" "${TEMPLATE_IDS[$idx]}"
        }
        printf '  Up/Down (or j/k) to cycle, number to jump, Enter to select, q to cancel.\n'
        draw_selection

        while :; do
            read_key
            case $KEY in
                A|k)
                    idx=$(((idx - 1 + n) % n))
                    draw_selection
                    ;;
                B|j)
                    idx=$(((idx + 1) % n))
                    draw_selection
                    ;;
                [1-9])
                    i=$((KEY - 1))
                    if (( i < n )); then idx=$i; draw_selection; fi
                    ;;
                $'\r'|$'\n'|'')
                    # Enter (or EOF) confirms the highlighted entry.
                    break
                    ;;
                q|Q)
                    restore_tty
                    trap - INT TERM HUP
                    printf '\n'
                    die "Template selection cancelled."
                    ;;
            esac
        done

        restore_tty
        trap - INT TERM HUP
        printf '\n'
    else
        while :; do
            read -r -p "Selection [1-$n]: " answer
            if [[ $answer =~ ^[0-9]+$ ]] && (( answer >= 1 && answer <= n )); then
                idx=$((answer - 1))
                break
            fi
            printf 'Please enter a number between 1 and %d.\n' "$n" >&2
        done
    fi

    SELECTED_TEMPLATE=${TEMPLATE_IDS[$idx]}
}

# ---------------------------------------------------------------------------
# Editor version resolution: installed first, newest release as fallback
# ---------------------------------------------------------------------------

RESOLVED_VERSION=""
RESOLVED_SOURCE=""

# "clr":   Unity 7.0 or newer (alpha, beta and final releases all count).
# "mono":  anything older than Unity 6.7 (6.6 and below, plus 2022, 2021, ...).
version_matches_target() {
    local version=$1 target=$2 major minor rest
    major=${version%%.*}
    rest=${version#*.}
    minor=${rest%%.*}
    [[ $major =~ ^[0-9]+$ ]] || major=0
    [[ $minor =~ ^[0-9]+$ ]] || minor=0

    case $target in
        clr)
            (( major >= 7000 ))
            ;;
        mono)
            (( major < 7000 )) && { (( major != 6000 )) || (( minor < 7 )); }
            ;;
        *)
            return 1
            ;;
    esac
}

# Unity 6 releases use the 6000.x version line (Unity 6.0-6.6).
is_unity6_version() {
    local version=$1 major rest minor
    major=${version%%.*}
    rest=${version#*.}
    minor=${rest%%.*}
    [[ $major =~ ^[0-9]+$ ]] || major=0
    [[ $minor =~ ^[0-9]+$ ]] || minor=0
    (( major == 6000 && minor < 7 ))
}

resolve_editor() {
    local target=$1 label=$2 out version
    RESOLVED_VERSION=""
    RESOLVED_SOURCE=""

    out=$(unity editors --installed --format tsv) || die "Could not query installed Unity editors."
    while IFS=$'\t' read -r version _; do
        [[ $version == Version || -z $version || $version == *-* ]] && continue
        version_matches_target "$version" "$target" || continue
        if [[ -z $RESOLVED_VERSION ]] || version_gt "$version" "$RESOLVED_VERSION"; then
            RESOLVED_VERSION=$version
            RESOLVED_SOURCE=installed
        fi
    done <<< "$out"

    [[ -n $RESOLVED_VERSION ]] && return 0

    out=$(unity releases --limit 500 --format tsv) || die "Could not query Unity releases."
    while IFS=$'\t' read -r version _; do
        [[ $version == Version || -z $version || $version == *-* ]] && continue
        version_matches_target "$version" "$target" || continue
        if [[ -z $RESOLVED_VERSION ]] || version_gt "$version" "$RESOLVED_VERSION"; then
            RESOLVED_VERSION=$version
            RESOLVED_SOURCE=release
        fi
    done <<< "$out"

    [[ -n $RESOLVED_VERSION ]] || die "No $label editor found (neither installed nor in available releases)."
}

confirm_uninstalled() {
    local label=$1 version=$2 answer
    printf '\nWarning: no installed %s editor was found; resolved %s from Unity releases.\n' "$label" "$version" >&2
    printf 'That editor is not installed locally, so `unity projects new` will fail until you run:\n  unity install %s\n' "$version" >&2
    read -r -p "Continue anyway? [y/N] " answer
    [[ $answer == [yY] || $answer == [yY][eE][sS] ]] || die "Aborted. Install the editor and re-run this script."
}

# ---------------------------------------------------------------------------
# File patching helpers
# ---------------------------------------------------------------------------

patch_project_settings() {
    local file=$1 company=$2 product=$3 tmp="${1}.tmp"
    [[ -f $file ]] || die "Missing ProjectSettings file: $file"
    awk -v c="$company" -v p="$product" '
        /^[[:space:]]*companyName:/ { print "  companyName: " c; next }
        /^[[:space:]]*productName:/ { print "  productName: " p; next }
        { print }
    ' "$file" > "$tmp" && mv "$tmp" "$file"
}

bind_local_package() {
    local manifest=$1 id=$2 relpath=$3 tmp="${1}.tmp"
    [[ -f $manifest ]] || die "Missing manifest file: $manifest"
    awk -v id="$id" -v rel="$relpath" '
        index($0, "\"" id "\"") > 0 { next }
        /"dependencies"[[:space:]]*:[[:space:]]*\{/ {
            if ($0 ~ /\{[[:space:]]*\}/) {
                sub(/\{[[:space:]]*\}/, "{\n    \"" id "\": \"file:" rel "\"\n  }")
                print
            } else {
                print
                in_deps = 1
            }
            next
        }
        in_deps && !added {
            t = $0
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
            if (t ~ /^\}/) {
                printf "    \"%s\": \"file:%s\"\n", id, rel
            } else {
                printf "    \"%s\": \"file:%s\",\n", id, rel
            }
            added = 1
        }
        { print }
    ' "$manifest" > "$tmp" && mv "$tmp" "$manifest"

    grep -q "\"$id\"[[:space:]]*:[[:space:]]*\"file:$relpath\"" "$manifest" || die "Failed to add the local package binding to $manifest"
}

patch_application_identifier() {
    local file=$1 identifier=$2 tmp="${1}.tmp"
    [[ -f $file ]] || die "Missing ProjectSettings file: $file"
    awk -v id="$identifier" '
        /^  applicationIdentifier:/ {
            if ($0 ~ /\{\}/) {
                print "  applicationIdentifier:"
                printf "    Android: %s\n    Standalone: %s\n    iPhone: %s\n", id, id, id
            } else {
                print
                in_block = 1
            }
            next
        }
        in_block && /^    [A-Za-z0-9_]+:/ {
            sub(/:.*/, ": " id)
            print
            next
        }
        { in_block = 0; print }
    ' "$file" > "$tmp" && mv "$tmp" "$file"
}

# Some URP templates ship a stale m_LastMaterialVersion. Unity then shows a
# "URP Material upgrade" dialog on first open even though the template materials
# are already current. Bring the value in line with the URP version the CLI
# resolved for this project.
patch_urp_material_version() {
    local project=$1 settings="$1/ProjectSettings/URPProjectSettings.asset"
    [[ -f $settings ]] || return 0

    local cache_dir source='' line list expected=1 rest current tmp
    for cache_dir in "$project/Library/PackageCache"/com.unity.render-pipelines.universal@*; do
        [[ -d $cache_dir ]] || continue
        source="$cache_dir/Editor/AssetPostProcessors/MaterialPostprocessor.cs"
        [[ -f $source ]] && break
        source=''
    done
    [[ -n $source ]] || return 0

    line=$(grep -m1 'k_Upgraders[[:space:]]*=[[:space:]]*{' "$source" 2>/dev/null) || return 0
    list=${line#*\{}
    list=${list%%\}*}
    [[ $list == *Upgrade* ]] || return 0

    rest=$list
    while [[ $rest == *,* ]]; do
        expected=$((expected + 1))
        rest=${rest#*,}
    done

    current=$(awk '/^[[:space:]]*m_LastMaterialVersion:/ { print $2; exit }' "$settings")
    [[ $current == "$expected" ]] && return 0

    tmp="${settings}.tmp"
    awk -v v="$expected" '
        /^[[:space:]]*m_LastMaterialVersion:/ { sub(/:.*/, ": " v) }
        { print }
    ' "$settings" > "$tmp" && mv "$tmp" "$settings"

    printf '  Normalized URP material metadata in %s to %d (was %s).\n' "$project" "$expected" "${current:-unset}"
}

write_license() {
    local path=$1
    case $LICENSE_CHOICE in
        MIT)
            cat > "$path" <<EOF
MIT License

Copyright (c) $COPYRIGHT_YEAR $COPYRIGHT_HOLDER

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
EOF
            ;;
        Apache-2.0)
            cat > "$path" <<EOF
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright $COPYRIGHT_YEAR $COPYRIGHT_HOLDER

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
EOF
            ;;
        BSD-3-Clause)
            cat > "$path" <<EOF
BSD 3-Clause License

Copyright (c) $COPYRIGHT_YEAR, $COPYRIGHT_HOLDER
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
EOF
            ;;
        Proprietary)
            cat > "$path" <<EOF
Copyright (c) $COPYRIGHT_YEAR $COPYRIGHT_HOLDER. All rights reserved.

This software and its documentation are proprietary to $COPYRIGHT_HOLDER.
No part of this software may be reproduced, distributed, or transmitted in
any form or by any means without the prior written permission of the
copyright holder.
EOF
            ;;
        None)
            cat > "$path" <<EOF
TODO: choose a license for $PACKAGE_DISPLAY and replace this file.
EOF
            ;;
        *)
            die "Unknown license choice: $LICENSE_CHOICE"
            ;;
    esac
}

write_project_gitignore() {
    local project_root=$1
    [[ -d $project_root ]] || die "Missing Unity project directory: $project_root"
    cat > "$project_root/.gitignore" <<'EOF'
# Unity generated directories (this file lives at the Unity project root)
/[Ll]ibrary/
/[Tt]emp/
/[Oo]bj/
/[Bb]uild/
/[Bb]uilds/
/[Ll]ogs/
/[Uu]ser[Ss]ettings/
/.vs/
/.idea/
*.csproj
*.sln
.DS_Store
EOF
}

create_project() {
    local folder=$1 version=$2 template=$3 out
    printf 'Creating Unity project %s (Unity %s, template %s)...\n' "$folder" "$version" "$template"
    if ! out=$(unity projects new "$folder" --path "$ROOT_DIR" --editor-version "$version" --template "$template" --format json --non-interactive 2>&1); then
        printf '%s\n' "$out" >&2
        die "Unity CLI failed to create project '$folder'."
    fi
    printf '%s\n' "$out" | grep -q '"success"[[:space:]]*:[[:space:]]*true' || {
        printf '%s\n' "$out" >&2
        die "Unity CLI reported failure while creating project '$folder'."
    }
}

# ---------------------------------------------------------------------------
# Gather inputs
# ---------------------------------------------------------------------------

printf 'Unity package repository generator\n'
printf '===================================\n\n'

while :; do
    read -r -p "Project name (e.g. FancyProject): " PROJECT_RAW
    PROJECT_NAME=$(pascal_case "$PROJECT_RAW")
    [[ -n $PROJECT_NAME ]] || { printf 'Please enter a project name.\n' >&2; continue; }
    [[ $PROJECT_NAME =~ ^[A-Za-z] ]] || die "Project name must start with a letter after normalization (got '$PROJECT_NAME')."
    break
done

# Default for CI prompt (set after tests prompt is known).
INCLUDE_CI=0

while :; do
    read -r -p "Company name (for com.<company>.<project>): " COMPANY_RAW
    COMPANY_ID_PART=$(printf '%s' "$COMPANY_RAW" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]')
    [[ -n $COMPANY_ID_PART ]] || { printf 'Company name must contain at least one letter or digit.\n' >&2; continue; }
    break
done

ROOT_DIR="$PWD/$PROJECT_NAME"
[[ -e $ROOT_DIR ]] && die "Target directory already exists: $ROOT_DIR"

COMPANY_NS=$(pascal_case "$COMPANY_RAW")
[[ $COMPANY_NS =~ ^[A-Za-z] ]] || COMPANY_NS="Company${COMPANY_NS}"
COMPANY_DISPLAY=$(printf '%s' "$COMPANY_RAW" | tr -cd '[:alnum:] ._-')

PACKAGE_ID="com.${COMPANY_ID_PART}.$(to_lower "$PROJECT_NAME")"
PACKAGE_FOLDER="${PROJECT_NAME}Package"
PACKAGE_DISPLAY="$PACKAGE_FOLDER"
CLR_FOLDER="${PROJECT_NAME}CoreCLR"
MONO_FOLDER="${PROJECT_NAME}Mono"
CLR_PRODUCT="$CLR_FOLDER"
MONO_PRODUCT="$MONO_FOLDER"

RUNTIME_ASM="$PROJECT_NAME"
EDITOR_ASM="${PROJECT_NAME}.Editor"
EDITMODE_ASM="${PROJECT_NAME}.Tests.EditMode"
PLAYMODE_ASM="${PROJECT_NAME}.Tests.PlayMode"
NAMESPACE="${COMPANY_NS}.${PROJECT_NAME}"

printf '\nPackage details (press Enter to accept a default):\n'
ask_value 'Package version' '0.1.0' PACKAGE_VERSION
ask_value 'Description' "Unity package for $PROJECT_NAME." PACKAGE_DESCRIPTION
ask_value 'Keywords (comma separated)' '' PACKAGE_KEYWORDS
ask_value 'Git URI (optional)' '' GIT_URI
ask_value 'Author email (optional)' '' AUTHOR_EMAIL
ask_value 'Author URL (optional)' '' AUTHOR_URL

if ask_yes_no 'Include Samples~/Example?' y; then INCLUDE_SAMPLES=1; else INCLUDE_SAMPLES=0; fi
if (( INCLUDE_SAMPLES )) && ask_yes_no 'Declare the sample in package.json?' y; then
    INCLUDE_SAMPLES_ENTRY=1
else
    INCLUDE_SAMPLES_ENTRY=0
fi
if ask_yes_no 'Include the Editor assembly?' y; then INCLUDE_EDITOR=1; else INCLUDE_EDITOR=0; fi
if ask_yes_no 'Include EditMode and PlayMode tests?' y; then INCLUDE_TESTS=1; else INCLUDE_TESTS=0; fi
if (( INCLUDE_TESTS )) && ask_yes_no 'Include GitHub CI workflows (GameCI package tests)?' y; then INCLUDE_CI=1; else INCLUDE_CI=0; fi

printf '\nRepository details:\n'
ask_value 'Copyright holder' "$COMPANY_DISPLAY" COPYRIGHT_HOLDER
ask_value 'Copyright year' "$(date +%Y)" COPYRIGHT_YEAR
choose_license
ask_value 'Application identifier' "$PACKAGE_ID" APP_ID
ask_value 'Extra root README notes (optional)' '' README_NOTES
if ask_yes_no 'Add a .gitattributes with Git LFS rules?' n; then ENABLE_LFS=1; else ENABLE_LFS=0; fi

# ---------------------------------------------------------------------------
# Resolve versions and templates
# ---------------------------------------------------------------------------

printf '\nResolving Unity editors...\n'
resolve_editor 'clr' 'Unity 7+ (CoreCLR)'
CLR_VERSION=$RESOLVED_VERSION
CLR_SOURCE=$RESOLVED_SOURCE
printf '  CoreCLR: %s (%s)\n' "$CLR_VERSION" "$CLR_SOURCE"

resolve_editor 'mono' 'pre-6.7 (Mono)'
MONO_VERSION=$RESOLVED_VERSION
MONO_SOURCE=$RESOLVED_SOURCE
printf '  Mono:    %s (%s)\n' "$MONO_VERSION" "$MONO_SOURCE"

[[ $CLR_SOURCE == installed ]] || confirm_uninstalled 'Unity 7+ (CoreCLR)' "$CLR_VERSION"
[[ $MONO_SOURCE == installed ]] || confirm_uninstalled 'pre-6.7 (Mono)' "$MONO_VERSION"

printf '\nChoose a template for each project (arrow keys or number keys cycle through installed templates).\n'
load_templates "$CLR_VERSION"
choose_template "$CLR_PRODUCT ($CLR_VERSION)"
CLR_TEMPLATE=$SELECTED_TEMPLATE
printf '  Selected: %s\n' "$CLR_TEMPLATE"

load_templates "$MONO_VERSION"
choose_template "$MONO_PRODUCT ($MONO_VERSION)"
MONO_TEMPLATE=$SELECTED_TEMPLATE
printf '  Selected: %s\n' "$MONO_TEMPLATE"

# ---------------------------------------------------------------------------
# Scaffold the package and docs
# ---------------------------------------------------------------------------

printf '\nCreating repository at %s...\n' "$ROOT_DIR"
mkdir -p "$ROOT_DIR/Docs" "$ROOT_DIR/$PACKAGE_FOLDER/Runtime"
(( INCLUDE_EDITOR )) && mkdir -p "$ROOT_DIR/$PACKAGE_FOLDER/Editor"
if (( INCLUDE_TESTS )); then
    mkdir -p "$ROOT_DIR/$PACKAGE_FOLDER/Tests/EditMode" "$ROOT_DIR/$PACKAGE_FOLDER/Tests/PlayMode"
fi
if (( INCLUDE_SAMPLES )); then
    mkdir -p "$ROOT_DIR/$PACKAGE_FOLDER/Samples~/Example"
fi

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

author_block="    \"name\": \"$(json_escape "$COMPANY_DISPLAY")\""
[[ -n $AUTHOR_EMAIL ]] && author_block+="$(printf ',\n    \"email\": \"%s\"' "$(json_escape "$AUTHOR_EMAIL")")"
[[ -n $AUTHOR_URL ]] && author_block+="$(printf ',\n    \"url\": \"%s\"' "$(json_escape "$AUTHOR_URL")")"

keywords_json=""
if [[ -n $PACKAGE_KEYWORDS ]]; then
    IFS=',' read -ra keyword_parts <<< "$PACKAGE_KEYWORDS"
    for kw in "${keyword_parts[@]}"; do
        kw=$(printf '%s' "$kw" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        [[ -n $kw ]] || continue
        [[ -n $keywords_json ]] && keywords_json+=", "
        keywords_json+="\"$(json_escape "$kw")\""
    done
fi

{
    printf '{\n'
    printf '  "name": "%s",\n' "$PACKAGE_ID"
    printf '  "version": "%s",\n' "$PACKAGE_VERSION"
    printf '  "displayName": "%s",\n' "$PACKAGE_DISPLAY"
    printf '  "description": "%s",\n' "$(json_escape "$PACKAGE_DESCRIPTION")"
    printf '  "unity": "2019.4",\n'
    printf '  "keywords": [%s],\n' "$keywords_json"
    printf '  "author": {\n%s\n  }' "$author_block"
    if [[ -n $GIT_URI ]]; then
        printf ',\n  "repository": {\n    "type": "git",\n    "url": "%s"\n  }' "$(json_escape "$GIT_URI")"
    fi
    printf ',\n  "dependencies": {}'
    if (( INCLUDE_SAMPLES_ENTRY )); then
        printf ',\n  "samples": [\n    {\n      "displayName": "Example",\n      "description": "Example sample for %s.",\n      "path": "Samples~/Example"\n    }\n  ]' "$PACKAGE_DISPLAY"
    fi
    printf '\n}\n'
} > "$ROOT_DIR/$PACKAGE_FOLDER/package.json"

readme_layout="- \`Runtime/\` - runtime assembly (\`$RUNTIME_ASM\`)"
(( INCLUDE_EDITOR )) && readme_layout+=$'\n'"- \`Editor/\` - editor-only assembly (\`$EDITOR_ASM\`)"
if (( INCLUDE_TESTS )); then
    readme_layout+=$'\n'"- \`Tests/EditMode/\` - EditMode tests"
    readme_layout+=$'\n'"- \`Tests/PlayMode/\` - PlayMode tests"
fi
(( INCLUDE_SAMPLES )) && readme_layout+=$'\n'"- \`Samples~/\` - optional samples (the trailing \`~\` hides them from Unity's asset database)"

cat > "$ROOT_DIR/$PACKAGE_FOLDER/README.md" <<EOF
# $PACKAGE_DISPLAY

$PACKAGE_DESCRIPTION

UPM package id: \`$PACKAGE_ID\`

This package is bound into both Unity projects in this repository through a
relative local file reference (\`file:../../$PACKAGE_FOLDER\`), so edits here are picked
up by both the CoreCLR and Mono projects.

## Layout

$readme_layout
EOF

cat > "$ROOT_DIR/$PACKAGE_FOLDER/CHANGELOG.md" <<EOF
# Changelog

All notable changes to $PACKAGE_DISPLAY are documented here.

## [$PACKAGE_VERSION]

- Initial package scaffold generated for $PROJECT_NAME.
EOF

write_license "$ROOT_DIR/$PACKAGE_FOLDER/LICENSE.md"
write_license "$ROOT_DIR/LICENSE.md"

if (( INCLUDE_SAMPLES )); then
    cat > "$ROOT_DIR/$PACKAGE_FOLDER/Samples~/Example/README.md" <<EOF
# Example sample

Replace this folder with a real UPM sample for $PACKAGE_DISPLAY.
EOF
fi

cat > "$ROOT_DIR/$PACKAGE_FOLDER/Runtime/$RUNTIME_ASM.asmdef" <<EOF
{
    "name": "$RUNTIME_ASM",
    "rootNamespace": "$NAMESPACE",
    "references": [],
    "includePlatforms": [],
    "excludePlatforms": [],
    "allowUnsafeCode": false,
    "overrideReferences": false,
    "precompiledReferences": [],
    "autoReferenced": true,
    "defineConstraints": [],
    "versionDefines": [],
    "noEngineReferences": false
}
EOF

if (( INCLUDE_EDITOR )); then
cat > "$ROOT_DIR/$PACKAGE_FOLDER/Editor/$EDITOR_ASM.asmdef" <<EOF
{
    "name": "$EDITOR_ASM",
    "rootNamespace": "$NAMESPACE.Editor",
    "references": [
        "$RUNTIME_ASM"
    ],
    "includePlatforms": [
        "Editor"
    ],
    "excludePlatforms": [],
    "allowUnsafeCode": false,
    "overrideReferences": false,
    "precompiledReferences": [],
    "autoReferenced": true,
    "defineConstraints": [],
    "versionDefines": [],
    "noEngineReferences": false
}
EOF
fi

if (( INCLUDE_TESTS )); then
cat > "$ROOT_DIR/$PACKAGE_FOLDER/Tests/EditMode/$EDITMODE_ASM.asmdef" <<EOF
{
    "name": "$EDITMODE_ASM",
    "rootNamespace": "$NAMESPACE.Tests",
    "references": [
        "$RUNTIME_ASM",
        "UnityEngine.TestRunner",
        "UnityEditor.TestRunner"
    ],
    "includePlatforms": [
        "Editor"
    ],
    "excludePlatforms": [],
    "allowUnsafeCode": false,
    "overrideReferences": false,
    "precompiledReferences": [],
    "autoReferenced": true,
    "defineConstraints": [
        "UNITY_INCLUDE_TESTS"
    ],
    "versionDefines": [],
    "noEngineReferences": false
}
EOF

cat > "$ROOT_DIR/$PACKAGE_FOLDER/Tests/EditMode/${PROJECT_NAME}EditModeTests.cs" <<EOF
using NUnit.Framework;

namespace $NAMESPACE.Tests
{
    public class ${PROJECT_NAME}EditModeTests
    {
        [Test]
        public void ExampleEditModeTest()
        {
            Assert.Pass("Replace this test with a real EditMode test.");
        }
    }
}
EOF

cat > "$ROOT_DIR/$PACKAGE_FOLDER/Tests/PlayMode/$PLAYMODE_ASM.asmdef" <<EOF
{
    "name": "$PLAYMODE_ASM",
    "rootNamespace": "$NAMESPACE.Tests",
    "references": [
        "$RUNTIME_ASM",
        "UnityEngine.TestRunner"
    ],
    "includePlatforms": [],
    "excludePlatforms": [],
    "allowUnsafeCode": false,
    "overrideReferences": false,
    "precompiledReferences": [],
    "autoReferenced": true,
    "defineConstraints": [
        "UNITY_INCLUDE_TESTS"
    ],
    "versionDefines": [],
    "noEngineReferences": false
}
EOF

cat > "$ROOT_DIR/$PACKAGE_FOLDER/Tests/PlayMode/${PROJECT_NAME}PlayModeTests.cs" <<EOF
using NUnit.Framework;
using UnityEngine;

namespace $NAMESPACE.Tests
{
    public class ${PROJECT_NAME}PlayModeTests
    {
        [Test]
        public void ExamplePlayModeTest()
        {
            Assert.IsNotNull(typeof(GameObject));
        }
    }
}
EOF
fi

# Unity owns .meta generation. Remove any stale .meta files from the generated
# package so SourceAssetDB cannot see mismatched asset/.meta timestamps.
find "$ROOT_DIR/$PACKAGE_FOLDER" -type f -name '*.meta' -delete

cat > "$ROOT_DIR/.gitignore" <<'EOF'
# Repository-level editor/OS files.
# Unity-generated output is ignored by the .gitignore inside each Unity project.
.vs/
.idea/
.DS_Store
EOF

if (( ENABLE_LFS )); then
    cat > "$ROOT_DIR/.gitattributes" <<EOF
*.psd filter=lfs diff=lfs merge=lfs -text
*.fbx filter=lfs diff=lfs merge=lfs -text
*.wav filter=lfs diff=lfs merge=lfs -text
*.mp3 filter=lfs diff=lfs merge=lfs -text
*.png filter=lfs diff=lfs merge=lfs -text
*.jpg filter=lfs diff=lfs merge=lfs -text
*.tga filter=lfs diff=lfs merge=lfs -text
*.mp4 filter=lfs diff=lfs merge=lfs -text
*.bytes filter=lfs diff=lfs merge=lfs -text
# JSON and Markdown stay plain text: GitHub renders them, and Unity reads UPM
# metadata (package.json, manifest.json, packages-lock.json) directly from disk.
EOF
fi

if (( INCLUDE_CI )); then
    if is_unity6_version "$MONO_VERSION"; then
        CI_UNITY_VERSION=$MONO_VERSION
        CI_VERSION_NOTE="GameCI package tests run on Unity $CI_UNITY_VERSION only (Unity 7 is excluded until GameCI supports it)."
    else
        # The resolved Mono-side editor is pre-6.7 but not on the Unity 6 (6000.x) line
        # (e.g. 2022/2021). Fall back to the newest Unity 6 release for GameCI, which
        # does not support Unity 7 yet.
        RESOLVED_CI=""
        out=$(unity releases --limit 500 --format tsv) || die "Could not query Unity releases for CI version selection."
        while IFS=$'\t' read -r version _; do
            [[ $version == Version || -z $version || $version == *-* ]] && continue
            is_unity6_version "$version" || continue
            if [[ -z $RESOLVED_CI ]] || version_gt "$version" "$RESOLVED_CI"; then
                RESOLVED_CI=$version
            fi
        done <<< "$out"
        [[ -n $RESOLVED_CI ]] || die "CI workflows requested, but no Unity 6 (6000.x, < 6.7) release was found for GameCI. Re-run without CI workflows or ensure a Unity 6 release is available."
        CI_UNITY_VERSION=$RESOLVED_CI
        CI_VERSION_NOTE="GameCI package tests run on Unity $CI_UNITY_VERSION only. The Mono project uses $MONO_VERSION, but GameCI workflows are limited to Unity 6 (Unity 7 is excluded until GameCI supports it)."
    fi

    mkdir -p "$ROOT_DIR/.github/workflows"
    cat > "$ROOT_DIR/.github/workflows/package-tests.yml" <<EOF
name: Package Tests

on:
  push:
  pull_request:

permissions:
  contents: read
  checks: write

jobs:
  test:
    name: \${{ matrix.testMode }} tests (\${{ matrix.unityVersion }})
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        projectPath:
          - $PACKAGE_FOLDER
        unityVersion:
          - $CI_UNITY_VERSION
        testMode:
          - editmode
          - playmode
    steps:
      - uses: actions/checkout@v4
        with:
          lfs: true

      - uses: game-ci/unity-test-runner@v4
        id: tests
        env:
          UNITY_LICENSE: \${{ secrets.UNITY_LICENSE }}
          UNITY_EMAIL: \${{ secrets.UNITY_EMAIL }}
          UNITY_PASSWORD: \${{ secrets.UNITY_PASSWORD }}
        with:
          packageMode: true
          projectPath: \${{ matrix.projectPath }}
          unityVersion: \${{ matrix.unityVersion }}
          testMode: \${{ matrix.testMode }}
          artifactsPath: \${{ matrix.testMode }}-artifacts
          githubToken: \${{ secrets.GITHUB_TOKEN }}
          checkName: \${{ matrix.testMode }} Test Results

      - uses: actions/upload-artifact@v4
        if: always()
        with:
          name: Test results for \${{ matrix.testMode }}
          path: \${{ steps.tests.outputs.artifactsPath }}
          retention-days: 14
EOF

    cat > "$ROOT_DIR/.github/workflows/package-release.yml" <<EOF
name: Package Release

on:
  push:
    branches:
      - main

permissions:
  contents: write

jobs:
  release:
    name: Release package
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
          fetch-tags: true

      - name: Read package version
        id: package
        run: |
          VERSION=\$(python3 -c "import json; print(json.load(open('$PACKAGE_FOLDER/package.json'))['version'])")
          echo "version=\$VERSION" >> "\$GITHUB_OUTPUT"
          echo "tag=v\$VERSION" >> "\$GITHUB_OUTPUT"

      - name: Generate changelog from conventional commits
        id: changelog
        env:
          TAG: \${{ steps.package.outputs.tag }}
        run: |
          set -euo pipefail
          PREV_TAG=\$(git tag --list 'v*' --sort=-version:refname | grep -vx "\$TAG" | head -n1 || true)
          mkdir -p dist
          if [ -n "\$PREV_TAG" ]; then
            RANGE="\$PREV_TAG..HEAD"
            printf 'Changes since %s.\n\n' "\$PREV_TAG" > dist/release-notes.md
          else
            RANGE="HEAD"
            printf 'Initial release.\n\n' > dist/release-notes.md
          fi

          FEAT=""; FIX=""; PERF=""; REFACTOR=""; DOCS=""; TESTS=""; BUILD=""; CI_SEC=""; CHORE=""; OTHER=""
          while IFS= read -r subject || [ -n "\$subject" ]; do
            [ -n "\$subject" ] || continue
            type="other"; entry="\$subject"
            if [[ "\$subject" =~ ^([a-z]+)(\(([^)]+)\))?(!)?:[[:space:]](.+)$ ]]; then
              type="\${BASH_REMATCH[1]}"
              scope="\${BASH_REMATCH[3]}"
              bang="\${BASH_REMATCH[4]}"
              desc="\${BASH_REMATCH[5]}"
              entry="\$desc"
              if [ -n "\$scope" ]; then entry="**\${scope}:** \$entry"; fi
              if [ -n "\$bang" ]; then entry="⚠️ BREAKING: \$entry"; fi
            fi
            case "\$type" in
              feat) FEAT+="- \${entry}"\$'\n' ;;
              fix) FIX+="- \${entry}"\$'\n' ;;
              perf) PERF+="- \${entry}"\$'\n' ;;
              refactor) REFACTOR+="- \${entry}"\$'\n' ;;
              docs) DOCS+="- \${entry}"\$'\n' ;;
              test|tests) TESTS+="- \${entry}"\$'\n' ;;
              build) BUILD+="- \${entry}"\$'\n' ;;
              ci) CI_SEC+="- \${entry}"\$'\n' ;;
              chore|style) CHORE+="- \${entry}"\$'\n' ;;
              revert|*) OTHER+="- \${entry}"\$'\n' ;;
            esac
          done < <(git log --pretty=format:'%s' "\$RANGE")

          append_section() {
            local title="\$1" body="\$2"
            if [ -n "\$body" ]; then
              printf '## %s\n%s\n' "\$title" "\$body" >> dist/release-notes.md
            fi
          }
          append_section "Features" "\$FEAT"
          append_section "Bug Fixes" "\$FIX"
          append_section "Performance" "\$PERF"
          append_section "Refactoring" "\$REFACTOR"
          append_section "Documentation" "\$DOCS"
          append_section "Tests" "\$TESTS"
          append_section "Build" "\$BUILD"
          append_section "CI" "\$CI_SEC"
          append_section "Chores" "\$CHORE"
          append_section "Other Changes" "\$OTHER"

          if ! grep -q '^## ' dist/release-notes.md; then
            printf 'No notable conventional-commit changes found.\n' >> dist/release-notes.md
          fi
          echo "Wrote dist/release-notes.md"

      - name: Build package archive
        run: |
          mkdir -p dist
          zip -r "dist/$PACKAGE_FOLDER-\${{ steps.package.outputs.version }}.zip" "$PACKAGE_FOLDER"

      - name: Create GitHub release
        env:
          GH_TOKEN: \${{ github.token }}
        run: |
          TAG="\${{ steps.package.outputs.tag }}"
          ARCHIVE="dist/$PACKAGE_FOLDER-\${{ steps.package.outputs.version }}.zip"
          NOTES="dist/release-notes.md"
          if gh release view "\$TAG" >/dev/null 2>&1; then
            gh release upload "\$TAG" "\$ARCHIVE" --clobber
            gh release edit "\$TAG" --notes-file "\$NOTES"
          else
            gh release create "\$TAG" "\$ARCHIVE" --target "\${{ github.sha }}" --title "$PACKAGE_DISPLAY \$TAG" --notes-file "\$NOTES"
          fi
EOF
fi

readme_notes_section=""
if [[ -n $README_NOTES ]]; then
    readme_notes_section=$(printf '\n## Notes\n\n%s\n' "$README_NOTES")
fi

docs_test_step=""
if (( INCLUDE_TESTS )); then
    docs_test_step=$'\n'"4. Run the EditMode and PlayMode tests in either project with the Unity Test Runner."
fi

ci_structure_row=""
ci_section=""
if (( INCLUDE_CI )); then
    ci_structure_row=$'\n'"| \`.github/workflows/\` | GameCI package test and release workflows |"
    ci_section=$(printf '\n## CI\n\n%s\n\n`package-tests.yml` uses [GameCI](https://game.ci/) `unity-test-runner` in package mode and runs against the package (`%s`) only, not the Unity projects. It runs EditMode and PlayMode tests on Unity %s.\n\n`package-release.yml` runs on pushes to `main` and creates/updates a GitHub release tagged from `%s/package.json` version. It generates release notes from conventional commits (since the previous `v*` tag) and uploads them with the release. The release archive contains only the `%s/` folder (the Unity projects are not included).\n\nConfigure these repository secrets before running the test workflow:\n\n- `UNITY_LICENSE`\n- `UNITY_EMAIL`\n- `UNITY_PASSWORD`\n' "$CI_VERSION_NOTE" "$PACKAGE_FOLDER" "$CI_UNITY_VERSION" "$PACKAGE_FOLDER" "$PACKAGE_FOLDER")
fi

cat > "$ROOT_DIR/README.md" <<EOF
# $PROJECT_NAME

Generated repository for developing the UPM package \`$PACKAGE_ID\` against two
Unity editor generations.

## Structure

| Path | Purpose |
| --- | --- |
| \`README.md\` | Repository overview |
| \`LICENSE.md\` | Copy of the package license |
| \`$CLR_FOLDER/\` | Unity 7+ project (editor \`$CLR_VERSION\`), product name \`$CLR_PRODUCT\` |
| \`$MONO_FOLDER/\` | pre-6.7 Mono project (editor \`$MONO_VERSION\`), product name \`$MONO_PRODUCT\` |
| \`$PACKAGE_FOLDER/\` | The UPM package, display name \`$PACKAGE_DISPLAY\` |
| \`Docs/\` | Additional documentation |$ci_structure_row

## Package binding

Both projects declare the package in \`Packages/manifest.json\` as:

\`\`\`json
"$PACKAGE_ID": "file:../../$PACKAGE_FOLDER"
\`\`\`

The path is relative to each project directory, so the repository can be moved
or cloned anywhere without editing the manifests.

## Working on the package

1. Open \`$CLR_FOLDER/\` with Unity \`$CLR_VERSION\`.
2. Open \`$MONO_FOLDER/\` with Unity \`$MONO_VERSION\`.
3. Edit files under \`$PACKAGE_FOLDER/\`; both projects resolve them directly from disk.$docs_test_step

Use \`unity open <project-path>\` from the new Unity CLI to open a project with
its pinned editor version.
$ci_section$readme_notes_section
EOF

# ---------------------------------------------------------------------------
# Create and wire up the two Unity projects
# ---------------------------------------------------------------------------

create_project "$CLR_FOLDER" "$CLR_VERSION" "$CLR_TEMPLATE"
create_project "$MONO_FOLDER" "$MONO_VERSION" "$MONO_TEMPLATE"
patch_urp_material_version "$ROOT_DIR/$CLR_FOLDER"
patch_urp_material_version "$ROOT_DIR/$MONO_FOLDER"
write_project_gitignore "$ROOT_DIR/$CLR_FOLDER"
write_project_gitignore "$ROOT_DIR/$MONO_FOLDER"

patch_project_settings "$ROOT_DIR/$CLR_FOLDER/ProjectSettings/ProjectSettings.asset" "$COMPANY_DISPLAY" "$CLR_PRODUCT"
patch_project_settings "$ROOT_DIR/$MONO_FOLDER/ProjectSettings/ProjectSettings.asset" "$COMPANY_DISPLAY" "$MONO_PRODUCT"
patch_application_identifier "$ROOT_DIR/$CLR_FOLDER/ProjectSettings/ProjectSettings.asset" "$APP_ID"
patch_application_identifier "$ROOT_DIR/$MONO_FOLDER/ProjectSettings/ProjectSettings.asset" "$APP_ID"

bind_local_package "$ROOT_DIR/$CLR_FOLDER/Packages/manifest.json" "$PACKAGE_ID" "../../$PACKAGE_FOLDER"
bind_local_package "$ROOT_DIR/$MONO_FOLDER/Packages/manifest.json" "$PACKAGE_ID" "../../$PACKAGE_FOLDER"

printf '\nDone. Created:\n'
printf '  %s/%s  (Unity %s, template %s)\n' "$ROOT_DIR" "$CLR_FOLDER" "$CLR_VERSION" "$CLR_TEMPLATE"
printf '  %s/%s  (Unity %s, template %s)\n' "$ROOT_DIR" "$MONO_FOLDER" "$MONO_VERSION" "$MONO_TEMPLATE"
printf '  %s/%s       (%s, version %s, license %s)\n' "$ROOT_DIR" "$PACKAGE_FOLDER" "$PACKAGE_ID" "$PACKAGE_VERSION" "$LICENSE_CHOICE"
printf '  %s/README.md\n' "$ROOT_DIR"
printf '  %s/LICENSE.md\n' "$ROOT_DIR"
printf '  %s/Docs\n' "$ROOT_DIR"
printf '\nLocal package binding: file:../../%s\n' "$PACKAGE_FOLDER"
printf 'Application identifier: %s\n' "$APP_ID"
