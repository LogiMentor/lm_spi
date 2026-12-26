# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
  [string]$Ghdl = "ghdl",
  [ValidateRange(1, 86400)]
  [int]$TimeoutSeconds = 120,
  [string]$StopTime = "1ms"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

if (-not $StopTime) {
  throw "-StopTime must not be empty."
}

$ghdlCommand = Get-Command $Ghdl -CommandType Application `
  -ErrorAction SilentlyContinue |
  Select-Object -First 1
if (-not $ghdlCommand) {
  [Console]::Error.WriteLine("GHDL command '$Ghdl' was not found.")
  exit 3
}
$ghdlPath = $ghdlCommand.Source

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$rtlPath = Join-Path $repoRoot "src\lm_spi_slave.vhd"
$testbenchPath = Join-Path $repoRoot "sim\tb_lm_spi_slave.vhd"
$invalidTestbenchPath = Join-Path $repoRoot "sim\tb_lm_spi_slave_invalid.vhd"
$masterPkgPath = Join-Path $repoRoot "src\lm_spi_master_pkg.vhd"
$masterRtlPath = Join-Path $repoRoot "src\lm_spi_master.vhd"
$masterSynthPath = Join-Path $PSScriptRoot "lm_spi_master_synth.vhd"
$masterTestbenches = @(
  "tb_lm_spi_master", "tb_lm_spi_master_invalid", "tb_lm_spi_master_slave",
  "tb_lm_spi_master_inactive", "tb_lm_spi_master_frequency"
)
$masterSimPaths = @($masterTestbenches | ForEach-Object { Join-Path $PSScriptRoot "$_.vhd" })
$sequencerRtlPaths = @(
  (Join-Path $repoRoot "src/lm_spi_seq_pkg.vhd")
  (Join-Path $repoRoot "src/lm_spi_sequencer.vhd")
  (Join-Path $repoRoot "examples/sequencer/example_program_pkg.vhd")
  (Join-Path $repoRoot "examples/sequencer/example_sequencer.vhd")
  (Join-Path $repoRoot "sim/lm_spi_sequencer_synth.vhd")
)
$sequencerTestbenches = @(
  "tb_lm_spi_sequencer"
  "tb_lm_spi_seq_bus"
  "tb_lm_spi_seq_timer"
  "tb_lm_spi_seq_invalid"
  "tb_lm_spi_seq_slave"
)
$sequencerSimPaths = @(
  (Join-Path $PSScriptRoot "spi_seq_register_model.vhd")
  $sequencerTestbenches | ForEach-Object { Join-Path $PSScriptRoot "$_.vhd" }
)
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$workRoot = Join-Path (
  $tempRoot
) ("lm_spi-ghdl-" + [guid]::NewGuid().ToString("N"))
$rtl93Work = Join-Path $workRoot "rtl-93"
$sim08Work = Join-Path $workRoot "sim-08"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$locationPushed = $false
$ghdlFailureExitCode = $null
$outputDrainTimeoutMilliseconds = 10000
$recoveryTimeoutMilliseconds = 10000
$processTerminationWaitMilliseconds = 2000

function ConvertTo-ProcessArgument {
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string]$Value
  )

  if ($Value.Length -ne 0 -and $Value -notmatch '[\s"]') {
    return $Value
  }

  $quoted = New-Object Text.StringBuilder
  [void]$quoted.Append('"')
  $backslashes = 0
  for ($index = 0; $index -lt $Value.Length; $index++) {
    $character = $Value[$index]
    if ($character -eq '\') {
      $backslashes++
    }
    elseif ($character -eq '"') {
      [void]$quoted.Append("\" * (2 * $backslashes + 1))
      [void]$quoted.Append('"')
      $backslashes = 0
    }
    else {
      [void]$quoted.Append("\" * $backslashes)
      [void]$quoted.Append($character)
      $backslashes = 0
    }
  }
  [void]$quoted.Append("\" * (2 * $backslashes))
  [void]$quoted.Append('"')
  return $quoted.ToString()
}

function Write-GhdlOutput {
  param(
    [AllowEmptyString()]
    [string]$StandardOutput,
    [AllowEmptyString()]
    [string]$StandardError
  )

  if ($StandardOutput.Length -gt 0) {
    [Console]::Out.Write($StandardOutput)
  }
  if ($StandardError.Length -gt 0) {
    [Console]::Error.Write($StandardError)
  }
}

function Get-CombinedOutput {
  param(
    [Parameter(Mandatory = $true)]
    [PSCustomObject]$Result
  )

  $text = $Result.StandardOutput
  if ($Result.StandardError.Length -gt 0) {
    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) {
      $text += "`n"
    }
    $text += $Result.StandardError
  }
  return $text
}

