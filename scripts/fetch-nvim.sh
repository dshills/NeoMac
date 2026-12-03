#!/bin/bash
# Downloads the pinned official Neovim arm64 release into Vendor/nvim and verifies
# its SHA-256. NeoMac bundles this artifact unmodified (SPEC.md BUND-1, LIC-3).
#
# To move to a new Neovim release: change NVIM_VERSION and set NVIM_SHA256 to the
# digest GitHub publishes for nvim-macos-arm64.tar.gz on that release. The
# integration tests read NVIM_VERSION from this file, so keep it on one line in
# the form NVIM_VERSION="vX.Y.Z".
set -euo pipefail

NVIM_VERSION="v0.12.7"
NVIM_SHA256="465d836c7a5bf950f026c4f2debc4764f5699a26e56f431da098bcbbfeab2c70"
ASSET="nvim-macos-arm64.tar.gz"
URL="https://github.com/neovim/neovim/releases/download/${NVIM_VERSION}/${ASSET}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${ROOT}/Vendor/nvim"
STAMP="${DEST}/.neomac-fetched"
WANT="${NVIM_VERSION} ${NVIM_SHA256}"

if [[ -f "${STAMP}" && "$(cat "${STAMP}")" == "${WANT}" && -x "${DEST}/bin/nvim" ]]; then
  echo "fetch-nvim: ${NVIM_VERSION} already present in Vendor/nvim"
  exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/neomac-fetch-nvim.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

echo "fetch-nvim: downloading ${URL}"
curl --fail --location --silent --show-error --output "${WORK}/${ASSET}" "${URL}"

GOT="$(shasum -a 256 "${WORK}/${ASSET}" | awk '{print $1}')"
if [[ "${GOT}" != "${NVIM_SHA256}" ]]; then
  echo "fetch-nvim: checksum mismatch for ${ASSET}" >&2
  echo "  expected ${NVIM_SHA256}" >&2
  echo "  got      ${GOT}" >&2
  exit 1
fi

mkdir "${WORK}/unpacked"
tar -xzf "${WORK}/${ASSET}" -C "${WORK}/unpacked" --strip-components=1

for required in bin/nvim lib share/nvim/runtime; do
  if [[ ! -e "${WORK}/unpacked/${required}" ]]; then
    echo "fetch-nvim: release archive is missing ${required}" >&2
    exit 1
  fi
done

rm -rf "${DEST}"
mkdir -p "$(dirname "${DEST}")"
mv "${WORK}/unpacked" "${DEST}"
echo "${WANT}" > "${STAMP}"
echo "fetch-nvim: installed $("${DEST}/bin/nvim" --version | head -1) in Vendor/nvim"
