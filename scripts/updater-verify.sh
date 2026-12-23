#!/usr/bin/env bash
# Sourced by the release scripts, never run. signed_fields needs minisign on PATH.

fail() {
  echo "::error::$*" >&2
  exit 1
}

sha256() { sha256sum <"$1" | cut -d' ' -f1; } # <file>

# The Cargo.lock cargo builds the app from: src-tauri's own when its Cargo.toml declares a workspace
# table, [workspace] or [workspace.<key>], and the root one otherwise. Read from the manifest, since a
# release job may have no Rust toolchain.
app_lock() { # <app dir with src-tauri/Cargo.toml>
  local lock="$1/Cargo.lock"
  if awk '/^[[:space:]]*\[[[:space:]]*workspace[[:space:]]*(\]|\.)/ { found = 1; exit } END { exit !found }' \
    "$1/src-tauri/Cargo.toml"; then
    lock="$1/src-tauri/Cargo.lock"
    [ -f "$lock" ] || fail "$1/src-tauri/Cargo.toml declares a workspace of its own, but there is no $lock"
  fi
  [ -f "$lock" ] || fail "no $lock: is the app checked out?"
  echo "$lock"
}

asset_name() { echo "unyt_$1_$2_$3-arc_$4"; } # <version> <product> <arc factor> <target and extension>

# A product name as GitHub renames it in an uploaded asset's name.
release_product() { # <productName>
  local product="${1//[ ()\[\]\{\}]/.}"
  echo "${product//../.}"
}

# Each installer the updater runs from: the `<os>-<arch>-<installer>` key the updater plugin looks up
# for the running bundle, and the end of the name its asset is published under. release_asset in the
# app's src-tauri/src/updater.rs holds the same table, and updater-asset-names.sh fails a release
# where the two differ.
updater_assets() {
  printf '%s\t%s\n' \
    linux-x86_64-deb amd64_linux.deb \
    linux-x86_64-appimage amd64_linux.AppImage \
    darwin-aarch64-app aarch64_darwin.app.tar.gz \
    darwin-x86_64-app x64_darwin.app.tar.gz \
    windows-x86_64-msi x64_windows.msi \
    windows-x86_64-nsis x64_windows.exe
}

# Every name a build row may stage for a release.
build_assets() { # <version> <product as the release names it>
  local arc suffix
  for arc in default zero; do
    while IFS=$'\t' read -r _ suffix; do
      asset_name "$1" "$2" "$arc" "$suffix"
      asset_name "$1" "$2" "$arc" "$suffix.sig"
    done < <(updater_assets)
    asset_name "$1" "$2" "$arc" aarch64_darwin.dmg
    asset_name "$1" "$2" "$arc" x64_darwin.dmg
  done
}

# The trusted comment of <dir>/<name>.sig, one field per line, once it verifies <dir>/<name> with
# <pubkey>, the base64 public key this run signs with, and names <version>. -H refuses minisign's legacy
# mode, as the app does: a genuine signature relabelled as legacy verifies the artifact's 64 byte hash
# as if it were the file.
signed_fields() { # <dir> <name> <pubkey> <version>
  local verified fields
  printf '%s' "$3" | base64 -d >/dev/null 2>&1 || fail "the public key is not base64"
  [ -f "$1/$2" ] || fail "$2, which $2.sig signs, is not on the release"
  base64 -d <"$1/$2.sig" >/dev/null 2>&1 || fail "$2.sig is not base64"
  verified="$(minisign -VHm "$1/$2" -x <(base64 -d <"$1/$2.sig") \
    -p <(printf '%s' "$3" | base64 -d) 2>&1)" ||
    fail "$2.sig does not verify $2 with the key this run signs with: $(tr '\n' ' ' <<<"$verified")"
  fields="$(sed -n 's/^Trusted comment: //p' <<<"$verified" | tr '\t' '\n')"
  [ "$(sed -n 's/^version://p' <<<"$fields")" = "$4" ] ||
    fail "$2.sig is not signed for $4, so the app would refuse it"
  echo "$fields"
}

# Writes <out dir>/SHA256SUMS holding <sums>, and SHA256SUMS.minisig, its signature for <version> by the key
# in TAURI_SIGNING_PRIVATE_KEY and TAURI_SIGNING_PRIVATE_KEY_PASSWORD, once that verifies with <pubkey>.
# Not SHA256SUMS.sig: the manifests job takes every .sig on a release for an updater signature. Needs
# minisign on PATH and the signer that `npm ci --prefix scripts/tauri-signer` installs.
sign_sums() { # <version> <pubkey> <sums> <out dir>
  (
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    printf '%s\n' "$3" >"$tmp/SHA256SUMS"
    "$(dirname "${BASH_SOURCE[0]}")/tauri-signer/node_modules/.bin/tauri" signer sign --app-version "$1" \
      "$tmp/SHA256SUMS" >/dev/null
    signed_fields "$tmp" SHA256SUMS "$2" "$1" >/dev/null
    cp "$tmp/SHA256SUMS" "$4/"
    base64 -d <"$tmp/SHA256SUMS.sig" >"$4/SHA256SUMS.minisig"
  )
}
