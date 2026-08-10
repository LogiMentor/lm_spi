# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
  [ValidateSet("Full", "Staged", "Tracked", "CommitMessage", "History")]
  [string]$Mode = "Full",
  [string]$CommitMessageFile,
  [string]$RevisionRange = "HEAD",
  [switch]$AllRefs
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$failures = [System.Collections.Generic.List[string]]::new()

$pathPattern = '(?i)(^|/)(reference|private|\.codex|\.claude|\.cursor)(/|$)|(^|/)(AGENTS|CLAUDE)\.md$|(^|/)copilot-instructions\.md$|(^|/)[^/]*(bitvis|hexagon|uvvm)[^/]*(/|$)|(^|/)spi_bfm_pkg\.vhd$|(^|/)(#[^/]+#|[^/]+~|[^/]+\.(swp|swo|tmp|temp|bak|orig|rej)|~\$[^/]+|\.DS_Store)$|\.(ghw|vcd|fst|wlf|vpd|fsdb|trn|jou|str|log|exe|o)$|(^|/)[^/]+\.shm(/|$)|(^|/)(build|dist|out|_build|work|work-ghdl[^/]*|coverage|covhtmlreport|synth|db|incremental_db|output_files|\.Xil|[^/]+\.(cache|gen|hw|ip_user_files|runs))(/|$)|(^|/)work-obj[^/]*\.cf$' # hygiene-pattern-definition
$absolutePathPattern = '(?i)([A-Za-z]:[\\/](Users|Documents and Settings)[\\/]|/(home|Users)/[^/\s]+/|file:///([A-Za-z]:|home/|Users/))' # hygiene-pattern-definition
$legacyIdentifierPattern = '(?i)(^|[^A-Za-z0-9_])ces_[A-Za-z0-9_]*' # hygiene-pattern-definition
$legacyOrganizationPattern = '(?i)Campera\s+Electronic\s+Systems(\s+Srl)?|([A-Za-z0-9-]+\.)?campera-es\.com' # hygiene-pattern-definition
$trailerPattern = '(?i)^\s*(co-authored-by|generated-by|assisted-by)\s*:' # hygiene-pattern-definition
$attributionPattern = '(?i)(^|[^A-Za-z0-9_])((generated|created|written|authored|assisted|produced)\s+(by|with|using)\s+(an?\s+)?(ai|llm|language[ -]model|chatgpt|codex|copilot|claude|gemini)|(ai|llm|language[ -]model)[ -](generated|assisted|authored))([^A-Za-z0-9_]|$)' # hygiene-pattern-definition
$promptPattern = '(?i)(^|[^A-Za-z0-9_])((system\s+prompt|developer\s+message|user\s+prompt|task\s+instructions)\s*:|begin\s+prompt|end\s+prompt|my\s+request\s+for\s+codex)([^A-Za-z0-9_]|$)' # hygiene-pattern-definition
$toolingMarkerPattern = '(?i)(^|[^A-Za-z0-9_])(codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf)([^A-Za-z0-9_]|$)' # hygiene-pattern-definition
$legacyToolPattern = '(?i)(^|[^A-Za-z0-9_])(bitvis|hexagon|uvvm)([^A-Za-z0-9_]|$)' # hygiene-pattern-definition
$genericContentPattern = @(
  '(co-authored-by|generated-by|assisted-by)[[:space:]]*:',
  '(generated|created|written|authored|assisted|produced)[[:space:]]+(by|with|using)[[:space:]]+(an?[[:space:]]+)?(ai|llm|language[ -]model|chatgpt|codex|copilot|claude|gemini)',
  '(ai|llm|language[ -]model)[ -](generated|assisted|authored)',
  'codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf',
  '(system[[:space:]]+prompt|developer[[:space:]]+message|user[[:space:]]+prompt|task[[:space:]]+instructions)[[:space:]]*:',
  'begin[[:space:]]+prompt|end[[:space:]]+prompt|my[[:space:]]+request[[:space:]]+for[[:space:]]+codex',
  'ces_[[:alnum:]_]*|Campera[[:space:]]+Electronic[[:space:]]+Systems|campera-es\.com',
  'bitvis|hexagon|uvvm'
) -join '|' # hygiene-pattern-definition
$forbiddenEmailPatterns = @(
  '(?i)@hexagon\.com$',
  '(?i)@campera-es\.com$'
)

function Add-Failure {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Location,
    [Parameter(Mandatory = $true)]
    [string]$Problem
  )

  $failures.Add("[HYG] ${Location}: $Problem")
}

