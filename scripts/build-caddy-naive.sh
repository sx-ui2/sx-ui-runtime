#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  build-caddy-naive.sh <version> <arch> <output-dir>

Arguments:
  version     Caddy upstream version, with or without leading "v"
  arch        Target architecture: amd64 | arm64
  output-dir  Directory to place built artifacts

Environment:
  XCADDY_VERSION          default: latest
  FORWARDPROXY_REPO       default: https://github.com/klzgrad/forwardproxy.git
  FORWARDPROXY_REF        default: naive
  FORWARDPROXY_COMMIT     optional pinned commit after clone
  FORWARDPROXY_PATCH      default: scripts/patches/forwardproxy-naive-stats.patch
EOF
}

if [[ $# -lt 3 ]]; then
  usage >&2
  exit 1
fi

VERSION="${1#v}"
# The first L4 build has its own release so the older Naive-only tag stays intact.
CADDY_VERSION="${VERSION%-l4.1}"
L4_VERSION=v0.1.3
export GOTOOLCHAIN=go1.26.9+auto
ARCH="$2"
OUTPUT_DIR="$3"

case "${ARCH}" in
  amd64|arm64)
    ;;
  *)
    echo "unsupported arch: ${ARCH}" >&2
    exit 1
    ;;
esac

XCADDY_VERSION="${XCADDY_VERSION:-latest}"
FORWARDPROXY_REPO="${FORWARDPROXY_REPO:-https://github.com/klzgrad/forwardproxy.git}"
FORWARDPROXY_REF="${FORWARDPROXY_REF:-naive}"
FORWARDPROXY_COMMIT="${FORWARDPROXY_COMMIT:-}"
FORWARDPROXY_PATCH="${FORWARDPROXY_PATCH:-scripts/patches/forwardproxy-naive-stats.patch}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "${FORWARDPROXY_PATCH}" != /* ]]; then
  if [[ -f "${PWD}/${FORWARDPROXY_PATCH}" ]]; then
    FORWARDPROXY_PATCH="${PWD}/${FORWARDPROXY_PATCH}"
  else
    FORWARDPROXY_PATCH="${SCRIPT_DIR}/../${FORWARDPROXY_PATCH}"
  fi
fi

mkdir -p "${OUTPUT_DIR}"
OUTPUT_DIR="$(cd "${OUTPUT_DIR}" && pwd)"

go install "github.com/caddyserver/xcaddy/cmd/xcaddy@${XCADDY_VERSION}"

XCADDY_BIN="$(go env GOPATH)/bin/xcaddy"
if [[ ! -x "${XCADDY_BIN}" ]]; then
  echo "xcaddy not found after installation" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT
FORWARDPROXY_DIR="${WORK_DIR}/forwardproxy"

git clone --depth=1 --branch "${FORWARDPROXY_REF}" "${FORWARDPROXY_REPO}" "${FORWARDPROXY_DIR}"
if [[ -n "${FORWARDPROXY_COMMIT}" ]]; then
  git -C "${FORWARDPROXY_DIR}" fetch --depth=1 origin "${FORWARDPROXY_COMMIT}"
  git -C "${FORWARDPROXY_DIR}" checkout "${FORWARDPROXY_COMMIT}"
fi
if [[ -n "${FORWARDPROXY_PATCH}" ]]; then
  if [[ ! -f "${FORWARDPROXY_PATCH}" ]]; then
    echo "forwardproxy patch not found: ${FORWARDPROXY_PATCH}" >&2
    exit 1
  fi
  git -C "${FORWARDPROXY_DIR}" apply "${FORWARDPROXY_PATCH}"
fi

pushd "${WORK_DIR}" >/dev/null
CGO_ENABLED=0 GOOS=linux GOARCH="${ARCH}" \
  "${XCADDY_BIN}" build "v${CADDY_VERSION}" \
    --output "${OUTPUT_DIR}/caddy" \
    --with "github.com/mholt/caddy-l4@${L4_VERSION}" \
    --with "github.com/caddyserver/forwardproxy=${FORWARDPROXY_DIR}"
popd >/dev/null

binary="${OUTPUT_DIR}/caddy"
go version -m "${binary}" | awk -v wanted="v${CADDY_VERSION}" '
  $2 == "github.com/caddyserver/caddy/v2" && $3 == wanted { found = 1 }
  END { exit !found }'
if [[ "$(go env GOHOSTOS)/$(go env GOHOSTARCH)" == "linux/${ARCH}" ]]; then
  modules="$("${binary}" list-modules)"
  for module in caddy.listeners.layer4 layer4.matchers.tls layer4.handlers.proxy http.handlers.forward_proxy; do
    grep -Fxq "${module}" <<< "${modules}" || { echo "missing ${module}" >&2; exit 1; }
  done
  "${binary}" validate --adapter caddyfile --config - <<'CADDY'
{
  auto_https off
  servers :8443 {
    protocols h1 h2
    listener_wrappers {
      layer4 {
        @node tls sni node.example.com
        route @node {
          proxy 127.0.0.1:9000
        }
      }
      tls
    }
  }
}
https://site.example.com:8443 {
  tls internal
  reverse_proxy /rpc/* h2c://127.0.0.1:9001
}
CADDY
fi

cat > "${OUTPUT_DIR}/build-info.json" <<EOF
{
  "version": "${VERSION}",
  "upstream": "v${CADDY_VERSION}",
  "layer4": "${L4_VERSION}",
  "goos": "linux",
  "goarch": "${ARCH}",
  "forwardproxy_repo": "${FORWARDPROXY_REPO}",
  "forwardproxy_ref": "${FORWARDPROXY_REF}",
  "forwardproxy_commit": "${FORWARDPROXY_COMMIT}",
  "forwardproxy_patch": "${FORWARDPROXY_PATCH}",
  "plugin": "github.com/caddyserver/forwardproxy (patched naive branch)",
  "note": "Caddy with caddy-l4, naive forward_proxy and the sx-ui stats patch."
}
EOF

chmod +x "${OUTPUT_DIR}/caddy"
