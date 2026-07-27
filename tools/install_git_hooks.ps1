# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot

& git -C $repoRoot config core.hooksPath .githooks
if ($LASTEXITCODE -ne 0) {
  exit $LASTEXITCODE
}

Write-Host "Repository Git hooks enabled from .githooks."
