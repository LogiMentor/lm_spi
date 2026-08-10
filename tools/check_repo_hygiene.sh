#!/usr/bin/env bash
# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail
shopt -s nocasematch

mode=Full
commit_message_file=
revision_range=HEAD
all_refs=false
failures=0
temp_root=

usage() {
  printf '%s\n' \
    "Usage:" \
    "  check_repo_hygiene.sh [--full|--staged|--tracked-paths]" \
    "  check_repo_hygiene.sh --commit-message-file <path>" \
    "  check_repo_hygiene.sh --history [--revision-range <range>|--all-refs]" >&2
}

while (($# > 0)); do
  case "$1" in
    --full)
      mode=Full
      shift
      ;;
    --staged)
      mode=Staged
      shift
      ;;
    --tracked-paths)
      mode=Tracked
      shift
      ;;
    --commit-message-file)
      if (($# < 2)); then
        usage
        exit 2
      fi
      mode=CommitMessage
      commit_message_file=$2
      shift 2
      ;;
    --history)
      mode=History
      shift
      ;;
    --revision-range)
      if (($# < 2)); then
        usage
        exit 2
      fi
      revision_range=$2
      shift 2
      ;;
    --all-refs)
      all_refs=true
      shift
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

script_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel)
temp_root=$(mktemp -d "${TMPDIR:-/tmp}/lm_spi-hygiene.XXXXXX")

cleanup() {
  rm -rf -- "$temp_root"
}
trap cleanup EXIT

path_pattern='(^|/)(reference|private|\.codex|\.claude|\.cursor)(/|$)|(^|/)(AGENTS|CLAUDE)\.md$|(^|/)copilot-instructions\.md$|(^|/)[^/]*(bitvis|hexagon|uvvm)[^/]*(/|$)|(^|/)spi_bfm_pkg\.vhd$|(^|/)(#[^/]+#|[^/]+~|[^/]+\.(swp|swo|tmp|temp|bak|orig|rej)|~\$[^/]+|\.DS_Store)$|\.(ghw|vcd|fst|wlf|vpd|fsdb|trn|jou|str|log|exe|o)$|(^|/)[^/]+\.shm(/|$)|(^|/)(build|dist|out|_build|work|work-ghdl[^/]*|coverage|covhtmlreport|synth|db|incremental_db|output_files|\.Xil|[^/]+\.(cache|gen|hw|ip_user_files|runs))(/|$)|(^|/)work-obj[^/]*\.cf$' # hygiene-pattern-definition
absolute_path_pattern='([[:alpha:]]:[\\/](Users|Documents and Settings)[\\/]|/(home|Users)/[^/[:space:]]+/|file:///([[:alpha:]]:|home/|Users/))' # hygiene-pattern-definition
legacy_identifier_pattern='(^|[^[:alnum:]_])ces_[[:alnum:]_]*' # hygiene-pattern-definition
legacy_organization_pattern='Campera[[:space:]]+Electronic[[:space:]]+Systems([[:space:]]+Srl)?|([[:alnum:]-]+\.)?campera-es\.com' # hygiene-pattern-definition
trailer_pattern='^[[:space:]]*(co-authored-by|generated-by|assisted-by)[[:space:]]*:' # hygiene-pattern-definition
attribution_pattern='(^|[^[:alnum:]_])((generated|created|written|authored|assisted|produced)[[:space:]]+(by|with|using)[[:space:]]+(an?[[:space:]]+)?(ai|llm|language[ -]model|chatgpt|codex|copilot|claude|gemini)|(ai|llm|language[ -]model)[ -](generated|assisted|authored))([^[:alnum:]_]|$)' # hygiene-pattern-definition
prompt_pattern='(^|[^[:alnum:]_])((system[[:space:]]+prompt|developer[[:space:]]+message|user[[:space:]]+prompt|task[[:space:]]+instructions)[[:space:]]*:|begin[[:space:]]+prompt|end[[:space:]]+prompt|my[[:space:]]+request[[:space:]]+for[[:space:]]+codex)([^[:alnum:]_]|$)' # hygiene-pattern-definition
tooling_marker_pattern='(^|[^[:alnum:]_])(codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf)([^[:alnum:]_]|$)' # hygiene-pattern-definition
legacy_tool_pattern='(^|[^[:alnum:]_])(bitvis|hexagon|uvvm)([^[:alnum:]_]|$)' # hygiene-pattern-definition
generic_content_pattern='(co-authored-by|generated-by|assisted-by)[[:space:]]*:|(generated|created|written|authored|assisted|produced)[[:space:]]+(by|with|using)[[:space:]]+(an?[[:space:]]+)?(ai|llm|language[ -]model|chatgpt|codex|copilot|claude|gemini)|(ai|llm|language[ -]model)[ -](generated|assisted|authored)|codex|chatgpt|openai|claude|anthropic|github[ -]?copilot|gemini|cursor|windsurf|(system[[:space:]]+prompt|developer[[:space:]]+message|user[[:space:]]+prompt|task[[:space:]]+instructions)[[:space:]]*:|begin[[:space:]]+prompt|end[[:space:]]+prompt|my[[:space:]]+request[[:space:]]+for[[:space:]]+codex|ces_[[:alnum:]_]*|Campera[[:space:]]+Electronic[[:space:]]+Systems|campera-es\.com|bitvis|hexagon|uvvm' # hygiene-pattern-definition
forbidden_email_pattern='@(hexagon\.com|campera-es\.com)$' # hygiene-pattern-definition