function Test-GhdlExecutableUnderWorkRoot {
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string]$ExecutablePath,

    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string]$OwnedWorkRoot
  )

  if ([string]::IsNullOrWhiteSpace($ExecutablePath) -or
      [string]::IsNullOrWhiteSpace($OwnedWorkRoot) -or
      -not [IO.Path]::IsPathRooted($ExecutablePath) -or
      -not [IO.Path]::IsPathRooted($OwnedWorkRoot)) {
    return $false
  }

  $comparison = [StringComparison]::Ordinal
  if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    $comparison = [StringComparison]::OrdinalIgnoreCase
  }
  try {
    $executableInputRoot = [IO.Path]::GetPathRoot($ExecutablePath)
    $ownedInputRoot = [IO.Path]::GetPathRoot($OwnedWorkRoot)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and
        ($executableInputRoot.EndsWith(":") -or
         $ownedInputRoot.EndsWith(":") -or
         $executableInputRoot -eq [IO.Path]::DirectorySeparatorChar -or
         $ownedInputRoot -eq [IO.Path]::DirectorySeparatorChar)) {
      return $false
    }
    $executable = [IO.Path]::GetFullPath($ExecutablePath)
    $rootPath = [IO.Path]::GetFullPath($OwnedWorkRoot)
    $executableRoot = [IO.Path]::GetPathRoot($executable).TrimEnd(
      [IO.Path]::DirectorySeparatorChar,
      [IO.Path]::AltDirectorySeparatorChar
    )
    $rootVolume = [IO.Path]::GetPathRoot($rootPath).TrimEnd(
      [IO.Path]::DirectorySeparatorChar,
      [IO.Path]::AltDirectorySeparatorChar
    )
    $executable = $executable.TrimEnd(
      [IO.Path]::DirectorySeparatorChar,
      [IO.Path]::AltDirectorySeparatorChar
    )
    $root = $rootPath.TrimEnd(
      [IO.Path]::DirectorySeparatorChar,
      [IO.Path]::AltDirectorySeparatorChar
    )
  }
  catch {
    return $false
  }

  if ($root.Length -eq 0 -or $executable.Length -eq 0 -or
      $root.Equals($rootVolume, $comparison) -or
      $executable.Equals($executableRoot, $comparison)) {
    return $false
  }
  return $executable.StartsWith(
    $root + [IO.Path]::DirectorySeparatorChar,
    $comparison
  )
}

function Get-GhdlOwnedProcesses {
  param(
    [Parameter(Mandatory = $true)]
    [string]$OwnedWorkRoot
  )

  $owned = New-Object 'Collections.Generic.List[Diagnostics.Process]'
  foreach ($candidate in [Diagnostics.Process]::GetProcesses()) {
    $keep = $false
    try {
      if (-not $candidate.HasExited -and
          (Test-GhdlExecutableUnderWorkRoot `
            -ExecutablePath $candidate.MainModule.FileName `
            -OwnedWorkRoot $OwnedWorkRoot)) {
        $owned.Add($candidate)
        $keep = $true
      }
    }
    catch {
      # Access denial and exit races are benign during failure cleanup.
    }
    finally {
      if (-not $keep) {
        $candidate.Dispose()
      }
    }
  }
  return $owned.ToArray()
}

function Stop-GhdlSingleProcess {
  param(
    [Parameter(Mandatory = $true)]
    [Diagnostics.Process]$Process,

    [Parameter(Mandatory = $true)]
    [string]$Description,

    [Parameter(Mandatory = $true)]
    [int]$WaitMilliseconds
  )

  try {
    if ($Process.HasExited) {
      return $null
    }
    $Process.Kill()
    if (-not $Process.WaitForExit([Math]::Max(0, $WaitMilliseconds))) {
      return "${Description} remained alive after termination was requested."
    }
  }
  catch [InvalidOperationException] {
    return $null
  }
  catch {
    try {
      if ($Process.HasExited) {
        return $null
      }
    }
    catch [InvalidOperationException] {
      return $null
    }
    catch {
      # Preserve the original error below.
    }
    return "Unable to terminate ${Description}: $($_.Exception.Message)"
  }
  return $null
}