function Test-Email {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Email,
    [Parameter(Mandatory = $true)]
    [string]$Location
  )

  foreach ($pattern in $forbiddenEmailPatterns) {
    if ($Email -match $pattern) {
      Add-Failure $Location "blocked public identity '$Email'"
      return
    }
  }
}

function Test-ConfiguredIdentity {
  foreach ($identityName in @("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT")) {
    $savedErrorActionPreference = $ErrorActionPreference
    try {
      $ErrorActionPreference = "Continue"
      $identityOutput = @(& git -C $repoRoot var $identityName 2>$null)
      $identityExitCode = $LASTEXITCODE
    }
    finally {
      $ErrorActionPreference = $savedErrorActionPreference
    }
    if ($identityExitCode -ne 0) {
      continue
    }
    $identity = $identityOutput -join ""
    if ($identity -match '<([^>]+)>') {
      Test-Email $Matches[1] "configured $identityName"
    }
  }
}

function Invoke-Git {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments
  )

  $savedErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $output = @(& git -C $repoRoot @Arguments 2>$null)
    $exitCode = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $savedErrorActionPreference
  }
  if ($exitCode -ne 0) {
    throw "Git failed: git $($Arguments -join ' ')"
  }
  return $output
}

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

function Get-GitObjectBytes {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ObjectSpec
  )

  $gitCommand = Get-Command git -CommandType Application -ErrorAction Stop |
    Select-Object -First 1
  $arguments = @("-C", $repoRoot, "show", "--no-textconv", $ObjectSpec)
  $startInfo = New-Object Diagnostics.ProcessStartInfo
  $startInfo.FileName = $gitCommand.Source
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true

  if ($null -ne $startInfo.PSObject.Properties["ArgumentList"]) {
    foreach ($argument in $arguments) {
      [void]$startInfo.ArgumentList.Add($argument)
    }
  }
  else {
    $startInfo.Arguments = (
      $arguments | ForEach-Object { ConvertTo-ProcessArgument $_ }
    ) -join " "
  }

  $process = New-Object Diagnostics.Process
  $memory = New-Object IO.MemoryStream
  try {
    $process.StartInfo = $startInfo
    if (-not $process.Start()) {
      throw "Unable to start Git while reading object '$ObjectSpec'."
    }
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.StandardOutput.BaseStream.CopyTo($memory)
    $process.WaitForExit()
    $stderr = $stderrTask.GetAwaiter().GetResult().Trim()
    if ($process.ExitCode -ne 0) {
      if (-not $stderr) {
        $stderr = "no error output"
      }
      throw (
        "Git failed with exit code $($process.ExitCode) while reading " +
        "object '$ObjectSpec': $stderr"
      )
    }
    [pscustomobject]@{
      Bytes = [byte[]]$memory.ToArray()
    }
  }
  finally {
    $memory.Dispose()
    $process.Dispose()
  }
}

function Test-TextPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
  if (@(
    ".cfg", ".conf", ".ini", ".json", ".md", ".ps1", ".sh", ".tcl",
    ".toml", ".txt", ".vhd", ".vhdl", ".yaml", ".yml"
  ) -contains $extension) {
    return $true
  }

  return @(
    ".editorconfig", ".gitattributes", ".gitignore", "commit-msg",
    "license", "notice", "pre-commit"
  ) -contains [IO.Path]::GetFileName($Path).ToLowerInvariant()
}