report_failure() {
  printf '[HYG] %s: %s\n' "$1" "$2" >&2
  failures=$((failures + 1))
}

check_email() {
  local email=$1
  local location=$2
  if [[ "$email" =~ $forbidden_email_pattern ]]; then
    report_failure "$location" "blocked public identity '$email'"
  fi
}

check_configured_identity() {
  local identity_name
  local identity
  local email

  for identity_name in GIT_AUTHOR_IDENT GIT_COMMITTER_IDENT; do
    if identity=$(git -C "$repo_root" var "$identity_name" 2>/dev/null); then
      email=${identity#*<}
      email=${email%%>*}
      check_email "$email" "configured $identity_name"
    fi
  done
}

is_text_path() {
  lower=${1,,}
  case "$lower" in
    *.cfg|*.conf|*.ini|*.json|*.md|*.ps1|*.sh|*.tcl|*.toml|*.txt|*.vhd|*.vhdl|*.yaml|*.yml)
      return 0
      ;;
  esac
  case "${lower##*/}" in
    .editorconfig|.gitattributes|.gitignore|commit-msg|license|notice|pre-commit)
      return 0
      ;;
  esac
  return 1
}

check_path() {
  display_path=${1//\\//}
  if [[ "$display_path" =~ $path_pattern ]]; then
    report_failure "$display_path" "blocked public path"
  fi
}

is_canonical_checker_location() {
  local normalized=${1//\\//}
  local canonical
  local historical_path
  local canonical_paths=(
    "tools/check_repo_hygiene.sh"
    "tools/check_repo_hygiene.ps1"
    "tools/check_public_hygiene.sh"
    "tools/check_public_hygiene.ps1"
  )

  for canonical in "${canonical_paths[@]}"; do
    if [ "$normalized" = "$canonical" ]; then
      return 0
    fi
  done
  if [[ "$normalized" =~ ^[0-9A-Fa-f]{40,64}:(.+)$ ]]; then
    historical_path=${BASH_REMATCH[1]}
    for canonical in "${canonical_paths[@]}"; do
      if [ "$historical_path" = "$canonical" ]; then
        return 0
      fi
    done
  fi
  return 1
}

check_restricted_line() {
  line=$1
  display_path=$2
  line_number=$3

  if is_canonical_checker_location "$display_path"; then
    return
  fi
  if [[ "$line" =~ $absolute_path_pattern ]]; then
    report_failure "$display_path:$line_number" "absolute local user path"
  fi
  if [[ "$line" =~ $legacy_identifier_pattern ]]; then
    report_failure "$display_path:$line_number" "legacy public identifier"
  fi
  if [[ "$line" =~ $legacy_organization_pattern ]]; then
    report_failure "$display_path:$line_number" "legacy organization marker"
  fi
  if [[ "$line" =~ $trailer_pattern ]]; then
    report_failure "$display_path:$line_number" "prohibited authorship trailer"
  fi
  if [[ "$line" =~ $attribution_pattern ]]; then
    report_failure "$display_path:$line_number" "prohibited attribution marker"
  fi
  if [[ "$line" =~ $prompt_pattern ]]; then
    report_failure "$display_path:$line_number" "prompt or task transcript"
  fi
  if [[ "$line" =~ $tooling_marker_pattern ]]; then
    report_failure "$display_path:$line_number" "prohibited tooling marker"
  fi
  if [[ "$line" =~ $legacy_tool_pattern ]]; then
    report_failure "$display_path:$line_number" "legacy verification marker"
  fi
}

check_text_file() {
  source_path=$1
  display_path=$2
  check_final_newline=${3:-true}
  line_number=0

  if ! iconv -f UTF-8 -t UTF-8 "$source_path" >/dev/null 2>&1; then
    report_failure "$display_path" "text is not valid UTF-8"
    return
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    line_number=$((line_number + 1))
    if [[ "$line" == *$'\r'* ]]; then
      report_failure "$display_path:$line_number" "carriage return"
      line=${line//$'\r'/}
    fi
    if [[ "$line" =~ [[:blank:]]$ ]]; then
      if [[ "$display_path" != *.md || ! "$line" =~ [^[:blank:]][[:space:]][[:space:]]$ ]]; then
        report_failure "$display_path:$line_number" "trailing whitespace"
      fi
    fi
    if [[ "$line" =~ ^(<<<<<<<|=======|\>\>\>\>\>\>\>)([[:space:]]|$) ]]; then
      report_failure "$display_path:$line_number" "merge-conflict marker"
    fi
    check_restricted_line "$line" "$display_path" "$line_number"
  done <"$source_path"

  if [[ "$check_final_newline" == true && -s "$source_path" ]]; then
    final_byte=$(tail -c 1 "$source_path" | od -An -tu1 | tr -d '[:space:]')
    if [[ "$final_byte" != "10" ]]; then
      report_failure "$display_path" "missing final newline"
    fi
  fi
}

check_generic_git_content() {
  local source=$1
  local path=$2
  local display_path=$3
  local revision=${4-}
  local output
  local exit_code
  local line
  local arguments=(grep)

  if is_canonical_checker_location "$display_path"; then
    return 0
  fi

  case "$source" in
    Working)
      arguments+=(--no-index)
      ;;
    Index)
      arguments+=(--cached)
      ;;
    Revision)
      if [[ -z "$revision" ]]; then
        printf '%s\n' \
          "Revision is required for generic historical content checks." >&2
        exit 3
      fi
      ;;
    *)
      printf 'Unknown generic content source: %s\n' "$source" >&2
      exit 3
      ;;
  esac
  arguments+=(-I -n -i -E -e "$generic_content_pattern")
  if [[ "$source" == Revision ]]; then
    arguments+=("$revision")
  fi
  arguments+=(-- "$path")

  if output=$(git -C "$repo_root" "${arguments[@]}" 2>/dev/null); then
    while IFS= read -r line; do
      [[ -n "$line" ]] && report_failure \
        "$display_path" "prohibited marker in generic text: $line"
    done <<<"$output"
  else
    exit_code=$?
    if ((exit_code > 1)); then
      printf 'Git failed while scanning generic content for %s.\n' \
        "$display_path" >&2
      exit 3
    fi
  fi
  return 0
}