function Stop-GhdlInvocationProcesses {
  param(
    [Parameter(Mandatory = $true)]
    [Diagnostics.Process]$LauncherProcess,

    [Parameter(Mandatory = $true)]
    [string]$OwnedWorkRoot,

    [int]$CleanupTimeoutMilliseconds = 10000,

    [int]$ProcessWaitMilliseconds = 2000
  )

  $watch = [Diagnostics.Stopwatch]::StartNew()
  $finalIssues = @()
  for ($pass = 0; $pass -lt 2; $pass++) {
    $remaining = [Math]::Max(
      0,
      $CleanupTimeoutMilliseconds - [int]$watch.ElapsedMilliseconds
    )
    $launcherIssue = Stop-GhdlSingleProcess `
      -Process $LauncherProcess `
      -Description "GHDL launcher process $($LauncherProcess.Id)" `
      -WaitMilliseconds ([Math]::Min($ProcessWaitMilliseconds, $remaining))
    $passIssues = @()
    $ownedProcesses = @(Get-GhdlOwnedProcesses `
      -OwnedWorkRoot $OwnedWorkRoot)
    foreach ($ownedProcess in $ownedProcesses) {
      try {
        $remaining = [Math]::Max(
          0,
          $CleanupTimeoutMilliseconds - [int]$watch.ElapsedMilliseconds
        )
        $issue = Stop-GhdlSingleProcess `
          -Process $ownedProcess `
          -Description "owned process $($ownedProcess.Id)" `
          -WaitMilliseconds ([Math]::Min(
            $ProcessWaitMilliseconds,
            $remaining
          ))
        if ($null -ne $issue) {
          $passIssues += $issue
        }
      }
      finally {
        $ownedProcess.Dispose()
      }
    }
    if ($pass -eq 1) {
      if ($null -ne $launcherIssue) {
        $finalIssues += $launcherIssue
      }
      $finalIssues += $passIssues
    }
    elseif ($watch.ElapsedMilliseconds -lt $CleanupTimeoutMilliseconds) {
      Start-Sleep -Milliseconds 50
    }
  }
  return @($finalIssues | Select-Object -Unique)
}

function Wait-GhdlOutputTasks {
  param(
    [Parameter(Mandatory = $true)]
    [Threading.Tasks.Task]$StandardOutputTask,

    [Parameter(Mandatory = $true)]
    [Threading.Tasks.Task]$StandardErrorTask,

    [Parameter(Mandatory = $true)]
    [int]$TimeoutMilliseconds
  )

  if ($TimeoutMilliseconds -le 0) {
    return
  }
  try {
    [void][Threading.Tasks.Task]::WaitAll(
      [Threading.Tasks.Task[]]@($StandardOutputTask, $StandardErrorTask),
      $TimeoutMilliseconds
    )
  }
  catch [AggregateException] {
    # The caller classifies terminal states without an unbounded result read.
  }
}

function Get-GhdlOutputTaskIssues {
  param(
    [Parameter(Mandatory = $true)]
    [Threading.Tasks.Task]$StandardOutputTask,

    [Parameter(Mandatory = $true)]
    [Threading.Tasks.Task]$StandardErrorTask
  )

  $issues = @()
  foreach ($entry in @(
    @{ Name = "stdout"; Task = $StandardOutputTask },
    @{ Name = "stderr"; Task = $StandardErrorTask }
  )) {
    if ($entry.Task.Status -eq [Threading.Tasks.TaskStatus]::Faulted) {
      $messages = @(
        $entry.Task.Exception.Flatten().InnerExceptions |
          ForEach-Object { $_.Message }
      )
      $issues += (
        "Redirected $($entry.Name) collection faulted: " +
        ($messages -join "; ")
      )
    }
    elseif ($entry.Task.Status -eq [Threading.Tasks.TaskStatus]::Canceled) {
      $issues += "Redirected $($entry.Name) collection was canceled."
    }
    elseif (
      $entry.Task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion
    ) {
      $issues += "Redirected $($entry.Name) collection remained incomplete."
    }
  }
  return $issues
}

function Get-GhdlCompletedOutput {
  param(
    [Parameter(Mandatory = $true)]
    [Threading.Tasks.Task[string]]$Task
  )

  if ($Task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) {
    return ""
  }
  return $Task.GetAwaiter().GetResult()
}

function Invoke-GhdlProcess {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments,
    [Parameter(Mandatory = $true)]
    [string]$Description
  )

  $startInfo = New-Object Diagnostics.ProcessStartInfo
  $startInfo.FileName = $ghdlPath
  $startInfo.WorkingDirectory = $workRoot
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true

  if ($null -ne $startInfo.PSObject.Properties["ArgumentList"]) {
    foreach ($argument in $Arguments) {
      [void]$startInfo.ArgumentList.Add($argument)
    }
  }
  else {
    $startInfo.Arguments = (
      $Arguments | ForEach-Object { ConvertTo-ProcessArgument $_ }
    ) -join " "
  }

  $launcher = New-Object Diagnostics.Process
  $launcher.StartInfo = $startInfo
  $started = $false
  $standardOutputTask = $null
  $standardErrorTask = $null
  $primaryFailure = $null
  $recoveryRequired = $false
  $cleanupIssues = @()
  $result = $null
  $timeoutMilliseconds = [int]($TimeoutSeconds * 1000)
  $watch = [Diagnostics.Stopwatch]::StartNew()

  try {
    try {
      if (-not $launcher.Start()) {
        throw "Unable to start $Description."
      }
      $started = $true
      $standardOutputTask = $launcher.StandardOutput.ReadToEndAsync()
      $standardErrorTask = $launcher.StandardError.ReadToEndAsync()
      $remaining = [Math]::Max(
        0,
        $timeoutMilliseconds - [int]$watch.ElapsedMilliseconds
      )
      if (-not $launcher.WaitForExit($remaining)) {
        $recoveryRequired = $true
        $primaryFailure = (
          "$Description exceeded the " +
          "$TimeoutSeconds-second wall-clock timeout."
        )
      }
      else {
        $remaining = [Math]::Max(
          0,
          $timeoutMilliseconds - [int]$watch.ElapsedMilliseconds
        )
        $drainWaitMilliseconds = [Math]::Min(
          $remaining,
          $outputDrainTimeoutMilliseconds
        )
        Wait-GhdlOutputTasks `
          $standardOutputTask $standardErrorTask $drainWaitMilliseconds
        $outputIssues = @(Get-GhdlOutputTaskIssues `
          $standardOutputTask $standardErrorTask)
        if ($outputIssues.Count -gt 0) {
          $recoveryRequired = $true
          $primaryFailure = (
            "$Description redirected output did not close within the " +
            "$drainWaitMilliseconds-ms bounded post-exit drain grace."
          )
        }
        else {
          $result = [PSCustomObject]@{
            ExitCode = $launcher.ExitCode
            StandardOutput = Get-GhdlCompletedOutput $standardOutputTask
            StandardError = Get-GhdlCompletedOutput $standardErrorTask
          }
        }
      }
    }
    catch {
      if ($null -eq $primaryFailure) {
        $primaryFailure = $_.Exception.Message
      }
    }

    if ($null -ne $primaryFailure) {
      if ($started) {
        if ($recoveryRequired) {
          try {
            $cleanupIssues += @(Stop-GhdlInvocationProcesses `
              -LauncherProcess $launcher `
              -OwnedWorkRoot $workRoot `
              -CleanupTimeoutMilliseconds $recoveryTimeoutMilliseconds `
              -ProcessWaitMilliseconds $processTerminationWaitMilliseconds)
          }
          catch {
            $cleanupIssues += "Process cleanup failed: $($_.Exception.Message)"
          }
        }
        else {
          $launcherIssue = Stop-GhdlSingleProcess `
            -Process $launcher `
            -Description "GHDL launcher process $($launcher.Id)" `
            -WaitMilliseconds $processTerminationWaitMilliseconds
          if ($null -ne $launcherIssue) {
            $cleanupIssues += $launcherIssue
          }
        }
      }
      if (($null -ne $standardOutputTask) -and
          ($null -ne $standardErrorTask)) {
        Wait-GhdlOutputTasks `
          $standardOutputTask `
          $standardErrorTask `
          $outputDrainTimeoutMilliseconds
        $standardOutput = Get-GhdlCompletedOutput $standardOutputTask
        $standardError = Get-GhdlCompletedOutput $standardErrorTask
        Write-GhdlOutput `
          -StandardOutput $standardOutput `
          -StandardError $standardError
        $cleanupIssues += @(Get-GhdlOutputTaskIssues `
          $standardOutputTask $standardErrorTask)
      }
      $cleanupIssues = @($cleanupIssues | Select-Object -Unique)
      if ($cleanupIssues.Count -gt 0) {
        $primaryFailure += " Cleanup/output details: " + (
          $cleanupIssues -join " "
        )
      }
      throw $primaryFailure
    }
    return $result
  }
  finally {
    $watch.Stop()
    $launcher.Dispose()
  }
}

