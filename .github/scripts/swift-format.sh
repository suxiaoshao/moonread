#!/usr/bin/env bash
set -euo pipefail

mode=${1:?Specify lint or format}
shift
git ls-files -z -- ':(glob)ios/**/*.swift' \
  ':(exclude)ios/Packages/MoonreadQueries' \
  ':(exclude)ios/Packages/MoonreadCoreBindings/Sources/MoonreadCoreBindings/moonread_core.swift' |
  xargs -0 swift-format "$mode" --configuration .swift-format "$@"