check_working_path() {
  local path=$1
  local strict_text=false
  local blob_file
  local diff_status

  check_path "$path"
  if is_text_path "$path"; then
    strict_text=true
  fi
  if git -C "$repo_root" ls-files --error-unmatch -- "$path" \
    >/dev/null 2>&1; then
    if git -C "$repo_root" diff --quiet -- "$path"; then
      if [[ "$strict_text" == true ]]; then
        blob_file="$temp_root/full-blob"
        if git -C "$repo_root" show --no-textconv ":$path" >"$blob_file"; then
          check_text_file "$blob_file" "$path"
        else
          report_failure "$path" "unable to read canonical tracked content"
        fi
      else
        check_generic_git_content Index "$path" "$path"
      fi
      return
    else
      diff_status=$?
      if ((diff_status > 1)); then
        printf 'Git failed while comparing tracked content for %s.\n' \
          "$path" >&2
        exit 3
      fi
    fi
  fi
  if [[ "$strict_text" == true ]]; then
    check_text_file "$repo_root/$path" "$path"
  else
    check_generic_git_content Working "$path" "$path"
  fi
}

check_staged_path() {
  path=$1
  check_path "$path"
  if is_text_path "$path"; then
    blob_file="$temp_root/staged-blob"
    if git -C "$repo_root" show --no-textconv ":$path" >"$blob_file"; then
      check_text_file "$blob_file" "$path"
    else
      report_failure "$path" "unable to read staged content"
    fi
  else
    check_generic_git_content Index "$path" "$path"
  fi
}