function Invoke-GhdlChecked {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments,
    [Parameter(Mandatory = $true)]
    [string]$Description
  )

  $result = Invoke-GhdlProcess `
    -Arguments $Arguments `
    -Description $Description
  Write-GhdlOutput `
    -StandardOutput $result.StandardOutput `
    -StandardError $result.StandardError
  if ($result.ExitCode -ne 0) {
    $script:ghdlFailureExitCode = $result.ExitCode
    throw "$Description failed with exit code $($result.ExitCode)."
  }
  return $result
}

function Invoke-GhdlSynthesisChecked {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments,
    [Parameter(Mandatory = $true)]
    [string]$Description,
    [Parameter(Mandatory = $true)]
    [string]$OutputFile
  )

  $result = Invoke-GhdlProcess `
    -Arguments $Arguments `
    -Description $Description
  [IO.File]::WriteAllText(
    $OutputFile,
    $result.StandardOutput,
    $utf8NoBom
  )
  if ($result.StandardError.Length -gt 0) {
    [Console]::Error.Write($result.StandardError)
  }
  if ($result.ExitCode -ne 0) {
    if ($result.StandardOutput.Length -gt 0) {
      [Console]::Out.Write($result.StandardOutput)
    }
    $script:ghdlFailureExitCode = $result.ExitCode
    throw "$Description failed with exit code $($result.ExitCode)."
  }
}

