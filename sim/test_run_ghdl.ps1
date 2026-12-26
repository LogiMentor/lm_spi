# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

# Check that run_ghdl.ps1 rejects simulations stopped by a GHDL watchdog.
# Each case runs the real runner on a temporary copy with one modified
# testbench. The unmodified suite is covered by running run_ghdl.ps1 itself.

[CmdletBinding()]
param(
  [string]$Ghdl = "ghdl"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$scratch = Join-Path (
  [IO.Path]::GetTempPath()
) ("lm_spi-runner-test-" + [guid]::NewGuid().ToString("N"))
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$powerShellPath = (Get-Process -Id $PID).Path

function Test-RunnerRejection {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Name,
    [Parameter(Mandatory = $true)]
    [string]$Testbench,
    [Parameter(Mandatory = $true)]
    [string]$Original,
    [Parameter(Mandatory = $true)]
    [string]$Replacement,
    [Parameter(Mandatory = $true)]
    [string[]]$Expected
  )

  $fixture = Join-Path $scratch $Name
  [void](New-Item -ItemType Directory -Path $fixture -Force)
  foreach ($folder in @("src", "sim", "examples")) {
    Copy-Item -LiteralPath (Join-Path $repoRoot $folder) `
      -Destination $fixture -Recurse
  }

  $testbenchPath = Join-Path (Join-Path $fixture "sim") "$Testbench.vhd"
  $lines = @([IO.File]::ReadAllLines($testbenchPath))
  if (@($lines | Where-Object { $_ -ceq $Original }).Count -ne 1) {
    throw "Expected exactly one line '$Original' in $Testbench.vhd."
  }
  $lines = @($lines | ForEach-Object {
    if ($_ -ceq $Original) { $Replacement } else { $_ }
  })
  [IO.File]::WriteAllText($testbenchPath, ($lines -join "`n") + "`n", $utf8NoBom)

  $runner = Join-Path (Join-Path $fixture "sim") "run_ghdl.ps1"
  $previousPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $output = & $powerShellPath -NoLogo -NoProfile -File $runner -Ghdl $Ghdl 2>&1 |
      Out-String -Width 4096
    $runnerExitCode = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $previousPreference
  }
  # PowerShell can color and wrap the terminating error.
  $text = $output -replace "\x1b\[[0-9;]*m", "" -replace '[\s|]+', ' '

  $issues = @()
  if ($runnerExitCode -eq 0) {
    $issues += "${Name}: the runner reported success."
  }
  foreach ($entry in $Expected) {
    if (-not $text.Contains($entry)) {
      $issues += "${Name}: missing runner output '$entry'."
    }
  }
  if ($issues.Count -eq 0) {
    Write-Host "Runner rejection confirmed: $Name"
  }
  else {
    Write-Host ($output.Substring([Math]::Max(0, $output.Length - 1000)))
  }
  return $issues
}

$failures = @()
try {
  [void](New-Item -ItemType Directory -Path $scratch -Force)

  $failures += @(Test-RunnerRejection `
    -Name "delta-stop-after-pass" `
    -Testbench "tb_lm_spi_slave" `
    -Original "    finish;" `
    -Replacement "    loop wait for 0 ns; end loop;" `
    -Expected @(
      "PASS: mode=0", "by --stop-delta",
      "ended with an assertion or simulation watchdog."
    ))

  $failures += @(Test-RunnerRejection `
    -Name "time-stop-after-pass" `
    -Testbench "tb_lm_spi_slave" `
    -Original "    finish;" `
    -Replacement "    wait;" `
    -Expected @(
      "PASS: mode=0", "by --stop-time",
      "ended with an assertion or simulation watchdog."
    ))

  # GHDL exits successfully after a watchdog stop, so add the diagnostic text to
  # an expected assertion failure to reach the second watchdog check.
  $failures += @(Test-RunnerRejection `
    -Name "delta-stop-with-expected-failure" `
    -Testbench "tb_lm_spi_slave_invalid" `
    -Original "  signal s_clk : std_logic := '0';" `
    -Replacement (
      "  signal s_clk : std_logic := '0'; function f_note return boolean is begin " +
      'report "simulation stopped @20ns by --stop-delta=5000"; return true; ' +
      "end function; constant C_NOTE : boolean := f_note;"
    ) `
    -Expected @(
      "SPI transfer width needs to be 8 bits minimum", "by --stop-delta",
      "Invalid generic check failed for an unexpected reason."
    ))
}
finally {
  if ([IO.Directory]::Exists($scratch)) {
    Remove-Item -LiteralPath $scratch -Recurse -Force
  }
}

if ($failures.Count -ne 0) {
  $failures | ForEach-Object { [Console]::Error.WriteLine($_) }
  [Console]::Error.WriteLine("$($failures.Count) runner watchdog check(s) failed.")
  exit 1
}
Write-Host "Runner watchdog tests passed."
exit 0