check_revision_tree() {
  revision=$1
  path_list="$temp_root/history-paths"
  git -C "$repo_root" ls-tree -r -z --name-only "$revision" >"$path_list"
  while IFS= read -r -d '' path; do
    check_path "$path"
    if is_text_path "$path"; then
      blob_file="$temp_root/history-blob"
      if git -C "$repo_root" show --no-textconv "$revision:$path" >"$blob_file"; then
        check_text_file "$blob_file" "$revision:$path"
      else
        report_failure "$revision:$path" "unable to read historical content"
      fi
    else
      check_generic_git_content Revision "$path" "$revision:$path" "$revision"
    fi
  done <"$path_list"
}

collect_history_commits() {
  history_list="$temp_root/history-commits"
  if [[ "$all_refs" == true ]]; then
    refs=()
    while IFS= read -r ref; do
      [[ -n "$ref" ]] && refs+=("$ref")
    done < <(
      git -C "$repo_root" for-each-ref \
        --format='%(refname)' refs/heads refs/remotes refs/tags
    )
    if ((${#refs[@]} == 0)); then
      : >"$history_list"
    else
      git -C "$repo_root" rev-list "${refs[@]}" | sort -u >"$history_list"
    fi
  else
    git -C "$repo_root" rev-list "$revision_range" >"$history_list"
  fi
}

case "$mode" in
  Full)
    path_list="$temp_root/full-paths"
    git -C "$repo_root" ls-files --cached --others --exclude-standard -z \
      >"$path_list"
    while IFS= read -r -d '' path; do
      if [[ -f "$repo_root/$path" ]]; then
        check_working_path "$path"
      fi
    done <"$path_list"
    ;;
  Staged)
    path_list="$temp_root/staged-paths"
    git -C "$repo_root" diff --cached --name-only --diff-filter=ACMR -z \
      >"$path_list"
    while IFS= read -r -d '' path; do
      check_staged_path "$path"
    done <"$path_list"
    if ! whitespace=$(git -C "$repo_root" diff --cached --check 2>&1); then
      while IFS= read -r line; do
        [[ -n "$line" ]] && report_failure "index" "whitespace error: $line"
      done <<<"$whitespace"
    fi
    check_configured_identity
    ;;
  Tracked)
    path_list="$temp_root/tracked-paths"
    git -C "$repo_root" ls-files -z >"$path_list"
    while IFS= read -r -d '' path; do
      check_path "$path"
    done <"$path_list"
    ;;
  CommitMessage)
    if [[ ! -f "$commit_message_file" ]]; then
      printf '%s\n' "Commit-message file is required and must exist." >&2
      exit 2
    fi
    check_text_file "$commit_message_file" "$commit_message_file" false
    ;;
  History)
    collect_history_commits
    while IFS= read -r revision; do
      author_email=$(git -C "$repo_root" show -s --format=%ae "$revision")
      committer_email=$(git -C "$repo_root" show -s --format=%ce "$revision")
      check_email "$author_email" "$revision:author"
      check_email "$committer_email" "$revision:committer"
      message_file="$temp_root/history-message"
      git -C "$repo_root" show -s --format=%B "$revision" >"$message_file"
      check_text_file "$message_file" "$revision:message"
      check_revision_tree "$revision"
    done <"$history_list"
    ;;
esac

if ((failures != 0)); then
  printf 'Repository hygiene failed with %s violation(s).\n' "$failures" >&2
  exit 1
fi

printf 'Repository hygiene passed (%s mode).\n' "$mode"