function Invoke-GhdlWithMarker {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments,
    [Parameter(Mandatory = $true)]
    [string]$Description,
    [Parameter(Mandatory = $true)]
    [string]$Marker,
    [Parameter(Mandatory = $true)]
    [string]$OutputFile
  )

  $result = Invoke-GhdlProcess `
    -Arguments $Arguments `
    -Description $Description
  $text = Get-CombinedOutput -Result $result
  [IO.File]::WriteAllText($OutputFile, $text, $utf8NoBom)
  Write-GhdlOutput `
    -StandardOutput $result.StandardOutput `
    -StandardError $result.StandardError

  if ($result.ExitCode -ne 0) {
    $script:ghdlFailureExitCode = $result.ExitCode
    throw "$Description failed with exit code $($result.ExitCode)."
  }
  if ($text -cmatch '\(assert(ion)? (error|failure)\):|simulation stopped (@\S+ )?by --stop-(time|delta)') {
    throw "$Description ended with an assertion or simulation watchdog."
  }
  $markerCount = [regex]::Matches(
    $text,
    [regex]::Escape($Marker)
  ).Count
  if ($markerCount -ne 1) {
    throw "Expected exactly one success marker: $Marker"
  }
}

function Invoke-GhdlExpectedFailure {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments,
    [Parameter(Mandatory = $true)]
    [string]$Description,
    [Parameter(Mandatory = $true)]
    [string]$Expected,
    [Parameter(Mandatory = $true)]
    [string]$OutputFile
  )

  $result = Invoke-GhdlProcess `
    -Arguments $Arguments `
    -Description $Description
  $text = Get-CombinedOutput -Result $result
  [IO.File]::WriteAllText($OutputFile, $text, $utf8NoBom)
  Write-GhdlOutput `
    -StandardOutput $result.StandardOutput `
    -StandardError $result.StandardError

  if ($result.ExitCode -eq 0) {
    throw "Invalid generic configuration was unexpectedly accepted."
  }
  $failures = @($text -split '\r?\n' | Where-Object {
    $_ -cmatch '\(assert(ion)? (error|failure)\):'
  })
  $expectedFailures = @($failures | Where-Object {
    $_ -cmatch '\(assert(ion)? failure\):' -and $_.Contains($Expected)
  })
  if ($expectedFailures.Count -eq 0 -or $failures.Count -ne $expectedFailures.Count -or
      $text -cmatch 'simulation stopped (@\S+ )?by --stop-(time|delta)') {
    throw "Invalid generic check failed for an unexpected reason."
  }

  Write-Host "Expected failure confirmed: $Expected"
}