function Test-PathPolicy {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $normalized = $Path.Replace("\", "/")
  if ($normalized -match $pathPattern) {
    Add-Failure $normalized "blocked public path"
  }
}

function Test-CanonicalCheckerLocation {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Location
  )

  $canonicalPaths = @(
    "tools/check_repo_hygiene.sh",
    "tools/check_repo_hygiene.ps1",
    "tools/check_public_hygiene.sh",
    "tools/check_public_hygiene.ps1"
  )
  $normalized = $Location.Replace("\", "/")
  if ($canonicalPaths -ccontains $normalized) {
    return $true
  }
  if ($normalized -match '^[0-9A-Fa-f]{40,64}:(.+)$') {
    return $canonicalPaths -ccontains $Matches[1]
  }
  return $false
}

function Test-Text {
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string]$Text,
    [Parameter(Mandatory = $true)]
    [string]$Location,
    [bool]$CheckFinalNewline = $true
  )

  if ($Text.Contains("`r")) {
    Add-Failure $Location "carriage return"
  }
  if ($CheckFinalNewline -and $Text.Length -gt 0 -and
      -not $Text.EndsWith("`n")) {
    Add-Failure $Location "missing final newline"
  }

  $lines = $Text.Split([char]"`n")
  for ($index = 0; $index -lt $lines.Count; $index++) {
    $line = $lines[$index]
    $lineLocation = "${Location}:$($index + 1)"
    if ($line -match "[`t ]$") {
      $markdownBreak = $Location.EndsWith(
        ".md",
        [StringComparison]::OrdinalIgnoreCase
      ) -and $line -match "\S {2}$"
      if (-not $markdownBreak) {
        Add-Failure $lineLocation "trailing whitespace"
      }
    }
    if ($line -match '^(<<<<<<<|=======|>>>>>>>)(\s|$)') {
      Add-Failure $lineLocation "merge-conflict marker"
    }
    if (Test-CanonicalCheckerLocation $Location) {
      continue
    }
    if ($line -match $absolutePathPattern) {
      Add-Failure $lineLocation "absolute local user path"
    }
    if ($line -match $legacyIdentifierPattern) {
      Add-Failure $lineLocation "legacy public identifier"
    }
    if ($line -match $legacyOrganizationPattern) {
      Add-Failure $lineLocation "legacy organization marker"
    }
    if ($line -match $trailerPattern) {
      Add-Failure $lineLocation "prohibited authorship trailer"
    }
    if ($line -match $attributionPattern) {
      Add-Failure $lineLocation "prohibited attribution marker"
    }
    if ($line -match $promptPattern) {
      Add-Failure $lineLocation "prompt or task transcript"
    }
    if ($line -match $toolingMarkerPattern) {
      Add-Failure $lineLocation "prohibited tooling marker"
    }
    if ($line -match $legacyToolPattern) {
      Add-Failure $lineLocation "legacy verification marker"
    }
  }
}

function Test-TextBytes {
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyCollection()]
    [byte[]]$Bytes,
    [Parameter(Mandatory = $true)]
    [string]$Location,
    [bool]$CheckFinalNewline = $true
  )

  if ([Array]::IndexOf($Bytes, [byte]0) -ge 0) {
    Add-Failure $Location "text contains a NUL byte"
    return
  }

  try {
    $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
    $text = $strictUtf8.GetString($Bytes)
  }
  catch {
    Add-Failure $Location "unable to read valid UTF-8 text"
    return
  }

  if ($CheckFinalNewline -and $Bytes.Length -gt 0 -and
      $Bytes[$Bytes.Length - 1] -ne [byte]10) {
    Add-Failure $Location "missing final newline"
  }
  Test-Text $text $Location $false
}

function Test-GenericGitContent {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Working", "Index", "Revision")]
    [string]$Source,
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    [string]$Location,
    [string]$Revision
  )

  if (Test-CanonicalCheckerLocation $Location) {
    return
  }

  $arguments = @("grep")
  switch ($Source) {
    "Working" { $arguments += "--no-index" }
    "Index" { $arguments += "--cached" }
    "Revision" {
      if (-not $Revision) {
        throw "Revision is required for generic historical content checks."
      }
    }
  }
  $arguments += @("-I", "-n", "-i", "-E", "-e", $genericContentPattern)
  if ($Source -eq "Revision") {
    $arguments += $Revision
  }
  $arguments += @("--", $Path)

  $savedErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $grepMatches = @(& git -C $repoRoot @arguments 2>$null)
    $grepExitCode = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $savedErrorActionPreference
  }

  if ($grepExitCode -eq 0) {
    foreach ($grepMatch in $grepMatches) {
      Add-Failure $Location "prohibited marker in generic text: $grepMatch"
    }
  }
  elseif ($grepExitCode -gt 1) {
    throw "Git failed while scanning generic content for '$Location'."
  }
}

function Test-FullFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  Test-PathPolicy $Path
  $strictText = Test-TextPath $Path

  $savedErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    & git -C $repoRoot ls-files --error-unmatch -- $Path *> $null
    $trackedExitCode = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $savedErrorActionPreference
  }
  if ($trackedExitCode -eq 0) {
    & git -C $repoRoot diff --quiet -- $Path
    $diffExitCode = $LASTEXITCODE
    if ($diffExitCode -eq 0) {
      if ($strictText) {
        $blob = Get-GitObjectBytes ":$Path"
        Test-TextBytes $blob.Bytes $Path
      }
      else {
        Test-GenericGitContent "Index" $Path $Path
      }
      return
    }
    if ($diffExitCode -gt 1) {
      throw "Git failed while comparing tracked content for '$Path'."
    }
  }
  elseif ($trackedExitCode -gt 1) {
    throw "Git failed while classifying tracked content for '$Path'."
  }

  if ($strictText) {
    $fullPath = Join-Path $repoRoot $Path
    try {
      $bytes = [IO.File]::ReadAllBytes($fullPath)
    }
    catch {
      Add-Failure $Path "unable to read file bytes"
      return
    }
    Test-TextBytes $bytes $Path
  }
  else {
    Test-GenericGitContent "Working" $Path $Path
  }
}

