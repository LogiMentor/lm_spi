#!/usr/bin/env sh
# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)

git -C "$repo_root" config core.hooksPath .githooks
printf '%s\n' "Repository Git hooks enabled from .githooks."
