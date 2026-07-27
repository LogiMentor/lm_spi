# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

param(
  [string]$Ghdl = "ghdl"
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$workDir = Join-Path $PSScriptRoot "work-ghdl-windows"

New-Item -ItemType Directory -Path $workDir -Force | Out-Null
Push-Location $workDir

& $Ghdl -a --std=08 "--workdir=$workDir" `
  (Join-Path $repoRoot "src/lm_spi_slave.vhd") `
  (Join-Path $PSScriptRoot "tb_lm_spi_slave_selfcheck.vhd")
if ($LASTEXITCODE -ne 0) {
  exit $LASTEXITCODE
}

& $Ghdl -e --std=08 "--workdir=$workDir" tb_lm_spi_slave_selfcheck
if ($LASTEXITCODE -ne 0) {
  exit $LASTEXITCODE
}

$testCases = @(
  @{ Mode = 0; Direction = 1; Width = 8;  Select = "'0'" },
  @{ Mode = 1; Direction = 1; Width = 8;  Select = "'0'" },
  @{ Mode = 2; Direction = 1; Width = 16; Select = "'0'" },
  @{ Mode = 3; Direction = 1; Width = 32; Select = "'0'" },
  @{ Mode = 0; Direction = 0; Width = 8;  Select = "'0'" },
  @{ Mode = 1; Direction = 0; Width = 9;  Select = "'0'" },
  @{ Mode = 2; Direction = 0; Width = 12; Select = "'1'" },
  @{ Mode = 3; Direction = 0; Width = 16; Select = "'1'" }
)

foreach ($testCase in $testCases) {
  Write-Host ("Running mode={0}, direction={1}, width={2}, select={3}" -f `
    $testCase.Mode, $testCase.Direction, $testCase.Width, $testCase.Select)

  & $Ghdl -r --std=08 "--workdir=$workDir" tb_lm_spi_slave_selfcheck `
    "-gg_mode=$($testCase.Mode)" `
    "-gg_shift_dir=$($testCase.Direction)" `
    "-gg_n=$($testCase.Width)" `
    "-gg_ssel_level=$($testCase.Select)" `
    --assert-level=error
  if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
  }
}

& $Ghdl --synth --std=08 "--workdir=$workDir" lm_spi_slave | Out-Null
if ($LASTEXITCODE -ne 0) {
  exit $LASTEXITCODE
}

Pop-Location
Write-Host "All lm_spi_slave tests and the GHDL synthesis check passed."
