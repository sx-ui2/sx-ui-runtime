# sx-ui Runtime Assets

This repository publishes managed runtime binaries used by `sx-ui`.

Published releases:
- `sing-box-stats-v*`
- `caddy-naive-v*`

Included workflows build Linux `amd64` and `arm64` runtime archives for:
- sing-box with stats support
- Caddy naive runtime with sx-ui traffic metrics and caddy-l4 (starting with
  `caddy-naive-v2.11.9-l4.1`, built from upstream `v2.11.9`). The original
  `caddy-naive-v2.11.9` is unchanged. Later upstream versions use plain tags.