function Test-GitFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Revision,
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    [string]$Location
  )

  Test-PathPolicy $Path
  if (-not (Test-TextPath $Path)) {
    if ($Revision -eq ":") {
      Test-GenericGitContent "Index" $Path $Location
    }
    else {
      Test-GenericGitContent "Revision" $Path $Location $Revision
    }
    return
  }
  if ($Revision -eq ":") {
    $objectSpec = ":$Path"
  }
  else {
    $objectSpec = "${Revision}:$Path"
  }
  $blob = Get-GitObjectBytes $objectSpec
  Test-TextBytes $blob.Bytes $Location
}

function Get-HistoryCommits {
  if (-not $AllRefs) {
    return @(Invoke-Git @("rev-list", $RevisionRange))
  }

  $refs = @(Invoke-Git @(
    "for-each-ref",
    "--format=%(refname)",
    "refs/heads",
    "refs/remotes",
    "refs/tags"
  ))
  if ($refs.Count -eq 0) {
    return @()
  }
  return @(Invoke-Git (@("rev-list") + $refs) | Sort-Object -Unique)
}

Push-Location $repoRoot
try {
  switch ($Mode) {
    "Full" {
      $paths = @(
        Invoke-Git @("ls-files", "--cached", "--others", "--exclude-standard")
      ) | Sort-Object -Unique
      foreach ($path in $paths) {
        if (Test-Path -LiteralPath (Join-Path $repoRoot "$path") -PathType Leaf) {
          Test-FullFile "$path"
        }
      }
    }
    "Staged" {
      $paths = @(Invoke-Git @(
        "diff", "--cached", "--name-only", "--diff-filter=ACMR"
      ))
      foreach ($path in $paths) {
        Test-GitFile ":" "$path" "$path"
      }
      $savedErrorActionPreference = $ErrorActionPreference
      try {
        $ErrorActionPreference = "Continue"
        $whitespace = @(& git -C $repoRoot diff --cached --check 2>&1)
        $whitespaceExitCode = $LASTEXITCODE
      }
      finally {
        $ErrorActionPreference = $savedErrorActionPreference
      }
      if ($whitespaceExitCode -ne 0) {
        foreach ($line in $whitespace) {
          Add-Failure "index" "whitespace error: $line"
        }
      }
      Test-ConfiguredIdentity
    }
    "Tracked" {
      foreach ($path in @(Invoke-Git @("ls-files"))) {
        Test-PathPolicy "$path"
      }
    }
    "CommitMessage" {
      if (-not $CommitMessageFile -or
          -not (Test-Path -LiteralPath $CommitMessageFile -PathType Leaf)) {
        throw "-CommitMessageFile is required in CommitMessage mode."
      }
      $message = [IO.File]::ReadAllText(
        [IO.Path]::GetFullPath($CommitMessageFile)
      )
      Test-Text $message $CommitMessageFile $false
    }
    "History" {
      foreach ($commit in @(Get-HistoryCommits)) {
        $authorEmail = (Invoke-Git @(
          "show", "-s", "--format=%ae", $commit
        )) -join ""
        $committerEmail = (Invoke-Git @(
          "show", "-s", "--format=%ce", $commit
        )) -join ""
        Test-Email $authorEmail "${commit}:author"
        Test-Email $committerEmail "${commit}:committer"
        $message = (Invoke-Git @(
          "show", "-s", "--format=%B", $commit
        )) -join "`n"
        Test-Text $message "${commit}:message" $false
        foreach ($path in @(Invoke-Git @(
          "ls-tree", "-r", "--name-only", $commit
        ))) {
          Test-GitFile $commit "$path" "${commit}:$path"
        }
      }
    }
  }
}
finally {
  Pop-Location
}

if ($failures.Count -ne 0) {
  $failures | ForEach-Object { [Console]::Error.WriteLine($_) }
  [Console]::Error.WriteLine(
    "Repository hygiene failed with $($failures.Count) violation(s)."
  )
  exit 1
}

Write-Host "Repository hygiene passed ($Mode mode)."
exit 0
