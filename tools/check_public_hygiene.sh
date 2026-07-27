#!/usr/bin/env bash
# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

mode=Staged
commit_message_file=
revision_range=HEAD
all_refs=false

while (($# > 0)); do
  case "$1" in
    --mode|-Mode)
      mode=$2
      shift 2
      ;;
    --commit-message-file|-CommitMessageFile)
      commit_message_file=$2
      shift 2
      ;;
    --revision-range|-RevisionRange)
      revision_range=$2
      shift 2
      ;;
    --all-refs|-AllRefs)
      all_refs=true
      shift
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

case "${mode,,}" in
  staged)
    mode=Staged
    ;;
  commitmessage)
    mode=CommitMessage
    ;;
  history)
    mode=History
    ;;
  *)
    printf 'Invalid mode: %s\n' "$mode" >&2
    exit 2
    ;;
esac

script_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel)
excluded_content_path=tools/check_public_hygiene.ps1
excluded_shell_content_path=tools/check_public_hygiene.sh

forbidden_text_pattern='(co-authored-by|generated-by|assisted-by)[[:space:]]*:|(^|[^[:alnum:]_])(codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf)([^[:alnum:]_]|$)|(^|[^[:alnum:]_])(ai[ -](generated|assisted)|llm[ -]generated)([^[:alnum:]_]|$)|(^|[^[:alnum:]_])(bitvis|hexagon|uvvm)([^[:alnum:]_]|$)'
git_content_pattern='(co-authored-by|generated-by|assisted-by)[[:space:]]*:|codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf|ai[ -](generated|assisted)|llm[ -]generated|bitvis|hexagon|uvvm'
forbidden_email_pattern='@hexagon\.com$'
forbidden_path_patterns=(
  '(^|/)\.(codex|claude|cursor)(/|$)'
  '(^|/)(agents|claude)\.md$'
  '(^|/)copilot-instructions\.md$'
  '(^|/)[^/]*(bitvis|hexagon|uvvm)[^/]*(/|$)'
  '(^|/)spi_bfm_pkg\.vhd$'
)

failures=()

add_failure() {
  local message=$1
  local existing
  for existing in "${failures[@]-}"; do
    if [[ "$existing" == "$message" ]]; then
      return
    fi
  done
  failures+=("$message")
}

test_text() {
  local text=$1
  local location=$2
  if grep -Eiq "$forbidden_text_pattern" <<< "$text"; then
    add_failure "$location contains a forbidden attribution or tooling marker."
  fi
}

test_email() {
  local email=$1
  local location=$2
  if grep -Eiq "$forbidden_email_pattern" <<< "$email"; then
    add_failure "$location uses forbidden email address '$email'."
  fi
}

test_paths() {
  local location=$1
  shift
  local path normalized pattern
  for path in "$@"; do
    normalized=${path//\\//}
    for pattern in "${forbidden_path_patterns[@]}"; do
      if grep -Eiq "$pattern" <<< "$normalized"; then
        add_failure "$location contains forbidden path '$normalized'."
        break
      fi
    done
  done
}

test_git_content() {
  local revision=${1-}
  local cached=${2-false}
  local arguments=(grep)
  local output exit_code line

  if [[ "$cached" == true ]]; then
    arguments+=(--cached)
  fi

  arguments+=(-n -I -i -E -e "$git_content_pattern")
  if [[ -n "$revision" ]]; then
    arguments+=("$revision")
  fi
  arguments+=(
    --
    .
    ":(exclude)$excluded_content_path"
    ":(exclude)$excluded_shell_content_path"
  )

  set +e
  output=$(git -C "$repo_root" "${arguments[@]}" 2>&1)
  exit_code=$?
  set -e

  if ((exit_code == 0)); then
    while IFS= read -r line; do
      [[ -n "$line" ]] && add_failure "Forbidden marker: $line"
    done <<< "$output"
  elif ((exit_code > 1)); then
    printf 'git %s failed: %s\n' "${arguments[*]}" "$output" >&2
    exit "$exit_code"
  fi
}

test_staged_changes() {
  local paths=()
  local path whitespace exit_code line identity

  while IFS= read -r path; do
    [[ -n "$path" ]] && paths+=("$path")
  done < <(
    git -C "$repo_root" diff --cached --name-only --diff-filter=ACMR
  )

  if ((${#paths[@]} > 0)); then
    test_paths "Staged changes" "${paths[@]}"
  fi

  set +e
  whitespace=$(git -C "$repo_root" diff --cached --check 2>&1)
  exit_code=$?
  set -e
  if ((exit_code != 0)); then
    while IFS= read -r line; do
      [[ -n "$line" ]] && add_failure "Whitespace error: $line"
    done <<< "$whitespace"
  fi

  identity=$(git -C "$repo_root" var GIT_AUTHOR_IDENT)
  if [[ "$identity" =~ \<([^[:space:]\>]+)\> ]]; then
    test_email "${BASH_REMATCH[1]}" "Configured author"
  fi

  test_git_content "" true
}

test_commit_message() {
  local message
  if [[ -z "$commit_message_file" ]]; then
    printf '%s\n' \
      "--commit-message-file is required in CommitMessage mode." >&2
    exit 2
  fi

  message=$(<"$commit_message_file")
  test_text "$message" "Commit message"
}

test_history() {
  local refs=()
  local commits=()
  local paths=()
  local ref commit path short_commit author_email committer_email message

  if [[ "$all_refs" == true ]]; then
    while IFS= read -r ref; do
      [[ -n "$ref" ]] && refs+=("$ref")
    done < <(
      git -C "$repo_root" for-each-ref \
        --format='%(refname)' refs/heads refs/remotes refs/tags
    )

    if ((${#refs[@]} == 0)); then
      return
    fi

    while IFS= read -r commit; do
      [[ -n "$commit" ]] && commits+=("$commit")
    done < <(git -C "$repo_root" rev-list "${refs[@]}" | sort -u)
  else
    while IFS= read -r commit; do
      [[ -n "$commit" ]] && commits+=("$commit")
    done < <(git -C "$repo_root" rev-list "$revision_range" | sort -u)
  fi

  for commit in "${commits[@]}"; do
    short_commit=$(git -C "$repo_root" rev-parse --short=12 "$commit")
    author_email=$(git -C "$repo_root" show -s --format=%ae "$commit")
    committer_email=$(git -C "$repo_root" show -s --format=%ce "$commit")
    message=$(git -C "$repo_root" show -s --format=%B "$commit")
    paths=()

    while IFS= read -r path; do
      [[ -n "$path" ]] && paths+=("$path")
    done < <(git -C "$repo_root" ls-tree -r --name-only "$commit")

    test_email "$author_email" "Commit $short_commit author"
    test_email "$committer_email" "Commit $short_commit committer"
    test_text "$message" "Commit $short_commit message"
    if ((${#paths[@]} > 0)); then
      test_paths "Commit $short_commit" "${paths[@]}"
    fi
    test_git_content "$commit" false
  done
}

case "$mode" in
  Staged)
    test_staged_changes
    ;;
  CommitMessage)
    test_commit_message
    ;;
  History)
    test_history
    ;;
esac

if ((${#failures[@]} > 0)); then
  printf '%s\n' "Public hygiene check failed:" >&2
  for failure in "${failures[@]}"; do
    printf '  - %s\n' "$failure" >&2
  done
  exit 1
fi

printf 'Public hygiene check passed (%s).\n' "$mode"