$runnerFailure = $null
$workspaceCleanupIssues = @()
try {
  [void](New-Item -ItemType Directory -Path $rtl93Work -Force)
  [void](New-Item -ItemType Directory -Path $sim08Work -Force)
  Push-Location $workRoot
  $locationPushed = $true

  [void](Invoke-GhdlChecked `
    -Description "GHDL version query" `
    -Arguments @("--version"))

  [void](Invoke-GhdlChecked `
    -Description "VHDL-93 RTL analysis" `
    -Arguments (@(
      "-a",
      "--std=93",
      "-Wall",
      "--warn-error",
      "--workdir=$rtl93Work",
      $rtlPath,
      $masterPkgPath,
      $masterRtlPath,
      $masterSynthPath
    ) + $sequencerRtlPaths))

  Invoke-GhdlSynthesisChecked `
    -Description "VHDL-93 synthesis" `
    -OutputFile (Join-Path $workRoot "rtl-93-synthesis.txt") `
    -Arguments @(
      "--synth",
      "--std=93",
      "--workdir=$rtl93Work",
      "lm_spi_slave"
    )

  foreach ($config in @("1 24", "2 32", "8 128", "256 128")) {
    $devices, $bits = $config.Split(" ")
    Invoke-GhdlSynthesisChecked `
      -Description "VHDL-93 master synthesis ($devices devices, $bits bits)" `
      -OutputFile (Join-Path $workRoot "master-synthesis-$devices.vhd") `
      -Arguments @(
        "--synth", "--std=93", "--workdir=$rtl93Work",
        "-gg_device_count=$devices", "-gg_max_frame_bits=$bits", "lm_spi_master_synth"
      )
  }

  Invoke-GhdlSynthesisChecked `
    -Description "VHDL-93 heterogeneous sequencer synthesis" `
    -OutputFile (Join-Path $workRoot "sequencer-example.vhd") `
    -Arguments @("--synth", "--std=93", "--workdir=$rtl93Work", "example_sequencer")

  foreach ($fixture in 0..2) {
    Invoke-GhdlSynthesisChecked `
      -Description "VHDL-93 sequencer synthesis (fixture $fixture)" `
      -OutputFile (Join-Path $workRoot "sequencer-synthesis-$fixture.vhd") `
      -Arguments @("--synth", "--std=93", "--workdir=$rtl93Work", "-gg_case=$fixture", "lm_spi_sequencer_synth")
  }

  [void](Invoke-GhdlChecked `
    -Description "VHDL-2008 simulation analysis" `
    -Arguments (@(
      "-a", "--std=08", "--workdir=$sim08Work",
      $rtlPath, $masterPkgPath, $masterRtlPath, $testbenchPath, $invalidTestbenchPath
    ) + $sequencerRtlPaths + $masterSimPaths + $sequencerSimPaths))
  [void](Invoke-GhdlChecked `
    -Description "VHDL-2008 testbench elaboration" `
    -Arguments @(
      "-e",
      "--std=08",
      "--workdir=$sim08Work",
      "tb_lm_spi_slave"
    ))
  [void](Invoke-GhdlChecked `
    -Description "VHDL-2008 invalid-generic testbench elaboration" `
    -Arguments @(
      "-e",
      "--std=08",
      "--workdir=$sim08Work",
      "tb_lm_spi_slave_invalid"
    ))

  foreach ($testbench in ($masterTestbenches + $sequencerTestbenches)) {
    [void](Invoke-GhdlChecked `
      -Description "VHDL-2008 $testbench elaboration" `
      -Arguments @("-e", "--std=08", "--workdir=$sim08Work", $testbench))
  }

  $testCases = @(
    @{ Mode = 0; MsbFirst = "true";  DataWidth = 8;  ActiveLevel = "'0'" },
    @{ Mode = 1; MsbFirst = "true";  DataWidth = 8;  ActiveLevel = "'0'" },
    @{ Mode = 2; MsbFirst = "true";  DataWidth = 16; ActiveLevel = "'0'" },
    @{ Mode = 3; MsbFirst = "true";  DataWidth = 32; ActiveLevel = "'0'" },
    @{ Mode = 0; MsbFirst = "false"; DataWidth = 8;  ActiveLevel = "'0'" },
    @{ Mode = 1; MsbFirst = "false"; DataWidth = 9;  ActiveLevel = "'0'" },
    @{ Mode = 2; MsbFirst = "false"; DataWidth = 12; ActiveLevel = "'1'" },
    @{ Mode = 3; MsbFirst = "false"; DataWidth = 16; ActiveLevel = "'1'" }
  )

  for ($index = 0; $index -lt $testCases.Count; $index++) {
    $testCase = $testCases[$index]
    Write-Host (
      "Running mode={0}, msb_first={1}, width={2}, ssel_active_level={3}" -f
        $testCase.Mode,
        $testCase.MsbFirst,
        $testCase.DataWidth,
        $testCase.ActiveLevel
    )
    $marker = (
      "PASS: mode=$($testCase.Mode), " +
      "msb_first=$($testCase.MsbFirst), " +
      "width=$($testCase.DataWidth), " +
      "ssel_active_level=$($testCase.ActiveLevel)"
    )
    Invoke-GhdlWithMarker `
      -Description "SPI simulation configuration $index" `
      -Marker $marker `
      -OutputFile (Join-Path $workRoot "simulation-$index.txt") `
      -Arguments @(
        "-r",
        "--std=08",
        "--workdir=$sim08Work",
        "tb_lm_spi_slave",
        "-gg_mode=$($testCase.Mode)",
        "-gg_msb_first=$($testCase.MsbFirst)",
        "-gg_data_width=$($testCase.DataWidth)",
        "-gg_ssel_active_level=$($testCase.ActiveLevel)",
        "--assert-level=error",
        "--stop-time=$StopTime"
      )
  }

  Invoke-GhdlExpectedFailure `
    -Description "invalid g_data_width simulation" `
    -Expected "SPI transfer width needs to be 8 bits minimum" `
    -OutputFile (Join-Path $workRoot "invalid-data-width.txt") `
    -Arguments @(
      "-r",
      "--std=08",
      "--workdir=$sim08Work",
      "tb_lm_spi_slave_invalid",
      "-gg_test_case=0",
      "--assert-level=error",
      "--stop-time=$StopTime"
    )

  Invoke-GhdlExpectedFailure `
    -Description "invalid g_cpol simulation" `
    -Expected "g_cpol must be '0' or '1'" `
    -OutputFile (Join-Path $workRoot "invalid-cpol.txt") `
    -Arguments @(
      "-r",
      "--std=08",
      "--workdir=$sim08Work",
      "tb_lm_spi_slave_invalid",
      "-gg_test_case=1",
      "--assert-level=error",
      "--stop-time=$StopTime"
    )

  Invoke-GhdlExpectedFailure `
    -Description "invalid g_cpha simulation" `
    -Expected "g_cpha must be '0' or '1'" `
    -OutputFile (Join-Path $workRoot "invalid-cpha.txt") `
    -Arguments @(
      "-r",
      "--std=08",
      "--workdir=$sim08Work",
      "tb_lm_spi_slave_invalid",
      "-gg_test_case=2",
      "--assert-level=error",
      "--stop-time=$StopTime"
    )

  Invoke-GhdlExpectedFailure `
    -Description "invalid g_ssel_active_level simulation" `
    -Expected "g_ssel_active_level must be '0' or '1'" `
    -OutputFile (Join-Path $workRoot "invalid-ssel-active-level.txt") `
    -Arguments @(
      "-r",
      "--std=08",
      "--workdir=$sim08Work",
      "tb_lm_spi_slave_invalid",
      "-gg_test_case=3",
      "--assert-level=error",
      "--stop-time=$StopTime"
    )

  foreach ($capacity in @(1, 24, 128)) {
    Invoke-GhdlWithMarker `
      -Description "SPI master simulation ($capacity bits)" `
      -Marker "PASS: SPI master pin-level contract" `
      -OutputFile (Join-Path $workRoot "master-$capacity.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_master",
        "-gg_capacity=$capacity", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

  Invoke-GhdlWithMarker `
    -Description "SPI master simulation (256 devices)" `
    -Marker "PASS: SPI master 256-device pin-level contract" `
    -OutputFile (Join-Path $workRoot "master-256-devices.txt") `
    -Arguments @(
      "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_master",
      "-gg_capacity=128", "-gg_max_devices=true", "--assert-level=error", "--stop-time=$StopTime"
    )

  foreach ($cpol in @(0, 1)) {
    Invoke-GhdlWithMarker `
      -Description "SPI master/slave integration (CPOL=$cpol)" `
      -Marker "PASS: SPI master and released slaves CPOL=$cpol" `
      -OutputFile (Join-Path $workRoot "master-slave-$cpol.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_master_slave",
        "-gg_cpol=$cpol", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

  foreach ($inactive in @(0, 1, 2, 3, 4, 5, 13, 500)) {
    Invoke-GhdlWithMarker `
      -Description "SPI master inactive timing ($inactive cycles)" `
      -Marker "PASS: SPI master inactive timing" `
      -OutputFile (Join-Path $workRoot "master-inactive-$inactive.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_master_inactive",
        "-gg_inactive=$inactive", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

  Invoke-GhdlWithMarker `
    -Description "SPI master frequency and timing boundaries" `
    -Marker "PASS: SPI master frequency and timing boundaries" `
    -OutputFile (Join-Path $workRoot "master-frequency.txt") `
    -Arguments @(
      "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_master_frequency",
      "--assert-level=error", "--stop-time=$StopTime"
    )

  $masterInvalidCases = @("EMPTY", "START", "DIRECTION", "COUNT", "CPOL", "CPHA",
    "SSEL", "FREQ", "TIMING", "FRAME", "FRAME", "FREQ", "FREQ")
  for ($testCase = 0; $testCase -lt $masterInvalidCases.Count; $testCase++) {
    Invoke-GhdlExpectedFailure `
      -Description "Invalid SPI master configuration $testCase" `
      -Expected "SPI_MASTER_CONFIG_$($masterInvalidCases[$testCase]):" `
      -OutputFile (Join-Path $workRoot "master-invalid-$testCase.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_master_invalid",
        "-gg_test_case=$testCase", "--assert-level=error", "--stop-time=$StopTime"
      )
  }
  foreach ($testCase in 0..12) {
    Invoke-GhdlWithMarker `
      -Description "SPI sequencer command $testCase" `
      -Marker "PASS: SPI sequencer command contract" `
      -OutputFile (Join-Path $workRoot "seq-cmd-$testCase.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_sequencer",
        "-gg_case=$testCase", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

  foreach ($testCase in 0..2) {
    Invoke-GhdlWithMarker `
      -Description "SPI sequencer bus $testCase" `
      -Marker "PASS: SPI sequencer physical bus contract" `
      -OutputFile (Join-Path $workRoot "seq-bus-$testCase.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_seq_bus",
        "-gg_case=$testCase", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

  Invoke-GhdlWithMarker `
    -Description "SPI sequencer with released slave" `
    -Marker "PASS: SPI sequencer with released slave" `
    -OutputFile (Join-Path $workRoot "seq-slave.txt") `
    -Arguments @(
      "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_seq_slave",
      "--assert-level=error", "--stop-time=$StopTime"
    )

  foreach ($config in @("1501 3", "3300 7", "4000 0", "337 65535", "50000000 1")) {
    $clockHz, $delayMs = $config.Split(" ")
    Invoke-GhdlWithMarker `
      -Description "SPI sequencer timer ($clockHz Hz, $delayMs ms)" `
      -Marker "PASS: SPI sequencer timer contract" `
      -OutputFile (Join-Path $workRoot "seq-timer-$clockHz-$delayMs.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_seq_timer",
        "-gg_clock_hz=$clockHz", "-gg_delay_ms=$delayMs", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

  $sequencerInvalidCases = @(
    "PROGRAM_LENGTH", "PROGRAM_LENGTH", "PROGRAM_INDEX", "PROGRAM_INDEX", "PROGRAM_LENGTH"
    "OPERAND_DEVICE", "OPERAND_FRAME", "OPERAND_FRAME", "OPERAND_TX", "OPERAND_PADDING"
    "OPERAND_RX_WIDTH", "OPERAND_RX_WIDTH", "OPERAND_RX_RANGE", "OPERAND_RX_RANGE", "OPERAND_RX_ORDER"
    "OPERAND_REG", "OPERAND_VALUE", "OPERAND_VALUE", "OPERAND_MASK", "OPERAND_MASK"
    "OPERAND_MASK", "OPERAND_POLL", "OPERAND_POLL", "OPERAND_LOOP", "PROGRAM_LOOP_BEFORE_CFG"
    "PROGRAM_LOOP_NESTED", "PROGRAM_LOOP_END", "PROGRAM_LOOP_EMPTY", "PROGRAM_LOOP_BODY", "PROGRAM_LOOP_TERMINAL"
    "PROGRAM_CFG_REPEAT", "PROGRAM_TRAILING", "CONFIG_CAPACITY", "CONFIG_CAPACITY", "CONFIG_DEVICES"
    "CONFIG_DEVICES", "CONFIG_DEVICES", "CONFIG_DEVICES", "PROGRAM_TRAILING", "PROGRAM_CFG_MISSING"
    "PROGRAM_NO_TERMINAL", "FRAME_LITERAL_LENGTH", "FRAME_LITERAL_LENGTH", "FRAME_LITERAL_BINARY", "OPERAND_RX_ORDER"
    "OPERAND_PADDING"
  )
  for ($testCase = 0; $testCase -lt $sequencerInvalidCases.Count; $testCase++) {
    Invoke-GhdlExpectedFailure `
      -Description "Invalid SPI sequencer case $testCase" `
      -Expected "SPI_SEQ_$($sequencerInvalidCases[$testCase]):" `
      -OutputFile (Join-Path $workRoot "seq-invalid-$testCase.txt") `
      -Arguments @(
        "-r", "--std=08", "--workdir=$sim08Work", "tb_lm_spi_seq_invalid",
        "-gg_case=$testCase", "--assert-level=error", "--stop-time=$StopTime"
      )
  }

}
catch {
  $runnerFailure = $_.Exception.Message
}
finally {
  if ($locationPushed) {
    try {
      Pop-Location
    }
    catch {
      $workspaceCleanupIssues += (
        "Unable to restore the previous location: $($_.Exception.Message)"
      )
    }
  }

  try {
    $resolvedWorkRoot = [IO.Path]::GetFullPath($workRoot)
    $resolvedTempRoot = [IO.Path]::GetFullPath($tempRoot)
    $tempPrefix = $resolvedTempRoot.TrimEnd(
      [IO.Path]::DirectorySeparatorChar,
      [IO.Path]::AltDirectorySeparatorChar
    ) + [IO.Path]::DirectorySeparatorChar
    $workLeaf = [IO.Path]::GetFileName($resolvedWorkRoot)
    if (-not $resolvedWorkRoot.StartsWith(
      $tempPrefix,
      [StringComparison]::OrdinalIgnoreCase
    ) -or -not $workLeaf.StartsWith(
      "lm_spi-ghdl-",
      [StringComparison]::Ordinal
    )) {
      throw "Refusing to remove an unexpected regression path."
    }
    if ([IO.Directory]::Exists($resolvedWorkRoot)) {
      Remove-Item -LiteralPath $resolvedWorkRoot -Recurse -Force
    }
  }
  catch {
    $workspaceCleanupIssues += $_.Exception.Message
  }
}

if ($null -ne $runnerFailure) {
  if ($workspaceCleanupIssues.Count -gt 0) {
    $runnerFailure += " Workspace cleanup details: " + (
      ($workspaceCleanupIssues | Select-Object -Unique) -join " "
    )
  }
  if ($null -ne $ghdlFailureExitCode) {
    [Console]::Error.WriteLine($runnerFailure)
    exit $ghdlFailureExitCode
  }
  throw $runnerFailure
}
if ($workspaceCleanupIssues.Count -gt 0) {
  throw "Workspace cleanup failed: " + (
    ($workspaceCleanupIssues | Select-Object -Unique) -join " "
  )
}

Write-Host "VHDL-93 RTL analysis and synthesis passed (slave, four master, and four sequencer configurations)."
Write-Host "VHDL-2008 passed: eight slave, 13 master, two integration, and 17 existing expected-failure simulations."
Write-Host "Sequencer passed: 22 functional and 46 expected-failure simulations."
exit 0
