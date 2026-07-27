# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
  [ValidateSet("Staged", "CommitMessage", "History")]
  [string]$Mode = "Staged",

  [string]$CommitMessageFile,

  [string]$RevisionRange = "HEAD",

  [switch]$AllRefs
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

$repoRoot = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.Generic.List[string]

$forbiddenTextPatterns = @(
  "(?i)(co-authored-by|generated-by|assisted-by)\s*:",
  "(?i)\b(codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf)\b",
  "(?i)\b(ai[ -](generated|assisted)|llm[ -]generated)\b",
  "(?i)\b(bitvis|hexagon|uvvm)\b"
)

$gitContentPattern = @(
  "(co-authored-by|generated-by|assisted-by)[[:space:]]*:",
  "codex|chatgpt|openai|claude|anthropic|github[ -]?copilot",
  "gemini|cursor|windsurf|ai[ -](generated|assisted)|llm[ -]generated",
  "bitvis|hexagon|uvvm"
) -join "|"

$forbiddenPathPatterns = @(
  "(?i)(^|/)\.(codex|claude|cursor)(/|$)",
  "(?i)(^|/)(agents|claude)\.md$",
  "(?i)(^|/)copilot-instructions\.md$",
  "(?i)(^|/)[^/]*(bitvis|hexagon|uvvm)[^/]*(/|$)",
  "(?i)(^|/)spi_bfm_pkg\.vhd$"
)

$forbiddenEmailPatterns = @(
  "(?i)@hexagon\.com$"
)

$excludedContentPaths = @(
  "tools/check_public_hygiene.ps1",
  "tools/check_public_hygiene.sh"
)

function Invoke-Git {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments
  )

  $output = & git -C $repoRoot @Arguments 2>&1
  if ($LASTEXITCODE -ne 0) {
    throw "git $($Arguments -join ' ') failed: $($output -join [Environment]::NewLine)"
  }

  return @($output | ForEach-Object { "$_" })
}

function Add-Failure {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Message
  )

  if (-not $failures.Contains($Message)) {
    $failures.Add($Message)
  }
}

function Test-Text {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Text,

    [Parameter(Mandatory = $true)]
    [string]$Location
  )

  foreach ($pattern in $forbiddenTextPatterns) {
    if ($Text -match $pattern) {
      Add-Failure "$Location contains a forbidden attribution or tooling marker."
      return
    }
  }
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
      Add-Failure "$Location uses forbidden email address '$Email'."
      return
    }
  }
}

function Test-Paths {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Paths,

    [Parameter(Mandatory = $true)]
    [string]$Location
  )

  foreach ($path in $Paths) {
    $normalizedPath = $path.Replace("\", "/")
    foreach ($pattern in $forbiddenPathPatterns) {
      if ($normalizedPath -match $pattern) {
        Add-Failure "$Location contains forbidden path '$normalizedPath'."
        break
      }
    }
  }
}

function Test-GitContent {
  param(
    [string]$Revision,
    [switch]$Cached
  )

  $arguments = @("grep")
  if ($Cached) {
    $arguments += "--cached"
  }

  $arguments += @(
    "-n",
    "-I",
    "-i",
    "-E",
    "-e",
    $gitContentPattern
  )

  if ($Revision) {
    $arguments += $Revision
  }

  $arguments += @("--", ".")
  foreach ($excludedContentPath in $excludedContentPaths) {
    $arguments += ":(exclude)$excludedContentPath"
  }

  $output = & git -C $repoRoot @arguments 2>&1
  $exitCode = $LASTEXITCODE

  if ($exitCode -eq 0) {
    foreach ($line in $output) {
      Add-Failure "Forbidden marker: $line"
    }
  } elseif ($exitCode -gt 1) {
    throw "git $($arguments -join ' ') failed: $($output -join [Environment]::NewLine)"
  }
}

function Test-StagedChanges {
  $paths = @(Invoke-Git @("diff", "--cached", "--name-only", "--diff-filter=ACMR"))
  if ($paths.Count -gt 0) {
    Test-Paths -Paths $paths -Location "Staged changes"
  }

  $whitespace = & git -C $repoRoot diff --cached --check 2>&1
  if ($LASTEXITCODE -ne 0) {
    foreach ($line in $whitespace) {
      Add-Failure "Whitespace error: $line"
    }
  }

  $identity = (Invoke-Git @("var", "GIT_AUTHOR_IDENT")) -join ""
  if ($identity -match "<([^>]+)>") {
    Test-Email -Email $Matches[1] -Location "Configured author"
  }

  Test-GitContent -Cached
}

function Test-CommitMessage {
  if (-not $CommitMessageFile) {
    throw "-CommitMessageFile is required in CommitMessage mode."
  }

  $message = Get-Content -LiteralPath $CommitMessageFile -Raw
  Test-Text -Text $message -Location "Commit message"
}

function Get-HistoryCommits {
  if ($AllRefs) {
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

    return Invoke-Git (@("rev-list") + $refs)
  }

  return Invoke-Git @("rev-list", $RevisionRange)
}

function Test-History {
  $commits = @(Get-HistoryCommits | Sort-Object -Unique)

  foreach ($commit in $commits) {
    $shortCommit = (Invoke-Git @("rev-parse", "--short=12", $commit)) -join ""
    $authorEmail = (Invoke-Git @("show", "-s", "--format=%ae", $commit)) -join ""
    $committerEmail = (Invoke-Git @("show", "-s", "--format=%ce", $commit)) -join ""
    $message = (Invoke-Git @("show", "-s", "--format=%B", $commit)) -join "`n"
    $paths = Invoke-Git @("ls-tree", "-r", "--name-only", $commit)

    Test-Email -Email $authorEmail -Location "Commit $shortCommit author"
    Test-Email -Email $committerEmail -Location "Commit $shortCommit committer"
    Test-Text -Text $message -Location "Commit $shortCommit message"
    Test-Paths -Paths $paths -Location "Commit $shortCommit"
    Test-GitContent -Revision $commit
  }
}

Push-Location $repoRoot
try {
  switch ($Mode) {
    "Staged" {
      Test-StagedChanges
    }
    "CommitMessage" {
      Test-CommitMessage
    }
    "History" {
      Test-History
    }
  }
} finally {
  Pop-Location
}

if ($failures.Count -gt 0) {
  Write-Host "Public hygiene check failed:" -ForegroundColor Red
  foreach ($failure in $failures) {
    Write-Host "  - $failure" -ForegroundColor Red
  }
  exit 1
}

Write-Host "Public hygiene check passed ($Mode)."
exit 0
