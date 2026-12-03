#!/bin/bash
# tools/validate.sh — structural completeness gate for saita-kun-planner.
#
# This is the build-time contract checker (the Ralph harness gate). It does NOT
# judge prose quality — only that the deliverable's structure is complete and
# self-consistent: required files exist, slash commands are well-formed, the
# manual references every command, templates referenced by commands exist, the
# 行政書士法 guardrail is present where required, and there are no broken
# internal links or leftover placeholders in shipped files.
#
# Each wave EXTENDS this with its own assertions. Exit 0 = all green.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PASS=0
FAIL=0
FAILED=()

ok()   { PASS=$((PASS+1)); }
bad()  { FAIL=$((FAIL+1)); FAILED+=("$1"); echo "FAIL: $1"; }

# check_file <path> [<min_bytes>] — file exists and is at least min_bytes (default 1)
check_file() {
  local f="$1" min="${2:-1}"
  if [ ! -f "$f" ]; then bad "missing file: $f"; return 1; fi
  local sz; sz=$(wc -c < "$f" | tr -d ' ')
  if [ "$sz" -lt "$min" ]; then bad "file too small (<${min}B): $f"; return 1; fi
  ok; return 0
}

# check_contains <path> <substring> <label>
check_contains() {
  local f="$1" needle="$2" label="$3"
  if [ ! -f "$f" ]; then bad "contains-check on missing file: $f ($label)"; return 1; fi
  if ! grep -qF -- "$needle" "$f"; then bad "$f missing expected content: $label"; return 1; fi
  ok; return 0
}

# check_in_order <path> <label> <substring>... — substrings appear in the given order
check_in_order() {
  local f="$1" label="$2"
  shift 2
  if [ ! -f "$f" ]; then bad "order-check on missing file: $f ($label)"; return 1; fi
  if python3 - "$f" "$@" <<'PY' >/dev/null 2>&1; then
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
needles = sys.argv[2:]
text = path.read_text(encoding="utf-8")
pos = 0
for needle in needles:
    found = text.find(needle, pos)
    if found < 0:
        raise SystemExit(1)
    pos = found + len(needle)
PY
    ok
    return 0
  fi
  bad "$f order mismatch: $label"
  return 1
}

# check_json <path> — JSON file parses with python3 stdlib
check_json() {
  local f="$1"
  if [ ! -f "$f" ]; then bad "json-check on missing file: $f"; return 1; fi
  if ! python3 -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$f" >/dev/null 2>&1; then
    bad "invalid JSON: $f"; return 1
  fi
  ok; return 0
}

# check_spec_confirmation_binding <spec> <confirmation> — confirmation pins spec bytes
check_spec_confirmation_binding() {
  local spec="$1" confirmation="$2"
  if [ ! -f "$spec" ] || [ ! -f "$confirmation" ]; then
    bad "sha binding check on missing file: $spec / $confirmation"; return 1
  fi
  if ! python3 -c 'import hashlib, json, sys; spec, confirmation = sys.argv[1:3]; actual = hashlib.sha256(open(spec, "rb").read()).hexdigest(); expected = json.load(open(confirmation, encoding="utf-8")).get("spec_sha256"); raise SystemExit(0 if expected == actual else 1)' "$spec" "$confirmation" >/dev/null 2>&1; then
    bad "confirmation spec_sha256 mismatch: $confirmation -> $spec"; return 1
  fi
  ok; return 0
}

# no_placeholder <path> — shipped files must not contain TODO/FIXME/XXX/lorem
no_placeholder() {
  local f="$1"
  [ -f "$f" ] || return 0
  if grep -qiE 'TODO|FIXME|\bXXX\b|\bT''BD\b|lorem ipsum|<placeholder>' "$f"; then
    bad "placeholder marker left in shipped file: $f"; return 1
  fi
  ok; return 0
}

# check_relative_links <path> — every ](relative/path) target must exist
check_relative_links() {
  local f="$1"
  [ -f "$f" ] || return 0
  local missing=0 target
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    case "$target" in http*|\#*|mailto:*) continue ;; esac
    target="${target%%#*}"
    [ -n "$target" ] || continue
    if [ ! -e "$(dirname "$f")/$target" ]; then
      bad "broken link in $f -> $target"; missing=1
    fi
  done < <(grep -oE '\]\(([^)]+)\)' "$f" 2>/dev/null | sed -E 's/^\]\(//; s/\)$//')
  [ "$missing" = "0" ] && ok
}

# ---- baseline structure (extended by later waves) --------------------------
check_file "README.md" 1
check_file "CLAUDE.md" 1
check_file ".gitignore" 1
[ -d ".claude/commands" ] && ok || bad "missing dir: .claude/commands"
[ -d "docs" ] && ok || bad "missing dir: docs"
[ -d "templates" ] && ok || bad "missing dir: templates"

# ---- WAVE EXTENSION POINT --------------------------------------------------
# Later waves append their assertions below this line.

# Wave: journey draft terminology and finalize failure formatting.
check_contains "templates/journey/base-flow.json" '"label": "計画書の叩き台を作る"' "journey drafting label uses tatakidai"
check_contains "templates/journey/base-flow.json" '"label": "叩き台を点検して直す"' "journey review label uses tatakidai"
check_contains "tools/test-check-finalize.sh" 'self.assertNotIn(": :", result.stdout)' "finalize failures reject doubled separators"

# Wave: canonical boundary rule is shipped with the core.
check_file "templates/pack/boundary-rule.txt" 1
no_placeholder "templates/pack/boundary-rule.txt"

# Wave: P-127b run each regression suite at most once in either validation mode.
# Accept a path so the same checker can inspect mutation fixtures.
check_suite_duplicates() {
  local duplicate_output
  if duplicate_output="$(python3 - "$1" <<'PY'
import collections
import pathlib
import re
import sys

text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
patterns = (
    r"^\s*(?:if|elif)\s+bash\s+tools/test-([\w-]+)\.sh\b",
    r"\$\(bash\s+tools/test-([\w-]+)\.sh\b",
)
counts = collections.Counter(
    name for pattern in patterns for name in re.findall(pattern, text, re.MULTILINE)
)
for name, count in sorted(counts.items()):
    if count > 1:
        print("validate.sh runs tools/test-{}.sh more than once".format(name))
sys.exit(1 if any(count > 1 for count in counts.values()) else 0)
PY
)"; then
    ok
  else
    bad "${duplicate_output:-validate.sh suite duplication check failed}"
  fi
}
check_suite_duplicates "tools/validate.sh"

# Wave: P-129 document-relative Markdown links
# Isolate the fixture root, expected failures, counters, and diagnostics.
relative_link_fixture() (
  local scenario="$1" fixture_root output status
  fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/relative-links.XXXXXX")" || exit 1
  trap 'rm -rf "$fixture_root"' EXIT
  ROOT="$fixture_root"
  cd "$ROOT" || exit 1
  mkdir docs || exit 1
  printf '# Section\n' > README.md || exit 1
  case "$scenario" in
    relative_link_rejects_root_fallback)
      printf '[root only](README.md)\n' > docs/x.md || exit 1
      ;;
    relative_link_accepts_parent_path)
      printf '[parent](../README.md)\n[section](../README.md#section)\n' > docs/x.md || exit 1
      ;;
    relative_link_external_and_fragment)
      printf '[https](https://example.invalid/a)\n[http](http://example.invalid/b)\n[mail](mailto:test@example.invalid)\n[anchor](#section)\n' > docs/x.md || exit 1
      ;;
    *) exit 1 ;;
  esac
  output="$(check_relative_links docs/x.md 2>&1)"
  status=$?
  if [ "$scenario" = relative_link_rejects_root_fallback ]; then
    [ "$status" -ne 0 ] &&
      [ "$output" = 'FAIL: broken link in docs/x.md -> README.md' ]
  else
    [ "$status" -eq 0 ] && [ -z "$output" ]
  fi
)
for relative_link_case in \
  relative_link_rejects_root_fallback \
  relative_link_accepts_parent_path \
  relative_link_external_and_fragment; do
  if relative_link_fixture "$relative_link_case"; then
    ok
  else
    bad "$relative_link_case"
  fi
done
# Wave: P-71 public release plan stays internal and outside the core manifest.
if python3 - <<'PY'
import json
import pathlib
import sys

sys.path.insert(0, "tools/lib")
from check_forbidden_phrases import load_export_excluded_paths

plan = "docs/design/public-release-plan.md"
excluded = load_export_excluded_paths(pathlib.Path("."))
manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
if plan not in excluded or plan in manifest["core_paths"]:
    raise SystemExit("public_release_plan_retired: exclusion/manifest mismatch")
PY
then
  ok
else
  bad "public_release_plan_retired: exclusion/manifest mismatch"
fi

# Wave: tane04-section-definition-uniqueness
for checker in spec drafts; do
  check_contains "tools/lib/check_${checker}.py" "duplicate section_id:" "check-${checker} reports duplicate section definitions"
  check_contains "tools/test-check-${checker}.sh" "test_tane04_duplicate_section_definition" "check-${checker} test covers duplicate section definitions"
  check_contains "tools/test-check-${checker}.sh" "test_tane04_section_scope" "check-${checker} test allows section IDs in different deliverables"
done
check_contains "tools/test-check-drafts.sh" "test_tane04_preserve_first_definition" "check-drafts test preserves the first section definition"

# Wave: a15-checker-false-negatives
check_contains "tools/lib/check_drafts.py" "duplicate draft for" "check-drafts reports duplicate draft keys"
check_contains "tools/test-check-drafts.sh" "drafts-duplicate" "check-drafts test covers duplicate drafts"
for fixture_file in \
  tools/fixtures/drafts/drafts-duplicate/section-1.md \
  tools/fixtures/drafts/drafts-duplicate/section-1-duplicate.md; do
  check_file "$fixture_file" 1
  no_placeholder "$fixture_file"
done

duplicate_output=$(bash tools/check-drafts.sh tools/fixtures/spec/good-spec.json tools/fixtures/drafts/drafts-duplicate 2>&1)
duplicate_status=$?
if [ "$duplicate_status" -ne 0 ] &&
   printf '%s\n' "$duplicate_output" | grep -qF -- "FAIL: duplicate draft for deliverable-1/section-1" &&
   printf '%s\n' "$duplicate_output" | grep -qF -- "tools/fixtures/drafts/drafts-duplicate/section-1.md" &&
   printf '%s\n' "$duplicate_output" | grep -qF -- "tools/fixtures/drafts/drafts-duplicate/section-1-duplicate.md"; then
  ok
else
  bad "duplicate draft fixture must fail with both paths"
fi

check_contains "tools/lib/check_spec.py" "check_application_deadline_freshness" "check-spec checks application deadline freshness"
check_contains "tools/test-check-spec.sh" "stale-deadline" "check-spec test covers stale deadline warning"
for json_file in \
  tools/fixtures/spec/stale-deadline.json \
  tools/fixtures/spec/stale-deadline.confirmation.json; do
  check_file "$json_file" 1
  check_json "$json_file"
  no_placeholder "$json_file"
done

# Fixed --now values make deadline checks deterministic past 2026. This is a
# determinism fix, not a relaxation of the freshness assertion.
stale_deadline_output=$(
  bash tools/check-spec.sh \
    tools/fixtures/spec/stale-deadline.json \
    --now 2026-07-17T12:00:00+09:00 \
    2>&1
)
stale_deadline_status=$?
if [ "$stale_deadline_status" -eq 0 ] &&
   printf '%s\n' "$stale_deadline_output" | grep -qF -- "WARN: application deadline 2020-01-01 has passed; 公募回が更新されていないか公式サイトで確認してください"; then
  ok
else
  bad "stale deadline fixture must warn without failing"
fi

good_spec_output=$(
  bash tools/check-spec.sh \
    tools/fixtures/spec/good-spec.json \
    --now 2026-12-30T12:00:00+09:00 \
    2>&1
)
good_spec_status=$?
if [ "$good_spec_status" -eq 0 ] &&
   ! printf '%s\n' "$good_spec_output" | grep -qF -- "application deadline"; then
  ok
else
  bad "future application deadline fixture must not warn"
fi

check_contains "tools/lib/predicate.py" "comparison_category" "predicate evaluator guards eq/ne by type category"
check_contains "tools/lib/predicate.py" "not isinstance(expected, list)" "predicate evaluator treats non-list in as unknown"
check_contains "tools/test-check-spec.sh" "emp-eq-25" "predicate test covers eq type mismatch"
check_contains "tools/test-check-spec.sh" "industry-in-string" "predicate test covers in string mismatch"
for json_file in \
  tools/fixtures/spec/predicate-type-mismatch.json \
  tools/fixtures/profiles/type-mismatch-string-emp.json \
  tools/fixtures/profiles/type-mismatch-bool-flag.json; do
  check_file "$json_file" 1
  check_json "$json_file"
  no_placeholder "$json_file"
done

check_predicate_unknown() {
  local rule_id="$1" profile="$2" output
  output=$(python3 tools/lib/predicate.py tools/fixtures/spec/predicate-type-mismatch.json "$rule_id" "$profile" 2>&1)
  if [ "$output" = "unknown" ]; then
    ok
  else
    bad "predicate type mismatch must be unknown: $rule_id with $profile -> $output"
  fi
}

check_predicate_unknown "emp-eq-25" "tools/fixtures/profiles/type-mismatch-string-emp.json"
check_predicate_unknown "emp-ne-25" "tools/fixtures/profiles/type-mismatch-string-emp.json"
check_predicate_unknown "industry-in-string" "tools/fixtures/profiles/seizou-25.json"
check_predicate_unknown "flag-eq-one" "tools/fixtures/profiles/type-mismatch-bool-flag.json"

# ---- internal-only paths (strategy SSoT + planning docs + release tooling) --
# The export script, validator, and customer-text checker consume this source.
EXPORT_EXCLUDED_PATHS_FILE="tools/lib/export-excluded-paths.txt"
INTERNAL_ONLY_PATHS=()
if [ -f "$EXPORT_EXCLUDED_PATHS_FILE" ]; then
  if normalized_internal_paths="$(
    python3 tools/lib/check_forbidden_phrases.py \
      --normalize-export-exclusions "$EXPORT_EXCLUDED_PATHS_FILE"
  )"; then
    while IFS= read -r internal_path || [ -n "$internal_path" ]; do
      [ -n "$internal_path" ] && INTERNAL_ONLY_PATHS+=("$internal_path")
    done <<< "$normalized_internal_paths"
  else
    bad "invalid shared export exclusion path list: $EXPORT_EXCLUDED_PATHS_FILE"
  fi
else
  bad "missing shared export exclusion path list: $EXPORT_EXCLUDED_PATHS_FILE"
fi

# A reviewed legacy file is accepted during migration. Any other active
# export-ignore definition is rejected so the shared list remains authoritative.
if [ ! -f ".gitattributes" ]; then
  bad "missing .gitattributes"
else
  if gitattributes_mode="$(python3 - <<'PY'
import pathlib
import re
import sys

sys.path.insert(0, "tools/lib")
import check_forbidden_phrases as checker

expected = set(checker.load_export_excluded_paths(pathlib.Path(".")))
legacy_expected = {
    ".ralph",
    "docs/strategy",
    "docs/design/pivot-decision.md",
    "docs/design/wave-plans.md",
    "docs/design/harness-backlog.md",
    "docs/plans",
    "tools/release",
}
active = []
errors = []
for line_number, raw_line in enumerate(
    pathlib.Path(".gitattributes").read_text(encoding="utf-8").splitlines(),
    start=1,
):
    stripped = raw_line.strip()
    if not stripped or stripped.startswith("#"):
        continue
    fields = stripped.split()
    attributes = fields[1:]
    export_attributes = [
        field
        for field in attributes
        if re.fullmatch(r"[-!]?export-ignore(?:=.*)?", field)
    ]
    if not export_attributes:
        continue
    if attributes != ["export-ignore"]:
        errors.append(f"line {line_number} is not a legacy export-ignore entry")
        continue
    pattern = fields[0]
    candidate = pattern[:-1] if pattern.endswith("/") else pattern
    normalized = checker._normalized_relative_path(
        candidate, source=f".gitattributes:{line_number}"
    )
    if normalized != candidate:
        errors.append(f"line {line_number} has a non-normalized pattern: {pattern!r}")
        continue
    active.append(normalized)

if active and (
    len(active) != len(set(active))
    or set(active) != legacy_expected
    or not legacy_expected.issubset(expected)
):
    errors.append(
        "active export-ignore entries are not the reviewed legacy set "
        "or are absent from the shared exclusions"
    )
if errors:
    for error in errors:
        print(error, file=sys.stderr)
    raise SystemExit(1)
print("legacy" if active else "clean")
PY
  )"; then
    if [ "$gitattributes_mode" = "legacy" ]; then
      echo "WARN: legacy .gitattributes export-ignore entries accepted for migration; replace with the upstream core file (update-core --apply --force-file .gitattributes)." >&2
    fi
    ok
  else
    bad ".gitattributes contains unsupported export-ignore definitions"
  fi
fi

# is_internal_only_path <path> - true if path is (under) an internal-only entry.
is_internal_only_path() {
  local candidate="$1" entry
  for entry in "${INTERNAL_ONLY_PATHS[@]}"; do
    case "$candidate" in
      "$entry"|"$entry"/*) return 0 ;;
    esac
  done
  return 1
}

# internal mode = development worktree (.ralph sentinel word list present)
VALIDATE_INTERNAL_MODE=0
[ -f ".ralph/public-scrub-sentinel-words.txt" ] && VALIDATE_INTERNAL_MODE=1

if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  check_contains "docs/design/harness-backlog.md" "rule_id 不存在" "backlog tracks missing rule_id predicate ambiguity"
  check_contains "docs/design/harness-backlog.md" "max_pages の対称対応" "backlog tracks max_pages symmetric handling"
  check_contains "docs/design/harness-backlog.md" "READINESS coverage 表示拡張" "backlog tracks readiness coverage display extension"
fi

# Wave: customer-claude-md
check_contains "CLAUDE.md" "Claude Code 契約者" "Claude Code subscriber premise"
check_contains "CLAUDE.md" '自分自身はフォローできない' "A1 script guidance"
check_contains "CLAUDE.md" "補助金申請用の事業計画書" "subsidy plan purpose"
check_contains "CLAUDE.md" "/intake" "workflow includes intake"
check_contains "CLAUDE.md" "/subsidy-fit" "workflow includes subsidy-fit"
check_contains "CLAUDE.md" "/draft-section" "workflow includes draft-section"
check_contains "CLAUDE.md" "/review" "workflow includes review"
check_contains "CLAUDE.md" "/finalize" "workflow includes finalize"
check_contains "CLAUDE.md" "作成者は顧客本人" "customer author guardrail"
check_contains "CLAUDE.md" "行政書士法" "administrative scrivener law guardrail"
check_contains "CLAUDE.md" "[要確認]" "unknown facts marker"
check_contains "CLAUDE.md" "募集要項" "official requirements priority"
check_contains "CLAUDE.md" "input/" "input directory guidance"
check_contains "CLAUDE.md" "templates/" "templates directory guidance"
check_contains "CLAUDE.md" "docs/" "docs directory guidance"
no_placeholder "CLAUDE.md"

# Wave: manual-core
check_file "docs/manual.md" 3000
check_contains "docs/manual.md" "## 概要" "manual overview section"
check_contains "docs/manual.md" "## 前提" "manual premise section"
check_contains "docs/manual.md" "Claude Code 契約者" "manual Claude Code subscriber premise"
check_contains "docs/manual.md" "git clone" "manual clone prerequisite"
check_contains "docs/manual.md" "## セットアップ" "manual setup section"
check_contains "docs/manual.md" "Claude Code で開" "manual open in Claude Code setup"
check_contains "docs/manual.md" "## 使い方" "manual usage section"
check_contains "docs/manual.md" "/intake" "manual mentions intake command"
check_contains "docs/manual.md" "/subsidy-fit" "manual mentions subsidy-fit command"
check_contains "docs/manual.md" "/draft-section" "manual mentions draft-section command"
check_contains "docs/manual.md" "/review" "manual mentions review command"
check_contains "docs/manual.md" "/finalize" "manual mentions finalize command"
check_contains "docs/manual.md" "## 法務上の注意" "manual legal section"
check_contains "docs/manual.md" "作成者は顧客本人" "manual customer author guardrail"
check_contains "docs/manual.md" "[要確認]" "manual unknown facts marker"
check_contains "docs/manual.md" "申請書の作成代行者ではありません" "manual no agency guardrail"
check_contains "docs/manual.md" "## つまずいたら" "manual troubleshooting section"
check_contains "docs/manual.md" "docs/faq.md" "manual points to FAQ"
no_placeholder "docs/manual.md"

# Wave: cmd-intake
check_file ".claude/commands/intake.md" 3000
check_contains ".claude/commands/intake.md" "description:" "intake command frontmatter description"
check_contains ".claude/commands/intake.md" '本人の言葉から AI が決めない' "A6 script guidance"
check_contains ".claude/commands/intake.md" '数え方を本人が確かめて' "A7 script guidance"
check_contains ".claude/commands/intake.md" '「未提示」' "B11 script guidance"
check_contains ".claude/commands/intake.md" '成果物判定前に質問' "B13 script guidance"
check_contains ".claude/commands/intake.md" "input/company-profile.md" "intake output path"
check_contains ".claude/commands/intake.md" "事業概要" "intake asks business overview"
check_contains ".claude/commands/intake.md" "沿革" "intake asks company history"
check_contains ".claude/commands/intake.md" "従業員" "intake asks employee scale"
check_contains ".claude/commands/intake.md" "売上規模" "intake asks revenue scale"
check_contains ".claude/commands/intake.md" "課題" "intake asks business challenges"
check_contains ".claude/commands/intake.md" "投資計画" "intake asks investment plan"
check_contains ".claude/commands/intake.md" "選択済み補助金の spec エコー" "intake echoes selected spec instead of asking subsidy field"
check_contains ".claude/commands/intake.md" "入力は顧客の実情報" "intake customer-data guardrail"
check_contains ".claude/commands/intake.md" "AIは整理のみ" "intake AI-only-organizes guardrail"
check_contains ".claude/commands/intake.md" "公開リポジトリへコミットしない" "intake input confidentiality guardrail"
check_file "templates/intake-questionnaire.md" 2000
check_contains "templates/intake-questionnaire.md" "作成者は顧客本人" "intake template customer author guardrail"
check_contains "templates/intake-questionnaire.md" "[要確認]" "intake template unknown facts marker"
no_placeholder ".claude/commands/intake.md"
no_placeholder "templates/intake-questionnaire.md"

# Wave: cmd-subsidy-fit
check_file ".claude/commands/subsidy-fit.md" 3000
check_contains ".claude/commands/subsidy-fit.md" "description:" "subsidy-fit command frontmatter description"
check_contains ".claude/commands/subsidy-fit.md" '本人回答あり・証憑未確認' "A8 script guidance"
check_contains ".claude/commands/subsidy-fit.md" 'funding.eligible_expenses[]' "A9 script guidance"
check_contains ".claude/commands/subsidy-fit.md" "input/company-profile.md" "subsidy-fit input profile path"
check_contains ".claude/commands/subsidy-fit.md" "募集要項" "subsidy-fit official requirements"
check_contains ".claude/commands/subsidy-fit.md" "一次情報" "subsidy-fit official source priority"
check_contains ".claude/commands/subsidy-fit.md" "[要確認]" "subsidy-fit unknown facts marker"
check_contains ".claude/commands/subsidy-fit.md" "除外要件チェック" "subsidy-fit exclusion check"
check_contains ".claude/commands/subsidy-fit.md" "必須要件チェック" "subsidy-fit required check"
check_contains ".claude/commands/subsidy-fit.md" "加点要素" "subsidy-fit bonus elements"
check_contains ".claude/commands/subsidy-fit.md" "不足準備" "subsidy-fit preparation gaps"
check_contains ".claude/commands/subsidy-fit.md" "3段階 explainable matching" "subsidy-fit explainable matching"
check_contains ".claude/commands/subsidy-fit.md" "要件・数値は募集要項が正" "subsidy-fit requirement-number guardrail"
check_file "templates/補助金要件マッピング.md" 2500
check_contains "templates/補助金要件マッピング.md" "募集要項" "requirement mapping official requirements"
check_contains "templates/補助金要件マッピング.md" "事業計画書セクション" "requirement mapping section mapping"
check_contains "templates/補助金要件マッピング.md" "除外要件チェック" "requirement mapping exclusion check"
check_contains "templates/補助金要件マッピング.md" "必須要件チェック" "requirement mapping required check"
check_contains "templates/補助金要件マッピング.md" "加点要素" "requirement mapping bonus elements"
check_contains "templates/補助金要件マッピング.md" "[要確認]" "requirement mapping unknown facts marker"
no_placeholder ".claude/commands/subsidy-fit.md"
no_placeholder "templates/補助金要件マッピング.md"

# Wave: cmd-draft-section
check_file ".claude/commands/draft-section.md" 3000
check_contains ".claude/commands/draft-section.md" "description:" "draft-section command frontmatter description"
check_contains ".claude/commands/draft-section.md" 'あと N 回実行する' "A11 script guidance"
check_contains ".claude/commands/draft-section.md" 'deliverable_id: sample-plan' "A12 script guidance"
check_contains ".claude/commands/draft-section.md" '本文に入れる前に本人に質問' "A13 script guidance"
check_contains ".claude/commands/draft-section.md" "input/company-profile.md" "draft-section company profile input"
check_contains ".claude/commands/draft-section.md" "input/subsidy-fit.md" "draft-section subsidy-fit input"
check_contains ".claude/commands/draft-section.md" "1 セクション" "draft-section one-section scope"
check_contains ".claude/commands/draft-section.md" "叩き台" "draft-section draft output"
check_contains ".claude/commands/draft-section.md" "課題" "draft-section challenge perspective"
check_contains ".claude/commands/draft-section.md" "解決" "draft-section solution perspective"
check_contains ".claude/commands/draft-section.md" "実現性" "draft-section feasibility perspective"
check_contains ".claude/commands/draft-section.md" "効果" "draft-section impact perspective"
check_contains ".claude/commands/draft-section.md" "数値根拠" "draft-section evidence perspective"
check_contains ".claude/commands/draft-section.md" "これは叩き台、確定は顧客本人" "draft-section customer finalization guardrail"
check_contains ".claude/commands/draft-section.md" "数値根拠なき主張は [要確認]" "draft-section unknown evidence guardrail"
check_file "templates/事業計画書テンプレ.md" 3000
check_contains "templates/事業計画書テンプレ.md" "事業概要" "plan template business overview section"
check_contains "templates/事業計画書テンプレ.md" "現状課題" "plan template current challenge section"
check_contains "templates/事業計画書テンプレ.md" "事業内容" "plan template project content section"
check_contains "templates/事業計画書テンプレ.md" "実施体制" "plan template implementation structure section"
check_contains "templates/事業計画書テンプレ.md" "スケジュール" "plan template schedule section"
check_contains "templates/事業計画書テンプレ.md" "資金計画" "plan template budget section"
check_contains "templates/事業計画書テンプレ.md" "効果・KPI" "plan template KPI section"
check_contains "templates/事業計画書テンプレ.md" "数値根拠なき主張は [要確認]" "plan template evidence guardrail"
no_placeholder ".claude/commands/draft-section.md"
no_placeholder "templates/事業計画書テンプレ.md"

# Wave: cmd-review
check_file ".claude/commands/review.md" 3000
check_contains ".claude/commands/review.md" "description:" "review command frontmatter description"
check_contains ".claude/commands/review.md" '1 文ずつ確かめ' "A13 script guidance"
check_contains ".claude/commands/review.md" '全 draft の `/review` → `/verify`' "A14 script guidance"
check_contains ".claude/commands/review.md" 'レビュー記録ファイルへの追記では変わりません' "A15 script guidance"
check_contains ".claude/commands/review.md" "募集要項" "review official requirements check"
check_contains ".claude/commands/review.md" "文字数" "review character-count check"
check_contains ".claude/commands/review.md" "judgment_basis" "review judgment basis check"
check_contains ".claude/commands/review.md" "[要確認]" "review unknown facts marker"
check_contains ".claude/commands/review.md" "捏造" "review fabrication detection"
check_contains ".claude/commands/review.md" "誇張" "review exaggeration detection"
check_contains ".claude/commands/review.md" "行政書士法" "review legal guardrail"
check_contains ".claude/commands/review.md" "作成者は顧客本人" "review customer author guardrail"
check_contains ".claude/commands/review.md" "作成代行" "review no drafting agency"
check_contains ".claude/commands/review.md" "代理提出" "review no proxy submission"
check_contains ".claude/commands/review.md" "顧客本人が修正" "review customer fixes issues"
check_contains ".claude/commands/review.md" "黙って完成版" "review does not silently rewrite filing"
no_placeholder ".claude/commands/review.md"

# Wave: cmd-finalize
check_file ".claude/commands/finalize.md" 3000
check_contains ".claude/commands/finalize.md" "description:" "finalize command frontmatter description"
check_contains ".claude/commands/finalize.md" '提出前チェックを通過した' "A16 script guidance"
check_contains ".claude/commands/finalize.md" "体裁整え" "finalize formatting purpose"
check_contains ".claude/commands/finalize.md" "見出し" "finalize heading check"
check_contains ".claude/commands/finalize.md" "文字数" "finalize character-count check"
check_contains ".claude/commands/finalize.md" "様式" "finalize form compliance check"
check_contains ".claude/commands/finalize.md" "添付資料" "finalize attachment check"
check_contains ".claude/commands/finalize.md" "期限" "finalize deadline check"
check_contains ".claude/commands/finalize.md" "提出前チェックリスト" "finalize pre-submission checklist"
check_contains ".claude/commands/finalize.md" "募集要項の最新版を確認した" "finalize official requirements checklist item"
check_contains ".claude/commands/finalize.md" "第三者支援の開示欄・誓約欄" "finalize checks third-party support disclosure"
check_contains ".claude/commands/finalize.md" "その様式と spec の clause が求める事項" "finalize checklist derives disclosure requirements from the form and spec"
check_contains ".claude/commands/ingest-guidelines.md" "produced_by=human_only" "ingest-guidelines keeps disclosure fields human-only"
check_contains ".claude/commands/ingest-guidelines.md" "開示・誓約まわりは二層で書き分ける" "ingest-guidelines documents the two-layer disclosure rule"
check_contains ".claude/commands/finalize.md" "作成者は顧客本人" "finalize customer author guardrail"
check_contains ".claude/commands/finalize.md" "提出は顧客本人の責任・判断" "finalize customer submission decision guardrail"
check_contains ".claude/commands/finalize.md" "申請代行" "finalize no filing agency"
check_contains ".claude/commands/finalize.md" "代理提出" "finalize no proxy submission"
check_contains ".claude/commands/finalize.md" "[要確認]" "finalize unknown facts marker"
check_contains ".claude/commands/finalize.md" "final-checklist を次の 5 つに分けて作ってください" "finalize keeps five checklist groups"
check_contains ".claude/commands/finalize.md" "5. 条件付き成果物の該当確認" "finalize includes conditional deliverables group"
check_contains ".claude/commands/finalize.md" "## 条件付き成果物の該当確認" "finalize template includes conditional deliverables section"
check_contains ".claude/commands/finalize.md" '- [ ] 条件付き成果物（`required=false` かつ `required_if` が null/未設定）の該当有無を、顧客本人が1件ずつ「該当する」「該当しない」「未確定」で答えた' "finalize checklist confirms each conditional deliverable"
check_contains ".claude/commands/finalize.md" '- [ ] 「該当する」と答えた条件付き成果物を、AI と作る成果物・人がやること・添付資料のうち条件に当てはまる表すべてに追加して消し込み対象にした' "finalize checklist routes applicable conditional deliverables"
check_contains ".claude/commands/finalize.md" '条件付き成果物の「該当」欄が未記入のまま残っている場合は、その件数と `deliverable_id` を「提出直前に再確認すること」に必ず挙げてください。' "finalize reports unresolved conditional deliverables"
check_contains ".claude/commands/finalize.md" '「未確定」を正しい回答として認め' "finalize allows undetermined conditional applicability"
check_contains ".claude/commands/finalize.md" '1〜3 の各表の条件を**独立に**評価し、当てはまる表すべてに追加' "finalize routes conditional deliverables to every matching table"
no_placeholder ".claude/commands/finalize.md"

# Wave: submission summary.
check_contains ".claude/commands/finalize.md" "tools/build-submission.sh" "finalize runs submission builder"
check_contains ".claude/commands/finalize.md" "input/submission-summary.md" "finalize provides submission summary path"
check_contains ".claude/commands/finalize.md" '提出用まとめの `本文に残っている [要確認]:` の行をそのまま伝える（自分で足し算しない）。' "finalize relays the generated marker total without arithmetic"
check_in_order ".claude/commands/finalize.md" "submission generation follows all gates and precedes state update" \
  "## 最初に確認すること" "## 最新 spec hash と check-spec 再実行" \
  "## 最新 draft hash の再計算" "## required_if 判定入力の鮮度確認" \
  "## 全 draft のレビュー記録ゲート" "### 提出用まとめを生成する" \
  "bash tools/build-submission.sh <spec_path> input/drafts/<subsidy_id>/ --current-application input/current-application.json --output input/submission-summary.md" \
  "## current-application.json の更新"
for path in tools/build-submission.sh tools/lib/build_submission.py tools/test-build-submission.sh; do
  check_contains "core-manifest.json" "\"$path\"" "manifest includes $path"
done
if bash tools/build-submission.sh examples/worked-example/pack/spec.sample.json examples/worked-example/drafts-sample --output - >/dev/null 2>&1; then
  ok
else
  bad "submission summary worked example must pass"
fi

# Wave: cmd-start-and-index
# Wave: small wording fixes.
check_contains ".claude/commands/start.md" "どの段階" "start supports orientation at any stage"
check_file ".claude/commands/start.md" 3000
check_contains ".claude/commands/start.md" "description:" "start command frontmatter description"
check_contains ".claude/commands/start.md" "Claude Code 契約者" "start confirms Claude Code subscriber premise"
check_contains ".claude/commands/start.md" "docs/manual.md" "start points to manual"
check_contains ".claude/commands/start.md" "/intake" "start points to intake"
check_contains ".claude/commands/start.md" "/subsidy-fit" "start points to subsidy-fit"
check_contains ".claude/commands/start.md" "/draft-section" "start points to draft-section"
check_contains ".claude/commands/start.md" "/review" "start points to review"
check_contains ".claude/commands/start.md" "/finalize" "start points to finalize"
check_contains ".claude/commands/start.md" "作成者は顧客本人" "start customer author guardrail"
check_contains ".claude/commands/start.md" "行政書士法" "start administrative scrivener law guardrail"
check_contains ".claude/commands/start.md" "[要確認]" "start unknown facts marker"

for cmd in start select-subsidy ingest-guidelines confirm-spec journey-map intake subsidy-fit plan-deliverables draft-section review verify finalize retrospect; do
  check_file ".claude/commands/${cmd}.md" 1
  check_contains "docs/manual.md" "/${cmd}" "manual mentions /${cmd}"
done

while IFS= read -r cmd; do
  check_file ".claude/commands/${cmd}.md" 1
done < <(grep -hoE '`/[A-Za-z0-9_-]+`' docs/manual.md CLAUDE.md | tr -d '`/' | sort -u)

for command_file in .claude/commands/*.md; do
  cmd="$(basename "$command_file" .md)"
  case "$cmd" in my-*) continue ;; esac
  check_contains "docs/manual.md" "/${cmd}" "manual references command file /${cmd}"
done

resolver_commands=(intake subsidy-fit plan-deliverables draft-section review verify finalize build-pack journey-map)
for cmd in "${resolver_commands[@]}"; do
  command_file=".claude/commands/${cmd}.md"
  check_in_order "$command_file" "resolver precedence for /${cmd}" \
    '## spec / confirmation / notes の解決順' \
    '同じ `subsidy_id` の spec は、次の順で最初に見つかったものに解決してください。' \
    '1. 利用者側 spec: `input/spec/` のパック形（`pack.json` の `spec.path` が指す spec）、なければ平置き `input/spec/<subsidy_id>.json`' \
    '2. 同梱 spec: `bash tools/check-spec.sh --list-bundled` の出力から `subsidy_id` が一致する spec パス（パック優先・重複 ID の FAIL・安定ソートを機械側で保証）' \
    '`current-application.spec_path` は入口として使いますが、同一 subsidy_id のパック形が存在する場合はパック形を優先し、`spec_path` の付け替えを案内してください。'
  check_contains "$command_file" '`spec_path` が旧同梱平置きパス（例: `specs/<subsidy_id>.json`）を指し、同一 subsidy_id のパック形が上記の解決結果に存在する場合は、パック形を優先するため、`spec_path` を付け替えるか `/select-subsidy` で再選択するよう案内してください。' "resolver stale spec_path guidance for /${cmd}"
  check_contains "$command_file" '同梱 spec の候補を `specs/` の目視や推測で選ばないでください。' "resolver forbids manual bundled spec selection for /${cmd}"
done

no_placeholder ".claude/commands/start.md"
no_placeholder "docs/manual.md"

# Wave: doc-subsidy-selection
check_file "docs/補助金の選び方.md" 5000
check_contains "docs/補助金の選び方.md" "Claude Code 契約者" "subsidy selection Claude Code subscriber audience"
check_contains "docs/補助金の選び方.md" "本書は探索の地図" "subsidy selection guide-map positioning"
check_contains "docs/補助金の選び方.md" "一次情報は必ず公式" "subsidy selection official primary source guidance"
check_contains "docs/補助金の選び方.md" "J-Net21" "subsidy selection J-Net21 source guidance"
check_contains "docs/補助金の選び方.md" "Jグランツ" "subsidy selection J-Grants source guidance"
check_contains "docs/補助金の選び方.md" "## 自社との適合を見極める" "subsidy selection fit evaluation section"
check_contains "docs/補助金の選び方.md" "## 締切から逆算する" "subsidy selection deadline back-planning section"
check_contains "docs/補助金の選び方.md" "## よくあるミスマッチ" "subsidy selection mismatch section"
check_contains "docs/補助金の選び方.md" "[要確認]" "subsidy selection unknown facts marker"
check_contains "docs/補助金の選び方.md" "作成者は顧客本人" "subsidy selection customer author guardrail"
check_contains "docs/manual.md" "docs/補助金の選び方.md" "manual references subsidy selection doc"
no_placeholder "docs/補助金の選び方.md"

# Wave: doc-plan-structure
check_file "docs/事業計画書の構成.md" 8000
check_contains "docs/事業計画書の構成.md" "templates/事業計画書テンプレ.md" "plan structure references plan template"
check_contains "docs/事業計画書の構成.md" "目的" "plan structure covers section purpose"
check_contains "docs/事業計画書の構成.md" "補助金審査での見られ方" "plan structure covers review perspective"
check_contains "docs/事業計画書の構成.md" "書く順番" "plan structure covers writing order"
check_contains "docs/事業計画書の構成.md" "数値根拠の置き方" "plan structure covers numeric evidence placement"
check_contains "docs/事業計画書の構成.md" "ありがちな減点" "plan structure covers common deductions"
check_contains "docs/事業計画書の構成.md" "作成者は顧客本人" "plan structure customer author guardrail"
check_contains "docs/事業計画書の構成.md" "行政書士法" "plan structure legal guardrail"
check_contains "docs/事業計画書の構成.md" "[要確認]" "plan structure unknown facts marker"
check_contains "docs/manual.md" "docs/事業計画書の構成.md" "manual references plan structure doc"

for section in 事業概要 現状課題 事業内容 実施体制 スケジュール 資金計画 効果・KPI; do
  check_contains "templates/事業計画書テンプレ.md" "$section" "plan template includes section: $section"
  check_contains "docs/事業計画書の構成.md" "$section" "plan structure includes section: $section"
done

no_placeholder "docs/事業計画書の構成.md"

# Wave: example-worked
check_file "examples/worked-example/README.md" 1500
check_file "examples/worked-example/company-profile.sample.md" 3000
check_file "examples/worked-example/subsidy-fit.sample.md" 3500
check_file "examples/worked-example/draft-section.sample.md" 3000
check_file "examples/worked-example/review-note.sample.md" 3000
if bash tools/check-quotes.sh examples/worked-example/pack/spec.sample.json examples/worked-example/review-note.sample.md >/dev/null 2>&1; then
  ok
else
  bad "worked review quote check failed"
fi
if bash tools/check-drafts.sh examples/worked-example/pack/spec.sample.json examples/worked-example/drafts-sample --review-record examples/worked-example/review-note.sample.md >/dev/null 2>&1; then
  ok
else
  bad "worked review record check failed"
fi
check_contains "examples/worked-example/README.md" "架空のサンプル" "worked example README fictional sample label"
check_contains "examples/worked-example/README.md" "/intake" "worked example README intake flow"
check_contains "examples/worked-example/README.md" "/subsidy-fit" "worked example README subsidy-fit flow"
check_contains "examples/worked-example/README.md" "/draft-section" "worked example README draft-section flow"
check_contains "examples/worked-example/README.md" "/review" "worked example README review flow"
check_contains "examples/worked-example/README.md" "実際の数値・要件は" "worked example actual requirements caution"
check_contains "examples/worked-example/README.md" "[要確認]" "worked example README unknown marker"
check_contains "examples/worked-example/company-profile.sample.md" "架空のサンプル" "worked company profile fictional sample label"
check_contains "examples/worked-example/company-profile.sample.md" "作成者: 顧客本人" "worked company profile customer author"
check_contains "examples/worked-example/company-profile.sample.md" "[要確認]" "worked company profile unknown marker"
check_contains "examples/worked-example/subsidy-fit.sample.md" "架空のサンプル" "worked subsidy fit fictional sample label"
check_contains "examples/worked-example/subsidy-fit.sample.md" "公式の募集要項" "worked subsidy fit official requirements"
check_contains "examples/worked-example/subsidy-fit.sample.md" "3段階 explainable matching" "worked subsidy fit explainable matching"
check_contains "examples/worked-example/subsidy-fit.sample.md" "[要確認]" "worked subsidy fit unknown marker"
check_contains "examples/worked-example/draft-section.sample.md" "架空のサンプル" "worked draft fictional sample label"
check_contains "examples/worked-example/draft-section.sample.md" "叩き台" "worked draft section draft label"
check_contains "examples/worked-example/draft-section.sample.md" "対象セクション: 現状課題" "worked draft one section"
check_contains "examples/worked-example/draft-section.sample.md" "[要確認]" "worked draft unknown marker"
check_contains "examples/worked-example/review-note.sample.md" "架空のサンプル" "worked review fictional sample label"
check_contains "examples/worked-example/review-note.sample.md" "judgment_basis" "worked review judgment basis"
check_contains "examples/worked-example/review-note.sample.md" "行政書士法" "worked review legal guardrail"
check_contains "examples/worked-example/review-note.sample.md" "[要確認]" "worked review unknown marker"
check_contains "docs/manual.md" "examples/worked-example/" "manual references worked example"
no_placeholder "examples/worked-example/README.md"
no_placeholder "examples/worked-example/company-profile.sample.md"
no_placeholder "examples/worked-example/subsidy-fit.sample.md"
no_placeholder "examples/worked-example/draft-section.sample.md"
no_placeholder "examples/worked-example/review-note.sample.md"

# Wave: doc-faq
check_file "docs/faq.md" 5000
check_contains "docs/faq.md" "Claude Code 契約者" "FAQ Claude Code subscriber audience"
check_contains "docs/faq.md" "## slash command が出てこない" "FAQ slash-command troubleshooting entry"
check_contains "docs/faq.md" ".claude/commands/" "FAQ command directory guidance"
check_contains "docs/faq.md" "リポジトリのルートフォルダを Claude Code で開いている" "FAQ open repo in Claude Code guidance"
check_contains "docs/faq.md" "## \`input/\` に何を置けばよいか" "FAQ input directory entry"
check_contains "docs/faq.md" "公開リポジトリにコミットしない" "FAQ input confidentiality guidance"
check_contains "docs/faq.md" "## コマンドの実行順を迷ったら" "FAQ command order entry"
check_contains "docs/faq.md" "/start" "FAQ mentions start command"
check_contains "docs/faq.md" "/intake" "FAQ mentions intake command"
check_contains "docs/faq.md" "/subsidy-fit" "FAQ mentions subsidy-fit command"
check_contains "docs/faq.md" "/draft-section" "FAQ mentions draft-section command"
check_contains "docs/faq.md" "/review" "FAQ mentions review command"
check_contains "docs/faq.md" "/finalize" "FAQ mentions finalize command"
check_contains "docs/faq.md" "## 行政書士法に関するよくある誤解" "FAQ legal misconception entry"
check_contains "docs/faq.md" "作成者は顧客本人" "FAQ customer author guardrail"
check_contains "docs/faq.md" "申請代行" "FAQ no application agency guardrail"
check_contains "docs/faq.md" "代理提出" "FAQ no proxy submission guardrail"
check_contains "docs/faq.md" "## 補助金が見つからない" "FAQ subsidy-not-found entry"
check_contains "docs/faq.md" "補助金の選び方.md" "FAQ links subsidy selection doc"
check_contains "docs/faq.md" "[要確認]" "FAQ unknown facts marker"
check_contains "docs/manual.md" "docs/faq.md" "manual references FAQ"
no_placeholder "docs/faq.md"

# Wave: readme-icp
check_file "README.md" 4500
check_contains "README.md" "Claude Code 契約者" "README states Claude Code subscriber ICP"
check_contains "README.md" "## 何ができるか" "README capabilities section"
check_contains "README.md" "## 対象" "README target audience section"
check_contains "README.md" "## 提供物" "README deliverables section"
check_contains "README.md" "## 5分クイックスタート" "README five-minute quickstart section"
check_contains "README.md" "Use this template" "README template quickstart"
check_contains "README.md" "git clone" "README clone quickstart"
check_contains "README.md" "Claude Code で開" "README open in Claude Code quickstart"
check_contains "README.md" "/start" "README quickstart names start command"
check_contains "README.md" "docs/manual.md" "README links manual"
check_contains "README.md" "slash commands" "README mentions slash commands"
check_contains "README.md" "作成者は顧客本人" "README customer author guardrail"
check_contains "README.md" "申請代行ではありません" "README no application agency disclaimer"
check_contains "README.md" "行政書士法" "README administrative scrivener law guardrail"
check_contains "README.md" "[要確認]" "README unknown facts marker"
check_relative_links "README.md"
no_placeholder "README.md"

# Wave: PR-F release notes and positioning.
check_file "CHANGELOG.md" 1
check_contains "CHANGELOG.md" "## 更新手順（すでに使っている人）" "CHANGELOG includes update instructions"
check_contains "CHANGELOG.md" "## v1.1.0（β版）" "CHANGELOG includes v1.1.0 release"
check_contains "CHANGELOG.md" "## v1.0.0（β版・2026-08-13）" "CHANGELOG includes v1.0.0 release"
check_contains "README.md" "[CHANGELOG.md](CHANGELOG.md)" "README links CHANGELOG"
check_contains "README.md" "補助金の種類を問わず使えます" "README states subsidy-independent positioning"
check_contains "README.en.md" "works with any Japanese subsidy program" "English README states subsidy-independent positioning"
check_contains "core-manifest.json" '"CHANGELOG.md"' "core manifest includes CHANGELOG"

# Wave: github-template-setup
check_file "LICENSE" 1000
check_contains "LICENSE" "Apache License" "Apache-2.0 license"
check_contains "LICENSE" "Version 2.0, January 2004" "Apache-2.0 version"
check_contains "LICENSE" "APPENDIX: How to apply the Apache License to your work." "Apache-2.0 appendix"
check_contains "LICENSE" "Copyright 2026 日本補助金支援機構株式会社" "Apache-2.0 copyright notice"
check_file ".github/ISSUE_TEMPLATE/feedback.md" 800
check_contains ".github/ISSUE_TEMPLATE/feedback.md" "質問・フィードバック" "GitHub issue template title"
check_contains ".github/ISSUE_TEMPLATE/feedback.md" "機密情報" "GitHub issue template confidentiality caution"
check_contains ".github/ISSUE_TEMPLATE/feedback.md" "作成者は顧客本人" "GitHub issue template customer author guardrail"
check_contains ".github/ISSUE_TEMPLATE/feedback.md" "申請代行" "GitHub issue template no agency guardrail"
check_file "docs/テンプレートrepoの使い方.md" 3000
check_contains "docs/テンプレートrepoの使い方.md" "Use this template" "template usage note mentions Use this template"
check_contains "docs/テンプレートrepoの使い方.md" "private" "template usage note recommends private repo"
check_contains "docs/テンプレートrepoの使い方.md" "input/" "template usage note covers input directory"
check_contains "docs/テンプレートrepoの使い方.md" "Claude Code 契約者" "template usage note Claude Code audience"
check_contains "docs/テンプレートrepoの使い方.md" "作成者は顧客本人" "template usage note customer author guardrail"
check_contains "docs/テンプレートrepoの使い方.md" "[要確認]" "template usage note unknown facts marker"
check_contains "README.md" "Use this template" "README mentions Use this template"
check_contains "README.md" "docs/テンプレートrepoの使い方.md" "README links template usage note"
check_contains "docs/manual.md" "docs/テンプレートrepoの使い方.md" "manual links template usage note"
check_relative_links "README.md"
check_relative_links "docs/manual.md"
no_placeholder "LICENSE"
no_placeholder ".github/ISSUE_TEMPLATE/feedback.md"
no_placeholder "docs/テンプレートrepoの使い方.md"

# Wave: legal-guardrail-pass
check_file "docs/法務とスコープ.md" 3000
check_contains "docs/法務とスコープ.md" "情報補助ツール" "legal scope information-assistance positioning"
check_contains "docs/法務とスコープ.md" "作成者は顧客本人" "legal scope customer author guardrail"
check_contains "docs/法務とスコープ.md" "申請代行" "legal scope no application agency"
check_contains "docs/法務とスコープ.md" "代理提出" "legal scope no proxy submission"
check_contains "docs/法務とスコープ.md" "税理士法" "legal scope tax accountant law boundary"
check_contains "docs/法務とスコープ.md" "行政書士法" "legal scope administrative scrivener law boundary"
check_contains "docs/法務とスコープ.md" "数値は推測しません" "legal scope no guessed numbers"
check_contains "docs/法務とスコープ.md" "公式の募集要項が正" "legal scope official requirements priority"
check_contains "docs/法務とスコープ.md" "[要確認]" "legal scope unknown facts marker"
check_contains "README.md" "docs/法務とスコープ.md" "README links legal scope doc"
check_contains "docs/manual.md" "docs/法務とスコープ.md" "manual links legal scope doc"

for f in CLAUDE.md docs/manual.md .claude/commands/review.md .claude/commands/finalize.md docs/法務とスコープ.md; do
  check_contains "$f" "作成者は顧客本人" "final legal consistency customer author in $f"
  check_contains "$f" "行政書士法" "final legal consistency administrative scrivener law in $f"
done

check_relative_links "README.md"
check_relative_links "docs/manual.md"
no_placeholder "docs/法務とスコープ.md"

# Wave: public-scrub
public_scrub_strategy_paths=(
  "docs/strategy/business-design.md"
  "docs/strategy/data-loop-design.md"
  "docs/strategy/monetization-research-2026-07-02.md"
  "docs/strategy/zagumi-research-2026-07-03.md"
  "docs/design/pivot-decision.md"
  "docs/design/wave-plans.md"
  "docs/design/harness-backlog.md"
)
if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  for strategy_path in "${public_scrub_strategy_paths[@]}"; do
    if [ -f "$strategy_path" ]; then
      ok
    else
      bad "strategy SSoT file missing (must exist in internal repo): $strategy_path"
    fi
  done
  for internal_path in "${INTERNAL_ONLY_PATHS[@]}"; do
    case "$internal_path" in
      */)
        if [ -f "core-manifest.json" ] && grep -qF -- "\"$internal_path" core-manifest.json; then
          bad "core-manifest.json must not include internal-only path: $internal_path"
        else
          ok
        fi
        ;;
      *)
        if [ -f "core-manifest.json" ] && grep -qF -- "\"$internal_path\"" core-manifest.json; then
          bad "core-manifest.json must not include internal-only path: $internal_path"
        else
          ok
        fi
        ;;
    esac
  done
else
  for removed_path in "${public_scrub_strategy_paths[@]}"; do
    if [ -e "$removed_path" ]; then
      bad "public scrub removed path still exists: $removed_path"
    else
      ok
    fi
  done
  for removed_path in "docs/plans" "tools/release"; do
    if [ -e "$removed_path" ]; then
      bad "public scrub internal-only path still exists: $removed_path"
    else
      ok
    fi
  done
fi

# The word list lives only in .ralph/ (excluded from the public tree). In the
# public repo this check self-skips, intentionally keeping those terms out of
# this script while still enforcing them in the private development worktree.
sentinel_file=".ralph/public-scrub-sentinel-words.txt"
sentinel_list_status=0
# Only ENOENT permits skipping; shell file predicates also hide access errors.
python3 - "$sentinel_file" <<'PY' || sentinel_list_status=$?
import os
import sys

try:
    os.stat(sys.argv[1])
except FileNotFoundError:
    raise SystemExit(3)
except OSError as error:
    print(f"public scrub sentinel scan execution failed: cannot stat word list: {error}",
          file=sys.stderr)
    raise SystemExit(1)
PY
if [ "$sentinel_list_status" -eq 0 ]; then
  # A subshell owns the temporary directory and its cleanup on every return.
  scan_public_scrub_sentinels() (
    sentinel_error() { echo "public scrub sentinel scan execution failed: $*" >&2; exit 1; }
    sentinel_words="$(cat "$sentinel_file")" || sentinel_error "cannot read word list"
    sentinel_tmp="$(mktemp -d "${TMPDIR:-/tmp}/public-scrub-sentinel.XXXXXX")" \
      || sentinel_error "cannot create temporary directory"
    trap 'rm -rf "$sentinel_tmp"' EXIT
    sentinel_files_file="$sentinel_tmp/tracked-files"
    sentinel_deleted_file="$sentinel_tmp/deleted-files"
    sentinel_hits_file="$sentinel_tmp/hits"
    git ls-files -z > "$sentinel_files_file" \
      || sentinel_error "cannot enumerate tracked files or write enumeration output"
    git ls-files -z --deleted > "$sentinel_deleted_file" \
      || sentinel_error "cannot enumerate deleted files or write enumeration output"
    # Git may also list inaccessible paths as deleted; verify actual absence.
    if ! python3 - "$sentinel_files_file" "$sentinel_deleted_file" \
      "${INTERNAL_ONLY_PATHS[@]}" <<'PY'
import os
import pathlib
import sys

tracked_path = pathlib.Path(sys.argv[1])
tracked_files = tracked_path.read_bytes().split(b"\0")
deleted_files = set()
# Match is_internal_only_path using the same normalized entries.
internal_paths = [os.fsencode(path) for path in sys.argv[3:]]
for path in pathlib.Path(sys.argv[2]).read_bytes().split(b"\0"):
    if not path or path.startswith(b".ralph/"):
        continue
    if any(path == entry or path.startswith(entry + b"/") for entry in internal_paths):
        continue
    try:
        os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        deleted_files.add(path)
tracked_path.write_bytes(b"".join(
    path + b"\0" for path in tracked_files if path and path not in deleted_files
))
PY
    then
      sentinel_error "cannot filter deleted paths from tracked file list"
    fi
    # An empty record marks EOF explicitly; read errors must not look like EOF.
    printf '\0' >> "$sentinel_files_file" || sentinel_error "cannot finish enumeration output"
    sentinel_fail=0
    # Split the checked word-list contents in memory, without another input file.
    while [ -n "$sentinel_words" ]; do
      sentinel_word="${sentinel_words%%$'\n'*}"
      if [ "$sentinel_words" = "$sentinel_word" ]; then
        sentinel_words=""
      else
        sentinel_words="${sentinel_words#*$'\n'}"
      fi
      case "$sentinel_word" in ""|\#*) continue ;; esac
      # Open output separately: a redirection error can also return status 1.
      exec 3> "$sentinel_hits_file" || sentinel_error "cannot open scan output"
      sentinel_read_complete=0
      while IFS= read -r -d '' tracked_file; do
        if [ -z "$tracked_file" ]; then sentinel_read_complete=1; break; fi
        case "$tracked_file" in
          .ralph/*) ;;
          *)
            if ! is_internal_only_path "$tracked_file"; then
              if grep -Fn -- "$sentinel_word" "$tracked_file" >&3; then
                sentinel_fail=1
              else
                sentinel_status=$?
                [ "$sentinel_status" -eq 1 ] \
                  || sentinel_error "grep status $sentinel_status for $tracked_file"
              fi
            fi
            ;;
        esac
      done < "$sentinel_files_file" || sentinel_error "cannot read tracked file list"
      [ "$sentinel_read_complete" = "1" ] || sentinel_error "incomplete tracked file list read"
      exec 3>&-
      cat "$sentinel_hits_file" || sentinel_error "cannot read scan output"
    done
    [ "$sentinel_fail" = "0" ] || { echo "public scrub sentinel scan found non-public wording" >&2; exit 1; }
  )
  if scan_public_scrub_sentinels; then
    ok
  else
    bad "public scrub sentinel scan failed"
  fi
elif [ "$sentinel_list_status" -eq 3 ]; then
  ok
else
  bad "public scrub sentinel scan execution failed: cannot access word list"
fi

if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  # Wave: P-97 / TANE-39 sentinel scan execution failures.
  check_file "tools/release/test-sentinel-scan.sh" 1
  for test_name in test_tane39_grep_status test_tane39_enumeration_io_failure \
    test_tane39_unstaged_deleted_paths test_tane39_excluded_unreadable_directories \
    test_tane39_manifest_access_errors \
    test_tane39_word_list_access test_tane39_manifest_cache_exclusions test_tane39_shellcheck_literals \
    test_tane39_no_success_artifacts test_tane39_normal_and_public_tree; do
    check_in_order "tools/release/test-sentinel-scan.sh" "sentinel regression defines and runs $test_name" \
      "def $test_name():" "    $test_name()"
  done
  check_contains "tools/release/export.sh" 'sentinel scan execution failed' \
    "export diagnoses sentinel execution failures"
  # shellcheck disable=SC2016 # Assert literal shell source without expanding variables.
  check_contains "tools/validate.sh" 'git ls-files -z > "$sentinel_files_file"' \
    "sentinel enumeration uses checked output instead of process substitution"
  # shellcheck disable=SC2016 # Assert literal shell source without expanding variables.
  check_contains "tools/validate.sh" 'git ls-files -z --deleted > "$sentinel_deleted_file"' \
    "sentinel enumeration checks worktree deletions before scanning"
  check_contains "tools/release/test-sentinel-scan.sh" 'mode not in ("normal", "unstaged_delete", "unstaged_move")' \
    "sentinel regression keeps full validation for normal and unstaged worktrees"
  check_contains "tools/release/test-sentinel-scan.sh" 'and mode not in excluded_directory_modes' \
    "sentinel regression keeps full validation for excluded unreadable directories"
  check_contains "tools/test-update-core.sh" '"apply preserves seeded input data"' \
    "update-core regression preserves fixture input when source gitkeep is deleted"
  check_contains "tools/release/export.sh" \
    'git show "$SRC:$EXCLUDED_PATHS_FILE"' \
    "export reads exclusions from source commit shared list"
  check_contains "tools/release/export.sh" \
    '--normalize-export-exclusions "$EXCLUDED_PATHS_BLOB"' \
    "export uses the shared fail-closed exclusion parser"
  check_contains "tools/release/export.sh" \
    'assert_exclusion_target_safe "$p"' \
    "export validates exclusion targets before removal"
  check_contains "tools/release/export.sh" \
    '[ -L "$current" ]' \
    "export rejects symlink path components"
  check_contains "tools/release/export.sh" \
    'rm -rf -- "$excluded_target"' \
    "export removes paths from shared exclusion list"
fi

# Wave: data-charter-public-sanitize
check_file "docs/governance/data-charter.md" 3000
check_contains "docs/governance/data-charter.md" "内部決定記録（非公開）" "data charter replaces internal references"
check_contains "docs/governance/data-charter.md" "**非接触原則（本憲章の第一原則）**" "data charter keeps non-contact principle heading"
check_contains "docs/governance/data-charter.md" "## 5. 任意性・consent・削除・保管" "data charter keeps optionality section"
check_contains "docs/governance/data-charter.md" "## 7. スポンサー独立性と COI" "data charter keeps COI section"
check_contains "docs/governance/data-charter.md" "## 9. 非営利 data steward への移行条件" "data charter keeps nonprofit steward transition section"

data_charter_removed_ref_pivot="pivot-""decision"
data_charter_removed_ref_zagumi="zagumi-""research"
for forbidden in "$data_charter_removed_ref_pivot" "$data_charter_removed_ref_zagumi"; do
  if grep -qF -- "$forbidden" "docs/governance/data-charter.md"; then
    bad "docs/governance/data-charter.md still references internal document: $forbidden"
  else
    ok
  fi
done

for f in TERMS.md docs/telemetry.md docs/data-policy.md docs/collaborator-招待手順.md; do
  check_contains "$f" "docs/governance/data-charter.md" "data charter reference remains in $f"
  check_relative_links "$f"
done

no_placeholder "docs/governance/data-charter.md"

# Wave: pivot-terms-licensing
check_file "TERMS.md" 3000
check_file "docs/data-policy.md" 1500
check_file "docs/licensing-tiers.md" 1500
check_contains "TERMS.md" "collaborator" "terms collaborator condition"
if grep -qF -- "外販しない" "TERMS.md" || grep -qF -- "外販しません" "TERMS.md"; then
  ok
else
  bad "TERMS.md missing expected content: no external sale wording"
fi
check_contains "TERMS.md" "支援者単位" "terms supporter-level license"
check_contains "TERMS.md" "行政書士法" "terms administrative scrivener law scope"
if grep -qF -- "発効日" "TERMS.md" || grep -qF -- "DRAFT" "TERMS.md"; then
  ok
else
  bad "TERMS.md missing expected content: effective date or draft marker"
fi
check_contains "docs/data-policy.md" "外販" "data policy external-sale wording"
check_contains "docs/licensing-tiers.md" "支援者単位" "licensing tiers supporter-level license"
check_contains "docs/licensing-tiers.md" "result-report" "licensing tiers result-report model"
check_contains "docs/licensing-tiers.md" "任意提出" "licensing tiers optional result-report"
check_contains "docs/licensing-tiers.md" "データ提供なしで同等機能" "licensing tiers B2B no-data same-function path"
check_contains "TERMS.md" "外販" "terms external-sale consistency"
check_contains "docs/data-policy.md" "外販" "data policy external-sale consistency"

# Wave: pivot-onboarding-setup
check_file "docs/onboarding/00-はじめに.md" 1000
check_file "docs/onboarding/01-githubアカウント作成.md" 1000
check_file "docs/onboarding/02-claude-codeセットアップ.md" 1000
check_file "docs/onboarding/03-このキットを自分のものにする.md" 1000
check_file ".claude/commands/setup.md" 3000
if [ "$(sed -n '1p' ".claude/commands/setup.md")" = "---" ] &&
   sed -n '2,/^---$/p' ".claude/commands/setup.md" | grep -q '^description:'; then
  ok
else
  bad ".claude/commands/setup.md missing YAML frontmatter description"
fi
check_contains ".claude/commands/setup.md" "/start" "setup command leads to start"
check_contains ".claude/commands/setup.md" "TERMS.md" "setup command references terms"
check_contains ".claude/commands/setup.md" "docs/data-policy.md" "setup command references data policy"
check_contains ".claude/commands/setup.md" "result-report 任意提出" "setup command checks result-report optional submission"
check_contains ".claude/commands/setup.md" "旧 collaborator 招待モデルは撤回済み" "setup command retires collaborator invite"
check_contains "CLAUDE.md" "/setup" "CLAUDE workflow references setup"
check_contains "docs/manual.md" "/setup" "manual references setup"
check_contains "CLAUDE.md" "docs/onboarding/" "CLAUDE references onboarding docs"
check_contains "docs/manual.md" "docs/onboarding/00-はじめに.md" "manual references onboarding start"
check_contains "docs/manual.md" "TERMS.md" "manual references terms"
check_contains "docs/manual.md" "docs/data-policy.md" "manual references data policy"

# Wave: pivot-collaborator-dataloop-docs
check_file "docs/collaborator-招待手順.md" 1500
check_file "docs/改善ループ.md" 1500
check_contains "docs/collaborator-招待手順.md" "result-report" "result-report guide uses result-report term"
check_contains "docs/collaborator-招待手順.md" "任意" "result-report guide states optionality"
check_contains "docs/collaborator-招待手順.md" "docs/governance/data-charter.md" "result-report guide references data charter"
check_contains "docs/collaborator-招待手順.md" "TERMS.md" "result-report guide references terms"
check_contains "docs/collaborator-招待手順.md" "allowlist" "result-report guide summarizes allowlist"
check_contains "docs/collaborator-招待手順.md" "denylist" "result-report guide summarizes denylist"
check_contains "docs/collaborator-招待手順.md" "consent" "result-report guide covers consent"
check_contains "docs/collaborator-招待手順.md" "削除" "result-report guide covers deletion"
check_contains "docs/改善ループ.md" "外販しない" "improvement loop no external sale condition"
check_contains "docs/改善ループ.md" "キット品質の改善" "improvement loop quality improvement purpose"
check_contains "docs/改善ループ.md" "result-report" "improvement loop uses result-report"
check_contains "docs/改善ループ.md" "allowlist" "improvement loop respects allowlist"

for f in \
  TERMS.md \
  docs/data-policy.md \
  docs/licensing-tiers.md \
  docs/onboarding/00-はじめに.md \
  docs/onboarding/01-githubアカウント作成.md \
  docs/onboarding/02-claude-codeセットアップ.md \
  docs/onboarding/03-このキットを自分のものにする.md \
  .claude/commands/setup.md \
  docs/collaborator-招待手順.md \
  docs/改善ループ.md; do
  no_placeholder "$f"
done

# Wave: spec-assets-wiring
for json_file in \
  schemas/subsidy-spec.schema.json \
  schemas/company-profile.schema.json \
  schemas/application-record.schema.json \
  schemas/taxonomy-v1.json \
  specs/jizokuka-20/jizokuka-20.json \
  specs/jizokuka-20/jizokuka-20.confirmation.json; do
  check_file "$json_file" 1
  check_json "$json_file"
done

check_contains "schemas/subsidy-spec.schema.json" "schema_version" "subsidy spec schema_version field"
check_contains "schemas/subsidy-spec.schema.json" "deliverables" "subsidy spec deliverables field"
check_contains "schemas/subsidy-spec.schema.json" "clauses" "subsidy spec clauses field"
check_contains "schemas/subsidy-spec.schema.json" "predicate" "subsidy spec predicate definition"
check_contains "schemas/subsidy-spec.schema.json" "schedule" "subsidy spec schedule field"
check_contains "schemas/subsidy-spec.schema.json" "source_clauses" "subsidy spec source_clauses references"

check_contains "schemas/company-profile.schema.json" "entity_type" "company profile entity_type field"
check_contains "schemas/company-profile.schema.json" "industry_class" "company profile industry_class field"
check_contains "schemas/company-profile.schema.json" "employees" "company profile employees field"
check_contains "schemas/company-profile.schema.json" "certifications" "company profile certifications field"
check_contains "schemas/company-profile.schema.json" "plans" "company profile plans field"

check_contains "schemas/application-record.schema.json" "record_id" "application record record_id field"
check_contains "schemas/application-record.schema.json" "result" "application record result field"
check_contains "schemas/application-record.schema.json" "lessons" "application record lessons field"
check_contains "schemas/application-record.schema.json" "next_actions" "application record next_actions field"

check_contains "schemas/taxonomy-v1.json" "taxonomy_version" "taxonomy version field"
check_contains "specs/jizokuka-20/jizokuka-20.confirmation.json" '"confirmed_by": "provider"' "jizokuka provider confirmation"
check_spec_confirmation_binding "specs/jizokuka-20/jizokuka-20.json" "specs/jizokuka-20/jizokuka-20.confirmation.json"

check_file "specs/README.md" 2000
check_contains "specs/README.md" "同梱 spec" "specs README explains bundled spec"
check_contains "specs/README.md" "優先" "specs README precedence rule"
check_contains "specs/README.md" "input/spec/" "specs README input spec override path"
check_contains "specs/README.md" "confirmation" "specs README confirmation report"
check_contains "specs/README.md" "spec_sha256" "specs README sha binding"
check_contains "specs/README.md" "provider" "specs README provider-confirmed bundled specs"
check_relative_links "specs/README.md"
no_placeholder "specs/README.md"

# Wave: check-spec-engine
check_file "tools/check-spec.sh" 100
check_file "tools/lib/check_spec.py" 8000

if [ "$(sed -n '1p' "tools/check-spec.sh")" = "#!/bin/bash" ]; then
  ok
else
  bad "tools/check-spec.sh must be a bash wrapper"
fi

check_contains "tools/check-spec.sh" "set -u" "check-spec wrapper uses set -u"
check_contains "tools/check-spec.sh" "lib/check_spec.py" "check-spec wrapper invokes Python engine"
check_contains "tools/lib/check_spec.py" "--list-predicate-keys" "check-spec exposes the predicate key registry"
check_contains "tools/lib/check_spec.py" "INFO: この spec は標準のプロフィール項目に無いキーを" "check-spec explains undeclared profile keys"
check_contains "schemas/company-profile.schema.json" "\"unit\"" "company profile schema declares units"

if grep -qF -- "import requests" "tools/lib/check_spec.py"; then
  bad "tools/lib/check_spec.py must not import requests"
else
  ok
fi

if grep -qF -- "import yaml" "tools/lib/check_spec.py"; then
  bad "tools/lib/check_spec.py must not import yaml"
else
  ok
fi

if bash tools/check-spec.sh specs/jizokuka-20/jizokuka-20.json >/dev/null 2>&1; then
  ok
else
  bad "tools/check-spec.sh must pass on specs/jizokuka-20/jizokuka-20.json"
fi

PREDICATE_KEYS_JSON=""
if PREDICATE_KEYS_JSON="$(
     bash tools/check-spec.sh \
       specs/jizokuka-20/jizokuka-20.json \
       --list-predicate-keys \
       2>/dev/null
   )" &&
   printf '%s\n' "$PREDICATE_KEYS_JSON" |
     python3 -c 'import json, sys; value = json.load(sys.stdin); assert isinstance(value.get("keys"), list)' \
       >/dev/null 2>&1; then
  ok
else
  bad "tools/check-spec.sh --list-predicate-keys must return JSON for the bundled spec"
fi
unset PREDICATE_KEYS_JSON

# Wave: check-drafts-engine
check_file "tools/check-drafts.sh" 100
check_file "tools/lib/check_drafts.py" 7000

if [ "$(sed -n '1p' "tools/check-drafts.sh")" = "#!/bin/bash" ]; then
  ok
else
  bad "tools/check-drafts.sh must be a bash wrapper"
fi

check_contains "tools/check-drafts.sh" "set -u" "check-drafts wrapper uses set -u"
check_contains "tools/check-drafts.sh" "lib/check_drafts.py" "check-drafts wrapper invokes Python engine"
check_contains "tools/lib/check_drafts.py" "Character count rule" "check-drafts documents character count rule"
check_contains "tools/lib/check_drafts.py" "## 叩き台" "check-drafts requires draft heading"
check_contains "tools/lib/check_drafts.py" "[要確認]" "check-drafts counts need-check markers"

if grep -qF -- "import requests" "tools/lib/check_drafts.py"; then
  bad "tools/lib/check_drafts.py must not import requests"
else
  ok
fi

if grep -qF -- "import yaml" "tools/lib/check_drafts.py"; then
  bad "tools/lib/check_drafts.py must not import yaml"
else
  ok
fi

if bash tools/check-drafts.sh tools/fixtures/spec/good-spec.json tools/fixtures/drafts/drafts-partial >/dev/null 2>&1; then
  ok
else
  bad "tools/check-drafts.sh must exit 0 when only WARN coverage lines are present"
fi

# Wave: test-check-spec-fixtures
check_file "tools/lib/predicate.py" 4000
check_file "tools/test-check-spec.sh" 2000

for json_file in \
  tools/fixtures/spec/good-spec.json \
  tools/fixtures/spec/good-spec.confirmation.json \
  tools/fixtures/spec/missing-required-key.json \
  tools/fixtures/spec/duplicate-id.json \
  tools/fixtures/spec/bad-id-pattern.json \
  tools/fixtures/spec/no-application-deadline.json \
  tools/fixtures/spec/bad-due-event.json \
  tools/fixtures/spec/bad-source-document.json \
  tools/fixtures/spec/bad-source-documents-fields.json \
  tools/fixtures/spec/bad-category-tag.json \
  tools/fixtures/spec/bonus-missing.json \
  tools/fixtures/spec/bonus-missing.confirmation.json \
  tools/fixtures/spec/confirmation-open-item.json \
  tools/fixtures/spec/confirmation-open-item.confirmation.json \
  tools/fixtures/spec/direct-bypass-confirmed.json \
  tools/fixtures/spec/direct-bypass-confirmed.confirmation.json \
  tools/fixtures/spec/stale-sha.json \
  tools/fixtures/spec/stale-sha.confirmation.json \
  tools/fixtures/profiles/shougyou-5.json \
  tools/fixtures/profiles/seizou-25.json \
  tools/fixtures/profiles/unknown-emp.json \
  tools/fixtures/profiles/embedded-application.json; do
  check_file "$json_file" 1
  check_json "$json_file"
done
no_placeholder "tools/fixtures/profiles/embedded-application.json"

check_contains "tools/lib/predicate.py" "def eval_predicate" "predicate evaluator entry point"
check_contains "tools/lib/predicate.py" "UNKNOWN" "predicate supports unknown"
check_contains "tools/lib/predicate.py" "op == \"gt\"" "predicate supports gt"
check_contains "tools/lib/predicate.py" "op == \"lt\"" "predicate supports lt"
check_contains "tools/lib/predicate.py" "--current-application" "predicate evaluator takes current application explicitly"
check_contains "tools/lib/predicate.py" "application scope requires --current-application" "predicate evaluator fails when application input is missing"
check_contains "tools/lib/predicate.py" "profile must not contain top-level application" "predicate evaluator rejects embedded application context"
check_contains "tools/lib/predicate.py" "def normalize_args_for_parser" "predicate evaluator preserves leading-hyphen rule ids"
check_contains "tools/lib/predicate.py" "isinstance(value, bool)" "predicate binding rejects bool as spec version"
check_contains "tools/test-check-spec.sh" "good-spec.json" "check-spec fixture test includes good spec"
check_contains "tools/test-check-spec.sh" "specs/jizokuka-20/jizokuka-20.json" "check-spec fixture test includes bundled spec"
check_contains "tools/test-check-spec.sh" "size-limit" "predicate fixture test uses jizokuka size-limit"
check_contains "tools/test-check-spec.sh" "addon-wage-up-chosen" "predicate CLI test covers explicit current application"
check_contains "tools/test-check-spec.sh" "nested-application-branch" "predicate CLI test covers nested application scope"
check_contains "tools/test-check-spec.sh" "LEADING_HYPHEN_PREDICATE_SPEC_FILE" "predicate CLI test covers leading-hyphen rule ids"
check_contains "tools/test-check-spec.sh" "current application spec_version must be an integer" "predicate CLI test covers binding type errors"
check_contains "tools/test-check-spec.sh" "chosen_funding.addon_ids" "predicate key registry test covers deliverable application keys"
check_contains "tools/test-check-spec.sh" "PREDICATE_KEYS_MERGE_SPEC_FILE" "predicate key registry test covers merged references"
check_contains "tools/test-check-spec.sh" "UNDECLARED_PROFILE_KEY_SPEC_FILE" "predicate key registry test covers undeclared profile warnings"
check_contains ".claude/commands/subsidy-fit.md" "--current-application" "subsidy-fit passes current application explicitly"

if grep -qF -- "import requests" "tools/lib/predicate.py"; then
  bad "tools/lib/predicate.py must not import requests"
else
  ok
fi

if grep -qF -- "import yaml" "tools/lib/predicate.py"; then
  bad "tools/lib/predicate.py must not import yaml"
else
  ok
fi

if bash tools/test-check-spec.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-check-spec.sh must pass"
fi

no_placeholder "tools/lib/predicate.py"

# Wave: walkthrough check gaps.
check_contains "tools/lib/predicate.py" 'return 2' "missing predicate IDs fail as CLI errors"
check_contains ".claude/commands/subsidy-fit.md" 'ID の指定を見直し' "fit stops on invalid IDs"
check_contains ".claude/commands/plan-deliverables.md" '参照切れは入力エラーで止めます' "planning stops on invalid IDs"
check_contains ".claude/commands/plan-deliverables.md" '期限未設定 [要確認]: 公式の公募要領で確認' "A10 script guidance"
check_contains ".claude/commands/plan-deliverables.md" '成果物の判定前に聞くこと' "B13 script guidance"

# P-80: the generator evaluates non-null predicates with application binding.
check_contains "tools/lib/build_deliverables.py" 'predicate.validate_application_binding(spec, app)' "planning validates application binding"
check_contains "tools/lib/build_deliverables.py" 'predicate.build_contexts(profile, app)' "planning passes application context"
check_contains "tools/lib/build_deliverables.py" 'predicate.eval_predicate(expr, contexts)' "planning uses shared predicate evaluator"
check_contains "tools/lib/build_deliverables.py" 'if expr is None:' "planning separates null predicates"
check_contains ".claude/commands/plan-deliverables.md" '失敗時は state を更新せず、原因を解消します' "planning stops on input errors"
for test_name in test_deliverable_worked_example test_deliverable_selection_and_three_values \
  test_deliverable_application_contract test_deliverable_null_and_unknown \
  test_predicate_cli_backward_compatibility; do
  check_contains "tools/test-check-spec.sh" "def $test_name(" "deliverable CLI regression includes $test_name"
done
no_placeholder "tools/test-check-spec.sh"

# Wave: test-check-drafts-fixtures
# Draft diagnostics consumed by the verification report.
for marker in '[要確認] in draft bodies:' '[要確認] in draft body:' 'chars:'; do
  check_contains "tools/lib/check_drafts.py" "$marker" "draft checker emits $marker"
  check_contains ".claude/commands/verify.md" "INFO: $marker" "verify consumes $marker"
done
check_contains ".claude/commands/verify.md" '雛形の定型行を含む' "verify labels whole-file marker counts"
check_contains ".claude/commands/verify.md" '本文の件数を主に記載' "verify prioritizes body marker counts"
check_file "tools/test-check-drafts.sh" 2000

for fixture_file in \
  tools/fixtures/drafts/drafts-good/section-1.md \
  tools/fixtures/drafts/drafts-good/section-2.md \
  tools/fixtures/drafts/drafts-overflow/section-2.md \
  tools/fixtures/drafts/drafts-no-frontmatter/section-1.md \
  tools/fixtures/drafts/drafts-unknown-ids/unknown.md \
  tools/fixtures/drafts/drafts-no-heading/section-1.md \
  tools/fixtures/drafts/drafts-partial/section-1.md; do
  check_file "$fixture_file" 1
  no_placeholder "$fixture_file"
done

check_contains "tools/fixtures/spec/good-spec.json" '"max_chars": 30' "good spec includes 30-char draft fixture section"
check_contains "tools/test-check-drafts.sh" "drafts-good" "check-drafts fixture test includes good drafts"
check_contains "tools/test-check-drafts.sh" "drafts-overflow" "check-drafts fixture test includes overflow drafts"
check_contains "tools/test-check-drafts.sh" "drafts-no-frontmatter" "check-drafts fixture test includes no-frontmatter drafts"
check_contains "tools/test-check-drafts.sh" "drafts-unknown-ids" "check-drafts fixture test includes unknown-id drafts"
check_contains "tools/test-check-drafts.sh" "drafts-no-heading" "check-drafts fixture test includes no-heading drafts"
check_contains "tools/test-check-drafts.sh" "drafts-partial" "check-drafts fixture test includes partial drafts"
check_contains "tools/test-check-drafts.sh" "^WARN:" "check-drafts fixture test asserts coverage warning"

if bash tools/test-check-drafts.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-check-drafts.sh must pass"
fi

no_placeholder "tools/test-check-drafts.sh"

# Wave: cmd-ingest-guidelines
check_file ".claude/commands/ingest-guidelines.md" 6000

if [ "$(sed -n '1p' ".claude/commands/ingest-guidelines.md")" = "---" ] &&
   sed -n '2,/^---$/p' ".claude/commands/ingest-guidelines.md" | grep -q '^description:'; then
  ok
else
  bad ".claude/commands/ingest-guidelines.md missing YAML frontmatter description"
fi

check_contains ".claude/commands/ingest-guidelines.md" "input/guidelines/" "ingest saves original guidelines"
check_contains ".claude/commands/ingest-guidelines.md" "document_id" "ingest assigns document ids"
check_contains ".claude/commands/ingest-guidelines.md" "source_documents[].url_or_path" "ingest uses schema source document locator"
check_contains ".claude/commands/ingest-guidelines.md" "schemas/subsidy-spec.schema.json" "ingest reads subsidy spec schema"
check_contains ".claude/commands/ingest-guidelines.md" "input/spec/<subsidy_id>.json" "ingest writes draft spec path"
check_contains ".claude/commands/ingest-guidelines.md" "status" "ingest controls spec status"
check_contains ".claude/commands/ingest-guidelines.md" "draft" "ingest starts with draft status"
# Wave: walkthrough script gaps.
check_contains ".claude/commands/ingest-guidelines.md" '今回申請する枠を本人が 1 つ選びます' "ingest requires applicant track selection"
check_contains ".claude/commands/ingest-guidelines.md" 'AI が枠を仮に決めて進めない' "ingest forbids provisional AI track selection"
check_contains ".claude/commands/ingest-guidelines.md" '選んでもらうまで draft spec を作りません' "ingest waits for track selection"
check_contains ".claude/commands/ingest-guidelines.md" 'キーの定義が要件の意味と一致する場合だけ既存のキーを使う' "ingest checks profile key semantics"
check_contains ".claude/commands/ingest-guidelines.md" 'boolean の拡張キーで作る' "ingest encodes bounded facts as boolean propositions"
check_contains ".claude/commands/ingest-guidelines.md" '何を指すキーかを rule の `verification` に書く' "ingest defines extension keys"
check_contains ".claude/commands/ingest-guidelines.md" '区分条件は `kind=mandatory` の rule' "ingest preserves size band conditions"

check_contains ".claude/commands/ingest-guidelines.md" "1 clause = 1 論点" "ingest extraction one-clause rule"
check_contains ".claude/commands/ingest-guidelines.md" "verbatim text" "ingest requires verbatim source text"
check_contains ".claude/commands/ingest-guidelines.md" "source_clauses" "ingest requires source clause references"
check_contains ".claude/commands/ingest-guidelines.md" "input/spec/<subsidy_id>.confirmation.json" "ingest writes confirmation path"
check_contains ".claude/commands/ingest-guidelines.md" "confirmation" "ingest mentions confirmation"
check_contains ".claude/commands/ingest-guidelines.md" "state=open" "ingest starts confirmation items open"
check_contains ".claude/commands/ingest-guidelines.md" "突合" "ingest delegates reconciliation"
check_contains ".claude/commands/ingest-guidelines.md" "/confirm-spec" "ingest routes reconciliation to confirm-spec"
check_contains ".claude/commands/ingest-guidelines.md" "confirmed" "ingest describes later confirmed status"
check_contains ".claude/commands/ingest-guidelines.md" "spec_sha256" "ingest describes later spec sha binding"
check_contains ".claude/commands/ingest-guidelines.md" "bash tools/check-spec.sh" "ingest runs check-spec"
check_contains ".claude/commands/ingest-guidelines.md" "input/current-application.json" "ingest writes current application"
check_contains ".claude/commands/ingest-guidelines.md" "state=spec_draft" "ingest sets spec_draft state"
check_contains ".claude/commands/ingest-guidelines.md" '次の作業は `/confirm-spec`' "ingest routes to confirm-spec next"
check_contains ".claude/commands/ingest-guidelines.md" "作成者は顧客本人" "ingest customer author guardrail"
check_contains ".claude/commands/ingest-guidelines.md" "数値は推測しない" "ingest no guessed numbers guardrail"
check_contains ".claude/commands/ingest-guidelines.md" "[要確認]" "ingest unknown facts marker"
check_contains ".claude/commands/ingest-guidelines.md" "募集要項が正" "ingest official guidelines priority"
check_contains ".claude/commands/ingest-guidelines.md" "育成層" "ingest output stays in user layer"
check_contains "docs/manual.md" "/ingest-guidelines" "manual references ingest-guidelines"
no_placeholder ".claude/commands/ingest-guidelines.md"
no_placeholder "docs/manual.md"

# Wave: cmd-plan-deliverables
check_file ".claude/commands/plan-deliverables.md" 6000

if [ "$(sed -n '1p' ".claude/commands/plan-deliverables.md")" = "---" ] &&
   sed -n '2,/^---$/p' ".claude/commands/plan-deliverables.md" | grep -q '^description:'; then
  ok
else
  bad ".claude/commands/plan-deliverables.md missing YAML frontmatter description"
fi

check_contains ".claude/commands/plan-deliverables.md" "input/current-application.json" "plan-deliverables reads current application"
check_contains ".claude/commands/plan-deliverables.md" "current-application.json" "plan-deliverables mentions current-application.json"
check_contains ".claude/commands/plan-deliverables.md" "input/deliverables.md" "plan-deliverables writes deliverables view"
check_contains ".claude/commands/plan-deliverables.md" "REGENERABLE VIEW" "plan-deliverables declares regenerable view"
check_contains ".claude/commands/plan-deliverables.md" "再生成" "plan-deliverables explains regeneration"
# Wave: walkthrough script gaps.
check_contains ".claude/commands/plan-deliverables.md" '`state` が `fit_done` 以降であれば、`chosen_funding` が `null` の場合も特例が未決定の状態として進めます' "planning allows undecided add-ons after fit"
check_contains ".claude/commands/plan-deliverables.md" '特例を使う場合に必要になるもの `[要確認]`' "planning separates unknown add-on deliverables"
check_contains ".claude/commands/plan-deliverables.md" '`false` に読み替えないでください' "planning preserves unknown"
check_contains ".claude/commands/plan-deliverables.md" '`/subsidy-fit` → `/plan-deliverables` をやり直す' "planning requires regeneration after add-on selection"

check_contains ".claude/commands/plan-deliverables.md" "chosen_funding" "plan-deliverables requires chosen funding"
check_contains ".claude/commands/plan-deliverables.md" "state=spec_confirmed" "plan-deliverables routes spec_confirmed to subsidy-fit"
check_contains ".claude/commands/plan-deliverables.md" "state" "plan-deliverables updates application state"
check_contains ".claude/commands/plan-deliverables.md" "planned" "plan-deliverables sets planned state"
check_contains ".claude/commands/plan-deliverables.md" "AIと作る成果物" "plan-deliverables AI deliverables section"
check_contains ".claude/commands/plan-deliverables.md" "人がやることリスト" "plan-deliverables human task list"
check_contains ".claude/commands/plan-deliverables.md" "添付チェックリスト" "plan-deliverables attachment checklist"
check_contains ".claude/commands/plan-deliverables.md" "締切カレンダー" "plan-deliverables deadline calendar"
check_contains ".claude/commands/plan-deliverables.md" "hard flag" "plan-deliverables hard deadline flag"
check_contains ".claude/commands/plan-deliverables.md" "relative" "plan-deliverables relative schedule handling"
check_contains ".claude/commands/plan-deliverables.md" "required_if" "plan-deliverables evaluates required_if"
check_contains ".claude/commands/plan-deliverables.md" "produced_by=ai_draftable" "plan-deliverables filters AI draftable outputs"
check_contains ".claude/commands/plan-deliverables.md" "produced_by=human_only" "plan-deliverables includes human-only work"
check_contains ".claude/commands/plan-deliverables.md" "produced_by=external" "plan-deliverables includes external work"
check_contains ".claude/commands/plan-deliverables.md" "type=attachment" "plan-deliverables includes attachments"
check_contains ".claude/commands/plan-deliverables.md" "issuer" "plan-deliverables shows issuer"
check_contains ".claude/commands/plan-deliverables.md" "due_event_id" "plan-deliverables shows due event"
check_contains ".claude/commands/plan-deliverables.md" "format" "plan-deliverables shows attachment format"
check_contains ".claude/commands/plan-deliverables.md" "upload_target" "plan-deliverables shows upload target"
check_contains ".claude/commands/plan-deliverables.md" "作成者は顧客本人" "plan-deliverables customer author guardrail"
check_contains ".claude/commands/plan-deliverables.md" "行政書士法" "plan-deliverables legal guardrail"
check_contains ".claude/commands/plan-deliverables.md" "数値は推測しない" "plan-deliverables no guessed numbers guardrail"
check_contains ".claude/commands/plan-deliverables.md" "[要確認]" "plan-deliverables unknown facts marker"
check_contains ".claude/commands/plan-deliverables.md" "募集要項が正" "plan-deliverables official requirements priority"
check_contains ".claude/commands/plan-deliverables.md" '出力先は `input/`' "plan-deliverables output stays in input"
check_contains ".claude/commands/plan-deliverables.md" '| false | null または未設定 | 条件付き成果物（下記） | 「条件付き（該当する場合のみ提出）」に `[要確認]` 付きで並べる |' "plan-deliverables routes optional natural-language conditions"
check_contains ".claude/commands/plan-deliverables.md" '### `required=false` かつ `required_if` が null/未設定 の成果物（条件が自然文にしかない）' "plan-deliverables explains conditional deliverables"
check_contains ".claude/commands/plan-deliverables.md" "要約、言い換え、条件の追加をしないでください" "plan-deliverables preserves condition wording"
check_contains ".claude/commands/plan-deliverables.md" "該当するかどうかを AI が判定しません" "plan-deliverables leaves applicability to customer"
check_contains ".claude/commands/plan-deliverables.md" '`type` と `phase` の表示を必ず確認' "plan-deliverables displays conditional type and phase"
check_contains ".claude/commands/plan-deliverables.md" '| 会社プロフィール（`scope=profile`） | 従業員数、所在地、業種による該当 | できる（推奨） |' "plan-deliverables allows profile predicates"
check_contains ".claude/commands/plan-deliverables.md" '| 今回の申請内容（`scope=application`） | 枠・加算・特例の選択（`chosen_funding.base` / `chosen_funding.addon_ids`）、資金調達の方法 | できる（推奨） |' "plan-deliverables allows application predicates"
check_contains ".claude/commands/plan-deliverables.md" '| 審査側や第三者の判断で事後に決まる | 「一定の基準を満たした事業者が対象」（口頭審査の対象化など） | できない。条件付きのまま自然文で残す |' "plan-deliverables rejects external judgment predicates"
check_contains ".claude/commands/plan-deliverables.md" "## 条件付き（該当する場合のみ提出）" "plan-deliverables template includes conditional section"
check_contains ".claude/commands/plan-deliverables.md" '- `required=false` かつ `required_if` が null/未設定 の成果物は、「条件付き（該当する場合のみ提出）」に全件が並び、条件の自然文と `[要確認]` があることを確認してください。該当有無を AI が判定しないでください。' "plan-deliverables output guard keeps conditional items"
check_in_order ".claude/commands/plan-deliverables.md" "plan-deliverables template orders conditional section" \
  '## required_if が [要確認] の項目' \
  '## 条件付き（該当する場合のみ提出）' \
  '## 対象外候補'
check_contains "docs/manual.md" "/plan-deliverables" "manual references plan-deliverables"
no_placeholder ".claude/commands/plan-deliverables.md"
no_placeholder "docs/manual.md"

# Wave: cmd-verify
# Wave: small wording fixes.
check_contains ".claude/commands/verify.md" "様式で上限を確認" "verify asks applicants to check form limits"
check_contains ".claude/commands/verify.md" "INFO: max_chars not set in spec:" "verify uses machine diagnostics for missing limits"
check_contains ".claude/commands/verify.md" "両方に節ごとに ID と実測字数" "verify reports each missing limit with measured chars"
check_file ".claude/commands/verify.md" 6000

if [ "$(sed -n '1p' ".claude/commands/verify.md")" = "---" ] &&
   sed -n '2,/^---$/p' ".claude/commands/verify.md" | grep -q '^description:'; then
  ok
else
  bad ".claude/commands/verify.md missing YAML frontmatter description"
fi

# Wave: walkthrough script gaps.
check_contains ".claude/commands/verify.md" '検証結果を green にせず、`state=verified` にも進めません' "verify blocks undecided funding"
check_contains ".claude/commands/verify.md" '特例が未決定のため検証を完了できません。/subsidy-fit で決めてから /plan-deliverables をやり直してください' "verify routes undecided funding to selection and planning"
if python3 - <<'PY_GATE'
import json
import pathlib
import re
import subprocess
import tempfile

text = pathlib.Path(".claude/commands/verify.md").read_text(encoding="utf-8")
preflight = text.split("## 前提チェック", 1)[1].split("## spec / confirmation", 1)[0]
blocks = re.findall(r"```bash\n(python3 - <<'PY'\n.*?\nPY)\n```", preflight, re.S)
assert len(blocks) == 1, "expected executable funding gate in verify preflight"
with tempfile.TemporaryDirectory(prefix="walkthrough-funding-") as directory:
    path = pathlib.Path(directory) / "input/current-application.json"
    path.parent.mkdir()
    for funding, expected in (
        (None, 1),
        ({"base": True, "addon_ids": []}, 0),
        ({}, 1),
        ({"addon_ids": []}, 1),
        ({"base": "yes", "addon_ids": []}, 1),
        ({"base": True, "addon_ids": "x"}, 1),
        ({"base": False, "addon_ids": []}, 0),
        ([], 1), ("x", 1), (True, 1), (1, 1),
        ({"base": 1, "addon_ids": []}, 1),
        ({"base": True}, 1),
        ({"base": True, "addon_ids": [1]}, 1),
        ({"base": True, "addon_ids": ["addon-a"]}, 0),
    ):
        path.write_text(json.dumps({"state": "drafting", "chosen_funding": funding}), encoding="utf-8")
        before = path.read_bytes()
        result = subprocess.run(["bash", "-c", blocks[0]], cwd=directory, capture_output=True, text=True)
        assert result.returncode == expected, (funding, result.stderr)
        assert path.read_bytes() == before, "preflight must not mutate application"
        if funding is None:
            assert "特例が未決定のため検証を完了できません" in result.stderr
        elif expected:
            assert "chosen_funding の形が正しくありません。/subsidy-fit をやり直してください" in result.stderr
        print(f"OK: verify funding gate {funding}: exit {result.returncode}; application unchanged")
PY_GATE
then
  ok
else
  bad "verify funding gate must block null or malformed funding and accept valid selections"
fi

check_contains ".claude/commands/verify.md" "input/current-application.json" "verify reads current application"
check_contains ".claude/commands/verify.md" "spec_path" "verify requires spec_path"
check_contains ".claude/commands/verify.md" "input/drafts/<subsidy_id>/" "verify uses subsidy draft directory"
check_contains ".claude/commands/verify.md" "bash tools/check-spec.sh" "verify runs check-spec"
check_contains ".claude/commands/verify.md" "bash tools/check-drafts.sh" "verify runs check-drafts"
check_contains ".claude/commands/verify.md" "input/checks/verify-report.md" "verify writes verify report"
check_contains ".claude/commands/verify.md" "verify-report.md" "verify mentions verify report"
check_contains ".claude/commands/verify.md" "spec_check" "verify report includes spec_check"
check_contains ".claude/commands/verify.md" "draft_check" "verify report includes draft_check"
check_contains ".claude/commands/verify.md" "draft_bodies_sha256" "verify report includes draft hash"
check_contains ".claude/commands/verify.md" "draft_hash_algorithm" "verify report includes hash algorithm"
check_contains ".claude/commands/verify.md" "generated_at" "verify report includes generated_at"
check_contains ".claude/commands/verify.md" "sha256 over draft body regions" "verify documents hash algorithm"
check_contains ".claude/commands/verify.md" "files sorted by path ascending" "verify documents file ordering"
check_contains ".claude/commands/verify.md" "joined with \\\\n---\\\\n" "verify documents hash joiner"
check_contains ".claude/commands/verify.md" "python3" "verify uses python3 stdlib"
check_contains ".claude/commands/verify.md" "## 叩き台" "verify hashes draft body region"
check_contains ".claude/commands/verify.md" "セクション別の字数" "verify summarizes per-section chars"
check_contains ".claude/commands/verify.md" "coverage gaps" "verify summarizes coverage gaps"
check_contains ".claude/commands/verify.md" "[要確認] total" "verify summarizes need-check total"
check_contains ".claude/commands/verify.md" 'state` が `drafting` または `verified`' "verify requires drafting or verified state"
check_contains ".claude/commands/verify.md" "state=planned" "verify routes planned state to draft-section"
check_contains ".claude/commands/verify.md" "/draft-section" "verify routes draft creation before verification"
check_contains ".claude/commands/verify.md" "state=fit_done" "verify routes fit_done state to plan-deliverables"
check_contains ".claude/commands/verify.md" "/plan-deliverables" "verify routes planning before verification"
check_contains ".claude/commands/verify.md" "state=intake_done" "verify routes intake_done state to subsidy-fit"
check_contains ".claude/commands/verify.md" "/subsidy-fit" "verify routes fit check before verification"
check_contains ".claude/commands/verify.md" "state=spec_confirmed" "verify routes spec_confirmed state to intake"
check_contains ".claude/commands/verify.md" "/intake" "verify routes intake before verification"
check_contains ".claude/commands/verify.md" 'state` が欠落' "verify routes missing state to spec selection"
check_contains ".claude/commands/verify.md" "state=verified" "verify sets verified state"
check_contains ".claude/commands/verify.md" "再実行" "verify explains rerun after draft edits"
check_contains ".claude/commands/verify.md" "作成者は顧客本人" "verify customer author guardrail"
check_contains ".claude/commands/verify.md" "行政書士法" "verify legal guardrail"
check_contains ".claude/commands/verify.md" "数値は推測しない" "verify no guessed numbers guardrail"
check_contains ".claude/commands/verify.md" "[要確認]" "verify unknown facts marker"
check_contains ".claude/commands/verify.md" "募集要項が正" "verify official requirements priority"
check_contains ".claude/commands/verify.md" '出力先は `input/`' "verify output stays in input"
check_contains "docs/manual.md" "/verify" "manual references verify"
no_placeholder ".claude/commands/verify.md"
no_placeholder "docs/manual.md"

# Wave: cmd-retrospect
check_file ".claude/commands/retrospect.md" 6000

if [ "$(sed -n '1p' ".claude/commands/retrospect.md")" = "---" ] &&
   sed -n '2,/^---$/p' ".claude/commands/retrospect.md" | grep -q '^description:'; then
  ok
else
  bad ".claude/commands/retrospect.md missing YAML frontmatter description"
fi

check_contains ".claude/commands/retrospect.md" "schemas/application-record.schema.json" "retrospect reads application-record schema"
check_contains ".claude/commands/retrospect.md" "application-record" "retrospect mentions application-record"
check_contains ".claude/commands/retrospect.md" "knowledge/records/" "retrospect writes records"
check_contains ".claude/commands/retrospect.md" "knowledge/lessons/" "retrospect writes lessons"
check_contains ".claude/commands/retrospect.md" "adopted" "retrospect result enum adopted"
check_contains ".claude/commands/retrospect.md" "rejected" "retrospect result enum rejected"
check_contains ".claude/commands/retrospect.md" "not_submitted" "retrospect result enum not_submitted"
check_contains ".claude/commands/retrospect.md" "pending" "retrospect result enum pending"
check_contains ".claude/commands/retrospect.md" "score" "retrospect captures score when available"
check_contains ".claude/commands/retrospect.md" "feedback_text" "retrospect captures feedback"
check_contains ".claude/commands/retrospect.md" "intake" "retrospect lessons include intake phase"
check_contains ".claude/commands/retrospect.md" "fit" "retrospect lessons include fit phase"
check_contains ".claude/commands/retrospect.md" "draft" "retrospect lessons include draft phase"
check_contains ".claude/commands/retrospect.md" "verify" "retrospect lessons include verify phase"
check_contains ".claude/commands/retrospect.md" "finalize" "retrospect lessons include finalize phase"
check_contains ".claude/commands/retrospect.md" "/draft-section" "retrospect explains next draft-section reads lessons"
check_contains ".claude/commands/retrospect.md" "/review" "retrospect explains next review reads lessons"
check_contains ".claude/commands/retrospect.md" "future result-report" "retrospect mentions future result-report"
check_contains ".claude/commands/retrospect.md" "未実装" "retrospect states result-report submission not implemented"
check_contains ".claude/commands/retrospect.md" "作成者は顧客本人" "retrospect customer author guardrail"
check_contains ".claude/commands/retrospect.md" "行政書士法" "retrospect legal guardrail"
check_contains ".claude/commands/retrospect.md" "[要確認]" "retrospect unknown facts marker"

check_file "knowledge/README.md" 2500
check_contains "knowledge/README.md" "育成層" "knowledge README explains growth layer"
check_contains "knowledge/README.md" "knowledge/records/" "knowledge README documents records"
check_contains "knowledge/README.md" "knowledge/lessons/" "knowledge README documents lessons"
check_contains "knowledge/README.md" "schemas/application-record.schema.json" "knowledge README references application-record schema"
check_contains "knowledge/README.md" "ユーザーの資産" "knowledge README user asset"
check_contains "knowledge/README.md" "コミット" "knowledge README committed asset"
check_contains "knowledge/README.md" "コア更新では触れません" "knowledge README core updates do not touch"
check_contains "knowledge/README.md" "/draft-section" "knowledge README draft-section reads lessons"
check_contains "knowledge/README.md" "/review" "knowledge README review reads lessons"
check_contains "knowledge/README.md" "result-report" "knowledge README future result-report"
check_contains "knowledge/README.md" "未実装" "knowledge README result-report not implemented"
check_contains "knowledge/README.md" "作成者は顧客本人" "knowledge README customer author guardrail"
check_contains "knowledge/README.md" "行政書士法" "knowledge README legal guardrail"
check_contains "knowledge/README.md" "[要確認]" "knowledge README unknown facts marker"

check_file "knowledge/records/.gitkeep" 1
check_file "knowledge/lessons/.gitkeep" 1

if printf '%s\n' knowledge/README.md knowledge/records/.gitkeep knowledge/lessons/.gitkeep | git check-ignore --stdin >/dev/null; then
  bad "knowledge/ must not be gitignored"
else
  ok
fi

check_contains "docs/manual.md" "/retrospect" "manual references retrospect"
no_placeholder ".claude/commands/retrospect.md"
no_placeholder "knowledge/README.md"
no_placeholder "docs/manual.md"

# Wave: cmd-intake-json-profile
check_contains ".claude/commands/intake.md" "input/company-profile.json" "intake writes company-profile JSON SSoT"
check_contains ".claude/commands/intake.md" "機械照合の正本" "intake identifies JSON as machine-matchable source of truth"
check_contains ".claude/commands/intake.md" "人間可読ビュー" "intake identifies md as human-readable view"
check_contains ".claude/commands/intake.md" "entity_type" "intake JSON includes entity_type"
check_contains ".claude/commands/intake.md" "industry_class" "intake JSON includes industry_class"
check_contains ".claude/commands/intake.md" "商業・サービス業" "intake industry_class commercial/service option"
check_contains ".claude/commands/intake.md" "宿泊・娯楽" "intake industry_class lodging/entertainment option"
check_contains ".claude/commands/intake.md" "製造業その他" "intake industry_class manufacturing/other option"
check_contains ".claude/commands/intake.md" "taxable_income_avg_3y" "intake JSON includes taxable income average"
check_contains ".claude/commands/intake.md" "past_adoption_unreported" "intake JSON includes unreported past adoption"
check_contains ".claude/commands/intake.md" "concurrent_applications" "intake JSON includes concurrent applications"
check_contains ".claude/commands/intake.md" "certifications" "intake JSON includes certifications"
check_contains ".claude/commands/intake.md" "plans" "intake JSON includes plans"
check_contains ".claude/commands/intake.md" "input/current-application.json" "intake reads current application"
check_contains ".claude/commands/intake.md" "state=spec_confirmed" "intake requires spec_confirmed current application state"
check_contains ".claude/commands/intake.md" "state=intake_done" "intake updates current application to intake_done"
check_contains ".claude/commands/intake.md" "入力は顧客の実情報" "intake retains customer-data guardrail after JSON refactor"
check_contains ".claude/commands/intake.md" "AIは整理のみ" "intake retains AI-only-organizes guardrail after JSON refactor"
check_contains ".claude/commands/intake.md" "公開リポジトリへコミットしない" "intake retains confidentiality guardrail after JSON refactor"
no_placeholder ".claude/commands/intake.md"

# Wave: cmd-subsidy-fit-spec
check_contains ".claude/commands/subsidy-fit.md" "input/company-profile.json" "subsidy-fit requires company-profile JSON"
check_contains ".claude/commands/subsidy-fit.md" "input/current-application.json" "subsidy-fit reads current application"
check_contains ".claude/commands/subsidy-fit.md" "current-application.json" "subsidy-fit mentions current-application.json"
check_contains ".claude/commands/subsidy-fit.md" "input/spec/" "subsidy-fit prefers input spec"
check_contains ".claude/commands/subsidy-fit.md" "specs/" "subsidy-fit falls back to bundled specs"
check_contains ".claude/commands/subsidy-fit.md" "spec を読み込み" "subsidy-fit reads spec as source"
check_contains ".claude/commands/subsidy-fit.md" "status" "subsidy-fit checks spec status"
check_contains ".claude/commands/subsidy-fit.md" "confirmed" "subsidy-fit requires confirmed spec"
check_contains ".claude/commands/subsidy-fit.md" "state=intake_done" "subsidy-fit requires intake_done state"
check_contains ".claude/commands/subsidy-fit.md" "eligibility.rules[]" "subsidy-fit drives matching from rules"
check_contains ".claude/commands/subsidy-fit.md" "kind=exclude" "subsidy-fit maps exclude rules"
check_contains ".claude/commands/subsidy-fit.md" "kind=mandatory" "subsidy-fit maps mandatory rules"
check_contains ".claude/commands/subsidy-fit.md" "kind=scoring" "subsidy-fit maps scoring rules"
check_contains ".claude/commands/subsidy-fit.md" "python3 tools/lib/predicate.py" "subsidy-fit runs predicate evaluator"
check_contains ".claude/commands/subsidy-fit.md" "predicate.py" "subsidy-fit mentions predicate.py"
check_contains ".claude/commands/subsidy-fit.md" "true" "subsidy-fit documents true result"
check_contains ".claude/commands/subsidy-fit.md" "false" "subsidy-fit documents false result"
check_contains ".claude/commands/subsidy-fit.md" "unknown" "subsidy-fit documents unknown result"
check_contains ".claude/commands/subsidy-fit.md" "source_clauses" "subsidy-fit quotes source clauses"
check_contains ".claude/commands/subsidy-fit.md" "clauses[].text" "subsidy-fit quotes clause text"
check_contains ".claude/commands/subsidy-fit.md" "採択可能性" "subsidy-fit does not assert acceptance probability"
check_contains ".claude/commands/subsidy-fit.md" "funding.add_ons[]" "subsidy-fit reads funding add-ons"
check_contains ".claude/commands/subsidy-fit.md" "add_ons[].required_rules" "subsidy-fit honors add-on required rules"
check_contains ".claude/commands/subsidy-fit.md" "funding.combinations[]" "subsidy-fit honors combination caps"
# Wave: walkthrough script gaps.
check_contains ".claude/commands/subsidy-fit.md" '`chosen_funding` を `null` のまま `state=fit_done` に進めてよい' "fit allows undecided add-ons"
check_contains ".claude/commands/subsidy-fit.md" '一部の特例だけ決めた場合も、全部が決まるまでは `null`' "fit preserves partial decisions without selecting funding"
check_contains ".claude/commands/subsidy-fit.md" 'AI は「使わない」に倒さない' "fit does not substitute declining add-ons"
check_contains ".claude/commands/subsidy-fit.md" '**`/verify` に進む前に確定が必要**' "fit requires funding decisions before verify"
check_contains ".claude/commands/subsidy-fit.md" '未達時の取扱い・返還義務など判断材料になる clause を原文で示し' "fit shows source clauses for undecided add-ons"

check_contains ".claude/commands/subsidy-fit.md" "chosen_funding" "subsidy-fit records chosen funding"
check_contains ".claude/commands/subsidy-fit.md" '"base": true' "subsidy-fit chosen funding base"
check_contains ".claude/commands/subsidy-fit.md" "addon_ids" "subsidy-fit chosen funding add-ons"
check_contains ".claude/commands/subsidy-fit.md" "state" "subsidy-fit updates application state"
check_contains ".claude/commands/subsidy-fit.md" "fit_done" "subsidy-fit sets fit_done state"
check_contains ".claude/commands/subsidy-fit.md" "input/subsidy-fit.md" "subsidy-fit writes fit memo"
check_contains ".claude/commands/subsidy-fit.md" "/ingest-guidelines" "subsidy-fit routes missing spec to ingest"
check_contains ".claude/commands/subsidy-fit.md" "/plan-deliverables" "subsidy-fit routes next step to plan-deliverables"
check_contains ".claude/commands/subsidy-fit.md" "作成者は顧客本人" "subsidy-fit retains customer author guardrail"
check_contains ".claude/commands/subsidy-fit.md" "行政書士法" "subsidy-fit retains legal guardrail"
check_contains ".claude/commands/subsidy-fit.md" "要件・数値は募集要項が正" "subsidy-fit retains official requirements priority"
check_contains ".claude/commands/subsidy-fit.md" "[要確認]" "subsidy-fit retains unknown facts marker"
no_placeholder ".claude/commands/subsidy-fit.md"

# Wave: cmd-draft-section-spec
check_contains ".claude/commands/draft-section.md" "input/current-application.json" "draft-section reads current application"
check_contains ".claude/commands/draft-section.md" "current-application.json" "draft-section mentions current-application.json"
check_contains ".claude/commands/draft-section.md" "state=planned" "draft-section routes unplanned state"
check_contains ".claude/commands/draft-section.md" "/plan-deliverables" "draft-section routes to plan-deliverables"
check_contains ".claude/commands/draft-section.md" "spec_path" "draft-section uses spec path"
check_contains ".claude/commands/draft-section.md" "produced_by=ai_draftable" "draft-section filters AI draftable deliverables"
check_contains ".claude/commands/draft-section.md" "deliverables[]" "draft-section reads spec deliverables"
check_contains ".claude/commands/draft-section.md" "sections[]" "draft-section reads spec sections"
check_contains ".claude/commands/draft-section.md" "review_criteria" "draft-section quotes review criteria"
check_contains ".claude/commands/draft-section.md" "input/drafts/" "draft-section writes drafts directory"
check_contains ".claude/commands/draft-section.md" "input/drafts/<subsidy_id>/<section_id>.md" "draft-section deterministic draft path"
check_contains ".claude/commands/draft-section.md" "## 叩き台" "draft-section uses counted draft body heading"
check_contains ".claude/commands/draft-section.md" "deliverable_id" "draft-section frontmatter deliverable id"
check_contains ".claude/commands/draft-section.md" "section_id" "draft-section frontmatter section id"
check_contains ".claude/commands/draft-section.md" "drafted_at" "draft-section frontmatter drafted timestamp"
check_contains ".claude/commands/draft-section.md" "knowledge/lessons/" "draft-section reads lessons"
check_contains ".claude/commands/draft-section.md" "state" "draft-section updates application state"
check_contains ".claude/commands/draft-section.md" "drafting" "draft-section sets drafting state"
check_contains ".claude/commands/draft-section.md" "bash tools/check-spec.sh" "draft-section can check confirmed spec"
check_contains ".claude/commands/draft-section.md" "/verify" "draft-section routes next to verify"
check_contains ".claude/commands/draft-section.md" "これは叩き台、確定は顧客本人" "draft-section retains draft guardrail after spec refactor"
check_contains ".claude/commands/draft-section.md" "数値根拠なき主張は [要確認]" "draft-section retains evidence guardrail after spec refactor"
no_placeholder ".claude/commands/draft-section.md"

# Wave: cmd-review-refocus
check_contains ".claude/commands/review.md" "/verify" "review routes mechanical checks to verify"
check_contains ".claude/commands/review.md" "字数・網羅・参照整合" "review separates mechanical draft checks"
check_contains ".claude/commands/review.md" "clause_id" "review requires clause ids for guideline judgments"
check_contains ".claude/commands/review.md" "quoted_text" "review requires quoted text for clause verification"
check_contains ".claude/commands/review.md" "clauses[].text" "review verifies against spec clause text"
check_contains ".claude/commands/review.md" "完全一致の部分文字列" "review requires exact substring quotes"
check_contains ".claude/commands/review.md" "NFKC" "review documents normalization before quote matching"
check_contains ".claude/commands/review.md" "捏造リスク" "review flags unlocatable quotes as fabrication risk"
check_contains ".claude/commands/review.md" "定性レビュー" "review is qualitative"
check_contains ".claude/commands/review.md" "input/reviews/" "review keeps output in reviews directory"
no_placeholder ".claude/commands/review.md"

# Wave: cmd-finalize-verify-gate
check_contains ".claude/commands/finalize.md" "input/checks/verify-report.md" "finalize requires verify report"
check_contains ".claude/commands/finalize.md" "verify-report.md" "finalize mentions verify report"
check_contains ".claude/commands/finalize.md" "spec_check=green" "finalize requires green spec check"
check_contains ".claude/commands/finalize.md" "draft_check=green" "finalize requires green draft check"
check_contains ".claude/commands/finalize.md" "draft_bodies_sha256" "finalize checks draft body hash"
check_contains ".claude/commands/finalize.md" "最新 draft" "finalize prevents stale draft checks"
check_contains ".claude/commands/finalize.md" "再計算" "finalize recomputes draft hash"
check_contains ".claude/commands/finalize.md" "/verify" "finalize routes stale checks to verify"
check_contains ".claude/commands/finalize.md" "input/current-application.json" "finalize reads current application"
check_contains ".claude/commands/finalize.md" "state=finalized" "finalize sets finalized state"
check_contains ".claude/commands/finalize.md" "input/deliverables.md" "finalize uses deliverables view"
check_contains ".claude/commands/finalize.md" "AIと作る成果物の最終確認" "finalize checks AI deliverables"
check_contains ".claude/commands/finalize.md" "人がやること消し込み" "finalize checks human task completion"
check_contains ".claude/commands/finalize.md" "hard 締切" "finalize checks hard deadlines"
check_contains "docs/manual.md" "draft_bodies_sha256" "manual finalize explains draft hash gate"
no_placeholder ".claude/commands/finalize.md"
no_placeholder "docs/manual.md"

# Wave: cmd-setup-start-refresh
check_contains ".claude/commands/setup.md" "python3" "setup checks python3 availability"
check_contains ".claude/commands/setup.md" "python3 --version" "setup runs python3 version self-check"
check_contains ".claude/commands/setup.md" "tools/check-*.sh" "setup explains python3 powers check scripts"
check_contains ".claude/commands/setup.md" "公式インストーラー" "setup points missing python3 to official installer"
check_contains ".claude/commands/start.md" "/ingest-guidelines" "start references ingest-guidelines flow"
check_contains ".claude/commands/start.md" "/plan-deliverables" "start references plan-deliverables flow"
check_contains ".claude/commands/start.md" "/verify" "start references verify flow"
check_contains ".claude/commands/start.md" "/retrospect" "start references retrospect flow"
check_contains ".claude/commands/start.md" "input/current-application.json" "start references current application state file"
check_contains ".claude/commands/start.md" "specs/" "start references bundled specs entry"
check_contains ".claude/commands/start.md" "育成層" "start explains growth layer"
check_contains ".claude/commands/start.md" "knowledge/" "start references knowledge directory"
check_contains ".claude/commands/start.md" "my-*" "start references my-* commands"
no_placeholder ".claude/commands/setup.md"
no_placeholder ".claude/commands/start.md"

# Wave: two-layer-update-core
check_file "core-manifest.json" 1000
check_json "core-manifest.json"
check_contains "core-manifest.json" "\"tools/validate.sh\"" "core manifest includes validate"

if VALIDATE_INTERNAL_ONLY_PATHS="${INTERNAL_ONLY_PATHS[*]}" python3 - <<'PY'
import json
import os
import pathlib
import stat
import sys

root = pathlib.Path(".")
internal_only = os.environ.get("VALIDATE_INTERNAL_ONLY_PATHS", "").split()
manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
errors = []

def is_internal_only(rel):
    for entry in internal_only:
        if rel == entry or rel.startswith(f"{entry}/"):
            return True
    return False

paths = manifest.get("core_paths")
if "manifest_version" not in manifest:
    errors.append("manifest_version missing")
if not isinstance(paths, list) or not paths:
    errors.append("core_paths must be a non-empty array")
    paths = []

seen = set()
for raw in paths:
    if not isinstance(raw, str):
        errors.append(f"non-string core path: {raw!r}")
        continue
    rel = raw
    pure = pathlib.PurePosixPath(rel)
    if not rel or rel.strip() != rel:
        errors.append(f"invalid whitespace in core path: {rel!r}")
    if "\\" in rel:
        errors.append(f"backslash in core path: {rel}")
    if pure.is_absolute() or any(part in ("", ".", "..") for part in pure.parts):
        errors.append(f"core path must be normalized relative path: {rel}")
    if any(ch in rel for ch in "*?[]"):
        errors.append(f"glob syntax in core path: {rel}")
    if rel.startswith("input/") or rel == "input":
        errors.append(f"input path must not be core: {rel}")
    if rel.startswith("knowledge/") or rel == "knowledge":
        errors.append(f"knowledge path must not be core: {rel}")
    if is_internal_only(rel):
        errors.append(f"internal-only path must not be core: {rel}")
        continue
    if rel.startswith(".claude/commands/my-") or "/my-" in rel:
        errors.append(f"my-* command path must not be core: {rel}")
    if rel == ".update-core-state.json":
        errors.append(".update-core-state.json must not be core")
    if rel in seen:
        errors.append(f"duplicate core path: {rel}")
    seen.add(rel)
    path = root / rel
    # Explicit stat keeps access errors visible on Python 3.14 as well.
    try:
        regular_file = stat.S_ISREG(path.stat().st_mode)
    except FileNotFoundError:
        regular_file = False
    except OSError as error:
        errors.append(f"cannot stat core path: {rel}: {error}")
        continue
    if not regular_file:
        errors.append(f"core path is not an existing regular file: {rel}")

expected = set()

def collect_core_files(directory):
    try:
        with os.scandir(str(directory)) as entries:
            for entry in entries:
                path = directory / entry.name
                rel = path.as_posix()
                # Prune internal paths before any stat or descent into the entry.
                if (is_internal_only(rel) or rel.startswith(".claude/commands/my-")
                        or "__pycache__" in path.parts):
                    continue
                try:
                    if entry.is_dir(follow_symlinks=False):
                        collect_core_files(path)
                    elif path.suffix != ".pyc" and stat.S_ISREG(path.stat().st_mode):
                        expected.add(rel)
                except FileNotFoundError:
                    # A path removed from the worktree is not a current file.
                    continue
                except OSError as error:
                    errors.append(f"cannot stat core candidate: {rel}: {error}")
    except FileNotFoundError:
        return
    except OSError as error:
        errors.append(f"cannot scan core directory: {directory}: {error}")

for base in (".claude/commands", "schemas", "specs", "tools", "templates", "docs"):
    collect_core_files(root / base)
expected.update({
    ".gitattributes",
    "AGENTS.md",
    "CHANGELOG.md",
    "CLAUDE.md",
    "CODE_OF_CONDUCT.md",
    "CONTRIBUTING.md",
    "LICENSE",
    "NOTICE",
    "ROADMAP.md",
    "README.md",
    "SECURITY.md",
    "TERMS.md",
    "TRADEMARK.md",
    "core-manifest.json",
})

for rel in sorted(expected - seen):
    errors.append(f"core manifest missing current core file: {rel}")

if errors:
    for error in errors:
        print(error, file=sys.stderr)
    raise SystemExit(1)
PY
then
  ok
else
  bad "core-manifest.json core_paths invalid"
fi

check_file "tools/update-core.sh" 400
check_file "tools/lib/update_core.py" 8000
check_file "tools/test-update-core.sh" 5000
check_in_order "tools/test-update-core.sh" "manifest regression checks files inside pyc directories" \
  'test_manifest_pyc_directory_missing() {' $'\ntest_manifest_pyc_directory_missing\n'
check_contains "tools/update-core.sh" "--dry-run" "update-core documents dry-run"
check_contains "tools/update-core.sh" "--apply" "update-core documents apply"
check_contains "tools/update-core.sh" "--repo-root <dir>" "update-core documents an explicit repo root"
check_contains "tools/lib/update_core.py" "user-modified" "update-core implements user-modified status"
check_contains "tools/lib/update_core.py" ".update-core-state.json" "update-core stores previous state"
check_contains "tools/lib/update_core.py" "--generate-state" "update-core can generate export baseline state"
check_contains "tools/lib/update_core.py" "--adopt-ancestor" "update-core can adopt an installed-version ancestor"
check_contains "tools/lib/update_core.py" "unknown-ancestor" "update-core distinguishes missing ancestor state"
check_contains "tools/lib/update_core.py" "if value == STATE_FILE" "update-core rejects state file in core_paths"
check_contains "tools/test-update-core.sh" "--dry-run" "update-core test exercises dry-run"
check_contains "tools/test-update-core.sh" "--apply" "update-core test exercises apply"
check_contains "tools/test-update-core.sh" "user-modified" "update-core test exercises user modified skip"
check_contains "tools/test-update-core.sh" "SEEDED FIRST-RUN" "update-core test covers state-seeded first run"

if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  check_contains "tools/release/export.sh" "--generate-state" "export generates update-core state before commit"
  check_contains "tools/release/test-export.sh" ".update-core-state.json" "export test validates update-core state"
fi

if [ "$VALIDATE_INTERNAL_MODE" = "0" ]; then
  check_file ".update-core-state.json" 100
fi
if [ -f ".update-core-state.json" ]; then
  if python3 - <<'PY'
import json
import pathlib
import re

manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
state_text = pathlib.Path(".update-core-state.json").read_text(encoding="utf-8")
if not state_text.endswith("\n"):
    raise SystemExit("state file must end with newline")
state = json.loads(state_text)
if state.get("state_version") != 1:
    raise SystemExit("state_version must be 1")
files = state.get("files")
if not isinstance(files, dict):
    raise SystemExit("files must be an object")
if list(files) != sorted(files):
    raise SystemExit("state file keys must be sorted")
core_paths = manifest.get("core_paths")
if not isinstance(core_paths, list) or not core_paths:
    raise SystemExit("core_paths must be a non-empty array")
if ".update-core-state.json" in core_paths:
    raise SystemExit(".update-core-state.json must not be in core_paths")
invalid_paths = []
for relative_path in files:
    pure = pathlib.PurePosixPath(relative_path)
    if (
        not isinstance(relative_path, str)
        or not relative_path
        or relative_path.strip() != relative_path
        or "\\" in relative_path
        or pure.is_absolute()
        or any(part in ("", ".", "..") for part in pure.parts)
        or any(ch in relative_path for ch in "*?[]")
        or relative_path == ".update-core-state.json"
        or relative_path == "input"
        or relative_path.startswith("input/")
        or relative_path == "knowledge"
        or relative_path.startswith("knowledge/")
        or relative_path.startswith(".claude/commands/my-")
        or "/my-" in relative_path
    ):
        invalid_paths.append(relative_path)
if invalid_paths:
    raise SystemExit(f"invalid state paths: {invalid_paths}")
bad_hashes = [
    relative_path
    for relative_path, digest in files.items()
    if not isinstance(digest, str) or re.fullmatch(r"[0-9a-f]{64}", digest) is None
]
if bad_hashes:
    raise SystemExit(f"invalid state sha256 entries: {bad_hashes}")
PY
  then
    ok
  else
    bad ".update-core-state.json format invalid"
  fi
fi

if [ "${SAITA_UPDATE_CORE_NESTED_VALIDATE:-0}" = "1" ]; then
  ok
elif bash tools/test-update-core.sh >/dev/null; then
  ok
else
  bad "tools/test-update-core.sh failed"
fi

no_placeholder "core-manifest.json"
no_placeholder "tools/update-core.sh"
no_placeholder "tools/lib/update_core.py"
no_placeholder "tools/test-update-core.sh"
no_placeholder "docs/manual.md"

# Wave: docs-growing-guide-and-manual
check_file "docs/ハーネスの育て方.md" 3000
check_contains "docs/ハーネスの育て方.md" "core-manifest.json" "growing guide explains core manifest"
check_contains "docs/ハーネスの育て方.md" "update-core.sh" "growing guide explains update-core"
check_contains "docs/ハーネスの育て方.md" "my-" "growing guide explains my-* commands"
check_contains "docs/ハーネスの育て方.md" "knowledge/" "growing guide explains knowledge layer"
check_contains "docs/ハーネスの育て方.md" "育成層" "growing guide explains growth layer"
check_contains "docs/ハーネスの育て方.md" "dry-run" "growing guide explains dry-run before apply"

check_contains "docs/manual.md" "/ingest-guidelines" "manual includes ingest-guidelines in new flow"
check_contains "docs/manual.md" "/plan-deliverables" "manual includes plan-deliverables in new flow"
check_contains "docs/manual.md" "/verify" "manual includes verify in new flow"
check_contains "docs/manual.md" "/retrospect" "manual includes retrospect in new flow"
check_contains "docs/manual.md" "同梱データを使う（近道）" "manual explains bundled shortcut"
check_contains "docs/manual.md" "公募要領から読み込む（標準）" "manual explains standard guidelines entry"
check_contains "docs/manual.md" "current-application.json" "manual explains current application state"
check_contains "docs/manual.md" "docs/ハーネスの育て方.md" "manual references growing guide"

check_contains "README.md" "ingest-guidelines" "README mentions ingest-guidelines"
check_contains "README.md" "retrospect" "README mentions retrospect"
check_contains "README.md" "schemas/" "README mentions schemas"
check_contains "README.md" "specs/" "README mentions specs"
check_contains "README.md" "knowledge/" "README mentions knowledge"
check_contains "README.md" "core-manifest.json" "README mentions core manifest"

check_contains "docs/faq.md" "spec とは何か" "FAQ explains spec"
check_contains "docs/faq.md" "confirmation" "FAQ explains confirmation"
check_contains "docs/faq.md" "current-application.json" "FAQ explains current application"
check_contains "docs/faq.md" "update-core" "FAQ explains update-core"
check_contains "docs/faq.md" "knowledge/" "FAQ explains knowledge"

check_contains "templates/補助金要件マッピング.md" "JSON spec が機械照合の正本" "requirement mapping positions spec as machine SSoT"
check_contains "templates/補助金要件マッピング.md" "spec field" "requirement mapping maps spec fields"

check_relative_links "README.md"
check_relative_links "docs/manual.md"
check_relative_links "docs/faq.md"
no_placeholder "docs/ハーネスの育て方.md"

# Wave: worked-example-v2
check_file "examples/worked-example/pack/spec.sample.json" 4000
check_file "examples/worked-example/pack/spec.sample.confirmation.json" 500
check_file "examples/worked-example/current-application.sample.json" 300
check_file "examples/worked-example/drafts-sample/current-challenge.md" 100
check_file "examples/worked-example/drafts-sample/short-summary.md" 100
check_file "examples/worked-example/verify-report.sample.md" 1000
check_file "examples/worked-example/record.sample.json" 500

for json_file in \
  examples/worked-example/pack/spec.sample.json \
  examples/worked-example/pack/spec.sample.confirmation.json \
  examples/worked-example/current-application.sample.json \
  examples/worked-example/record.sample.json; do
  check_json "$json_file"
done

check_contains "examples/worked-example/pack/spec.sample.json" '"schema_version": "3.0"' "worked example spec v3 schema version"
check_contains "schemas/subsidy-spec.schema.json" '"schema_version": { "type": "string", "const": "3.0" }' "subsidy spec schema version is fixed at 3.0"
check_contains "examples/worked-example/pack/spec.sample.json" '"status": "confirmed"' "worked example spec confirmed status"
check_contains "examples/worked-example/pack/spec.sample.json" '"event_kind": "application_deadline"' "worked example spec application deadline"
check_contains "examples/worked-example/pack/spec.sample.json" '"max_chars": 30' "worked example spec includes 30-char section"
check_contains "examples/worked-example/pack/spec.sample.json" '"predicate"' "worked example spec includes predicate"
check_contains "examples/worked-example/pack/spec.sample.json" '"deliverable_id": "plan-doc"' "worked example spec plan deliverable"
check_contains "examples/worked-example/pack/spec.sample.json" '"deliverable_id": "estimate-attachment"' "worked example spec attachment deliverable"
check_contains "examples/worked-example/pack/spec.sample.confirmation.json" "spec_sha256" "worked example confirmation pins spec sha"
check_contains "examples/worked-example/pack/spec.sample.confirmation.json" '"state": "confirmed"' "worked example confirmation items confirmed"
check_spec_confirmation_binding "examples/worked-example/pack/spec.sample.json" "examples/worked-example/pack/spec.sample.confirmation.json"

check_contains "examples/worked-example/current-application.sample.json" '"state": "verified"' "worked example current application verified"
check_contains "examples/worked-example/current-application.sample.json" '"chosen_funding"' "worked example current application chosen funding"
check_contains "examples/worked-example/current-application.sample.json" "draft_bodies_sha256" "worked example current application draft hash"
check_contains "examples/worked-example/drafts-sample/current-challenge.md" "deliverable_id: plan-doc" "worked example draft frontmatter deliverable"
check_contains "examples/worked-example/drafts-sample/current-challenge.md" "section_id: current-challenge" "worked example current-challenge section id"
check_contains "examples/worked-example/drafts-sample/current-challenge.md" "## 叩き台" "worked example current-challenge draft body"
check_contains "examples/worked-example/drafts-sample/short-summary.md" "section_id: short-summary" "worked example short-summary section id"
check_contains "examples/worked-example/drafts-sample/short-summary.md" "## 叩き台" "worked example short-summary draft body"

check_contains "examples/worked-example/verify-report.sample.md" '```json' "worked example verify report fenced json header"
check_contains "examples/worked-example/verify-report.sample.md" '"spec_check": "green"' "worked example verify report green spec"
check_contains "examples/worked-example/verify-report.sample.md" '"draft_check": "green"' "worked example verify report green drafts"
check_contains "examples/worked-example/verify-report.sample.md" "draft_bodies_sha256" "worked example verify report draft hash"
check_contains "examples/worked-example/record.sample.json" '"result": "pending"' "worked example record pending result"
check_contains "examples/worked-example/record.sample.json" '"lessons"' "worked example record lessons"
check_contains "examples/worked-example/README.md" "/retrospect" "worked example README mentions retrospect"
check_contains "examples/worked-example/README.md" "spec.sample.json" "worked example README mentions sample spec"
check_contains "examples/worked-example/README.md" "verify-report.sample.md" "worked example README mentions verify report"

if bash tools/check-spec.sh examples/worked-example/pack/spec.sample.json >/dev/null 2>&1; then
  ok
else
  bad "tools/check-spec.sh must pass on examples/worked-example/pack/spec.sample.json"
fi

if bash tools/check-drafts.sh examples/worked-example/pack/spec.sample.json examples/worked-example/drafts-sample >/dev/null 2>&1; then
  ok
else
  bad "tools/check-drafts.sh must pass on examples/worked-example/drafts-sample"
fi

if actual_worked_hash="$(bash tools/draft-hash.sh examples/worked-example/pack/spec.sample.json examples/worked-example/drafts-sample 2>/dev/null)" && python3 - "$actual_worked_hash" <<'PY'
import json
import pathlib
import re
import sys

root = pathlib.Path(".")
actual = sys.argv[1]
app = json.loads((root / "examples/worked-example/current-application.sample.json").read_text(encoding="utf-8"))
report_text = (root / "examples/worked-example/verify-report.sample.md").read_text(encoding="utf-8")
match = re.match(r"\A```json\n(.*?)\n```\n", report_text, re.S)
if not match:
    print("verify report must start with fenced json", file=sys.stderr)
    raise SystemExit(1)
report = json.loads(match.group(1))

if app.get("draft_bodies_sha256") != actual or report.get("draft_bodies_sha256") != actual:
    print("draft_bodies_sha256 mismatch across current application, report, and drafts", file=sys.stderr)
    raise SystemExit(1)
PY
then
  ok
else
  bad "worked example draft hash mismatch"
fi

for f in \
  examples/worked-example/README.md \
  examples/worked-example/pack/spec.sample.json \
  examples/worked-example/pack/spec.sample.confirmation.json \
  examples/worked-example/current-application.sample.json \
  examples/worked-example/drafts-sample/current-challenge.md \
  examples/worked-example/drafts-sample/short-summary.md \
  examples/worked-example/verify-report.sample.md \
  examples/worked-example/record.sample.json; do
  no_placeholder "$f"
done

# Wave: review3-fixes
check_contains "tools/lib/update_core.py" "previous_hash is None" "update-core first-run classifies unknown local differences as user-modified"
check_contains "tools/lib/update_core.py" "--force-file" "update-core warning explains force-file override"
check_contains "tools/test-update-core.sh" "FIRST-RUN" "update-core test covers first-run local edits"
check_contains "tools/test-update-core.sh" "WARN: skipped user-modified docs/manual.md" "update-core first-run skip assertion"

check_contains "tools/lib/check_spec.py" "required_confirmation_field_paths" "check-spec derives confirmation coverage paths"
check_contains "tools/lib/check_spec.py" "missing or empty source_clauses" "check-spec requires fact-bearing source clauses"
check_contains "tools/lib/check_spec.py" "validate_predicate" "check-spec validates predicate AST shape"
check_contains "tools/lib/check_spec.py" "unknown depends_on reference" "check-spec validates deliverable depends_on references"
check_contains "tools/lib/check_spec.py" "DOCUMENT_ID_RE" "check-spec uses schema-compatible document id pattern"
check_contains "tools/lib/predicate.py" "VALID_OPS" "predicate evaluator rejects invalid operators as unknown"
check_contains "tools/lib/predicate.py" "and items else UNKNOWN" "predicate evaluator treats empty all/any as unknown"
check_contains "tools/test-check-spec.sh" "assert_check_spec_fails_with" "check-spec tests assert expected substrings"
check_contains "tools/test-check-spec.sh" "not-unknown" "predicate Kleene not unknown test"
check_contains "tools/test-check-spec.sh" "predicate-invalid-empty-all" "predicate invalid AST fixture test"

for f in \
  tools/fixtures/spec/confirmation-missing-path.json \
  tools/fixtures/spec/confirmation-missing-path.confirmation.json \
  tools/fixtures/spec/source-clauses-empty.json \
  tools/fixtures/spec/bad-depends-on.json \
  tools/fixtures/spec/predicate-kleene.json \
  tools/fixtures/spec/predicate-application-scope.json \
  tools/fixtures/spec/predicate-invalid-empty-all.json \
  tools/fixtures/spec/predicate-invalid-empty-any.json \
  tools/fixtures/spec/predicate-invalid-missing-value.json; do
  check_file "$f" 100
  check_json "$f"
  no_placeholder "$f"
done

for application_fixture in \
  tools/fixtures/applications/chosen-funding-wage-up.json \
  tools/fixtures/applications/subsidy-id-mismatch.json \
  tools/fixtures/applications/spec-version-mismatch.json; do
  check_file "$application_fixture" 1
  check_json "$application_fixture"
  no_placeholder "$application_fixture"
done

check_contains "tools/fixtures/spec/good-spec.confirmation.json" "deliverables.deliverable-1.sections.section-1.max_chars" "good spec confirmation covers section max chars"
check_contains "examples/worked-example/pack/spec.sample.confirmation.json" "funding.base_award" "worked example confirmation covers funding base"
check_contains "examples/worked-example/pack/spec.sample.confirmation.json" "deliverables.plan-doc.sections.current-challenge.max_chars" "worked example confirmation covers all limited sections"
check_contains "specs/jizokuka-20/jizokuka-20.confirmation.json" "mirasapo-guide" "jizokuka confirmation note explains mirasapo basis"
if grep -qF -- "status=draftの理由" "specs/jizokuka-20/jizokuka-20.confirmation.json"; then
  bad "jizokuka confirmation note must not describe confirmed spec as status=draft"
else
  ok
fi

check_contains ".claude/commands/verify.md" "spec_sha256" "verify report records spec hash"
check_contains ".claude/commands/verify.md" "spec_version" "verify report records spec version"
check_contains ".claude/commands/finalize.md" "spec_sha256" "finalize recomputes spec hash"
check_contains ".claude/commands/finalize.md" "bash tools/check-spec.sh <spec_path>" "finalize reruns check-spec on current spec"
check_contains "examples/worked-example/verify-report.sample.md" "spec_sha256" "worked example verify report records spec hash"
check_contains "examples/worked-example/verify-report.sample.md" "spec_version" "worked example verify report records spec version"



# Wave: e2e-fixes
check_file "tools/draft-hash.sh" 300
check_contains "core-manifest.json" "\"tools/draft-hash.sh\"" "core manifest includes draft-hash"
check_contains ".claude/commands/verify.md" "tools/draft-hash.sh" "verify uses draft-hash script"
check_contains ".claude/commands/finalize.md" "tools/draft-hash.sh" "finalize uses draft-hash script"
check_contains "tools/lib/check_drafts.py" "next same-level" "check-drafts stops body at next same-level heading"
check_contains "tools/lib/check_drafts.py" "draft_bodies_sha256" "check-drafts exposes shared draft hash"
check_contains "tools/fixtures/drafts/drafts-good/section-2.md" "## 顧客本人が確認・修正する点" "draft fixture covers post-body heading"
check_contains "tools/fixtures/spec/good-spec.json" "\"optional\": true" "good spec fixture includes optional section"
check_contains "tools/test-check-drafts.sh" "optional section" "check-drafts test covers optional section without WARN"
check_contains "schemas/subsidy-spec.schema.json" "\"optional\"" "schema supports optional section flag"
check_contains "specs/jizokuka-20/jizokuka-20.json" "\"optional\": true" "jizokuka optional section marked"
check_contains "specs/jizokuka-20/jizokuka-20.confirmation.json" "funding.combinations.invoice+wage-increase" "confirmation combination field path is id-based"
check_contains "tools/lib/check_spec.py" "unconfirmed required item" "check-spec reports open required confirmations clearly"
check_contains "tools/lib/check_spec.py" "invalid confirmation state" "check-spec still rejects unknown confirmation states"
check_contains ".claude/commands/ingest-guidelines.md" 'max_chars` または `max_pages` が `null` ではないセクション' "ingest confirmation guidance matches checker limited sections"
check_contains ".gitignore" "__pycache__/" "gitignore excludes python cache"

if draft_hash="$(bash tools/draft-hash.sh examples/worked-example/pack/spec.sample.json examples/worked-example/drafts-sample 2>/dev/null)" && [[ "$draft_hash" =~ ^[0-9a-f]{64}$ ]]; then
  ok
else
  bad "tools/draft-hash.sh must output one 64-hex hash on worked example"
fi

if spec_output="$(bash tools/check-spec.sh tools/fixtures/spec/good-spec.json 2>&1)" && printf '%s\n' "$spec_output" | grep -q '^OK:'; then
  ok
else
  bad "tools/check-spec.sh green output must include OK"
fi

if drafts_output="$(bash tools/check-drafts.sh tools/fixtures/spec/good-spec.json tools/fixtures/drafts/drafts-good 2>&1)" && printf '%s\n' "$drafts_output" | grep -q '^OK:' && ! printf '%s\n' "$drafts_output" | grep -q '^WARN:'; then
  ok
else
  bad "tools/check-drafts.sh green output must include OK and skip optional-section WARN"
fi

# Wave: flow-reorder-core
check_file ".claude/commands/select-subsidy.md" 3000

if [ "$(sed -n '1p' ".claude/commands/select-subsidy.md")" = "---" ] &&
   sed -n '2,/^---$/p' ".claude/commands/select-subsidy.md" | grep -q '^description:'; then
  ok
else
  bad ".claude/commands/select-subsidy.md missing YAML frontmatter description"
fi

check_contains ".claude/commands/select-subsidy.md" "specs/<id>.json" "select-subsidy selects bundled spec path"
check_contains ".claude/commands/select-subsidy.md" '原本をダウンロード' "A2 script guidance"
check_contains ".claude/commands/select-subsidy.md" '答えは本人が出し' "A3 script guidance"
check_contains ".claude/commands/select-subsidy.md" '同梱メモに不足する必須要素' "A4 script guidance"
check_contains ".claude/commands/select-subsidy.md" "input/current-application.json" "select-subsidy writes current application"
check_contains ".claude/commands/select-subsidy.md" "state=spec_confirmed" "select-subsidy initializes spec_confirmed"
check_contains ".claude/commands/select-subsidy.md" '"chosen_funding": null' "select-subsidy leaves chosen funding null"
check_contains ".claude/commands/select-subsidy.md" "/intake" "select-subsidy routes next to intake"
check_contains ".claude/commands/select-subsidy.md" "作成者は顧客本人" "select-subsidy customer author guardrail"
check_contains ".claude/commands/select-subsidy.md" "行政書士法" "select-subsidy legal guardrail"
check_contains ".claude/commands/select-subsidy.md" "[要確認]" "select-subsidy unknown facts marker"

check_contains ".claude/commands/intake.md" "spec 駆動" "intake describes spec-driven hearing"
check_contains ".claude/commands/intake.md" "confirmed spec を読み込み" "intake instructs reading confirmed spec"
check_contains ".claude/commands/intake.md" "eligibility.rules[]" "intake prioritizes rules-driven company facts"
check_contains ".claude/commands/intake.md" "scope=profile" "intake prioritizes profile predicate keys"
check_contains ".claude/commands/intake.md" "kind=scoring" "intake prioritizes scoring items"
check_contains ".claude/commands/intake.md" "選択済み補助金の spec エコー" "intake replaces subsidy-field section with spec echo"
check_contains ".claude/commands/intake.md" "state=spec_confirmed" "intake precondition is spec_confirmed"
check_contains ".claude/commands/intake.md" "intake_done" "intake writes intake_done state"
check_contains ".claude/commands/intake.md" "/select-subsidy" "intake routes missing bundled spec selection"
check_contains ".claude/commands/intake.md" "--list-predicate-keys" "intake derives predicate keys from the spec mechanically"
check_contains ".claude/commands/intake.md" "目視の走査で代替したことにしない" "intake does not replace predicate key listing with visual inspection"
check_contains ".claude/commands/intake.md" '`confirm_phase` に `intake` を含む `scope=profile` のキー' "intake selects intake profile keys by confirm_phase"

check_contains ".claude/commands/ingest-guidelines.md" '次の作業は `/confirm-spec`' "ingest next command is confirm-spec"
check_contains ".claude/commands/ingest-guidelines.md" '会社プロフィールはこの後の `/intake`' "ingest no longer recommends intake before spec"
check_contains ".claude/commands/subsidy-fit.md" "state=intake_done" "subsidy-fit precondition is intake_done"
check_contains ".claude/commands/plan-deliverables.md" "state=intake_done" "plan-deliverables routes intake_done to subsidy-fit"
check_contains ".claude/commands/draft-section.md" "state=intake_done" "draft-section routes intake_done to subsidy-fit and planning"
check_contains ".claude/commands/verify.md" "/select-subsidy" "verify routes missing current application to select-subsidy"
check_contains ".claude/commands/finalize.md" "/select-subsidy" "finalize routes missing current application to select-subsidy"
check_contains ".claude/commands/retrospect.md" "state=spec_confirmed" "retrospect documents new first state for next applications"

check_contains "docs/manual.md" "/select-subsidy" "manual references select-subsidy"
check_contains "docs/manual.md" "spec_draft → spec_confirmed → intake_done → fit_done → planned → drafting → verified → finalized" "manual includes spec_draft state flow"
check_contains "core-manifest.json" "\".claude/commands/select-subsidy.md\"" "core manifest includes select-subsidy"

no_placeholder ".claude/commands/select-subsidy.md"
no_placeholder ".claude/commands/intake.md"
no_placeholder ".claude/commands/ingest-guidelines.md"
no_placeholder "templates/intake-questionnaire.md"
no_placeholder "docs/manual.md"

# Wave: descriptive entry names and ingestion-first guidance.
if python3 - <<'PY_ENTRY'
import pathlib
import re

paths = (
    ".claude/commands/start.md", ".claude/commands/select-subsidy.md",
    ".claude/commands/subsidy-fit.md", "docs/ai-agent-guide.md",
    "README.md", "README.en.md", "CLAUDE.md", "AGENTS.md",
)
for path in paths:
    text = pathlib.Path(path).read_text(encoding="utf-8")
    if re.search(r"入口[AB]", text):
        raise SystemExit(f"{path}: legacy entry label remains")

def section(text, heading):
    match = re.search(r"^## " + re.escape(heading) + r"\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    if match is None:
        raise SystemExit(f"missing section: {heading}")
    return match.group(1)

def ingestion_first(text, label):
    ingest = text.find("/ingest-guidelines")
    select = text.find("/select-subsidy")
    if not 0 <= ingest < select:
        raise SystemExit(f"{label}: ingestion must precede bundled selection")

start = pathlib.Path(".claude/commands/start.md").read_text(encoding="utf-8")
for heading in ("案内する作業順", "入口の選び方"):
    ingestion_first(section(start, heading), f"start {heading}")
readme = pathlib.Path("README.md").read_text(encoding="utf-8")
rows = "\n".join(line for line in section(readme, "基本フロー").splitlines() if line.startswith("|"))
ingestion_first(rows, "README flow table")
if "\n".join(readme.splitlines()[:40]).count("持続化") > 1:
    raise SystemExit("README first 40 lines repeat the bundled subsidy")
PY_ENTRY
then
  ok "descriptive entry names and ingestion-first guidance"
else
  bad "descriptive entry names and ingestion-first guidance"
fi
check_contains "README.md" '## 同梱している読み取り済みデータ' "README has bundled data section"

# Wave: flow-reorder-docs
check_in_order "README.md" "README quickstart uses spec-first flow" \
  '公募要領から読み込む（標準）: `/ingest-guidelines`' \
  '→ `/confirm-spec`' \
  '同梱データを使う（近道）: `/select-subsidy`' \
  '→ `/build-pack`' \
  '→ `/intake`' \
  '→ `/subsidy-fit`' \
  '→ `/plan-deliverables`' \
  '→ `/draft-section`' \
  '→ `/review`' \
  '→ `/verify`' \
  '→ `/finalize`' \
  '→ `/retrospect`'

check_in_order "README.md" "README flow table uses spec-first flow" \
  '| `/start`' \
  '| 公募要領から読み込む（標準）: `/ingest-guidelines`' \
  '| `/confirm-spec`' \
  '| 同梱データを使う（近道）: `/select-subsidy`' \
  '| `/build-pack`' \
  '| `/intake`' \
  '| `/subsidy-fit`' \
  '| `/plan-deliverables`' \
  '| `/draft-section`' \
  '| `/review`' \
  '| `/verify`' \
  '| `/finalize`' \
  '| `/retrospect`'

check_in_order "CLAUDE.md" "CLAUDE workflow uses spec-first flow" \
  '2. `/start`' \
  '3. 公募要領から読み込む（標準）: `/ingest-guidelines`' \
  '4. `/confirm-spec`' \
  '同梱データを使う（近道）: `/select-subsidy`' \
  '5. `/build-pack`' \
  '6. `/intake`' \
  '7. `/subsidy-fit`' \
  '8. `/plan-deliverables`' \
  '9. `/draft-section`' \
  '10. `/review`' \
  '11. `/verify`' \
  '12. `/finalize`' \
  '13. `/retrospect`'

check_in_order "docs/manual.md" "manual table uses spec-first flow" \
  '| 0A | 公募要領から読み込む（標準）: `/ingest-guidelines`' \
  '| 0B | `/confirm-spec`' \
  '| 0C | 同梱データを使う（近道）: `/select-subsidy`' \
  '| 0D | 任意: `/journey-map`' \
  '| 0E | `/build-pack`' \
  '| 1 | `/intake`' \
  '| 2 | `/subsidy-fit`' \
  '| 3 | `/plan-deliverables`' \
  '| 4 | `/draft-section`' \
  '| 5 | `/review`' \
  '| 6 | `/verify`' \
  '| 7 | `/finalize`' \
  '| 8 | `/retrospect`'

check_in_order "docs/manual.md" "manual command explanations use spec-first flow" \
  '### `/ingest-guidelines`' \
  '### `/confirm-spec`' \
  '### `/select-subsidy`' \
  '### `/build-pack`' \
  '### `/intake`' \
  '### `/subsidy-fit`' \
  '### `/plan-deliverables`' \
  '### `/draft-section`' \
  '### `/review`' \
  '### `/verify`' \
  '### `/finalize`' \
  '### `/retrospect`'

check_in_order "docs/faq.md" "FAQ command order uses spec-first flow" \
  '基本の順番は `/start` → 公募要領から読み込む（標準）: `/ingest-guidelines`' \
  '→ `/confirm-spec`' \
  '同梱データを使う（近道）: `/select-subsidy`' \
  '→ `/build-pack`' \
  '→ `/intake`' \
  '→ `/subsidy-fit`' \
  '→ `/plan-deliverables`' \
  '→ `/draft-section`' \
  '→ `/review`' \
  '→ `/verify`' \
  '→ `/finalize`' \
  '→ `/retrospect`'

check_in_order "docs/補助金の選び方.md" "subsidy-selection doc routes to spec before intake" \
  '`/ingest-guidelines`' \
  '`/confirm-spec`' \
  '`/select-subsidy`' \
  '`/build-pack`' \
  '`/intake`' \
  '`/subsidy-fit`'

check_in_order "docs/design/harness-ingest-loop.md" "design section 1 uses spec-first state transition" \
  '入口A: /select-subsidy' \
  '入口B: /ingest-guidelines' \
  'state=spec_draft' \
  '/confirm-spec ─' \
  'state=spec_confirmed' \
  '/build-pack ─' \
  '/intake ─' \
  'state=intake_done' \
  '/subsidy-fit'

check_in_order "docs/onboarding/00-はじめに.md" "onboarding overview uses spec-first flow" \
  '→ /start' \
  '公募要領から読み込む（標準）: /ingest-guidelines' \
  '→ /confirm-spec' \
  '同梱データを使う（近道）: /select-subsidy' \
  '→ /build-pack' \
  '→ /intake' \
  '→ /subsidy-fit' \
  '→ /plan-deliverables' \
  '→ /draft-section' \
  '→ /review' \
  '→ /verify' \
  '→ /finalize'

check_in_order "docs/テンプレートrepoの使い方.md" "template usage note uses spec-first flow" \
  '`/start`' \
  '`/select-subsidy`' \
  '`/ingest-guidelines`' \
  '`/confirm-spec`' \
  '`/build-pack`' \
  '`/intake`' \
  '`/subsidy-fit`' \
  '`/plan-deliverables`' \
  '`/draft-section`' \
  '`/review`' \
  '`/verify`' \
  '`/finalize`'

check_contains "README.md" "state=spec_confirmed" "README flow records spec_confirmed before intake"
check_contains "README.md" "state=intake_done" "README flow records intake_done after intake"
check_contains "docs/faq.md" "state=intake_done" "FAQ state list includes intake_done"
check_contains "docs/design/harness-ingest-loop.md" "state          spec_draft|spec_confirmed|intake_done|fit_done|planned|drafting|verified|finalized" "design current-application states use new order"
check_contains "docs/design/harness-ingest-loop.md" "spec_draft → spec_confirmed → intake_done → fit_done → planned → drafting → verified → finalized" "design state transition uses new order"

if grep -qF -- '基本の順番は `/start` → `/intake`' "docs/faq.md"; then
  bad "docs/faq.md still starts command order with /intake"
else
  ok
fi

if grep -qF -- '迷わなければ `/intake`' "README.md"; then
  bad "README.md still starts quickstart flow with /intake"
else
  ok
fi

if grep -qF -- '迷わなければ `/intake`' "docs/テンプレートrepoの使い方.md"; then
  bad "template usage note still starts flow with /intake"
else
  ok
fi

if grep -qF -- '注: 下記 §1 の図・状態遷移' "docs/design/harness-ingest-loop.md"; then
  bad "design doc still contains stale section-1 old-order note"
else
  ok
fi

# Wave: collaborator-residue-cleanup
check_contains "docs/collaborator-招待手順.md" '旧 `collaborator` 招待手順の置き換え' "retired collaborator guide is repurposed"
check_contains "docs/collaborator-招待手順.md" "非提出でも、ローカルで動く slash command" "result-report guide states core works without submission"
check_contains "docs/collaborator-招待手順.md" 'docs/governance/data-charter.md` §4-5' "result-report guide links charter sections"
check_contains "docs/collaborator-招待手順.md" 'TERMS.md` 第2条' "result-report guide links terms section 2"
check_contains "docs/licensing-tiers.md" "事業者直販" "licensing tiers direct business layer"
check_contains "docs/licensing-tiers.md" "支援者・B2B" "licensing tiers supporter B2B layer"
check_contains "docs/licensing-tiers.md" "提供側を利用者の private repo に共同作業者として招待することは利用条件ではありません" "licensing tiers rejects collaborator condition"
check_contains ".claude/commands/setup.md" '非提出を理由に `/start` への案内を止めない' "setup does not block on result-report non-submission"
check_contains "CLAUDE.md" "result-report 任意提出" "CLAUDE setup flow mentions result-report optional submission"
check_contains "docs/manual.md" "提供側を private repo に招待することは利用条件ではありません" "manual rejects collaborator condition"
check_contains "docs/onboarding/00-はじめに.md" "result-report 任意提出" "onboarding overview mentions result-report optional submission"
check_contains "docs/onboarding/01-githubアカウント作成.md" "提供側をあなたの private repo に共同作業者として招待することは利用条件ではありません" "GitHub onboarding rejects collaborator condition"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "result-report 任意提出" "repo onboarding mentions result-report optional submission"
check_contains "docs/改善ループ.md" "任意 result-report" "improvement loop uses optional result-report"

for f in \
  CLAUDE.md \
  docs/manual.md \
  docs/onboarding/00-はじめに.md \
  docs/onboarding/01-githubアカウント作成.md \
  docs/onboarding/03-このキットを自分のものにする.md \
  .claude/commands/setup.md \
  docs/licensing-tiers.md \
  docs/collaborator-招待手順.md; do
  if grep -qF -- "collaborator 招待確認" "$f" ||
     grep -qF -- "collaborator 未招待" "$f" ||
     grep -qF -- "collaborator 受入れ | **必須**" "$f" ||
     grep -qF -- "collaborator 受入れを利用条件" "$f" ||
     grep -qF -- "private repo の collaborator として招待していただきます" "$f"; then
    bad "$f still presents collaborator invite as a condition"
  else
    ok
  fi
done

# Wave: charter-artifacts-license-governance
check_contains "core-manifest.json" '"TRADEMARK.md"' "core manifest includes trademark policy"
check_contains "core-manifest.json" '"CONTRIBUTING.md"' "core manifest includes contributing guide"
check_contains "core-manifest.json" '"NOTICE"' "core manifest includes notice"
check_contains "core-manifest.json" '"docs/telemetry.md"' "core manifest includes telemetry disclosure"

check_file "TRADEMARK.md" 500
check_contains "TRADEMARK.md" "サイタくん" "trademark policy names Saita-kun"
check_contains "TRADEMARK.md" "商標" "trademark policy states trademark"
check_contains "TRADEMARK.md" "Apache-2.0" "trademark policy distinguishes Apache-2.0"
check_contains "TRADEMARK.md" "別レイヤー" "trademark policy separates license and trademark layers"

check_file "CONTRIBUTING.md" 500
check_contains "CONTRIBUTING.md" "DCO" "contributing guide requires DCO"
check_contains "CONTRIBUTING.md" "Signed-off-by" "contributing guide requires sign-off"
check_contains "CONTRIBUTING.md" "CLA" "contributing guide mentions CLA"
check_contains "CONTRIBUTING.md" "採用しません" "contributing guide rejects CLA"

check_file "NOTICE" 80
check_contains "NOTICE" "サイタくん (saita-kun-planner)" "notice names product"
check_contains "NOTICE" "日本補助金支援機構株式会社" "notice names copyright holder"
check_contains "NOTICE" "TRADEMARK.md" "notice references trademark policy"

check_file "docs/telemetry.md" 1000
check_contains "docs/telemetry.md" "任意" "telemetry disclosure states optional submission"
check_contains "docs/telemetry.md" "allowlist に相当する収集項目" "telemetry disclosure states allowlist"
check_contains "docs/telemetry.md" "何を集めないか（denylist）" "telemetry disclosure states denylist"
check_contains "docs/telemetry.md" "削除" "telemetry disclosure covers deletion"
check_contains "docs/telemetry.md" "consent" "telemetry disclosure covers consent"

check_contains "README.md" "TRADEMARK.md" "README deliverables include trademark policy"
check_contains "README.md" "CONTRIBUTING.md" "README deliverables include contributing guide"
check_contains "README.md" "NOTICE" "README deliverables include notice"
check_contains "README.md" "docs/telemetry.md" "README deliverables include telemetry disclosure"
check_contains "TERMS.md" '配布ライセンス（コード・テンプレの使用許諾）は `LICENSE` を参照' "TERMS keeps license pointer"

# Wave: reference-and-contradiction-pass
reference_scan_fail=0
for forbidden_ref in "docs/strategy/" "pivot-decision" "wave-plans" "harness-backlog"; do
  hits=$(grep -RFn --exclude='public-release-plan.md' -- "$forbidden_ref" docs README.md TERMS.md 2>/dev/null || true)
  if [ "$VALIDATE_INTERNAL_MODE" = "1" ] && [ -n "$hits" ]; then
    filtered_hits=""
    while IFS= read -r hit_line; do
      [ -n "$hit_line" ] || continue
      hit_path="${hit_line%%:*}"
      if ! is_internal_only_path "$hit_path"; then
        filtered_hits="${filtered_hits}${hit_line}"$'\n'
      fi
    done <<< "$hits"
    hits="${filtered_hits%$'\n'}"
  fi
  if [ -n "$hits" ]; then
    printf '%s\n' "$hits"
    reference_scan_fail=1
  fi
done
if [ "$reference_scan_fail" = "0" ]; then
  ok
else
  bad "public docs still reference removed internal planning documents"
fi

check_contains "TERMS.md" "result-report は任意提出です" "terms states result-report optionality"
check_contains "TERMS.md" "非提出でも、中核ハーネス" "terms states core works without result-report"
check_contains "TERMS.md" "公式サービスの付加価値" "terms ties benefits to added value"
check_contains "docs/data-policy.md" "result-report は任意提出です" "data policy states result-report optionality"
check_contains "docs/data-policy.md" "非提出でも、ローカルで動く中核ハーネス" "data policy states core works without result-report"
check_contains "docs/telemetry.md" "非提出でも、ハーネスのローカル機能" "telemetry states local features work without result-report"
check_contains "docs/licensing-tiers.md" "非提出でも中核機能は使える" "licensing tiers states core works without result-report"
check_contains "docs/collaborator-招待手順.md" "これは非提出者を中核機能から除外する条件ではありません" "result-report guide rejects condition wording"
check_contains "docs/faq.md" "result-report を出さないと使えないのか" "FAQ covers result-report optionality"
check_contains "docs/faq.md" "採否データ提出を無料利用の必須条件にするものではありません" "FAQ rejects result-data condition"
check_contains "docs/ハーネスの育て方.md" "採否データ提出をキット利用の必須条件にするものではありません" "growth guide rejects result-data condition"
check_contains "docs/design/カスタマージャーニー-01-接点.md" "採否データ提供をキット利用条件にしません" "customer journey rejects result-data condition"
no_placeholder "TERMS.md"
no_placeholder "docs/data-policy.md"
no_placeholder "docs/telemetry.md"
no_placeholder "docs/licensing-tiers.md"
no_placeholder "docs/collaborator-招待手順.md"
no_placeholder "docs/改善ループ.md"
no_placeholder "docs/design/harness-ingest-loop.md"
no_placeholder "docs/design/カスタマージャーニー-01-接点.md"
no_placeholder "docs/faq.md"
no_placeholder "docs/ハーネスの育て方.md"

# Wave: oss-community-files
check_contains "core-manifest.json" '"SECURITY.md"' "core manifest includes security policy"
check_contains "core-manifest.json" '"CODE_OF_CONDUCT.md"' "core manifest includes code of conduct"

check_file "SECURITY.md" 1000
check_contains "SECURITY.md" "Private Vulnerability Reporting" "security policy names GitHub private reporting"
check_contains "SECURITY.md" "info@subsidy-support.tech" "security policy contact email"
check_contains "SECURITY.md" "対象範囲" "security policy scope section"
check_contains "SECURITY.md" "対象外" "security policy out-of-scope section"
check_contains "SECURITY.md" "受領確認: 7日以内" "security policy response target"
check_contains "SECURITY.md" "公開までの非開示" "security policy disclosure request"

check_file "CODE_OF_CONDUCT.md" 3000
check_contains "CODE_OF_CONDUCT.md" "Contributor Covenant" "code of conduct names Contributor Covenant"
check_contains "CODE_OF_CONDUCT.md" "info@subsidy-support.tech" "code of conduct contact email"
check_contains "CODE_OF_CONDUCT.md" "私たちの誓約" "code of conduct pledge section"
check_contains "CODE_OF_CONDUCT.md" "執行ガイドライン" "code of conduct enforcement guidelines"

check_file ".github/PULL_REQUEST_TEMPLATE.md" 500
check_contains ".github/PULL_REQUEST_TEMPLATE.md" "Signed-off-by" "PR template DCO sign-off checklist"
check_contains ".github/PULL_REQUEST_TEMPLATE.md" "tools/validate.sh" "PR template validate checklist"
check_contains ".github/PULL_REQUEST_TEMPLATE.md" "機微情報" "PR template confidentiality checklist"

check_file ".github/ISSUE_TEMPLATE/bug.md" 500
check_contains ".github/ISSUE_TEMPLATE/bug.md" "name:" "bug issue template frontmatter name"
check_contains ".github/ISSUE_TEMPLATE/bug.md" "about:" "bug issue template frontmatter about"
check_contains ".github/ISSUE_TEMPLATE/bug.md" "機密情報" "bug issue template confidentiality caution"

check_file ".github/ISSUE_TEMPLATE/feature.md" 500
check_contains ".github/ISSUE_TEMPLATE/feature.md" "name:" "feature issue template frontmatter name"
check_contains ".github/ISSUE_TEMPLATE/feature.md" "about:" "feature issue template frontmatter about"
check_contains ".github/ISSUE_TEMPLATE/feature.md" "機密情報" "feature issue template confidentiality caution"

check_file ".github/ISSUE_TEMPLATE/config.yml" 100
check_contains ".github/ISSUE_TEMPLATE/config.yml" "blank_issues_enabled: true" "issue template config allows blank issues"
check_contains ".github/ISSUE_TEMPLATE/config.yml" "SECURITY.md" "issue template config points to security policy"

check_contains "CONTRIBUTING.md" "CODE_OF_CONDUCT.md" "contributing links code of conduct"
check_contains "CONTRIBUTING.md" "SECURITY.md" "contributing links security policy"

no_placeholder "SECURITY.md"
no_placeholder "CODE_OF_CONDUCT.md"
no_placeholder ".github/PULL_REQUEST_TEMPLATE.md"
no_placeholder ".github/ISSUE_TEMPLATE/bug.md"
no_placeholder ".github/ISSUE_TEMPLATE/feature.md"
no_placeholder ".github/ISSUE_TEMPLATE/config.yml"
no_placeholder "CONTRIBUTING.md"

# Wave: ci-workflows-and-gitleaks
check_file ".github/workflows/validate.yml" 250
check_contains ".github/workflows/validate.yml" "name: validate" "validate workflow name"
check_contains ".github/workflows/validate.yml" "push:" "validate workflow runs on push"
check_contains ".github/workflows/validate.yml" "pull_request:" "validate workflow runs on pull_request"
check_contains ".github/workflows/validate.yml" "actions/checkout@v6" "validate workflow checks out repository"
check_contains ".github/workflows/validate.yml" "bash tools/validate.sh" "validate workflow runs local validation"
check_contains ".github/workflows/validate.yml" "CI の実走検証は GitHub 上（private repo push 後、設計書 §4.2 手順4）でのみ可能" "validate workflow documents GitHub-only execution check"

check_file ".github/workflows/gitleaks.yml" 300
check_contains ".github/workflows/gitleaks.yml" "name: gitleaks" "gitleaks workflow name"
check_contains ".github/workflows/gitleaks.yml" "push:" "gitleaks workflow runs on push"
check_contains ".github/workflows/gitleaks.yml" "pull_request:" "gitleaks workflow runs on pull_request"
check_contains ".github/workflows/gitleaks.yml" "actions/checkout@v6" "gitleaks workflow checks out repository"
check_contains ".github/workflows/gitleaks.yml" "fetch-depth: 0" "gitleaks workflow scans full history"
check_contains ".github/workflows/gitleaks.yml" "gitleaks_8.30.1_linux_x64.tar.gz" "gitleaks workflow installs fixed CLI version"
check_contains ".github/workflows/gitleaks.yml" "./gitleaks git --no-banner --redact --config .gitleaks.toml" "gitleaks workflow runs CLI scan"
check_contains ".github/workflows/gitleaks.yml" "CI の実走検証は GitHub 上（private repo push 後、設計書 §4.2 手順4）でのみ可能" "gitleaks workflow documents GitHub-only execution check"

check_file ".gitleaks.toml" 300
check_contains ".gitleaks.toml" "useDefault = true" "gitleaks extends default rules"
check_contains ".gitleaks.toml" "taxable_income_avg_3y" "gitleaks allowlist covers taxable income predicate key"
check_contains ".gitleaks.toml" "specs/jizokuka-20" "gitleaks allowlist is scoped to bundled spec"
check_contains ".gitleaks.toml" 'condition = "AND"' "gitleaks allowlist requires both path and regex"
check_contains ".gitleaks.toml" "entropy誤検知であり秘密情報ではない" "gitleaks allowlist reason explains false positive"
no_placeholder ".github/workflows/validate.yml"
no_placeholder ".github/workflows/gitleaks.yml"
no_placeholder ".gitleaks.toml"

# Wave: readme-oss-reframe
check_contains "README.md" "license-Apache--2.0" "README has Apache-2.0 license badge"
check_contains "README.md" "actions/workflows/validate.yml/badge.svg" "README has validate CI badge"
check_contains "README.md" "saita-kun/saita-kun-planner" "README names public GitHub org and repo"
check_contains "README.md" "## このリポジトリの使い方（Use this template）" "README has Use this template section"
check_contains "README.md" "/setup" "README template usage starts with setup"
check_contains "README.md" "tools/update-core.sh" "README explains update-core upstream update path"
check_contains "README.md" '本家 `saita-kun/saita-kun-planner` がコア層の正史' "README states upstream is canonical"
check_contains "README.md" "## なぜ無料で公開するのか" "README has mission section"
check_contains "README.md" "情報の非対称性" "README explains mission problem"
check_contains "README.md" "支援がなくても自分で申請できる状態" "README states self-serve mission"
check_contains "README.md" "GUI ラッパー" "README welcomes GUI wrappers"
check_contains "README.md" "白ラベル UI" "README welcomes white-label UI"
check_contains "README.md" "AI は利用者持ち込み（BYO）" "README states BYO AI"
check_contains "README.md" "現在のキットは Claude Code に特化" "README avoids overclaiming non-Claude support"
check_contains "README.md" "SECURITY.md" "README links security policy"
check_contains "README.md" "CODE_OF_CONDUCT.md" "README links code of conduct"
check_contains "README.md" "TERMS.md" "README links terms"
check_relative_links "README.md"
no_placeholder "README.md"

# Wave: public-roadmap
check_file "ROADMAP.md" 1200
if [ "$(grep -c '^## ' ROADMAP.md)" -eq 5 ]; then
  ok
else
  bad "ROADMAP.md must have exactly five level-2 sections"
fi
check_contains "ROADMAP.md" "## 採択後モジュール" "roadmap adoption-after module section"
check_contains "ROADMAP.md" "## spec レジストリの公共財化" "roadmap spec registry section"
check_contains "ROADMAP.md" "## 補助金パックの拡充" "roadmap subsidy pack expansion section"
check_contains "ROADMAP.md" "## 公募要領改訂の監視パイプライン" "roadmap revision monitoring section"
check_contains "ROADMAP.md" "## 政策提言" "roadmap policy proposal section"
check_contains "README.md" "ROADMAP.md" "README links roadmap"
check_contains "docs/faq.md" "ROADMAP.md" "FAQ links roadmap"
check_contains "core-manifest.json" '"ROADMAP.md"' "core manifest includes roadmap"
no_placeholder "ROADMAP.md"

# Wave: roadmap-current-subsidy-names
if [ "$(grep -cF 'ものづくり・商業・サービス生産性向上促進補助金、デジタル化・AI導入補助金（旧 IT導入補助金）' ROADMAP.md)" -eq 1 ]; then
  ok
else
  bad "roadmap-current-subsidy-names: expected names must appear exactly once"
fi
# Pin the approved subsidy-name replacements and descriptive guidelines entry name.
# The fixed digest keeps exported templates independent of internal Git history.
if python3 - <<'PY' >/dev/null 2>&1; then
import hashlib
import pathlib

expected_sha256 = "9c5b4b0f4c89f6c249a052509a2fde11aee52f2ea08f6b3b47336d7fe00b065e"
actual_sha256 = hashlib.sha256(pathlib.Path("ROADMAP.md").read_bytes()).hexdigest()
raise SystemExit(0 if actual_sha256 == expected_sha256 else 1)
PY
  ok
else
  bad "roadmap-name-only-change: ROADMAP.md must match the approved name-only replacement"
fi

# Wave: pack-builder-doc
check_file "docs/design/harness-pack-builder.md" 3000
check_contains "docs/design/harness-pack-builder.md" "## 1. 補助金パックの構造" "pack builder design pack structure heading"
check_contains "docs/design/harness-pack-builder.md" "### 2.1 resolver 規約（全コマンド共通）" "pack builder design resolver heading"
check_contains "docs/design/harness-pack-builder.md" "### 6.4 CLI 仕様（check-spec）" "pack builder design check-spec CLI heading"
check_contains "docs/design/harness-pack-builder.md" "## 11. スキーマ changelog" "pack builder design schema changelog heading"
check_contains "docs/design/harness-ingest-loop.md" "harness-pack-builder.md" "ingest loop links pack builder design"
no_placeholder "docs/design/harness-pack-builder.md"

# Wave: repo-structure-doc
check_file "docs/design/repo-structure.md" 3000
check_contains "docs/design/repo-structure.md" "## 0. 決定（原則）" "repo structure design decision heading"
check_contains "docs/design/repo-structure.md" "**repo は育成単位、補助金パックは配布単位、完成環境は生成物。**" "repo structure design core principle"
check_contains "docs/design/repo-structure.md" "## 1. 採らなかった案: 補助金ごとにリポジトリを分割する" "repo structure design rejected split heading"
check_contains "docs/design/repo-structure.md" "パックレジストリ" "repo structure design pack registry direction"
check_contains "docs/design/repo-structure.md" "生成 starter" "repo structure design generated starter direction"
check_contains "docs/design/repo-structure.md" "harness-pack-builder.md" "repo structure design links pack builder"
check_contains "docs/design/harness-pack-builder.md" '配布アーキテクチャの方向（repo＝育成単位・パック＝配布単位・完成環境＝生成物）は `docs/design/repo-structure.md` を正とする。' "pack builder section 12 links repo structure design"
if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  if grep -F -- "18. **spec レジストリ**" docs/design/harness-backlog.md | grep -qF -- "[repo-structure.md](repo-structure.md)"; then
    ok
  else
    bad "harness-backlog item 18 must link repo-structure design"
  fi
fi
check_contains "core-manifest.json" '"docs/design/repo-structure.md"' "core manifest includes repo structure design"
no_placeholder "docs/design/repo-structure.md"

# Wave: spec-draft-gate
check_file "schemas/spec-confirmation.schema.json" 1000
check_json "schemas/spec-confirmation.schema.json"
check_contains "schemas/spec-confirmation.schema.json" "spec_path" "spec confirmation schema spec_path"
check_contains "schemas/spec-confirmation.schema.json" "spec_version" "spec confirmation schema spec_version"
check_contains "schemas/spec-confirmation.schema.json" "spec_sha256" "spec confirmation schema spec_sha256"
check_contains "schemas/spec-confirmation.schema.json" "confirmed_by" "spec confirmation schema confirmed_by"
check_contains "schemas/spec-confirmation.schema.json" "confirmed_at" "spec confirmation schema confirmed_at"
check_contains "schemas/spec-confirmation.schema.json" "field_path" "spec confirmation schema item field_path"
check_contains "schemas/spec-confirmation.schema.json" "source_clauses" "spec confirmation schema source clauses"
check_contains "schemas/spec-confirmation.schema.json" "predicate_state" "spec confirmation schema predicate state"
check_contains "schemas/spec-confirmation.schema.json" "confirmed_via" "spec confirmation schema confirmed_via"
check_contains "schemas/spec-confirmation.schema.json" "shown_page" "spec confirmation schema shown page"
check_contains "tools/lib/check_spec.py" "--gate" "check-spec CLI gate option"
check_contains "tools/lib/check_spec.py" "READINESS:" "check-spec readiness output"
check_contains "tools/lib/check_spec.py" "predicate_state pending" "check-spec confirm gate predicate pending"
check_contains "tools/lib/check_spec.py" "predicate_state mismatch" "check-spec confirm gate predicate mismatch"
check_contains "tools/lib/check_spec.py" "confirmation spec_path mismatch" "check-spec draft confirmation spec_path match"
check_contains "tools/test-check-spec.sh" "gate-green-draft" "check-spec gate green fixture test"
check_contains "tools/test-check-spec.sh" "gate-open-remaining" "check-spec gate open fixture test"
check_contains "tools/test-check-spec.sh" "gate-predicate-pending" "check-spec gate predicate pending fixture test"
check_contains "tools/test-check-spec.sh" "gate-predicate-mismatch" "check-spec gate predicate mismatch fixture test"
check_contains "tools/test-check-spec.sh" "coverage-missing-draft" "check-spec draft confirmation coverage fixture test"
check_contains "core-manifest.json" "\"schemas/spec-confirmation.schema.json\"" "core manifest includes spec confirmation schema"
for f in \
  tools/fixtures/spec/gate-green-draft.json \
  tools/fixtures/spec/gate-green-draft.confirmation.json \
  tools/fixtures/spec/gate-open-remaining.json \
  tools/fixtures/spec/gate-open-remaining.confirmation.json \
  tools/fixtures/spec/gate-predicate-pending.json \
  tools/fixtures/spec/gate-predicate-pending.confirmation.json \
  tools/fixtures/spec/gate-predicate-mismatch.json \
  tools/fixtures/spec/gate-predicate-mismatch.confirmation.json \
  tools/fixtures/spec/coverage-missing-draft.json \
  tools/fixtures/spec/coverage-missing-draft.confirmation.json; do
  check_file "$f" 100
  check_json "$f"
  check_contains "core-manifest.json" "\"$f\"" "core manifest includes $f"
done
no_placeholder "schemas/spec-confirmation.schema.json"
no_placeholder "docs/design/harness-ingest-loop.md"

# Wave: clause-verbatim
check_contains "schemas/subsidy-spec.schema.json" "extract_path" "subsidy spec source_documents extract_path"
check_contains "tools/lib/check_spec.py" "extract_path" "check-spec handles source document extract_path"
check_contains "tools/lib/check_spec.py" "normalize_verbatim_text" "check-spec normalizes verbatim text"
check_contains "tools/lib/check_spec.py" "clause verbatim mismatch" "check-spec reports verbatim mismatch"
check_contains "tools/lib/check_spec.py" "verbatim coverage" "check-spec readiness reports verbatim coverage"
check_contains "tools/test-check-spec.sh" "verbatim-match" "check-spec test covers verbatim match fixture"
check_contains "tools/test-check-spec.sh" "verbatim-mismatch" "check-spec test covers verbatim mismatch fixture"
for f in \
  tools/fixtures/spec/verbatim-match.json \
  tools/fixtures/spec/verbatim-match.confirmation.json \
  tools/fixtures/spec/verbatim-mismatch.json \
  tools/fixtures/spec/verbatim-mismatch.confirmation.json; do
  check_file "$f" 100
  check_json "$f"
  check_contains "core-manifest.json" "\"$f\"" "core manifest includes $f"
done
for f in \
  tools/fixtures/spec/verbatim-match.extract.md \
  tools/fixtures/spec/verbatim-mismatch.extract.md; do
  check_file "$f" 20
  check_contains "core-manifest.json" "\"$f\"" "core manifest includes $f"
  no_placeholder "$f"
done
no_placeholder "tools/lib/check_spec.py"

# Wave: pdf-intake-flow
check_contains ".claude/commands/ingest-guidelines.md" "extract" "ingest explains extract generation"
# Wave: walkthrough script gaps.
check_contains ".claude/commands/ingest-guidelines.md" '`## p.N` と clause の `page` は、PDF の先頭から数えた物理ページ' "ingest uses physical PDF pages"
check_contains ".claude/commands/ingest-guidelines.md" 'PDF の N ページ目（紙面に印刷されたページ番号とは異なる場合があります）' "ingest explains physical pages in spot checks"

check_contains ".claude/commands/ingest-guidelines.md" "ページアンカー" "ingest requires page anchors"
check_contains ".claude/commands/ingest-guidelines.md" "スポットチェック" "ingest requires spot check"
check_contains ".claude/commands/ingest-guidelines.md" "要約禁止" "ingest forbids summarized source extraction"
check_contains ".claude/commands/ingest-guidelines.md" "source_documents[].extract_path" "ingest records extract_path"
check_contains ".claude/commands/ingest-guidelines.md" "input/guidelines/<name>.extract.md" "ingest writes extract md next to original"
check_contains ".claude/commands/ingest-guidelines.md" "Web ページしかない場合" "ingest handles web pasted original"
check_contains ".claude/commands/ingest-guidelines.md" "スキャン画像などで読めない場合" "ingest handles unreadable scanned originals"
check_contains ".claude/commands/ingest-guidelines.md" "無作為に 3 clause" "ingest spot-checks three random clauses"
check_contains ".claude/commands/ingest-guidelines.md" "原本を開ける人間が同席しない実行での代替（機械照合）" "ingest defines the AI-only machine-verification substitute"
check_contains ".claude/commands/ingest-guidelines.md" "機械照合は目視の上位互換ではなく" "ingest keeps the visual spot check mandatory when a human is present"
check_contains "docs/design/harness-pack-builder.md" "AI 単独工程での例外" "pack builder design records the AI-only spot-check exception"
check_contains ".claude/commands/ingest-guidelines.md" '原本の本文を取り出した後' "B1 script guidance"
check_contains ".claude/commands/ingest-guidelines.md" '候補を AI が 1〜2 個' "B2 script guidance"
check_contains ".claude/commands/ingest-guidelines.md" 'ページ数が少なく表の少ない' "B3 script guidance"
check_contains ".claude/commands/ingest-guidelines.md" 'clause の候補の切り出し' "B4 script guidance"
check_contains ".claude/commands/ingest-guidelines.md" '一部の区分だけを既存キーに寄せない' "B5 script guidance"
check_contains ".claude/commands/ingest-guidelines.md" '加点項目の一覧は `bonus_items[]`' "B6 script guidance"
check_contains ".claude/commands/ingest-guidelines.md" '表が中心の資料での extract 生成と `raw_text` / `text` の使い分け' "ingest documents table-heavy extract and raw_text/text split"
check_contains ".claude/commands/ingest-guidelines.md" '**`raw_text` を優先し、無ければ `text`**' "ingest states raw_text is the preferred verbatim needle"
check_contains ".claude/commands/ingest-guidelines.md" '`text` は読み順に正規化した verbatim です' "ingest defines text as reading-order normalized verbatim"
check_contains ".claude/commands/ingest-guidelines.md" '`pdftotext` の導入を顧客に要求しないでください' "ingest keeps pdftotext optional for customers"
check_contains ".claude/commands/setup.md" "pdftotext" "setup optionally detects pdftotext"
check_contains ".claude/commands/setup.md" "pdftotext は任意" "setup marks pdftotext optional"
check_contains ".claude/commands/setup.md" "必須要件は python3 と bash" "setup keeps required tools unchanged"
no_placeholder ".claude/commands/ingest-guidelines.md"
no_placeholder ".claude/commands/setup.md"

# Wave: cmd-confirm-spec
check_file ".claude/commands/confirm-spec.md" 6000
if [ "$(sed -n '1p' ".claude/commands/confirm-spec.md")" = "---" ] &&
   sed -n '2p' ".claude/commands/confirm-spec.md" | grep -q '^description:' &&
   [ "$(sed -n '3p' ".claude/commands/confirm-spec.md")" = "---" ]; then
  ok
else
  bad ".claude/commands/confirm-spec.md must have YAML frontmatter with description only"
fi
check_contains ".claude/commands/confirm-spec.md" "作成者は顧客本人" "confirm-spec customer author guardrail"
check_contains ".claude/commands/confirm-spec.md" 'repo の外の一時ディレクトリ' "B7 script guidance"
check_contains ".claude/commands/confirm-spec.md" '種類と件数' "B8 script guidance"
check_contains ".claude/commands/confirm-spec.md" '同じページの項目' "B9 script guidance"
check_contains ".claude/commands/confirm-spec.md" 'このコマンドでは新しいキー' "B12 script guidance"
check_contains ".claude/commands/confirm-spec.md" "行政書士法" "confirm-spec legal guardrail"
check_contains ".claude/commands/confirm-spec.md" "数値は推測しない" "confirm-spec no guessed numbers"
check_contains ".claude/commands/confirm-spec.md" "[要確認]" "confirm-spec unknown marker"
check_contains ".claude/commands/confirm-spec.md" "募集要項が正" "confirm-spec official requirements priority"
check_contains ".claude/commands/confirm-spec.md" "AI が confirmed を代行しない" "confirm-spec no AI confirmation agency"
check_contains ".claude/commands/confirm-spec.md" "input/" "confirm-spec writes only input"
check_contains ".claude/commands/confirm-spec.md" "進捗" "confirm-spec progress dashboard"
check_contains ".claude/commands/confirm-spec.md" "チェックポイント" "confirm-spec checkpoint save"
check_contains ".claude/commands/confirm-spec.md" "--gate confirm" "confirm-spec runs confirm gate"
check_contains ".claude/commands/confirm-spec.md" "spec_draft" "confirm-spec handles spec_draft state"
check_contains ".claude/commands/confirm-spec.md" "state=spec_confirmed" "confirm-spec promotes to spec_confirmed"
check_contains ".claude/commands/confirm-spec.md" "confirmed_via" "confirm-spec records audit confirmation path"
# Wave: walkthrough script gaps.
check_contains ".claude/commands/confirm-spec.md" 'PDF の先頭から数える' "confirmation records physical PDF pages"
check_contains ".claude/commands/confirm-spec.md" 'PDF の N ページ目（紙面に印刷されたページ番号とは異なる場合があります）' "confirmation explains shown page numbering"

check_contains ".claude/commands/confirm-spec.md" "shown_page" "confirm-spec records shown page"
check_contains ".claude/commands/confirm-spec.md" "predicate_state" "confirm-spec records predicate state"
check_contains ".claude/commands/confirm-spec.md" "1 件だけ直す" "confirm-spec recovery single item"
check_contains ".claude/commands/confirm-spec.md" "版違い" "confirm-spec recovery version mismatch"
check_contains ".claude/commands/confirm-spec.md" "リセット" "confirm-spec recovery reset warning"
check_contains ".claude/commands/ingest-guidelines.md" "state=spec_draft" "ingest initializes spec_draft"
check_contains ".claude/commands/ingest-guidelines.md" "/confirm-spec" "ingest points to confirm-spec"
check_contains "docs/manual.md" "/confirm-spec" "manual references confirm-spec"
check_contains "core-manifest.json" "\".claude/commands/confirm-spec.md\"" "core manifest includes confirm-spec"

for cmd in select-subsidy intake subsidy-fit plan-deliverables draft-section review verify finalize; do
  check_contains ".claude/commands/${cmd}.md" "state=spec_draft" "${cmd} routes spec_draft"
  check_contains ".claude/commands/${cmd}.md" "突合が未完了です。/confirm-spec を実行してください" "${cmd} tells user to run confirm-spec"
  check_contains ".claude/commands/${cmd}.md" "status=draft" "${cmd} detects draft status after confirmation"
  check_contains ".claude/commands/${cmd}.md" "同一 subsidy_id のパック形" "${cmd} detects stale flat bundled path"
done

no_placeholder ".claude/commands/confirm-spec.md"

# Wave: pack-checker
check_file "schemas/subsidy-pack.schema.json" 1000
check_contains "schemas/subsidy-pack.schema.json" "derived_from_spec_sha256" "subsidy pack schema tracks semantic stale notes"
check_file "tools/check-pack.sh" 100
if [ "$(sed -n '1p' "tools/check-pack.sh")" = "#!/bin/bash" ]; then
  ok
else
  bad "tools/check-pack.sh must be a bash wrapper"
fi
check_contains "tools/check-pack.sh" "set -u" "check-pack wrapper uses set -u"
check_contains "tools/check-pack.sh" "lib/check_pack.py" "check-pack wrapper invokes Python engine"
check_file "tools/lib/check_pack.py" 8000
check_contains "tools/lib/check_pack.py" "parse_limited_frontmatter" "check-pack uses limited frontmatter parser"
check_contains "tools/lib/check_pack.py" "derived_from_spec_sha256 mismatch" "check-pack detects stale notes"
check_contains "tools/lib/check_pack.py" "unsupported file in pack dir" "check-pack bans non-data files"
check_contains "tools/lib/check_pack.py" "examples note missing source:" "check-pack requires examples sources"
check_contains "tools/lib/check_pack.py" "ATX_HEADING_RE" "check-pack excludes ATX headings from fact-like warning"
if grep -Eq 'import (requests|yaml)' tools/lib/check_pack.py; then
  bad "tools/lib/check_pack.py must not import third-party modules"
else
  ok
fi
check_file "tools/test-check-pack.sh" 4000
check_contains "tools/test-check-pack.sh" "missing-required-key" "check-pack test covers missing required key"
check_contains "tools/test-check-pack.sh" "sha-mismatch" "check-pack test covers sha mismatch"
check_contains "tools/test-check-pack.sh" "stale-derived" "check-pack test covers derived stale"
check_contains "tools/test-check-pack.sh" "bad-clause" "check-pack test covers unknown clause"
check_contains "tools/test-check-pack.sh" "unsupported-file" "check-pack test covers non-md/json file"
check_contains "tools/test-check-pack.sh" "heading-not-fact-like" "check-pack test covers heading exclusion"
check_contains "tools/test-check-pack.sh" "heading-like-but-not-heading" "check-pack test covers non-heading hash lines"
check_file "tools/fixtures/packs/green/pack.json" 1000
check_file "tools/fixtures/packs/green/notes/review-lens.md" 200
check_contains "tools/fixtures/packs/green/pack.json" "derived_from_spec_sha256" "green pack fixture records derived spec sha"
check_contains "tools/fixtures/packs/green/notes/review-lens.md" "[clause:" "green pack fixture note cites clauses"
# Wave: walkthrough check gaps.
check_contains "tools/test-check-pack.sh" 'numeric-$unit-$digits-$marker' "pack checks numeric unit citations"

if bash tools/test-check-pack.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-check-pack.sh must pass"
fi
no_placeholder "schemas/subsidy-pack.schema.json"
no_placeholder "tools/check-pack.sh"
no_placeholder "tools/lib/check_pack.py"
no_placeholder "tools/test-check-pack.sh"
no_placeholder "tools/fixtures/packs/green/pack.json"
no_placeholder "tools/fixtures/packs/green/pack-fixture.json"
no_placeholder "tools/fixtures/packs/green/pack-fixture.confirmation.json"
no_placeholder "tools/fixtures/packs/green/notes/review-lens.md"
no_placeholder "tools/fixtures/packs/green/notes/scoring-strategy.md"
no_placeholder "tools/fixtures/packs/green/notes/sections/plan--overview.md"

# Wave: cmd-build-pack
check_file ".claude/commands/build-pack.md" 6000
if [ "$(sed -n '1p' ".claude/commands/build-pack.md")" = "---" ] &&
   sed -n '2p' ".claude/commands/build-pack.md" | grep -q '^description:' &&
   [ "$(sed -n '3p' ".claude/commands/build-pack.md")" = "---" ]; then
  ok
else
  bad ".claude/commands/build-pack.md must have YAML frontmatter with description only"
fi
check_contains ".claude/commands/build-pack.md" "作成者は顧客本人" "build-pack customer author guardrail"
check_contains ".claude/commands/build-pack.md" '欠けているものだけ' "A4 script guidance"
check_contains ".claude/commands/build-pack.md" '公募要領に減点の明記は見当たらない' "A5 script guidance"
check_contains ".claude/commands/build-pack.md" '条件が確定してから書き始める' "B10 script guidance"
check_contains ".claude/commands/build-pack.md" "行政書士法" "build-pack legal guardrail"
check_contains ".claude/commands/build-pack.md" "数値は推測しない" "build-pack no guessed numbers"
check_contains ".claude/commands/build-pack.md" "[要確認]" "build-pack unknown marker"
check_contains ".claude/commands/build-pack.md" "募集要項が正" "build-pack official requirements priority"
check_contains ".claude/commands/build-pack.md" "input/spec/<subsidy_id>/" "build-pack writes to input spec pack dir"
check_contains ".claude/commands/build-pack.md" "review-lens" "build-pack creates review-lens note"
check_contains ".claude/commands/build-pack.md" "scoring-strategy" "build-pack creates scoring-strategy note"
check_contains ".claude/commands/build-pack.md" "sections/<deliverable_id>--<section_id>.md" "build-pack creates section notes"
check_contains ".claude/commands/build-pack.md" "examples.md" "build-pack handles optional examples note"
check_contains ".claude/commands/build-pack.md" "[clause:" "build-pack requires clause refs"
check_contains ".claude/commands/build-pack.md" "templates/pack/boundary-rule.txt" "build-pack uses canonical boundary rule"
check_contains ".claude/commands/build-pack.md" "frontmatter 直後の最初の空でない行（見出しより前）" "build-pack fixes boundary rule position"
check_contains ".claude/commands/build-pack.md" 'bash tools/check-pack.sh` が完全一致を検査' "build-pack enforces exact boundary rule"
check_contains ".claude/commands/build-pack.md" "provider のメモがある場合は、それを土台にし" "build-pack reuses provider notes"
check_contains ".claude/commands/build-pack.md" "derived_from_spec_sha256" "build-pack records note source sha"
check_contains ".claude/commands/build-pack.md" "sha256" "build-pack records file shas"
check_contains ".claude/commands/build-pack.md" "bash tools/check-pack.sh" "build-pack runs check-pack"
check_contains ".claude/commands/build-pack.md" "書き方メモを作る" "build-pack uses customer-facing wording"
check_contains ".claude/commands/build-pack.md" "コア層は書き換えない" "build-pack does not edit core layer"
check_contains ".claude/commands/draft-section.md" "解決済みパックの notes" "draft-section reads resolved pack notes"
check_contains ".claude/commands/draft-section.md" "該当 section-note と review-lens" "draft-section uses section-note and review-lens"
check_contains ".claude/commands/draft-section.md" "境界規律: notes 中で clause 引用のない記述は一般知見扱い" "draft-section states notes boundary discipline"
check_contains ".claude/commands/draft-section.md" "同梱パックの notes へ加筆したい場合は knowledge/lessons/ へ" "draft-section routes bundled notes additions to lessons"
check_contains ".claude/commands/review.md" "解決済みパックの notes" "review reads resolved pack notes"
check_contains ".claude/commands/review.md" "review-lens を追加" "review adds review-lens perspective"
check_contains ".claude/commands/review.md" "境界規律: notes 中で clause 引用のない記述は一般知見扱い" "review states notes boundary discipline"
check_contains ".claude/commands/review.md" "同梱パックの notes へ加筆したい場合は knowledge/lessons/ へ" "review routes bundled notes additions to lessons"
check_contains "core-manifest.json" "\".claude/commands/build-pack.md\"" "core manifest includes build-pack"
check_contains "docs/manual.md" "/build-pack" "manual references build-pack"
no_placeholder ".claude/commands/build-pack.md"

# Wave: jizokuka-pack
jizokuka_spec="specs/jizokuka-20/jizokuka-20.json"
jizokuka_confirmation="specs/jizokuka-20/jizokuka-20.confirmation.json"
jizokuka_pack="specs/jizokuka-20/pack.json"

check_file "$jizokuka_spec" 1000
check_json "$jizokuka_spec"
check_file "$jizokuka_confirmation" 1000
check_json "$jizokuka_confirmation"
check_file "$jizokuka_pack" 1000
check_json "$jizokuka_pack"

check_contains "$jizokuka_spec" '"spec_version": 7' "jizokuka bundled spec version is current"
check_contains "$jizokuka_spec" '"sha256": "2261d64e2bb1f6fbbfced5a440f11c87841d3e2c43a158e667b5b3f5193806ee"' "jizokuka spec pins revision 9 guidelines sha256"
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
clauses = spec.get("clauses", [])
for clause_id in ("disclosure-001", "pledge-001"):
    matches = [clause for clause in clauses if clause.get("clause_id") == clause_id]
    if len(matches) != 1:
        raise SystemExit(1)
    clause = matches[0]
    if any(
        not isinstance(clause.get(field), str) or not clause[field]
        for field in ("text", "raw_text")
    ):
        raise SystemExit(1)
    if clause.get("page") != 2 or clause.get("source_document_id") != "koubo-r20":
        raise SystemExit(1)
PY
  ok
else
  bad "jizokuka spec must contain exactly one complete page-2 koubo-r20 disclosure-001 and pledge-001 clause"
fi
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
matches = [
    clause
    for clause in spec.get("clauses", [])
    if clause.get("clause_id") == "disclosure-001"
]
if len(matches) != 1:
    raise SystemExit(1)
text = matches[0].get("text", "")
for required in (
    "確認事項入力(様式2)",
    "虚偽の報告として不採択・交付決定取消",
):
    if required not in text:
        raise SystemExit(1)
PY
  ok
else
  bad "jizokuka disclosure-001 must preserve the revision 8 core disclosure and penalty wording"
fi
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
matches = [
    deliverable
    for deliverable in spec.get("deliverables", [])
    if deliverable.get("deliverable_id") == "kakunin-jiko"
]
if len(matches) != 1:
    raise SystemExit(1)
deliverable = matches[0]
if deliverable.get("produced_by") != "human_only":
    raise SystemExit(1)
if deliverable.get("type") != "form_input" or deliverable.get("phase") != "application":
    raise SystemExit(1)
if not {"disclosure-001", "pledge-001"}.issubset(
    set(deliverable.get("source_clauses", []))
):
    raise SystemExit(1)
if not deliverable.get("depends_on"):
    raise SystemExit(1)
PY
  ok
else
  bad "jizokuka kakunin-jiko must remain a dependent human-only application form sourced from both disclosure clauses"
fi
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
clauses = [
    clause
    for clause in spec.get("clauses", [])
    if clause.get("clause_id") == "authorship-001"
]
if len(clauses) != 1:
    raise SystemExit(1)
clause = clauses[0]
if clause.get("page") != 2 or clause.get("source_document_id") != "koubo-r20":
    raise SystemExit(1)
if any(
    not isinstance(clause.get(field), str) or not clause[field].strip()
    for field in ("text", "raw_text")
):
    raise SystemExit(1)

deliverables = spec.get("deliverables", [])
for deliverable_id in ("keiei-keikaku", "hojo-jigyo-keikaku"):
    matches = [
        deliverable
        for deliverable in deliverables
        if deliverable.get("deliverable_id") == deliverable_id
    ]
    if len(matches) != 1 or "authorship-001" not in matches[0].get("source_clauses", []):
        raise SystemExit(1)
kakunin_jiko = [
    deliverable
    for deliverable in deliverables
    if deliverable.get("deliverable_id") == "kakunin-jiko"
]
if len(kakunin_jiko) != 1:
    raise SystemExit(1)
if "authorship-001" in kakunin_jiko[0].get("source_clauses", []):
    raise SystemExit(1)
PY
  ok
else
  bad "jizokuka authorship-001 must be a complete page-2 clause referenced by both plan deliverables and excluded from kakunin-jiko"
fi
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
required_boundary = "地域別最低賃金額未満"
legacy_boundary = "地域別最低賃金額以下"
clauses = [
    clause
    for clause in spec.get("clauses", [])
    if clause.get("clause_id") == "bonus-016"
]
bonus_items = [
    item
    for item in spec.get("bonus_items", [])
    if item.get("bonus_id") == "min-wage-raise-bonus"
]
if len(clauses) != 1 or len(bonus_items) != 1:
    raise SystemExit(1)

clause = clauses[0]
bonus_item = bonus_items[0]
required_fields = (
    clause.get("text"),
    clause.get("raw_text"),
    bonus_item.get("description"),
)
if any(
    not isinstance(value, str) or required_boundary not in value
    for value in required_fields
):
    raise SystemExit(1)
if legacy_boundary in json.dumps(spec, ensure_ascii=False):
    raise SystemExit(1)
PY
  ok
else
  bad "jizokuka spec bonus-016 text/raw_text and min-wage-raise-bonus description must use the revision 8 boundary with no legacy inclusive wording anywhere"
fi
# Pin revision 9 wording by clause ID and the source PDF digest.
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
clauses = {clause["clause_id"]: clause for clause in spec["clauses"]}
for clause_id in ("expense-cat-005", "expense-cat-006"):
    text = clauses[clause_id]["text"]
    assert "上限は30万円です。" in text
    assert "30万円(税込)" not in text
assert "赤字賃金引上げ加点" in clauses["bonus-002"]["text"]
assert "2026年12月15日(火)" in clauses["schedule-001"]["text"]
documents = [doc for doc in spec["source_documents"] if doc["document_id"] == "koubo-r20"]
assert len(documents) == 1
assert documents[0]["sha256"] == "2261d64e2bb1f6fbbfced5a440f11c87841d3e2c43a158e667b5b3f5193806ee"
PY
  ok
else
  bad "jizokuka revision 9 expense caps, deficit wage bonus, deadline weekday and source digest must match"
fi
if python3 - "$jizokuka_spec" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
portal_url = spec.get("portal_url")
if not isinstance(portal_url, str) or not portal_url.startswith("https://"):
    raise SystemExit(1)
PY
  ok
else
  bad "jizokuka spec portal_url must be a non-null https URL"
fi
check_contains "$jizokuka_spec" '"portal_url": "https://www.chusho.meti.go.jp/koukai/hojyokin/kobo/2026/260527002.html"' "jizokuka spec portal URL points to D5 official portal"
check_contains "$jizokuka_spec" '"event_id": "application-start"' "jizokuka spec records application start event"
check_contains "$jizokuka_spec" '"event_kind": "other"' "jizokuka application start event uses other kind"
check_contains "$jizokuka_spec" '"date": "2026-11-05"' "jizokuka application start date"
check_contains "$jizokuka_spec" '"schedule-001"' "jizokuka application start source clause"
check_contains "$jizokuka_confirmation" '"spec_path": "specs/jizokuka-20/jizokuka-20.json"' "jizokuka confirmation points to packed spec"
check_contains "$jizokuka_confirmation" '"spec_version": 7' "jizokuka confirmation spec version matches bundled spec"
if python3 - "$jizokuka_confirmation" <<'PY' >/dev/null 2>&1; then
import json
import sys

confirmation = json.load(open(sys.argv[1], encoding="utf-8"))
matches = [
    item
    for item in confirmation.get("items", [])
    if item.get("field_path") == "deliverables.kakunin-jiko"
]
if len(matches) != 1 or matches[0].get("state") != "confirmed":
    raise SystemExit(1)
PY
  ok
else
  bad "jizokuka confirmation must confirm deliverables.kakunin-jiko"
fi
check_contains "$jizokuka_confirmation" "変更は portal_url 追加のみ" "jizokuka confirmation records D4 portal_url-only audit note"
check_contains "$jizokuka_confirmation" '"confirmed_by": "provider"' "jizokuka confirmation remains provider confirmed"
check_contains "$jizokuka_confirmation" '"predicate_state": "encoded"' "jizokuka confirmation records encoded predicates"
check_contains "$jizokuka_confirmation" '"predicate_state": "not_encodable"' "jizokuka confirmation records not-encodable predicates"
check_spec_confirmation_binding "$jizokuka_spec" "$jizokuka_confirmation"

if python3 - "$jizokuka_spec" "$jizokuka_confirmation" <<'PY' >/dev/null 2>&1; then
import json
import sys

spec = json.load(open(sys.argv[1], encoding="utf-8"))
confirmation = json.load(open(sys.argv[2], encoding="utf-8"))
rules = {
    rule["rule_id"]: ("encoded" if rule.get("predicate") is not None else "not_encodable")
    for rule in spec.get("eligibility", {}).get("rules", [])
}
items = {item.get("field_path"): item for item in confirmation.get("items", [])}
for rule_id, expected_state in rules.items():
    item = items.get(f"eligibility.rules.{rule_id}")
    if not item or item.get("predicate_state") != expected_state:
        raise SystemExit(1)
for item in confirmation.get("items", []):
    if item.get("state") == "confirmed" and (
        not item.get("confirmed_at") or item.get("confirmed_via") != "group-table"
    ):
        raise SystemExit(1)
PY
  ok
else
  bad "jizokuka confirmation must mark every rule predicate_state and audit confirmed items"
fi

for note_file in \
  specs/jizokuka-20/notes/review-lens.md \
  specs/jizokuka-20/notes/scoring-strategy.md \
  specs/jizokuka-20/notes/sections/keiei-keikaku--kigyo-gaiyo.md \
  specs/jizokuka-20/notes/sections/keiei-keikaku--kokyaku-needs-shijo-doko.md \
  specs/jizokuka-20/notes/sections/keiei-keikaku--jisha-shohin-service-tsuyomi.md \
  specs/jizokuka-20/notes/sections/keiei-keikaku--keiei-hoshin-mokuhyo-plan.md \
  specs/jizokuka-20/notes/sections/hojo-jigyo-keikaku--hojo-jigyo-mei.md \
  specs/jizokuka-20/notes/sections/hojo-jigyo-keikaku--hanro-kaitaku-torikumi.md \
  specs/jizokuka-20/notes/sections/hojo-jigyo-keikaku--gyomu-koritsuka-torikumi.md \
  specs/jizokuka-20/notes/sections/hojo-jigyo-keikaku--hojo-jigyo-koka.md; do
  check_file "$note_file" 200
  check_contains "$note_file" "[clause:" "jizokuka provider note cites clauses: $note_file"
  no_placeholder "$note_file"
done

check_contains "$jizokuka_pack" '"built_by": "provider"' "jizokuka pack built by provider"
check_contains "$jizokuka_pack" '"spec_version": 7' "jizokuka pack spec version matches bundled spec"
check_contains "$jizokuka_pack" '"derived_from_spec_sha256"' "jizokuka pack records note semantic source sha"
check_contains ".claude/commands/select-subsidy.md" "specs/<id>/<id>.json" "select-subsidy enumerates pack-form bundled specs"
check_contains ".claude/commands/select-subsidy.md" "specs/<id>.json" "select-subsidy keeps flat-form residual compatibility"
check_contains ".claude/commands/select-subsidy.md" "### 2. 原本入手" "select-subsidy adds original document acquisition step"
check_contains ".claude/commands/select-subsidy.md" "shasum -a 256 <file>" "select-subsidy pins sha256 command"
check_contains ".claude/commands/select-subsidy.md" '不一致なら版違いとして公募要領から読み込む入口（`/ingest-guidelines`）へ' "select-subsidy routes hash mismatch to guidelines entry"
check_contains ".claude/commands/select-subsidy.md" '`/build-pack`（推奨）または `/intake`' "select-subsidy routes next to build-pack or intake"
check_contains ".claude/commands/confirm-spec.md" '`/build-pack`（推奨）または `/intake`' "confirm-spec routes next to build-pack or intake"
check_contains "specs/README.md" "specs/<subsidy_id>/<subsidy_id>.json" "specs README documents packed bundled spec path"
check_contains "specs/README.md" "残留平置き" "specs README documents residual flat specs"
check_contains "specs/README.md" "## 原本の入手と版一致の確認" "specs README documents original document acquisition"
check_contains "specs/README.md" "portal_url" "specs README explains portal URL"
check_contains "specs/README.md" "shasum -a 256 <file>" "specs README documents sha256 check"
check_contains "specs/README.md" '公募要領から読み込む入口の `/ingest-guidelines`' "specs README routes hash mismatch to guidelines entry"
check_contains "specs/README.md" "商工会議所地区と商工会地区" "specs README notes chamber/society page split"
check_contains "core-manifest.json" "\"specs/jizokuka-20/pack.json\"" "core manifest includes jizokuka pack"
check_contains "core-manifest.json" "\"specs/jizokuka-20/notes/review-lens.md\"" "core manifest includes jizokuka review note"
check_contains "core-manifest.json" "\"specs/jizokuka-20/notes/scoring-strategy.md\"" "core manifest includes jizokuka scoring note"
if grep -qF -- "\"specs/jizokuka-20.json\"" core-manifest.json ||
   grep -qF -- "\"specs/jizokuka-20.confirmation.json\"" core-manifest.json; then
  bad "core-manifest.json must not keep old flat jizokuka spec entries"
else
  ok
fi

if bash tools/check-pack.sh specs/jizokuka-20 >/dev/null 2>&1; then
  ok
else
  bad "tools/check-pack.sh must pass on specs/jizokuka-20"
fi

no_placeholder "$jizokuka_spec"
no_placeholder "$jizokuka_confirmation"
no_placeholder "$jizokuka_pack"

# Wave: profile-chusho-class
check_contains "schemas/company-profile.schema.json" "chusho_kihonho_class" "company profile chusho kihonho class field"
check_contains "schemas/company-profile.schema.json" "卸売業" "company profile chusho enum wholesale"
check_contains "schemas/company-profile.schema.json" "小売業" "company profile chusho enum retail"
check_contains "schemas/company-profile.schema.json" "サービス業" "company profile chusho enum service"
check_contains "schemas/company-profile.schema.json" "中小企業基本法系" "company profile chusho description"
if python3 - "schemas/company-profile.schema.json" <<'PY' >/dev/null 2>&1; then
import json
import sys

schema = json.load(open(sys.argv[1], encoding="utf-8"))
field = schema.get("properties", {}).get("chusho_kihonho_class", {})
expected = {"製造業その他", "卸売業", "小売業", "サービス業", None}
if set(field.get("enum", [])) != expected:
    raise SystemExit(1)
if "chusho_kihonho_class" in schema.get("required", []):
    raise SystemExit(1)
if field.get("type") != ["string", "null"]:
    raise SystemExit(1)
PY
  ok
else
  bad "schemas/company-profile.schema.json chusho_kihonho_class must be optional enum|null"
fi
check_contains ".claude/commands/intake.md" "chusho_kihonho_class" "intake includes chusho profile key"
check_contains ".claude/commands/intake.md" "中小企業基本法" "intake asks chusho kihonho class"
check_contains ".claude/commands/intake.md" "資本金・従業員数のしきい値" "intake asks capital and employee threshold combination"
check_contains ".claude/commands/intake.md" "\"chusho_kihonho_class\": null" "intake JSON example includes chusho key"
check_contains "tools/fixtures/spec/predicate-kleene.json" "chusho-service-capital-employees" "predicate fixture includes chusho rule"
check_contains "tools/test-check-spec.sh" "chusho-service-ok.json" "predicate test covers chusho true"
check_contains "tools/test-check-spec.sh" "chusho-retail-false.json" "predicate test covers chusho false"
check_contains "tools/test-check-spec.sh" "chusho-unknown-null.json" "predicate test covers chusho unknown"
for profile_fixture in \
  tools/fixtures/profiles/chusho-service-ok.json \
  tools/fixtures/profiles/chusho-retail-false.json \
  tools/fixtures/profiles/chusho-unknown-null.json; do
  check_file "$profile_fixture" 1
  check_json "$profile_fixture"
  check_contains "$profile_fixture" "chusho_kihonho_class" "chusho profile fixture has class key: $profile_fixture"
  no_placeholder "$profile_fixture"
done
check_contains "core-manifest.json" "\"tools/fixtures/profiles/chusho-service-ok.json\"" "core manifest includes chusho true fixture"
check_contains "core-manifest.json" "\"tools/fixtures/profiles/chusho-retail-false.json\"" "core manifest includes chusho false fixture"
check_contains "core-manifest.json" "\"tools/fixtures/profiles/chusho-unknown-null.json\"" "core manifest includes chusho unknown fixture"
no_placeholder "schemas/company-profile.schema.json"
no_placeholder ".claude/commands/intake.md"
no_placeholder "tools/fixtures/spec/predicate-kleene.json"
no_placeholder "tools/test-check-spec.sh"

# Wave: docs-pack-flow
check_contains "docs/manual.md" '公募要領から読み込む（標準）: `/ingest-guidelines`' "manual documents staged guidelines ingest"
check_contains "docs/manual.md" '`/confirm-spec`' "manual documents confirm-spec"
check_contains "docs/manual.md" '`/build-pack`' "manual documents build-pack"
check_contains "docs/manual.md" "spec_draft → spec_confirmed" "manual state list includes spec_draft"
check_contains "docs/manual.md" "補助金パック" "manual explains subsidy pack"
check_contains "docs/manual.md" "書き方メモ" "manual explains writing notes"
check_contains "docs/manual.md" "書き方メモに書かれた一般的な助言は、募集要項の数値や要件の根拠にはなりません" "manual states writing-note boundary"

for user_doc in README.md docs/manual.md docs/faq.md docs/補助金の選び方.md .claude/commands/start.md CLAUDE.md; do
  check_contains "$user_doc" "/confirm-spec" "user doc references confirm-spec: $user_doc"
  check_contains "$user_doc" "/build-pack" "user doc references build-pack: $user_doc"
  check_contains "$user_doc" "書き方メモ" "user doc uses writing-note wording: $user_doc"
done

check_contains "README.md" "state=spec_draft" "README entry B records spec_draft"
check_contains "README.md" "補助金パック" "README mentions subsidy pack"
check_contains "CLAUDE.md" "補助金パック" "CLAUDE workflow mentions subsidy pack"
check_contains "CLAUDE.md" "state=spec_draft" "CLAUDE workflow mentions spec_draft"
check_contains ".claude/commands/start.md" "state=spec_draft" "start routes spec_draft"
check_contains ".claude/commands/start.md" '`/ingest-guidelines` → `/confirm-spec` → `/build-pack`' "start documents staged entry B and build-pack"
check_contains "docs/補助金の選び方.md" "同梱の補助金パック" "subsidy selection mentions bundled pack"
check_contains "docs/補助金の選び方.md" '`/ingest-guidelines` → `/confirm-spec`' "subsidy selection documents entry B split"

check_contains "docs/faq.md" "## 突合が長い・途中でやめたい" "FAQ has long confirmation interruption entry"
check_contains "docs/faq.md" "## 公募要領の版が変わったら" "FAQ has guideline version-change entry"
check_contains "docs/faq.md" "## 書き方メモとは何か" "FAQ has writing-note entry"
check_contains "docs/faq.md" '| `spec_draft` | `/confirm-spec` |' "FAQ resume table includes spec_draft"
check_contains "docs/faq.md" "state=spec_draft" "FAQ explains spec_draft resume"

check_contains "docs/ハーネスの育て方.md" "同梱パック" "growing guide classifies bundled pack"
check_contains "docs/ハーネスの育て方.md" "自作パック" "growing guide classifies user pack"
check_contains "docs/ハーネスの育て方.md" "input/spec/<subsidy_id>/" "growing guide user pack path"
check_contains "docs/ハーネスの育て方.md" "残留ファイル" "growing guide residual file handling"
check_contains "docs/ハーネスの育て方.md" "手動で削除" "growing guide optional manual deletion"
check_contains "docs/ハーネスの育て方.md" ".gitignore" "growing guide gitignore adjustment"
check_contains "docs/ハーネスの育て方.md" "コミットしたいパックだけを明示的に許可" "growing guide scoped gitignore option"

check_contains "docs/onboarding/03-このキットを自分のものにする.md" "公募要領 PDF" "onboarding asks user to place guideline PDF"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "input/guidelines/" "onboarding guideline input path"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "/ingest-guidelines" "onboarding points to ingest"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "/confirm-spec" "onboarding points to confirm-spec"

check_contains "docs/design/harness-ingest-loop.md" "spec_draft → spec_confirmed" "ingest-loop design state transition includes spec_draft"
check_contains "docs/design/harness-ingest-loop.md" "/confirm-spec ─────────" "ingest-loop design includes confirm-spec stage"
check_contains "docs/design/harness-ingest-loop.md" "/build-pack ───────────" "ingest-loop design includes build-pack stage"
check_contains "docs/design/harness-ingest-loop.md" "harness-pack-builder.md" "ingest-loop design references pack-builder source"
check_contains "docs/design/harness-ingest-loop.md" "突合確認は行わず" "ingest-loop design narrows ingest responsibility"
check_contains "docs/design/harness-ingest-loop.md" "confirmed spec から review-lens" "ingest-loop design documents build-pack notes"

check_contains "docs/テンプレートrepoの使い方.md" "/confirm-spec" "template usage doc references confirm-spec"
check_contains "docs/テンプレートrepoの使い方.md" "/build-pack" "template usage doc references build-pack"
check_contains "docs/テンプレートrepoの使い方.md" "書き方メモ" "template usage doc references writing notes"

for public_flow_doc in README.md docs/manual.md docs/faq.md docs/補助金の選び方.md .claude/commands/start.md CLAUDE.md; do
  if grep -qE 'pack\.json|checker|predicate' "$public_flow_doc"; then
    bad "$public_flow_doc must not expose internal pack-builder terms"
  else
    ok
  fi
done
no_placeholder "README.md"
no_placeholder "docs/manual.md"
no_placeholder "docs/faq.md"
no_placeholder "docs/ハーネスの育て方.md"
no_placeholder "docs/onboarding/03-このキットを自分のものにする.md"
no_placeholder "docs/テンプレートrepoの使い方.md"
no_placeholder "docs/補助金の選び方.md"
no_placeholder "docs/design/harness-ingest-loop.md"

# Wave: worked-example-pack
check_file "examples/worked-example/pack/pack.json" 500
check_json "examples/worked-example/pack/pack.json"
check_file "examples/worked-example/pack/notes/review-lens.md" 500
check_contains "examples/worked-example/pack/pack.json" '"path": "spec.sample.json"' "worked example pack points to sample spec"
check_contains "examples/worked-example/pack/pack.json" '"path": "spec.sample.confirmation.json"' "worked example pack points to sample confirmation"
check_contains "examples/worked-example/pack/pack.json" '"path": "notes/review-lens.md"' "worked example pack lists review-lens note"
check_contains "examples/worked-example/pack/pack.json" "derived_from_spec_sha256" "worked example pack records note source sha"
check_contains "examples/worked-example/pack/notes/review-lens.md" "subsidy_id: worked-sample" "worked example note limited frontmatter subsidy id"
check_contains "examples/worked-example/pack/notes/review-lens.md" "kind: review-lens" "worked example note limited frontmatter kind"
check_contains "examples/worked-example/pack/notes/review-lens.md" "[clause:" "worked example note cites clauses"
check_contains "examples/worked-example/pack/notes/review-lens.md" "合成データ" "worked example note states synthetic data"
check_contains "examples/worked-example/README.md" "bash tools/check-pack.sh examples/worked-example/pack" "worked example README documents check-pack"
if bash tools/check-pack.sh examples/worked-example/pack >/dev/null 2>&1; then
  ok
else
  bad "tools/check-pack.sh must pass on examples/worked-example/pack"
fi
if grep -qF -- "examples/worked-example" core-manifest.json; then
  bad "core-manifest.json must not include examples/worked-example"
else
  ok
fi
no_placeholder "examples/worked-example/pack/pack.json"
no_placeholder "examples/worked-example/pack/notes/review-lens.md"

# Wave: sponsor-page-and-boundary-faq
check_file "docs/sponsorship.md" 2000
check_contains "docs/sponsorship.md" "独立性宣言" "sponsorship starts with independence declaration"
check_contains "docs/sponsorship.md" "スポンサー資金は推薦順位・診断結果に一切影響しません" "sponsorship no influence declaration"
check_contains "docs/sponsorship.md" "data-charter の COI ファイアウォール" "sponsorship references data charter COI"
check_contains "docs/sponsorship.md" "25万円" "sponsorship tier 25万"
check_contains "docs/sponsorship.md" "100万円" "sponsorship tier 100万"
check_contains "docs/sponsorship.md" "200万円" "sponsorship tier 200万"
check_contains "docs/sponsorship.md" "非機能的便益" "sponsorship non-functional benefits only"
check_contains "docs/sponsorship.md" "データ維持インフラ" "sponsorship public infrastructure narrative"
check_contains "docs/sponsorship.md" "公募要領の改訂追随" "sponsorship supports guideline revision tracking"
check_contains "docs/sponsorship.md" "spec の鮮度" "sponsorship supports spec freshness"
check_contains "docs/sponsorship.md" "info@subsidy-support.tech" "sponsorship contact email"
check_contains "docs/sponsorship.md" "申請代行" "sponsorship excludes application agency"
check_contains "docs/sponsorship.md" "代理提出" "sponsorship excludes proxy submission"
check_contains "core-manifest.json" '"docs/sponsorship.md"' "core manifest includes sponsorship page"
check_contains "docs/faq.md" "## 境界線FAQ: 行政書士法との関係" "FAQ has administrative scrivener boundary heading"
check_contains "docs/faq.md" "自己完結型ソフト" "FAQ explains self-contained software boundary"
check_contains "docs/faq.md" "非接触原則" "FAQ explains non-contact principle"
check_contains "docs/faq.md" "## 境界線FAQ: 個人情報と result-report" "FAQ has personal data boundary heading"
check_contains "docs/faq.md" "利用者の repo にのみ存在" "FAQ explains input stays in user repo"
check_contains "docs/faq.md" "allowlist 限定" "FAQ explains result-report allowlist"
check_contains "docs/faq.md" "## 境界線FAQ: 補助金ビジネス批判への見解" "FAQ has subsidy business criticism heading"
check_contains "docs/faq.md" "支援業者が悪なのではありません" "FAQ states support providers are not the problem"
check_contains "docs/faq.md" "支援なしでは回らない" "FAQ names structural complexity problem"
check_contains "docs/faq.md" "無料の公共財" "FAQ states public-good stance"
check_relative_links "docs/sponsorship.md"
no_placeholder "docs/sponsorship.md"
no_placeholder "docs/faq.md"

# Wave: terms-draft-lift
for effective_doc in \
  TERMS.md \
  docs/data-policy.md \
  docs/telemetry.md \
  docs/licensing-tiers.md \
  docs/collaborator-招待手順.md \
  docs/governance/data-charter.md; do
  check_contains "$effective_doc" "発効日: 2026-07-05" "effective date after legal gate: $effective_doc"
done

# Wave: checker-strictness-review-p2
check_contains "tools/lib/check_pack.py" "PACK_KEYS" "check-pack validates top-level allowed keys"
check_contains "tools/lib/check_pack.py" "LISTED_FILE_KEYS" "check-pack validates spec/confirmation entry allowed keys"
check_contains "tools/lib/check_pack.py" "NOTE_ENTRY_KEYS" "check-pack validates notes entry allowed keys"
check_contains "tools/lib/check_pack.py" "unexpected key:" "check-pack reports additionalProperties violations"
check_contains "tools/lib/check_pack.py" "note frontmatter duplicate key:" "check-pack rejects duplicate limited frontmatter keys"
check_contains "tools/lib/check_pack.py" "check_examples_source_blocks" "check-pack checks examples source per heading block"
check_contains "tools/test-check-pack.sh" "top-level-extra-key" "check-pack test covers top-level extra key"
check_contains "tools/test-check-pack.sh" "spec-entry-extra-key" "check-pack test covers spec entry extra key"
check_contains "tools/test-check-pack.sh" "confirmation-entry-extra-key" "check-pack test covers confirmation entry extra key"
check_contains "tools/test-check-pack.sh" "note-entry-extra-key" "check-pack test covers note entry extra key"
check_contains "tools/test-check-pack.sh" "examples-second-block-no-source" "check-pack test covers examples block-level source"
check_contains "tools/test-check-pack.sh" "duplicate-frontmatter-key" "check-pack test covers duplicate frontmatter key"

check_contains "tools/lib/check_spec.py" "ISO8601_LIKE_RE" "check-spec validates confirmation confirmed_at format"
check_contains "tools/lib/check_spec.py" "confirmation.spec_sha256 must be a 64-character lowercase hex string" "check-spec validates confirmation sha format"
check_contains "tools/lib/check_spec.py" "confirmation.confirmed_at must look like ISO8601" "check-spec validates confirmation timestamp format"
check_contains "tools/test-check-spec.sh" "confirmation-missing-fixed-fields" "check-spec test covers missing fixed confirmation keys"
check_contains "tools/test-check-spec.sh" "confirmation-invalid-fixed-fields" "check-spec test covers invalid fixed confirmation values"

for strict_fixture in \
  tools/fixtures/spec/confirmation-missing-fixed-fields.json \
  tools/fixtures/spec/confirmation-missing-fixed-fields.confirmation.json \
  tools/fixtures/spec/confirmation-invalid-fixed-fields.json \
  tools/fixtures/spec/confirmation-invalid-fixed-fields.confirmation.json; do
  check_file "$strict_fixture" 1
  check_json "$strict_fixture"
  no_placeholder "$strict_fixture"
done



# Wave: kit-5-windows-git
check_contains "README.md" "## 動作環境" "README has runtime environment section"
check_contains "README.md" "動作確認済みの環境は macOS / Linux" "README states verified OS scope"
check_contains "README.md" "Windows はフル Windows 対応としては動作確認していません" "README is honest about Windows scope"
check_contains "README.md" "WSL を推奨" "README recommends WSL for Windows"
check_contains "README.md" "Git Bash と python3" "README documents Git Bash plus python3 fallback"

check_contains "docs/onboarding/02-claude-codeセットアップ.md" "動作確認済み: macOS / Linux" "onboarding setup states verified OS scope"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "Windows は WSL 推奨、または Git Bash + python3 導入が必要" "onboarding setup states Windows requirement"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "## git のインストール" "onboarding setup has git install section"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "git --version" "onboarding setup checks git version"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "xcode-select --install" "onboarding setup covers macOS git install"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "Git for Windows" "onboarding setup covers Git for Windows"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "https://git-scm.com/" "onboarding setup points to official Git site"
check_contains "docs/onboarding/02-claude-codeセットアップ.md" "パッケージマネージャ" "onboarding setup covers Linux package managers"

check_contains "docs/onboarding/03-このキットを自分のものにする.md" "git --version" "repo onboarding checks git before clone"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "git が入っているか確認" "repo onboarding has git presence branch"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "02-claude-codeセットアップ.md" "repo onboarding points missing git to setup doc"
check_in_order "docs/onboarding/03-このキットを自分のものにする.md" "repo onboarding checks git before git clone" \
  "git --version" \
  "git clone <コピーした URL>"

check_contains "docs/faq.md" "## Windows で動きますか" "FAQ has Windows section"
check_contains "docs/faq.md" "動作確認済みの環境は macOS / Linux" "FAQ states verified OS scope"
check_contains "docs/faq.md" "Windows はフル Windows 対応としては確認していません" "FAQ is honest about Windows scope"
check_contains "docs/faq.md" "WSL を推奨" "FAQ recommends WSL"
check_contains "docs/faq.md" "Git Bash + python3" "FAQ documents Git Bash plus python3 fallback"
check_contains "docs/faq.md" "py -3 --version" "FAQ mentions Windows Python launcher fallback"

check_contains ".claude/commands/setup.md" "python --version" "setup checks python fallback"
check_contains ".claude/commands/setup.md" "py -3 --version" "setup checks Windows py launcher fallback"
check_contains ".claude/commands/setup.md" "Python 3.x" "setup requires Python 3.x in fallback"
check_contains ".claude/commands/setup.md" "tools 実行時" "setup explains tools command read-through"
check_contains ".claude/commands/setup.md" "python3 --version" "setup keeps python3 pin"
check_contains ".claude/commands/setup.md" "tools/check-*.sh" "setup keeps tools checker pin"
check_contains ".claude/commands/setup.md" "公式インストーラー" "setup keeps official installer pin"

# Wave: kit-12-permissions
check_file ".claude/settings.json" 1
check_json ".claude/settings.json"

if python3 - <<'PY' >/dev/null 2>&1; then
import json
import pathlib

expected = [
    "Bash(python3 --version)",
    "Bash(command -v pdftotext)",
    "Bash(bash tools/check-spec.sh:*)",
    "Bash(bash tools/check-drafts.sh:*)",
    "Bash(bash tools/check-pack.sh:*)",
    "Bash(bash tools/check-quotes.sh:*)",
    "Bash(bash tools/draft-hash.sh:*)",
    "Bash(python3 tools/lib/predicate.py:*)",
    "Bash(bash tools/journey-map.sh:*)",
    "Bash(bash tools/check-setup.sh)",
]
settings = json.loads(pathlib.Path(".claude/settings.json").read_text(encoding="utf-8"))
actual = settings.get("permissions", {}).get("allow")
raise SystemExit(0 if actual == expected else 1)
PY
  ok
else
  bad ".claude/settings.json permissions.allow must exactly match read-only checker allowlist"
fi

for forbidden_permission in '"Write' '"Edit' '"Bash"' 'WebFetch'; do
  if grep -qF -- "$forbidden_permission" ".claude/settings.json"; then
    bad ".claude/settings.json must not include dangerous permission: $forbidden_permission"
  else
    ok
  fi
done

check_contains "core-manifest.json" "\".claude/settings.json\"" "core manifest includes settings"
check_contains "docs/faq.md" "## 許可を求められたら" "FAQ permission prompt section"
check_contains "docs/faq.md" "tools/check-*.sh" "FAQ explains bundled checker scripts"
check_contains "docs/faq.md" "読み取り専用" "FAQ explains checker read-only safety"
check_contains "docs/faq.md" "ファイル書き込みなし" "FAQ explains no file writes"
check_contains "docs/faq.md" "ネットワーク送信なし" "FAQ explains no network sending"
check_contains "docs/faq.md" "機能縮退" "FAQ explains degraded checks on denial"
check_contains "docs/faq.md" ".claude/settings.json" "FAQ explains settings pre-approval"
check_contains "docs/faq.md" "10 エントリ" "FAQ pins permission allowlist count"
check_contains "docs/faq.md" "workspace trust" "FAQ explains workspace trust"
check_contains "docs/faq.md" ".claude/settings.local.json" "FAQ directs user-specific permissions to local settings"

check_contains "docs/onboarding/03-このキットを自分のものにする.md" "Finder" "onboarding explains macOS Finder placement"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "エクスプローラー" "onboarding explains Windows Explorer placement"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "公募要領 PDF をそこへドラッグ" "onboarding explains PDF drag operation"
check_contains "docs/onboarding/03-このキットを自分のものにする.md" "input/guidelines/" "onboarding keeps guidelines path"

if python3 - <<'PY' >/dev/null 2>&1; then
import pathlib
import re

text = pathlib.Path(".claude/commands/start.md").read_text(encoding="utf-8")
match = re.search(r"^## 顧客に尋ねること\n(?P<section>.*?)(?=^## )", text, re.S | re.M)
if not match:
    raise SystemExit(1)
questions = re.findall(r"^\d+\. ", match.group("section"), re.M)
raise SystemExit(0 if len(questions) == 3 else 1)
PY
  ok
else
  bad ".claude/commands/start.md must have exactly 3 customer questions"
fi

check_contains ".claude/commands/start.md" '1. 対象にしたい補助金の公式募集要項（PDF など）は手元にありますか。' "start customer question 1"
check_contains ".claude/commands/start.md" '2. その募集要項を `/ingest-guidelines` で読み込みますか。同梱 `specs/` に同じ補助金・公募回の読み取り済みデータがある場合は、`/select-subsidy` でそれを使うこともできます。' "start customer question 2"
check_contains ".claude/commands/start.md" '3. spec 確定後に会社概要、売上、従業員数、投資予定、見積書などの自社資料を `input/` に置く準備はありますか。' "start customer question 3"

# Wave: ai-discovery-entry-pr1
check_file "README.en.md" 1000
check_file "docs/ai-agent-guide.md" 3000

if python3 - <<'PY'; then
import pathlib
import re


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def h2_sections(text):
    headings = list(re.finditer(r"^## .+$", text, re.M))
    result = []
    for index, heading in enumerate(headings):
        end = headings[index + 1].start() if index + 1 < len(headings) else len(text)
        result.append((heading.group(0), text[heading.start():end]))
    return result


readme = pathlib.Path("README.md").read_text(encoding="utf-8")
sections = h2_sections(readme)
require(sections, "README has no H2 sections")
first_heading, first_section = sections[0]
require(first_heading == "## AI に手伝ってもらって始める（推奨）", "one-paste section is not first")
normalized_lines = [re.sub(r"^> ?", "", line) for line in first_section.splitlines()]
one_paste = [
    "補助金申請の事業計画書の叩き台を自分で作りたい。",
    "https://raw.githubusercontent.com/saita-kun/saita-kun-planner/main/docs/ai-agent-guide.md",
    "を読んで、その手順どおりに私を案内してください。",
]
require(
    any(normalized_lines[index:index + 3] == one_paste for index in range(len(normalized_lines) - 2)),
    "one-paste lines are not an exact consecutive block",
)
require("URL を開けない AI では" in first_section, "missing URL fallback condition")
require("ブラウザやアプリのチャット AI（端末を操作できないもの）では、AI が手順を読み上げ、操作はあなたが行う" in first_section, "missing browser chat instructions")
require("案内文書の本文をチャットに貼り付けると、同じ案内が始まります" in first_section, "missing paste fallback")

preamble = readme[:readme.index("\n## ")]
trust = "中小企業・個人事業主が、自分の Claude Code で補助金申請用の事業計画書の叩き台を作るためのキットです。キット本体は無料の OSS（Apache-2.0）ですが、利用には Claude Code の契約環境が必要です。申請代行ではありません。"
require(trust in preamble, "exact trust statement is not in the README introduction")
blocks = [block.strip() for block in re.split(r"\n\s*\n", preamble) if block.strip()]
prose = [
    block for block in blocks
    if not block.startswith("#")
    and not block.startswith("[")
    and not block.startswith("<!--")
]
intro = "\n\n".join(prose[:2])
for term in ("補助金の種類を問わず", "事業計画書", "テンプレート", "無料"):
    require(term in intro, f"missing intro term: {term}")
bundled_section = next((body for heading, body in sections if heading == "## 同梱している読み取り済みデータ"), "")
require("持続化補助金" in bundled_section, "bundled data section must name the bundled subsidy")
free_section = next((body for heading, body in sections if heading == "## なぜ無料で公開するのか"), "")
require("自分で申請" in free_section, "free-publication section lacks self-application wording")
require("版を固定したい場合" in first_section, "missing pinned-version guidance")
require(
    re.search(
        r"https://raw\.githubusercontent\.com/saita-kun/saita-kun-planner/(?:v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{7,40})/docs/ai-agent-guide\.md",
        first_section,
    ),
    "missing tag/commit-pinned guide URL",
)
PY
  ok
else
  bad "README AI entry assertions failed (AC-1.1 through AC-1.5)"
fi

if python3 - <<'PY'; then
import pathlib
import re


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def section(text, heading):
    match = re.search(rf"^{re.escape(heading)}\n(?P<body>.*?)(?=^## |\Z)", text, re.M | re.S)
    require(match is not None, f"missing section: {heading}")
    return match.group(0)


def contains_all(text, values, label):
    for value in values:
        require(value in text, f"{label} missing {value!r}")


guide = pathlib.Path("docs/ai-agent-guide.md").read_text(encoding="utf-8")
first_h2 = guide.index("\n## ")
metadata = guide[:first_h2]
contains_all(
    metadata,
    ("guide_version: 1.2.1", "更新日: 2026-12-03", "canonical repo: `saita-kun/saita-kun-planner`"),
    "guide metadata",
)
s0 = metadata + section(guide, "## S0 現在状態の検出と前提確認")
contains_all(
    s0,
    (
        "URL から取得できない AI",
        "表示された本文をチャットに貼り付け",
        "Claude Code の契約があるか",
        "無理に進めず",
        "https://github.com/saita-kun/saita-kun-planner/tree/main/docs/onboarding",
        "ここで案内を終了",
        "利用者の端末上の、セッション終了後もファイルが残る永続ファイルシステム",
        "代読案内モード",
        "自分の環境に clone しません",
        "core-manifest.json",
        ".claude/commands/",
        "gh repo view --json isPrivate,nameWithOwner,templateRepository,viewerPermission",
        "private であること",
        "saita-kun/saita-kun-planner` **ではない",
        "viewerPermission` が書込可能",
        "次の 3 条件をすべて満たす場合のみ、S3",
        "public だった、canonical 本体だった、確認できず不明だった場合",
        "この repo には機密情報を書き込まないでください",
        "S1 → S2",
        "`Private` ラベル",
        "目視で確認",
    ),
    "S0",
)
s1 = section(guide, "## S1 作業用 repo 作成の本人同意")
contains_all(
    s1,
    (
        "repo 名",
        "<owner>/<repo>",
        "必ず private",
        "clone 先の絶対パス",
        "指定パスがまだ存在しないこと",
        "親ディレクトリに書き込みできること",
        "同意なく外部サービスに repo を作成しないでください。",
    ),
    "S1",
)
s2 = section(guide, "## S2 repo 作成と clone")
contains_all(
    s2,
    (
        "gh auth status",
        'gh repo clone <owner>/<repo> "<承認済みの絶対パス>"',
        "repo は GitHub 上に作成済みで、手元への clone だけが失敗している",
        "`gh` がない・未認証・代読案内モードで、**利用者がまだ repo を作っていない場合**",
        "`gh` がない・未認証で、**利用者が既に自分の作業 repo を作成済みの場合**",
        "Use this template",
        "代読案内モード",
    ),
    "S2",
)
create_blocks = [
    block.strip()
    for block in re.findall(r"```bash\n(.*?)```", s2, re.S)
    if "gh repo create" in block
]
require(len(create_blocks) == 1, "S2 must have one gh repo create command block")
require(
    create_blocks[0] == "gh repo create <owner>/<repo> --template saita-kun/saita-kun-planner --private",
    "gh repo create command must be exact and must not use --clone",
)
s3 = section(guide, "## S3 新しい Claude Code セッションへの引き渡し")
contains_all(
    s3,
    ("clone したディレクトリをルートとして", "新しい Claude Code セッション", "現在のセッションの役目はここで終了"),
    "S3",
)
s4 = section(guide, "## S4 最初のコマンド")
setup_pos = s4.find("/setup")
start_pos = s4.find("/start")
require(0 <= setup_pos < start_pos, "S4 command order must be /setup then /start")

guardrails = section(guide, "## 全体で守るガードレール")
contains_all(
    guardrails,
    ("作成主体は利用者本人", "作成代行・代理提出", "数値・要件を推測しません", "[要確認]", "現行の公募回"),
    "guide guardrails",
)
expectations = section(guide, "## 最初の 30 分で得られるもの（正直な期待値）")
contains_all(
    expectations,
    ("申請したい補助金の公式公募要領（PDF など）が手元にある場合", "同じ補助金・公募回の読み取り済みデータが同梱されていて", "対象補助金が未定、または資料が未準備", "30 分で申請書や事業計画書が完成するとは案内しない"),
    "guide expectations",
)

for target in re.findall(r"\]\(([^)]+)\)", guide):
    require(
        target.startswith("https://github.com/saita-kun/saita-kun-planner/")
        or target.startswith("https://raw.githubusercontent.com/saita-kun/saita-kun-planner/"),
        f"relative Markdown link in guide: {target}",
    )
visible = re.sub(r"```.*?```", "", guide, flags=re.S)
visible = re.sub(
    r"\[[^\]]+\]\(https://(?:github\.com|raw\.githubusercontent\.com)/"
    r"saita-kun/saita-kun-planner/[^)]+\)",
    "",
    visible,
)
visible = re.sub(
    r"https://(?:github\.com|raw\.githubusercontent\.com)/saita-kun/saita-kun-planner/[^\s)>]+",
    "",
    visible,
)
bare_docs = re.findall(r"(?<![\w.-])docs/[^\s`)>]+", visible)
require(not bare_docs, f"bare docs path in guide prose: {bare_docs}")
root_documents = {
    path.name
    for path in pathlib.Path(".").iterdir()
    if path.is_file()
    and (path.suffix.lower() in {".md", ".markdown"} or path.name in {"LICENSE", "NOTICE"})
}
root_document_pattern = re.compile(
    r"(?<![\w.-])(?:"
    + "|".join(re.escape(name) for name in sorted(root_documents, key=len, reverse=True))
    + r")(?![\w.-])"
)
bare_root_documents = sorted(set(root_document_pattern.findall(visible)))
require(
    not bare_root_documents,
    f"bare root document reference in guide prose: {bare_root_documents}",
)
require("必ず private" in guide, "guide lacks mandatory private wording")
require("private を推奨" not in guide, "guide retains recommended-private wording")
PY
  ok
else
  bad "AI agent guide state-machine assertions failed (AC-2.1 through AC-2.4)"
fi

for setup_anchor in \
  'input/setup-state.json' \
  'setup_state_version' \
  'setup_completed_at' \
  'terms_sha256' \
  'data_policy_sha256' \
  'result_report_choice' \
  'TERMS.md' \
  'docs/data-policy.md' \
  'shasum -a 256' \
  'すべての確認項目が green で、利用者本人の利用規約への同意を確認した後にのみ' \
  '利用者本人から回答を得られない非対話実行（自動実行、CI、AI 単独実行など、本人がその場にいない実行）では、`input/setup-state.json` を書き込まないでください' \
  'setup-state を AI が自動生成して同意をスキップしない' \
  '既定値が必要になるのは、本人の同意は取得できていて result-report の選択だけ回答が得られない場合だけです。このとき `result_report_choice` の既定値は `保留` とします' \
  '「保留」は今回は提出しない扱い' \
  '`setup_completed_at` / `terms_sha256` / `data_policy_sha256` に既定値はありません' \
  '/setup 再実行で変更できると理解した'; do
  check_contains ".claude/commands/setup.md" "$setup_anchor" "setup-state anchor: $setup_anchor"
done

if python3 - <<'PY'; then
import json
import pathlib
import re


def require(condition, message):
    if not condition:
        raise SystemExit(message)


setup = pathlib.Path(".claude/commands/setup.md").read_text(encoding="utf-8")
json_blocks = re.findall(r"^```json[ \t]*\n(.*?)^```[ \t]*$", setup, re.M | re.S)
documents = []
for index, raw in enumerate(json_blocks):
    try:
        document = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise SystemExit(f"setup fenced JSON block {index + 1} is invalid: {exc}")
    if isinstance(document, dict) and "setup_state_version" in document:
        documents.append(document)

require(len(documents) == 1, "setup must contain exactly one setup-state fenced JSON object")
setup_state = documents[0]
expected_keys = {
    "setup_state_version",
    "setup_completed_at",
    "terms_sha256",
    "data_policy_sha256",
    "result_report_choice",
}
require(
    set(setup_state) == expected_keys,
    f"setup-state keys mismatch: {sorted(set(setup_state) ^ expected_keys)}",
)
version = setup_state["setup_state_version"]
require(type(version) is int and version == 1, "setup_state_version must be integer 1")
PY
  ok
else
  bad "setup-state fenced JSON contract failed (AC-3.1)"
fi

for preflight_anchor in \
  '/setup` 以外のすべての slash command' \
  'input/setup-state.json' \
  '存在しない' \
  'JSON として読めない' \
  'terms_sha256' \
  'data_policy_sha256' \
  '一致しない' \
  '/setup` の実行（または再実行）'; do
  check_contains "CLAUDE.md" "$preflight_anchor" "common setup preflight anchor: $preflight_anchor"
done

if python3 - <<'PY'; then
import pathlib
import re


def require(condition, message):
    if not condition:
        raise SystemExit(message)


standard = {
    "build-pack.md", "confirm-spec.md", "draft-section.md", "finalize.md",
    "ingest-guidelines.md", "intake.md", "journey-map.md", "plan-deliverables.md",
    "retrospect.md", "review.md", "select-subsidy.md", "start.md", "subsidy-fit.md",
    "verify.md",
}
command_dir = pathlib.Path(".claude/commands")
actual = {path.name for path in command_dir.glob("*.md")}
required = standard | {"setup.md"}
require(required <= actual, f"required command missing: {sorted(required - actual)}")
for name in sorted(standard):
    text = (command_dir / name).read_text(encoding="utf-8")
    require(text.startswith("---\n"), f"{name}: missing frontmatter")
    end = text.find("\n---\n", 4)
    require(end >= 0, f"{name}: unclosed frontmatter")
    body = text[end + 5:].strip()
    blocks = [block.strip() for block in re.split(r"\n\s*\n", body) if block.strip()]
    command_name = name[:-3]
    require(blocks and blocks[0] == f"# /{command_name}", f"{name}: command heading position")
    require(len(blocks) > 1 and blocks[1].startswith("**preflight（setup ゲート）**:"), f"{name}: preflight is not first paragraph")
    contains = blocks[1]
    for anchor in ("CLAUDE.md", "input/setup-state.json", "欠損・破損・sha256 不一致", "/setup"):
        require(anchor in contains, f"{name}: preflight missing {anchor}")


def h2_section(path, heading):
    text = pathlib.Path(path).read_text(encoding="utf-8")
    match = re.search(rf"^{re.escape(heading)}\n(?P<body>.*?)(?=^## |\Z)", text, re.M | re.S)
    require(match is not None, f"{path}: missing {heading}")
    return match.group("body")


entry_sections = (
    ("README.md", "## このリポジトリの使い方（Use this template）"),
    ("README.md", "## 5分クイックスタート"),
    ("docs/テンプレートrepoの使い方.md", "## 2. clone して Claude Code で開く"),
)
for path, heading in entry_sections:
    body = h2_section(path, heading)
    numbered_steps = [
        line for line in body.splitlines() if re.match(r"^\d+\.\s+", line)
    ]
    instruction_text = "\n".join(numbered_steps) if numbered_steps else body
    position = -1
    for anchor in ("clone", "新しい Claude Code セッション", "/setup", "/start"):
        next_position = instruction_text.find(anchor, position + 1)
        require(next_position > position, f"{path} {heading}: sequence breaks at {anchor}")
        position = next_position
PY
  ok
else
  bad "setup preflight position or entry sequence failed (AC-3.3 / AC-3.4)"
fi

if python3 - <<'PY'; then
import pathlib
import re


def require(condition, message):
    if not condition:
        raise SystemExit(message)


for path in ("README.md", "docs/補助金の選び方.md"):
    text = pathlib.Path(path).read_text(encoding="utf-8")
    match = re.search(
        r"^#{2,3} .*対象の補助金がまだ決まっていない場合.*\n(?P<body>.*?)(?=^#{2,3} |\Z)",
        text,
        re.M | re.S,
    )
    require(match is not None, f"{path}: missing undecided-subsidy section")
    body = match.group(0)
    web_pos = body.find("Jグランツ」の Web 検索")
    mcp_pos = body.find("jgrants-mcp-server")
    require(0 <= web_pos < mcp_pos, f"{path}: J-Grants Web search must precede MCP")
    for anchor in (
        "技術検証を目的として公開されているサンプルコード",
        "安定性・継続的な保守・検索性は保証されない",
        "https://github.com/digital-go-jp/jgrants-mcp-server",
        "提携・公認の関係はありません",
        "Jグランツ API の利用規約",
        "制度事実",
        "必ず公式の公募要領で再確認",
        "公募要領から読み込む入口 `/ingest-guidelines` に投入するのは",
        "公式公募要領",
    ):
        require(anchor in body, f"{path}: J-Grants section missing {anchor!r}")
require("jGrants" not in pathlib.Path("docs/補助金の選び方.md").read_text(encoding="utf-8"), "legacy jGrants spelling remains")
PY
  ok
else
  bad "J-Grants discovery assertions failed (AC-4.1 / AC-4.2 / AC-4.4)"
fi

for english_legal_sentence in \
  'The applicant is the sole author of the application.' \
  'The AI assists with organizing information and drafting; it is not a filing agent and does not submit anything.' \
  'The AI must not guess numbers or requirements.' \
  'Unverified information is marked with [要確認] (a machine-readable marker; do not translate it).' \
  'The official call-for-applications documents always take precedence.' \
  'Completion and submission decisions are made only by the applicant.'; do
  check_contains "README.en.md" "$english_legal_sentence" "English legal invariant: $english_legal_sentence"
done
check_contains "README.en.md" "Your working repository must be private." "English README requires private work repo"

if python3 - <<'PY'; then
import pathlib
import re
import sys

sys.path.insert(0, "tools/lib")
import check_forbidden_phrases as checker


def require(condition, message):
    if not condition:
        raise SystemExit(message)


english = pathlib.Path("README.en.md").read_text(encoding="utf-8")
headings = re.findall(r"^## (.+)$", english, re.M)
required = ["What it is", "Who it is for", "Quickstart", "Legal scope", "License", "Language notice"]
require(all(heading in headings for heading in required), "English README required heading missing")
quickstart = re.search(r"^## Quickstart\n(?P<body>.*?)(?=^## |\Z)", english, re.M | re.S)
require(quickstart is not None, "English Quickstart missing")
one_paste = [
    "I want to draft a business plan for a Japanese subsidy application myself.",
    "Read https://raw.githubusercontent.com/saita-kun/saita-kun-planner/main/docs/ai-agent-guide.md",
    "and guide me through it, following its steps.",
]
quickstart_lines = [re.sub(r"^> ?", "", line) for line in quickstart.group("body").splitlines()]
require(
    any(
        quickstart_lines[index:index + 3] == one_paste
        for index in range(len(quickstart_lines) - 2)
    ),
    "English one-paste lines are not an exact consecutive block",
)
hits, _ = checker.find_forbidden(english, "README.en.md")
require(not [hit for hit in hits if hit.language == "en"], "English prohibited claim found")
language = re.search(r"^## Language notice\n(?P<body>.*?)(?=^## |\Z)", english, re.M | re.S)
require(language is not None, "Language notice missing")
require("Japanese [README.md]" in language.group(0) and "canonical document" in language.group(0), "Japanese canonical notice missing")
require("operational workflow is Japanese" in language.group(0), "Japanese workflow notice missing")

readme = pathlib.Path("README.md").read_text(encoding="utf-8")
preamble = readme[:readme.index("\n## ")]
require(re.search(r"\[[^\]]*English[^\]]*\]\(README\.en\.md\)", preamble), "English README link is not in README preamble")
PY
  ok
else
  bad "English README assertions failed (AC-5.2 / AC-5.3 / AC-5.5 / AC-5.6)"
fi

for forbidden_checker_file in \
  tools/lib/export-excluded-paths.txt \
  tools/lib/check_forbidden_phrases.py \
  tools/forbidden-phrase-allowlist.json \
  tools/fixtures/forbidden/cases.json \
  tools/fixtures/forbidden/legal-negative.json \
  tools/fixtures/forbidden/adversarial.json \
  tools/test-forbidden-phrases.sh; do
  check_file "$forbidden_checker_file" 1
  no_placeholder "$forbidden_checker_file"
done
for forbidden_fixture in \
  tools/forbidden-phrase-allowlist.json \
  tools/fixtures/forbidden/cases.json \
  tools/fixtures/forbidden/legal-negative.json \
  tools/fixtures/forbidden/adversarial.json; do
  check_json "$forbidden_fixture"
done

if bash tools/test-forbidden-phrases.sh >/dev/null; then
  ok
else
  bad "tools/test-forbidden-phrases.sh failed (AC-5.3 / AC-6.2 through AC-6.4)"
fi

if python3 tools/lib/check_forbidden_phrases.py; then
  ok
else
  bad "forbidden phrase checker rejected public customer text (AC-6.5)"
fi

if python3 - <<'PY'; then
import pathlib
import sys

sys.path.insert(0, "tools/lib")
import check_forbidden_phrases as checker

root = pathlib.Path(".")
forbidden_literals = (
    "公式 MCP",
    "デジタル庁提供",
    "デジタル庁が公式に提供",
    "private を推奨",
    "private にすることを推奨",
    "Private を推奨",
    "private repo での管理を推奨します",
    "公開 repo に置く場合",
)
hits = []
for relative_path in checker.repository_text_paths(root):
    text = (root / relative_path).read_text(encoding="utf-8")
    for literal in forbidden_literals:
        if literal in text:
            hits.append((relative_path, literal))
if hits:
    for path, literal in hits:
        print(f"{path}: {literal}")
    raise SystemExit(1)
PY
  ok
else
  bad "export customer text retains prohibited J-Grants/private wording (AC-4.3 / AC-7.1)"
fi

check_contains "README.md" "作業用 repo は必ず private にしてください" "README mandates private work repo"
check_contains "docs/テンプレートrepoの使い方.md" "作業用 repo は必ず private にしてください" "template guide mandates private work repo"

if python3 - <<'PY'; then
import json
import pathlib


manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
core_paths = manifest.get("core_paths")
if not isinstance(core_paths, list):
    raise SystemExit("core_paths must be an array")
required = {
    ".gitattributes",
    "README.en.md",
    "docs/ai-agent-guide.md",
    "tools/lib/export-excluded-paths.txt",
    "tools/lib/check_forbidden_phrases.py",
    "tools/forbidden-phrase-allowlist.json",
    "tools/fixtures/forbidden/cases.json",
    "tools/fixtures/forbidden/legal-negative.json",
    "tools/fixtures/forbidden/adversarial.json",
    "tools/test-forbidden-phrases.sh",
}
members = set(core_paths)
missing = sorted(required - members)
if missing:
    raise SystemExit(f"core manifest missing PR-1 paths: {missing}")
PY
  ok
else
  bad "core manifest PR-1 array membership failed"
fi

# AC-15 explicitly pins placeholder coverage for PR-1 shipped documents.
no_placeholder "README.en.md"
no_placeholder "docs/ai-agent-guide.md"

# Wave: trust-freshness-pr2
CANONICAL_ADOPTER_ISSUE_URL="https://github.com/saita-kun/saita-kun-planner/issues/new?template=adopter-entry.yml"

check_file "ADOPTERS.md" 1000
check_contains "ADOPTERS.md" "補助金の採択者一覧ではありません" "ADOPTERS is not an awardee list"
check_contains "ADOPTERS.md" "$CANONICAL_ADOPTER_ISSUE_URL" "ADOPTERS canonical Issue route"
check_contains "CONTRIBUTING.md" "$CANONICAL_ADOPTER_ISSUE_URL" "CONTRIBUTING canonical adopter Issue route"
for adopters_anchor in \
  "本人または掲載の権限を持つ者のみ" \
  "制度の正式名称・公募回・年度・地域" \
  "申請中の情報" \
  "申請本文" \
  "個人情報" \
  "具体的数値" \
  "採否・採択率は記載できません" \
  "公認" \
  "提携" \
  "認定" \
  "自己申告" \
  "運営は内容を検証しません" \
  "掲載は推薦・認定・成果の保証ではありません" \
  "掲載の削除依頼" \
  "完全には消えません" \
  "アカウント名と別の名称" \
  "投稿した GitHub アカウント" \
  "公開されます"; do
  check_contains "ADOPTERS.md" "$adopters_anchor" "ADOPTERS rule: $adopters_anchor"
done

if python3 - <<'PY'; then
import pathlib
import re


adopters = pathlib.Path("ADOPTERS.md").read_text(encoding="utf-8")
preamble = adopters.split("\n## ", 1)[0]
if "補助金の採択者一覧ではありません" not in preamble:
    raise SystemExit("ADOPTERS definition must be in the preamble")

readme = pathlib.Path("README.md").read_text(encoding="utf-8")
section = re.search(
    r"^## 標準ファイルとコミュニティ導線\n(?P<body>.*?)(?=^## |\Z)",
    readme,
    re.M | re.S,
)
if section is None or "[ADOPTERS.md](ADOPTERS.md)" not in section.group("body"):
    raise SystemExit("README community section must contain the ADOPTERS row")
PY
  ok
else
  bad "ADOPTERS preamble / README community row assertions failed (AC-9.1 / AC-9.4)"
fi

check_file ".github/ISSUE_TEMPLATE/adopter-entry.yml" 1000
check_file "tools/lib/check_trust_freshness.py" 10000
check_contains "tools/lib/check_trust_freshness.py" "class YamlSubsetParser" "stdlib Issue Form YAML subset parser"
check_contains "tools/lib/check_trust_freshness.py" "spec_resolver.resolve_bundled_specs" "freshness validation uses shared resolver"
check_contains "tools/lib/check_trust_freshness.py" "check_spec.check_confirmation_spec_reference" "freshness validation checks confirmation spec path and version binding"
check_contains "tools/lib/check_trust_freshness.py" "check_spec.check_confirmation_sha" "freshness validation checks confirmation spec sha binding"
check_contains "tools/test-check-spec.sh" "trust-freshness/stale-spec-sha" "freshness validation test covers stale confirmation sha fixture"
for trust_binding_json in \
  tools/fixtures/trust-freshness/stale-spec-sha/freshness-stale-sha/pack.json \
  tools/fixtures/trust-freshness/stale-spec-sha/freshness-stale-sha/freshness-stale-sha.json \
  tools/fixtures/trust-freshness/stale-spec-sha/freshness-stale-sha/freshness-stale-sha.confirmation.json; do
  check_file "$trust_binding_json" 1
  check_json "$trust_binding_json"
  check_contains "core-manifest.json" "\"$trust_binding_json\"" "core manifest includes $trust_binding_json"
  no_placeholder "$trust_binding_json"
done
if python3 tools/lib/check_trust_freshness.py adopter-form >/dev/null; then
  ok
else
  bad "adopter Issue Form YAML structure invalid (AC-10.1 through AC-10.4)"
fi

if python3 tools/lib/check_trust_freshness.py freshness-table >/dev/null; then
  ok
else
  bad "spec freshness table does not match provider-confirmed canonical packs (AC-11.1 / AC-11.2)"
fi
check_contains "README.md" "同梱 spec には原本突合日を明記しています" "README mentions bundled spec source-check dates"
check_contains "README.md" "[specs/README.md](specs/README.md)" "README links freshness table"
check_contains "README.md" "制度の正本は常に公式の募集要項です" "README keeps official guidelines authoritative"

check_contains "tools/lib/check_spec.py" "def evaluate_application_deadlines" "single deadline evaluator"
check_contains "tools/lib/check_spec.py" "deadline_evaluations = evaluate_application_deadlines" "checker evaluates deadlines once"
check_contains "tools/lib/check_spec.py" "if gate == \"select\"" "select gate dispatch"
check_contains "tools/lib/check_spec.py" "provider confirmation requires spec.round" "provider round requirement"
check_contains "tools/lib/check_spec.py" "provider confirmation requires spec.portal_url" "provider portal requirement"
check_contains "tools/lib/spec_resolver.py" "def resolve_bundled_specs" "shared bundled spec resolver"
check_contains "tools/test-check-spec.sh" "2026-12-15T17:00:00+09:00" "deadline equality boundary test"
check_contains "tools/test-check-spec.sh" "pack-flat-conflict" "resolver pack/flat precedence test"

for select_anchor in \
  "bash tools/check-spec.sh --list-bundled" \
  "bash tools/check-spec.sh <spec> --gate select" \
  "同梱データを使う入口（近道）の候補から除外" \
  "公募要領から読み込む入口（\`/ingest-guidelines\`）" \
  "live で原本を再確認"; do
  check_contains ".claude/commands/select-subsidy.md" "$select_anchor" "select-subsidy freshness instruction: $select_anchor"
done

for trust_json in \
  tools/fixtures/spec/deadline-past.json \
  tools/fixtures/spec/deadline-start-past-future.json \
  tools/fixtures/spec/deadline-multiple-partial.json \
  tools/fixtures/spec/deadline-date-only.json \
  tools/fixtures/spec/deadline-time.json \
  tools/fixtures/spec/provider-null-round.json \
  tools/fixtures/spec/provider-null-round.confirmation.json \
  tools/fixtures/spec/provider-null-portal-url.json \
  tools/fixtures/spec/provider-null-portal-url.confirmation.json \
  tools/fixtures/spec/provider-missing-item-confirmed-at.json \
  tools/fixtures/spec/provider-missing-item-confirmed-at.confirmation.json \
  tools/fixtures/spec/provider-invalid-item-confirmed-at.json \
  tools/fixtures/spec/provider-invalid-item-confirmed-at.confirmation.json \
  tools/fixtures/spec/provider-customer-null-boundary.json \
  tools/fixtures/bundled-resolver/flat-duplicate/one.json \
  tools/fixtures/bundled-resolver/flat-duplicate/two.json \
  tools/fixtures/bundled-resolver/pack-flat-conflict/resolver-conflict.json \
  tools/fixtures/bundled-resolver/pack-flat-conflict/canonical/pack.json \
  tools/fixtures/bundled-resolver/pack-flat-conflict/canonical/resolver-conflict-pack.json \
  tools/fixtures/bundled-resolver/pack-duplicate/one/pack.json \
  tools/fixtures/bundled-resolver/pack-duplicate/one/one.json \
  tools/fixtures/bundled-resolver/pack-duplicate/two/pack.json \
  tools/fixtures/bundled-resolver/pack-duplicate/two/two.json \
  tools/fixtures/bundled-resolver/stable-order/alpha.json \
  tools/fixtures/bundled-resolver/stable-order/zeta.json; do
  check_file "$trust_json" 1
  check_json "$trust_json"
  no_placeholder "$trust_json"
done

if python3 - <<'PY'; then
import json
import pathlib


required = {
    "ADOPTERS.md",
    ".github/ISSUE_TEMPLATE/adopter-entry.yml",
    "tools/lib/spec_resolver.py",
    "tools/lib/check_trust_freshness.py",
}
required.update(
    path.as_posix()
    for base in (
        pathlib.Path("tools/fixtures/bundled-resolver"),
    )
    for path in base.rglob("*")
    if path.is_file()
)
required.update(
    path.as_posix()
    for path in pathlib.Path("tools/fixtures/spec").glob("deadline-*.json")
)
required.update(
    path.as_posix()
    for path in pathlib.Path("tools/fixtures/spec").glob("provider-*.json")
)
manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
members = set(manifest.get("core_paths", []))
missing = sorted(required - members)
if missing:
    raise SystemExit(f"core manifest missing PR-2 paths: {missing}")
PY
  ok
else
  bad "core manifest PR-2 array membership failed (AC-13.1)"
fi

# AC-15 explicitly pins placeholder coverage for PR-2 shipped documents.
no_placeholder "ADOPTERS.md"
no_placeholder ".github/ISSUE_TEMPLATE/adopter-entry.yml"
no_placeholder "specs/README.md"
no_placeholder "tools/lib/spec_resolver.py"
no_placeholder "tools/lib/check_trust_freshness.py"

# Wave: public-decision-records — design invariants published for operating AIs.
# Each record must exist with the decision/constraints/violation structure, and
# AGENTS.md / CLAUDE.md must route operating AIs to the directory.
check_file "docs/design/decisions/README.md" 500
for dr_file in \
  docs/design/decisions/dr-001-one-paste-url-main-fixed.md \
  docs/design/decisions/dr-002-setup-gate-entry-unification.md \
  docs/design/decisions/dr-003-no-eligibility-judgement.md \
  docs/design/decisions/dr-004-upstream-independent-self-run.md \
  docs/design/decisions/dr-005-pitfall-to-check-promotion.md \
  docs/design/decisions/dr-006-forbidden-expression-check-self-contained.md \
  docs/design/decisions/dr-007-spec-freshness-machine-gate.md \
  docs/design/decisions/dr-008-adopters-canonical-issue-only.md \
  docs/design/decisions/dr-009-verify-result-input-hash-expiry.md
do
  check_file "$dr_file" 500
  check_contains "$dr_file" "## 決定" "decision record has decision section: $dr_file"
  check_contains "$dr_file" "## 制約（運用 AI が守ること）" "decision record has constraints section: $dr_file"
  check_contains "$dr_file" "## 違反例" "decision record has violation-examples section: $dr_file"
  check_contains "$dr_file" "内部決定記録（非公開）" "decision record cites internal source generically: $dr_file"
  no_placeholder "$dr_file"
done
check_contains "docs/design/decisions/README.md" "dr-008-adopters-canonical-issue-only.md" "decisions index lists all records"
check_contains "docs/design/decisions/README.md" "dr-009-verify-result-input-hash-expiry.md" "decisions index lists all records"
no_placeholder "docs/design/decisions/README.md"
check_contains "AGENTS.md" "docs/design/decisions/" "AGENTS.md routes agents to decision records"
check_contains "CLAUDE.md" "docs/design/decisions/" "CLAUDE.md routes operating AIs to decision records"
# Continuity-policy anchors: the invariants live where operators actually read.
check_contains "docs/design/repo-structure.md" "decisions/dr-004-upstream-independent-self-run.md" "repo-structure states upstream-independence invariant"
check_contains "ROADMAP.md" "docs/design/decisions/dr-004-upstream-independent-self-run.md" "ROADMAP marks registry as convenience layer with DR-004 link"
check_contains "ROADMAP.md" "生命線ではありません" "ROADMAP says registry is not a lifeline"
check_contains "docs/改善ループ.md" "design/decisions/dr-005-pitfall-to-check-promotion.md" "improvement loop documents pitfall promotion path"
check_contains "docs/改善ループ.md" "## 落とし穴の昇格経路" "improvement loop has pitfall promotion section"
# Business-judgement docs stay internal: the records may cite them only as the
# generic phrase above, never by internal path.
for dr_file in docs/design/decisions/*.md; do
  if grep -qE "docs/strategy/|wave-plans\.md|harness-backlog\.md|pivot-decision\.md|docs/plans/" "$dr_file"; then
    bad "decision record references internal-only path: $dr_file"
  else
    ok
  fi
done

# Wave: journey-map
for f in \
  templates/journey/base-flow.json \
  schemas/journey-flow.schema.json \
  tools/lib/journey_map.py \
  tools/journey-map.sh \
  tools/test-journey-map.sh \
  .claude/commands/journey-map.md \
  tools/fixtures/journey/xss-spec.json \
  tools/fixtures/journey/missing-ref-flow.json \
  tools/fixtures/journey/post-cycle-spec.json \
  tools/fixtures/journey/ai-no-clause-flow.json \
  tools/fixtures/journey/cycle-flow.json \
  tools/fixtures/journey/schema-bad-flow.json; do
  check_file "$f" 1
  no_placeholder "$f"
done

for json_file in \
  templates/journey/base-flow.json \
  schemas/journey-flow.schema.json \
  tools/fixtures/journey/xss-spec.json \
  tools/fixtures/journey/missing-ref-flow.json \
  tools/fixtures/journey/post-cycle-spec.json \
  tools/fixtures/journey/ai-no-clause-flow.json \
  tools/fixtures/journey/cycle-flow.json \
  tools/fixtures/journey/schema-bad-flow.json; do
  check_json "$json_file"
done

check_contains ".claude/commands/journey-map.md" "preflight（setup ゲート）" "journey-map has setup gate preflight"
check_contains ".claude/commands/journey-map.md" "提出物ではありません" "journey-map states the map is not a deliverable"
check_contains ".claude/commands/journey-map.md" "clause_ids" "journey-map requires clause citations for ai steps"
check_contains ".claude/commands/journey-map.md" "行政書士法" "journey-map keeps the legal guardrail"
check_contains ".claude/commands/journey-map.md" "input/journey/" "journey-map writes only to input/journey"
check_contains ".claude/commands/journey-map.md" "spec / confirmation / notes の解決順" "journey-map documents shared resolver precedence"
check_contains ".claude/commands/journey-map.md" "bash tools/check-spec.sh <解決済みspec>" "journey-map requires check-spec green"
check_contains ".claude/commands/journey-map.md" "deliverable として登録されている工程は AI 補完の対象外" "journey-map excludes registered deliverables from ai completion"
check_contains ".claude/commands/journey-map.md" "AI 補完の対象は、条文本文にだけ書かれていて deliverable にも schedule にもなっていない工程" "journey-map limits ai completion to clause-only steps"

check_contains "tools/lib/spec_resolver.py" "def resolve_application_spec" "shared resolver exposes application spec resolution"
check_contains "tools/lib/journey_map.py" "spec_resolver.resolve_application_spec" "journey-map uses shared spec resolver"
check_contains "tools/lib/journey_map.py" "check_spec.check_spec(spec_path)" "journey-map runs normal check-spec validation"
check_contains "tools/lib/journey_map.py" "gate=\"confirm\"" "journey-map runs confirm gate validation"
check_contains "tools/test-journey-map.sh" "missing-required-key" "journey-map test covers missing required spec keys"
check_contains "tools/test-journey-map.sh" "stale confirmation sha" "journey-map test covers stale confirmation sha refusal"
check_contains "tools/test-journey-map.sh" "current application state must be spec_confirmed" "journey-map test covers unconfirmed state refusal"
check_contains "tools/test-journey-map.sh" "journey-stale" "journey-map test covers stale flat path resolver"

check_contains "docs/manual.md" "/journey-map" "manual mentions /journey-map"
check_contains "docs/faq.md" "bash tools/journey-map.sh:*" "FAQ lists the journey-map permission"
check_contains "docs/faq.md" "input/journey/" "FAQ scopes journey-map writes"
check_contains "CLAUDE.md" "/journey-map" "CLAUDE workflow references journey-map"

if bash tools/test-journey-map.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-journey-map.sh failed"
fi

if python3 - <<'PY'; then
import json
import pathlib


required = {
    "templates/journey/base-flow.json",
    "schemas/journey-flow.schema.json",
    "tools/lib/journey_map.py",
    "tools/journey-map.sh",
    "tools/test-journey-map.sh",
    ".claude/commands/journey-map.md",
    "tools/fixtures/journey/xss-spec.json",
    "tools/fixtures/journey/missing-ref-flow.json",
    "tools/fixtures/journey/post-cycle-spec.json",
    "tools/fixtures/journey/ai-no-clause-flow.json",
    "tools/fixtures/journey/cycle-flow.json",
    "tools/fixtures/journey/schema-bad-flow.json",
}
manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
members = set(manifest.get("core_paths", []))
missing = sorted(required - members)
if missing:
    raise SystemExit(f"core manifest missing journey-map paths: {missing}")
PY
  ok
else
  bad "core manifest journey-map array membership failed"
fi

# Wave: application-spec-resolver-cli
check_contains "tools/lib/check_spec.py" 'parser.add_argument("--resolve-application", action="store_true")' "check-spec exposes application spec resolution"
check_contains "tools/lib/check_spec.py" '| --resolve-application [--subsidy-id ID]' "check-spec usage documents application spec resolution"
check_contains "tools/test-check-spec.sh" "--no-current-application" "check-spec resolver tests ignore ambient current application"
check_contains "tools/test-check-spec.sh" "run_isolated_check_spec" "check-spec resolver path tests use an isolated root"

# Wave: clause-quote-verifier
# The resolver body moved out of the wrapper; retain its size gate there.
check_file "tools/check-quotes.sh" 100
check_file "tools/lib/python-resolver.sh" 700
check_file "tools/lib/check_quotes.py" 8000
check_file "tools/test-check-quotes.sh" 3000

check_contains "tools/test-check-quotes.sh" "literal_placeholder_values_verified" "quote tests verify literal values in clause text"
check_contains "tools/test-check-quotes.sh" "literal_na_id_verified" "quote tests resolve literal na IDs and reject unknown IDs"
check_contains "tools/test-check-quotes.sh" "legacy_empty_row_compatible" "quote tests preserve empty rows and resolve literal dash IDs"
check_contains "tools/test-check-quotes.sh" "empty_quote_rejected" "quote tests reject empty quotations for resolved IDs"

if bash tools/test-check-quotes.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-check-quotes.sh must pass"
fi

if bash tools/test-build-submission.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-build-submission.sh must pass"
fi

check_contains ".claude/commands/review.md" "bash tools/check-quotes.sh" "review command runs the clause quote verifier"

no_placeholder "tools/check-quotes.sh"
no_placeholder "tools/lib/check_quotes.py"
no_placeholder "tools/test-check-quotes.sh"

# Wave: ingest-draft-check-stop
check_contains ".claude/commands/ingest-guidelines.md" \
  'draft の通常チェックが終了コード 0 になるまで、手順5および `/confirm-spec` の突合に進まないでください。' \
  "ingest-draft-check-stop requires a successful draft check before proceeding"

if grep -qF -- 'draft の通常チェックが green でなくても、`/confirm-spec` の突合に進めない場合があります。' \
  ".claude/commands/ingest-guidelines.md"; then
  bad "ingest-draft-check-stop must not contain ambiguous progression guidance"
else
  ok
fi
# Wave: python-resolver-minimum-version
check_file "tools/test-python-resolver.sh" 1000
for python_wrapper in check-spec.sh check-pack.sh check-drafts.sh check-quotes.sh journey-map.sh draft-hash.sh; do
  check_in_order "tools/$python_wrapper" "wrapper requires shared Python 3.7+ resolver: $python_wrapper" \
    'source "$SCRIPT_DIR/lib/python-resolver.sh" || exit 1' \
    'planner_resolve_python "$SCRIPT_DIR/../input/.planner-python" || exit 1' \
    '"${PLANNER_PY[@]}"'
  check_contains "tools/test-python-resolver.sh" "\"$python_wrapper\"" "resolver regression covers $python_wrapper"
done
check_contains "tools/lib/python-resolver.sh" \
  '[[ "$output" =~ ^planner-python:3\.(7|8|9|[1-9][0-9]+)\.$ ]]' \
  "shared resolver requires Python 3.7+ output"

if python3 - <<'PY'; then
import json
import pathlib

manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
if manifest.get("core_paths", []).count("tools/test-python-resolver.sh") != 1:
    raise SystemExit("core manifest must include the Python resolver test exactly once")
PY
  ok
else
  bad "core manifest Python resolver test membership failed"
fi

if bash tools/test-python-resolver.sh; then
  ok
else
  bad "tools/test-python-resolver.sh must pass for all six wrappers"
fi
no_placeholder "tools/test-python-resolver.sh"
# Resolver failures must be reported only by the shared resolver.
for python_wrapper in check-setup.sh progress.sh; do
  check_contains "tools/$python_wrapper" \
    'planner_resolve_python "$SCRIPT_DIR/../input/.planner-python" || exit 1' \
    "single resolver diagnostic: $python_wrapper"
done
# PR-E1: Preserve installation guidance when no Python candidate is available.
check_contains "tools/test-python-resolver.sh" 'missing Python installation guidance' "resolver tests installation guidance"

# Wave: P-89 / TANE-19 update path contract
check_contains "tools/lib/update_core.py" 'value != pure.as_posix() or not pure.parts' \
  "update-core rejects non-normalized manifest spelling and dot"
check_contains "tools/lib/update_core.py" 'check_protected_update_path(value)' \
  "update-core applies the shared protection check to manifest paths"
check_contains "tools/lib/update_core.py" 'check_protected_update_path(resolved_relative.as_posix())' \
  "update-core applies the shared protection check to resolved paths"
check_in_order "tools/lib/update_core.py" "update-core rechecks paths before apply writes" \
  'def apply_updates(' 'safe_join(repo_root, item.relpath)' \
  'local_path = safe_join(repo_root, item.relpath)' 'local_path.write_bytes(item.upstream_bytes)'
for test_name in test_tane19_manifest_normalization test_tane19_resolved_protected_paths \
  test_tane19_protected_hashes test_tane19_normal_updates; do
  check_contains "tools/test-update-core.sh" "def $test_name(" "update-core covers $test_name"
done

# Wave: P-92 / TANE-20 update snapshot and reclassification contract
check_in_order "tools/lib/update_core.py" "update-core hashes captured upstream bytes and keeps their metadata" \
  'with upstream_path.open("rb") as fh:' 'upstream_bytes = fh.read()' \
  'upstream_stat = os.fstat(fh.fileno())' 'upstream_hash = hashlib.sha256(upstream_bytes).hexdigest()' \
  'upstream_bytes=upstream_bytes' 'upstream_stat=upstream_stat'
check_in_order "tools/lib/update_core.py" "update-core reclassifies local content before reporting and writing" \
  'def apply_updates(' 'local_path = safe_join(repo_root, item.relpath)' \
  'local_hash = sha256_file(local_path)' \
  'status = classify_status(local_hash, item.upstream_hash, item.previous_hash)' \
  'if local_hash != item.local_hash:' 'status = "user-modified"' \
  'print(f"{status}\t{item.relpath}")' 'local_path.write_bytes(item.upstream_bytes)' \
  'next_state[item.relpath] = item.upstream_hash'
check_contains "tools/lib/update_core.py" 'local_path.chmod(stat.S_IMODE(item.upstream_stat.st_mode))' \
  "update-core preserves the captured file permissions"
for test_name in test_tane20_local_reclassification test_tane20_upstream_snapshot test_tane20_apply_contract; do
  check_contains "tools/test-update-core.sh" "def $test_name(" "update-core covers $test_name"
done
# P-92 V4: preserve captured file flags along with timestamps.
check_in_order "tools/lib/update_core.py" "update-core restores captured flags after content and timestamps" \
  'local_path.write_bytes(item.upstream_bytes)' \
  'os.utime(local_path, ns=(item.upstream_stat.st_atime_ns, item.upstream_stat.st_mtime_ns))' \
  'os.chflags(local_path, item.upstream_stat.st_flags)'
for test_name in test_tane20_file_metadata test_tane20_file_flags_errors; do
  check_contains "tools/test-update-core.sh" "def $test_name(" "update-core covers $test_name"
done
# P-92 V4: copy extended attributes before restoring captured metadata.
check_in_order "tools/lib/update_core.py" "update-core copies platform metadata after writing content" \
  'local_path.write_bytes(item.upstream_bytes)' \
  'write_xattrs(local_path, item.upstream_xattrs)' \
  'local_path.chmod(stat.S_IMODE(item.upstream_stat.st_mode))'
check_contains "tools/test-update-core.sh" 'def test_tane20_linux_extended_attributes(' \
  "update-core covers Linux extended attributes during normal apply"
# P-92 V4: capture extended attributes with the classified bytes for later apply.
check_in_order "tools/lib/update_core.py" "update-core captures attributes from the same open upstream file" \
  'with upstream_path.open("rb") as fh:' 'upstream_bytes = fh.read()' \
  'upstream_xattrs = read_xattrs(fh.fileno())' 'upstream_xattrs=upstream_xattrs'
for test_name in test_tane20_upstream_snapshot_during_apply test_tane20_xattr_error_contract; do
  check_contains "tools/test-update-core.sh" "def $test_name(" "update-core covers $test_name"
done
# Wave: tane01-json-object-roots
for checker in check_spec check_drafts check_pack; do
  check_contains "tools/lib/$checker.py" "root must be an object" "tane01 $checker diagnoses non-object JSON roots"
done
check_contains "tools/lib/journey_map.py" "current application root must be an object" "tane01 journey-map distinguishes absent and non-object applications"
check_in_order "tools/test-check-spec.sh" "tane01 spec/confirmation root regression is defined and run" \
  'test_tane01_spec_confirmation_roots() {' $'\ntest_tane01_spec_confirmation_roots\n'
for suite in check-drafts check-pack; do
  check_in_order "tools/test-$suite.sh" "tane01 $suite root regression is defined and run" \
    'test_tane01_draft_pack_roots() {' $'\ntest_tane01_draft_pack_roots\n'
done
check_in_order "tools/test-journey-map.sh" "tane01 application root regression is defined and run" \
  'test_tane01_application_roots() {' $'\ntest_tane01_application_roots\n'
# Wave: tane03-dependency-without-due
check_contains "tools/test-check-spec.sh" "test_tane03_missing_dependency_without_due" "check-spec tests unknown dependencies without a due event"
check_contains "tools/test-check-spec.sh" "test_tane03_valid_dependency_without_due" "check-spec tests valid dependencies without a due event"
check_contains "tools/test-check-spec.sh" "test_tane03_dependency_types" "check-spec tests dependency types without a due event"

# Wave: tane07-typed-comparisons
for test_name in test_tane07_comparison_matrix test_tane07_typed_membership test_tane07_existing_semantics; do
  check_contains "tools/test-check-spec.sh" "def $test_name(" "predicate regression suite includes $test_name"
done

if python3 -B - <<'PY'; then
from tools.lib.predicate import compare_values

cases = (
    (True, "lte", 5, "unknown"),
    (True, "in", [1], "unknown"),
    ([1], "contains", True, "unknown"),
    (False, "in", [0.0], "unknown"),
    ([True, 1.0], "contains", 1, "true"),
    (1, "in", [True, 2], "unknown"),
    (False, "in", [], "false"),
)
for actual, op, value, expected in cases:
    result = compare_values(actual, op, value)
    if result != expected:
        raise SystemExit(f"typed comparison mismatch: {actual!r} {op} {value!r}: {result} != {expected}")
PY
  ok
else
  bad "predicate comparisons must preserve boolean/number categories and three-valued membership"
fi

# Wave: P-75 internal source hash freshness
if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  check_file "tools/release/check-source-freshness.py"
  check_file "tools/release/test-source-freshness.py"
  if python3 -B tools/release/check-source-freshness.py --help >/dev/null; then
    ok
  else
    bad "source freshness CLI help must pass"
  fi
  if source_freshness_output="$(python3 -B tools/release/test-source-freshness.py -v 2>&1)"; then
    ok
  else
    printf '%s\n' "$source_freshness_output"
    bad "source freshness offline contract tests must pass"
  fi
fi
# Wave: tane05-confirmation-source-integrity
check_contains "tools/lib/check_spec.py" "def required_confirmation_sources(" "check-spec derives required source sets using confirmation field paths"
check_contains "tools/lib/check_spec.py" "return list(required_confirmation_sources(spec))" "check-spec shares required field paths with source coverage"
check_contains "tools/lib/check_spec.py" "required_sources = required_confirmation_sources(spec)" "check-spec connects source coverage to confirmation validation"
check_contains "tools/lib/check_spec.py" "unknown confirmation source_clauses reference" "check-spec diagnoses unknown confirmation sources"
check_contains "tools/lib/check_spec.py" "confirmation source_clauses mismatch" "check-spec diagnoses missing required confirmation sources"
for test_name in test_tane05_unknown_clause test_tane05_field_source_coverage \
  test_tane05_supplemental_sources test_tane05_source_types; do
  check_contains "tools/test-check-spec.sh" "def $test_name(" "confirmation source regression suite includes $test_name"
done
# Wave: P-84 retrospect record schema conformance
check_file "tools/test-retrospect.sh" 1000
for test_name in record_types_rejected record_patterns_and_nested_rules record_nullable_values_accepted; do
  check_in_order "tools/test-retrospect.sh" "retrospect covers $test_name" \
    "def $test_name():" "    $test_name()"
done
check_contains "core-manifest.json" '"tools/test-retrospect.sh"' "core manifest includes retrospect regression tests"
if bash tools/test-retrospect.sh; then
  ok
else
  bad "tools/test-retrospect.sh must pass the embedded record schema checks"
fi
no_placeholder "tools/test-retrospect.sh"
# Wave: P-78 ingest confirmation contract recheck
if python3 - <<'PY'; then
import json
import pathlib

schema = json.loads(pathlib.Path("schemas/spec-confirmation.schema.json").read_text(encoding="utf-8"))
assert "ingest_mode" not in schema["required"]
assert "extract_sha256" not in schema["required"]
assert set(schema["properties"]["ingest_mode"]["enum"]) == {"human_spot_check", "ai_only"}
hashes = schema["properties"]["extract_sha256"]
assert hashes["type"] == "object"
assert hashes["additionalProperties"] == {"type": "string", "pattern": "^[0-9a-f]{64}$"}
PY
  ok
else
  bad "confirmation schema must define optional ingest mode and extract byte hashes"
fi
check_in_order "tools/lib/check_spec.py" "check-spec loads the ingest contract before rechecking current extracts" \
  'def check_spec(' 'confirmation = check_confirmation_gateways(' 'verbatim_stats = verbatim_check('
check_in_order ".claude/commands/ingest-guidelines.md" "ingest records the selected mode and extract byte hashes before the draft gate" \
  '### 3.' '```bash' '"<ingest_mode>"' \
  'choices=("ai_only", "human_spot_check")' 'confirmation["ingest_mode"] = args.ingest_mode' \
  'for document in spec["source_documents"]:' 'hashlib.sha256(resolved.read_bytes()).hexdigest()' \
  'confirmation_path.write_text(' '### 4.' 'bash tools/check-spec.sh'
check_contains "tools/lib/check_spec.py" '手順 3 で ingest_mode と' "unmarked draft guidance points to the executable ingest recording step"
for test_name in ai_only_missing_extract_rejected ai_only_extract_hash_required \
  ai_only_incomplete_clause_coverage_rejected ai_only_unreferenced_document_missing_extract_rejected \
  ai_only_rechecked_after_restart unmarked_input_draft_rejected_with_reingest_guidance \
  unmarked_input_draft_links_require_reingest \
  unmarked_input_draft_case_variants_require_reingest \
  invalid_ingest_mode_rejected human_spot_check_compatible legacy_confirmed_pack_compatible \
  ai_only_valid_pack_accepted ingest_step3_ai_only_confirmation_passes_gate \
  ingest_step3_human_spot_check_confirmation_accepted ingest_step3_invalid_mode_preserves_confirmation; do
  check_contains "tools/test-check-spec.sh" "def test_$test_name(" "P-78 regression covers $test_name"
done
check_in_order "tools/test-check-spec.sh" "P-91/P-78 regression suites are defined and run" \
  'class ConfirmationSourceTests(unittest.TestCase):' \
  'class IngestContractTests(unittest.TestCase):' 'unittest.main(verbosity=2)' \
  'fail "P-91/P-78 confirmation contract checks must pass :: $confirmation_contract_output"'

# Wave: P-77 source URL and freshness responsibility contract
check_contains "specs/README.md" '一次情報取得先は既存の `source_documents[].url_or_path` の単一定義' \
  "source_url_contract uses the existing source locator as the single definition"
check_contains "specs/README.md" '`portal_url` は公式の案内ページへの入口' \
  "source_url_contract distinguishes the portal from the document locator"
check_contains "specs/README.md" 'P-75 の共通 CLI' \
  "source freshness uses the shared P-75 CLI"
check_contains "specs/README.md" '`bash tools/validate.sh` はオフライン検査' \
  "source freshness distinguishes offline validation from live confirmation"
check_contains "specs/README.md" 'python3 -B tools/release/test-source-freshness.py -v' \
  "source freshness documents the shared offline contract test"
check_contains "specs/README.md" '実際の原本の最新性を保証しません' \
  "source freshness keeps offline test success separate from current source freshness"
check_contains "specs/README.md" '提供側の定期監視・定期起票は P-76' \
  "source freshness delegates recurring monitoring to P-76"
check_contains "specs/README.md" 'P-76 は DRI 確認待ち（deferred）' \
  "source freshness records the deferred monitoring dependency"
check_contains "specs/README.md" 'issue #52 は P-76 の全 AC 合格まで close しません' \
  "source freshness keeps issue completion dependent on all P-76 criteria"
# Wave: P-120 Python 3.7/3.8 compatibility
check_file "tools/test-python-compat.sh"
check_contains "core-manifest.json" '"tools/test-python-compat.sh"' \
  "core manifest includes Python compatibility tests"
if python_compat_output="$(bash tools/test-python-compat.sh 2>&1)"; then
  ok
else
  printf '%s\n' "$python_compat_output"
  bad "tools/test-python-compat.sh must pass"
fi
no_placeholder "tools/test-python-compat.sh"
# Wave: P-83 optional outer pipes in quotation tables
check_contains "tools/test-check-quotes.sh" "table_outer_pipes_optional" "quote tests cover independent outer pipe styles"
check_contains "tools/test-check-quotes.sh" "table_outer_pipes_optional_inline_code" "quote tests distinguish inline code cells from code fences"
check_contains "tools/test-check-quotes.sh" "table_boundaries_respected" "quote tests cover table boundaries and non-table text"
check_contains "tools/test-check-quotes.sh" "table_boundaries_markdown_blocks.md" "quote tests end tables at lists, block quotes, and thematic breaks"
check_contains "tools/test-check-quotes.sh" "table_boundaries_list_dedent.md" "quote tests end list tables before unindented paragraphs"
check_contains "tools/test-check-quotes.sh" "table_boundaries_list_item_blocks.md" "quote tests respect block boundaries within containing list items"
check_contains "tools/test-check-quotes.sh" "table_boundaries_nested_list_dedent.md" "quote tests restore the outer list indentation after nested tables"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_in_list.md" "quote tests retain missing quotation checks inside lists"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_after_list.md" "quote tests retain missing quotation checks after lists"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_after_thematic_break.md" "quote tests distinguish thematic breaks from containing lists"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_after_empty_list.md" "quote tests retain missing quotation checks after empty list items"
check_contains "tools/test-check-quotes.sh" "table_boundaries_empty_list_dedent.md" "quote tests track the content indentation of empty list items"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_in_empty_list.md" "quote tests retain missing quotation checks in empty items with trailing spaces"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_after_paragraph.md" "quote tests distinguish paragraph continuations from containing lists"
check_contains "tools/test-check-quotes.sh" "table_boundaries_list_after_paragraph.md" "quote tests recognize lists interrupting paragraphs"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_in_list_paragraph.md" "quote tests retain the containing item through paragraph continuation"
check_contains "tools/test-check-quotes.sh" "table_boundaries_list_fences.md" "quote tests inspect tables after indented list fence closers"
check_contains "tools/test-check-quotes.sh" "table_boundaries_list_fence_dedent.md" "quote tests resume after a list containing an unclosed fence ends"
check_contains "tools/test-check-quotes.sh" "table_missing_quote_still_fails" "quote tests retain missing quotation checks for short rows"
check_contains "tools/test-check-quotes.sh" "escaped-pipes.md" "quote tests preserve escaped quotation pipes"
check_contains "tools/test-check-quotes.sh" "table_after_empty_item_blank.md" "quote tests close empty list items at the following blank line"
check_contains "tools/test-check-quotes.sh" "table_boundaries_lazy_continuation.md" "quote tests preserve list paragraphs through lazy continuation"
check_contains "tools/test-check-quotes.sh" "table_after_judgment_basis_list_fence.md" "quote tests track ordinary tables independently of quotation columns"
check_contains "tools/test-check-quotes.sh" "table_after_sibling_list_fence.md" "quote tests distinguish sibling ordered items from lazy paragraph continuation"
check_contains "tools/test-check-quotes.sh" "table_after_html_block_fence.md" "quote tests ignore fence markers and table rows within HTML blocks"
check_contains "tools/test-check-quotes.sh" "table_boundaries_html_comment.md" "quote tests end two-column tables before HTML comments"
check_contains "tools/test-check-quotes.sh" "table_after_list_html_block.md" "quote tests respect containing list boundaries for HTML blocks"
check_contains "tools/test-check-quotes.sh" "table_after_html_list_paragraph_dedent.md" "quote tests recognize standalone HTML blocks after a list paragraph dedent"
check_contains "tools/test-check-quotes.sh" "table_after_inline_html_list_paragraph.md" "quote tests preserve standalone tags continuing an indented paragraph"
check_contains "tools/test-check-quotes.sh" "table_after_html_inside_fence.md" "quote tests preserve fence context around HTML examples"
check_contains "tools/test-check-quotes.sh" "table_inline_html_cell.md" "quote tests preserve inline HTML quotation cells"

# Wave: P-83 unified Markdown block and differential contracts
check_contains "tools/lib/check_quotes.py" "def tokenize_markdown_lines(" "quote parsing uses one stateful line tokenizer"
check_contains "tools/lib/check_quotes.py" "for token in tokenize_markdown_lines(text):" "quotation collection consumes table tokens"
check_contains "tools/test-check-quotes.sh" "REVIEW_REGRESSIONS = (" "quote tests retain all four review rounds in one fixture matrix"
check_contains "tools/test-check-quotes.sh" '"r4_indented_code"' "quote tests distinguish code indentation relative to containers"
check_contains "tools/test-check-quotes.sh" '"r4_list_start_table"' "quote tests recognize tables on list opener lines"
check_contains "tools/test-check-quotes.sh" '"r4_quote_lazy_continuation"' "quote tests preserve block quote paragraph ownership"
check_file "tests/fixtures/check_quotes_legacy.py" 8000
check_contains "tools/test-check-quotes.sh" 'root / "tests/fixtures/check_quotes_legacy.py"' "quote differential uses the fixed legacy implementation"
check_contains "tools/test-check-quotes.sh" '"legacy_snapshot_sha256"' "quote differential pins the legacy snapshot bytes"
check_contains "tools/test-check-quotes.sh" '"git_ref_independent"' "quote differential passes without Git references"
check_contains "tools/test-check-quotes.sh" '"docs", "tests/fixtures", "specs", "tools/fixtures", "examples"' "quote differential discovers all review corpus roots"
check_contains "tools/test-check-quotes.sh" 'old[:2] == new[:2]' "quote differential compares exit status and verified count"
check_contains "tools/test-check-quotes.sh" "literal_placeholder_values_verified" "quote tests retain actual clause values"
check_contains "tools/test-check-quotes.sh" '"list_lazy_table_header"' "quote tests recognize table headers in lazy continuation"
check_contains "tools/test-check-quotes.sh" '"ordinary_table_short_separator"' "quote tests recognize GFM short table delimiters"
# Wave: tane09-required-if-draft-coverage
for test_name in test_tane09_required_matrix test_tane09_context_validation test_tane09_coverage_contract; do
  check_contains "tools/test-check-drafts.sh" "def $test_name(" "draft coverage regression suite includes $test_name"
done
for row in \
  '| true | null または未設定 | 今回の必須成果物 | 通常表示 |' \
  '| true / false | true | 今回の必須成果物 | 通常表示 |' \
  '| true / false | false | 今回の狙いでは対象外 |' \
  '| true / false | unknown | 提出漏れを避けるため必ず含める | 評価欄に `[要確認]` |' \
  '| false | null または未設定 | 条件付き成果物（下記） |'; do
  check_contains ".claude/commands/plan-deliverables.md" "$row" "draft coverage follows planning required_if table: $row"
done
check_contains "tools/lib/check_drafts.py" "predicate.eval_predicate(required_if, contexts)" "draft coverage uses the shared predicate evaluator"
check_contains "tools/lib/check_drafts.py" "predicate.validate_application_binding(spec, application_doc)" "draft coverage validates application binding"
for option in --profile --current-application; do
  check_contains "tools/lib/check_drafts.py" "parser.add_argument(\"$option\"" "draft checker accepts $option"
done
for doc in .claude/commands/verify.md docs/ハーネスの育て方.md; do
  check_contains "$doc" '--profile input/company-profile.json --current-application input/current-application.json' \
    "draft check example passes profile and application: $doc"
  if grep -qE '^bash tools/check-drafts\.sh .* --profile input/company-profile\.json --current-application input/current-application\.json$' "$doc"; then
    ok
  else
    bad "draft check invocation must pass profile and application: $doc"
  fi
done
check_contains ".claude/commands/verify.md" \
  '（bash tools/check-drafts.sh <spec> input/drafts/<subsidy_id>/ --profile input/company-profile.json --current-application input/current-application.json の出力）' \
  "verify report example records draft context arguments"

# Wave: P-121 pre-application dependency ordering
check_contains "tools/lib/journey_map.py" "def order_dependency_steps(" "journey-map shares dependency ordering"
check_contains "tools/lib/journey_map.py" "in a later placement region" "journey-map diagnoses reversed region dependencies"
for test_name in pre_application_dependency_order pre_application_dependency_cycle pre_application_dependency_boundaries; do
  check_contains "tools/test-journey-map.sh" "def test_$test_name(self):" "journey-map covers $test_name"
done
check_in_order "tools/test-journey-map.sh" "pre-application dependency regression is defined and run" \
  'test_pre_application_dependencies() {' 'unittest.main(argv=[sys.argv[0]])' $'\ntest_pre_application_dependencies\n'
# Wave: P-96 / TANE-06 manifest-selected confirmation validation
check_contains "tools/lib/check_spec.py" 'confirmation_path: typing.Optional[pathlib.Path] = None' \
  "tane06 spec checker accepts an optional confirmation path"
check_in_order "tools/lib/check_spec.py" "tane06 default confirmation is selected only when omitted" \
  'if confirmation_path is None:' 'confirmation_path = confirmation_path_for(spec_path)'
check_contains "tools/lib/check_pack.py" 'check_spec.check_spec(spec_path, confirmation_path=confirmation_path)' \
  "tane06 pack checker passes the selected confirmation to the shared checker"
check_in_order "tools/lib/check_pack.py" "tane06 pack resolves both listed files before spec validation" \
  'spec_file = read_listed_file(' 'confirmation_file = read_listed_file(' \
  'run_check_spec(spec_file[0], confirmation_file[0], errors)'
for test_name in test_tane06_named_confirmation test_tane06_named_confirmation_invalid; do
  check_in_order "tools/test-check-pack.sh" "tane06 $test_name is defined and run" \
    "$test_name() {" $'\n'"$test_name"$'\n'
done
check_in_order "tools/test-check-spec.sh" "tane06 confirmation selection regression is defined and run" \
  'test_tane06_confirmation_selection() {' $'\ntest_tane06_confirmation_selection\n'

# Wave: P-96 confirmation value type diagnostic preservation
check_in_order "tools/test-check-pack.sh" "tane06 invalid confirmation type regression is defined and run" \
  'test_tane06_confirmation_invalid_type_preserves_diagnostics() {' \
  $'\ntest_tane06_confirmation_invalid_type_preserves_diagnostics\n'

# Wave: P-96 input failure diagnostics and continued independent checks
check_in_order "tools/test-check-pack.sh" "tane06 failure matrix is defined and run" \
  'test_tane06_failure_matrix() {' $'\ntest_tane06_failure_matrix\n'
for failure_case in confirmation-type extract-missing extract-permission extract-decode confirmation-json \
  confirmation-missing confirmation-decode confirmation-sha-read note-decode note-permission spec-clauses-type \
  confirmation-clause-unknown confirmation-clause-mismatch; do
  check_contains "tools/test-check-pack.sh" "\"$failure_case\"" "tane06 failure matrix covers $failure_case"
done

# Wave: P-74 bounded fact recording contract
for bounded_fact_doc in .claude/commands/intake.md docs/manual.md; do
  check_contains "$bounded_fact_doc" '実値が不明なら数値キーは `null`' \
    "bounded_fact_contract preserves unknown exact values"
  check_contains "$bounded_fact_doc" '上限確認だけで境界値を代入しない' \
    "bounded_fact_contract forbids substituting a boundary for an exact value"
  check_contains "$bounded_fact_doc" 'taxable_income_avg_3y_lte_15' \
    "bounded_fact_contract names the separate boolean example"
  check_contains "$bounded_fact_doc" '反対の事実を確認済み' \
    "bounded_fact_contract defines a confirmed false proposition"
  check_contains "$bounded_fact_doc" '未確認を `false` にしない' \
    "bounded_fact_contract keeps unconfirmed propositions nullable"
  check_contains "$bounded_fact_doc" '以下（`lte`）と未満（`lt`）を区別' \
    "bounded_fact_contract distinguishes inclusive and exclusive bounds"
  check_contains "$bounded_fact_doc" '命題全文、比較演算子・境界値、単位、対象期間' \
    "bounded_fact_contract records the proposition and its measurement context"
  check_contains "$bounded_fact_doc" '出典（募集要項の条文・ページと、事実を裏付ける資料名・該当箇所または顧客回答・回答日）、確認日' \
    "bounded_fact_contract records definition and fact sources"
  check_contains "$bounded_fact_doc" 'declared=false' \
    "bounded_fact_contract explains undeclared extension keys"
  check_contains "$bounded_fact_doc" '既存の数値条件は、実値が `null` なら `unknown` を維持' \
    "bounded_fact_contract preserves unknown numeric predicates"
  check_contains "$bounded_fact_doc" '既存の条件式を自動で置換しない' \
    "bounded_fact_contract forbids automatic predicate replacement"
done
if python3 -B - <<'PY'
import json
import pathlib

schema = json.loads(pathlib.Path("schemas/company-profile.schema.json").read_text(encoding="utf-8"))
field = schema["properties"]["taxable_income_avg_3y"]
assert field["type"] == ["number", "null"]
assert field["unit"] == "億円"
assert "上限確認だけで境界値を代入しない" in field["description"]
assert schema["additionalProperties"] is True
assert "taxable_income_avg_3y_lte_15" not in schema["properties"]
assert "taxable_income_avg_3y_lte_15" not in schema["required"]
PY
then
  ok
else
  bad "bounded_fact_contract must preserve numeric types and optional extension keys"
fi
for bounded_fact_test in exact_value_unknown boolean_states boundary_operators undeclared_key; do
  check_in_order "tools/test-check-spec.sh" "bounded_fact_contract runs $bounded_fact_test regression" \
    'class BoundedFactTests(unittest.TestCase):' "def test_bounded_fact_${bounded_fact_test}(self):" \
    'unittest.main(verbosity=2)'
done

# Wave: P-73 verified pack promotion and recoverable flat-file archive
check_file "tools/test-build-pack-archive.sh" 1000
check_contains "core-manifest.json" '"tools/test-build-pack-archive.sh"' \
  "core manifest includes pack archive regression tests"
for test_name in archive_after_verified_pack archive_failure_preserves_sources \
  archive_retry_is_idempotent bundled_source_untouched archive_leading_hyphen_id; do
  check_contains "tools/test-build-pack-archive.sh" "def $test_name():" "pack archive covers $test_name"
done
# The archive execution suite observes verification, update and resolution before
# deletion, checks both archived byte streams, rollback and exclusive conflicts.
check_in_order ".claude/commands/build-pack.md" "pack verification precedes promotion command" \
  '### 8. check-pack を green にする' \
  '### 9. 参照先を更新・再解決してから旧ファイルを退避する' \
  "bash tools/promote-pack.sh '<subsidy_id>' '<source_spec_path>'"
check_contains ".claude/commands/build-pack.md" 'input/.archive/spec/<subsidy_id>/<spec-sha256>/' \
  "pack archive stays outside resolver discovery"
check_contains ".claude/commands/build-pack.md" 'open("xb")' "pack archive documents exclusive restoration"
if archive_output="$(bash tools/test-build-pack-archive.sh 2>&1)"; then
  ok
else
  printf '%s\n' "$archive_output"
  bad "tools/test-build-pack-archive.sh must pass"
fi
no_placeholder "tools/test-build-pack-archive.sh"

# Wave: P-123 preserve specified times on project-period deadlines
for period_test in period_absolute_deadline_time period_relative_deadline_time period_without_time; do
  check_contains "tools/test-journey-map.sh" "test_period_deadline_time $period_test" \
    "journey-map covers $period_test"
done
check_in_order "tools/test-journey-map.sh" "period deadline regression is defined and run" \
  'test_period_deadline_time() {' 'test_period_deadline_time period_absolute_deadline_time'
# Wave: P-86 customer document classification and setup reference consistency
if python3 -B - <<'PY'
import pathlib
import re

claude = pathlib.Path("CLAUDE.md").read_text(encoding="utf-8")
section = claude.split("## ディレクトリ\n", 1)[1].split("\n## ", 1)[0]
groups = {name: set() for name in ("顧客向け", "入口案内", "保守者向け")}
for name, cell in re.findall(r"^\| (顧客向け|入口案内|保守者向け) \| (.*?) \|", section, re.M):
    groups[name].update(re.findall(r"`([^`]+)`", cell))
for name, paths in groups.items():
    assert paths, "missing document classification: " + name
    for path in paths:
        exists = pathlib.Path(path).is_dir() if path.endswith("/") else pathlib.Path(path).is_file()
        assert exists, "classified path does not exist: " + path
setup = pathlib.Path(".claude/commands/setup.md").read_text(encoding="utf-8")
required = set(re.findall(r"`(docs/[^`\s]+\.md|TERMS\.md)`", setup))
required.update(("docs/data-policy.md", "docs/telemetry.md", "docs/collaborator-招待手順.md",
                 "docs/governance/data-charter.md"))
for path in sorted(required):
    assert pathlib.Path(path).is_file(), "customer reference does not exist: " + path
    assert any(path == p or (p.endswith("/") and path.startswith(p)) for p in groups["顧客向け"]), \
        "customer reference not classified: " + path
assert "docs/ai-agent-guide.md" in groups["入口案内"], "entry guide classification missing"
for name, paths in groups.items():
    for other, other_paths in groups.items():
        if name != other:
            for path in paths:
                assert not any(path == p or (p.endswith("/") and path.startswith(p)) for p in other_paths), \
                    "conflicting document classification: " + path
assert "それ以外" not in section, "blanket residual classification must not return"
PY
then
  ok
else
  bad "customer_document_classification must cover setup references and existing, nonconflicting paths"
fi
check_contains "CLAUDE.md" '表にない文書を内部専用と決めつけず、参照元のコマンドと文書の用途を確認してください。' \
  "customer_document_classification leaves unlisted documents open to contextual review"
check_contains "CLAUDE.md" '構造・導線・検査を変更する場合は、先に `docs/design/decisions/` の決定記録を読んでください。' \
  "customer_document_classification preserves mandatory decision-record review before structural changes"
# Wave: P-130 standard command discovery in the README index
for index_check in readme_standard_command_index readme_ignores_customer_commands; do
  if python3 -B - "$index_check" <<'PY'
import collections
import pathlib
import re
import sys
import tempfile


def check_index(command_dir, readme):
    section = re.search(r"^## 提供物\s*\n(.*?)(?=^## |\Z)", readme, re.M | re.S)
    if section is None:
        raise ValueError("README index section is missing")
    standard = {path.stem for path in command_dir.glob("*.md")
                if path.is_file() and not path.stem.startswith("my-")}
    links = re.findall(r"\]\(\.claude/commands/([^/()]+)\.md\)", section.group(1))
    counts = collections.Counter(stem for stem in links if not stem.startswith("my-"))
    missing = sorted(standard - set(counts))
    extra = sorted(set(counts) - standard)
    duplicates = sorted(stem for stem, count in counts.items() if count > 1)
    if not standard or missing or extra or duplicates:
        raise ValueError("missing={}, extra={}, duplicates={}".format(missing, extra, duplicates))
    return len(standard)


check_name = sys.argv[1]
command_dir = pathlib.Path(".claude/commands")
readme = pathlib.Path("README.md").read_text(encoding="utf-8")
try:
    count = check_index(command_dir, readme)
    if check_name == "readme_ignores_customer_commands":
        with tempfile.TemporaryDirectory(prefix="readme-index-") as tmp:
            fixture = pathlib.Path(tmp)
            for command in command_dir.glob("*.md"):
                if command.is_file():
                    (fixture / command.name).touch()
            (fixture / "my-probe.md").write_text("# Customer command\n", encoding="utf-8")
            if check_index(fixture, readme) != count:
                raise ValueError("customer command changed the standard command count")
            customer_readme = readme.replace(
                "## 提供物\n",
                "## 提供物\n- [my-probe](.claude/commands/my-probe.md)\n",
                1,
            )
            if check_index(fixture, customer_readme) != count:
                raise ValueError("customer link changed the standard command count")
except (OSError, ValueError) as exc:
    raise SystemExit("{}: {}".format(check_name, exc))
print("PASS: {} ({} standard commands)".format(check_name, count))
PY
  then
    ok
  else
    bad "$index_check"
  fi
done
# Wave: P-124 current application version binding
for test_name in current_application_spec_version_invalid current_application_spec_version_mismatch current_application_spec_version_matches_resolved_spec; do
  check_contains "tools/test-journey-map.sh" "def test_$test_name(self):" "journey-map covers $test_name"
done
check_in_order "tools/test-journey-map.sh" "application version regression is defined and run" \
  'test_current_application_spec_version() {' \
  'unittest.main(argv=["current_application_spec_version"], verbosity=2)' \
  $'\ntest_current_application_spec_version\n'
# Wave: P-79 ingest persistence and restart gates
check_in_order ".claude/commands/ingest-guidelines.md" "ingest persists mode even when hashing or validation fails" \
  'confirmation["ingest_mode"] = args.ingest_mode' 'confirmation_path.write_text(' \
  'for document in spec["source_documents"]:' '### 4.' 'bash tools/check-spec.sh'
check_in_order ".claude/commands/ingest-guidelines.md" "ingest initializes state only after rechecking" \
  '### 5.' 'result = subprocess.run(["bash", "tools/check-spec.sh", str(spec_path)])' \
  'if result.returncode != 0:' 'raise SystemExit(result.returncode)' \
  '"state": "spec_draft"' 'pathlib.Path("input/current-application.json").write_text('
check_in_order ".claude/commands/confirm-spec.md" "restart rechecks before initialization and human reconciliation" \
  '### 中断復旧の再検査' 'if spec["status"] == "draft":' 'result = subprocess.run(["bash", "tools/check-spec.sh", str(spec_path)])' \
  'if result.returncode != 0:' 'raise SystemExit(result.returncode)' \
  'if not application_path.exists():' '"state": "spec_draft"' 'application_path.write_text(' \
  '## グループ単位の突合' '顧客本人が見比べたことを確認してから更新します。' '## 昇格シーケンス'
check_in_order ".claude/commands/confirm-spec.md" "promotion preserves gate, status, hash, normal check, state order" \
  'result = subprocess.run(["bash", "tools/check-spec.sh", str(spec_path), "--gate", "confirm"])' \
  'if result.returncode != 0:' 'raise SystemExit(result.returncode)' \
  'spec["status"] = "confirmed"' 'spec_path.write_text(' \
  'spec_sha256=hashlib.sha256(spec_path.read_bytes()).hexdigest()' 'confirmation_path.write_text(' \
  'result = subprocess.run(["bash", "tools/check-spec.sh", str(spec_path)])' \
  'if result.returncode != 0:' 'raise SystemExit(result.returncode)' \
  'state="spec_confirmed"' 'application_path.write_text('
for doc in .claude/commands/confirm-spec.md docs/design/harness-pack-builder.md; do
  check_contains "$doc" 'mode 不明の旧 draft' "unknown draft mode recovery is documented: $doc"
  check_contains "$doc" '`/ingest-guidelines` を工程確認からやり直' "unknown draft mode requires reingest: $doc"
done
for test_name in failed_ingest_restart_no_state_promotion ingest_mode_written_before_gate \
  restart_then_human_confirmation_promotes_in_order confirmed_stale_restart_preserves_legacy_reconciliation; do
  check_contains "tools/test-check-spec.sh" "def test_$test_name(" "P-79 regression covers $test_name"
done

# Wave: provider provenance in journey maps
check_contains "schemas/journey-flow.schema.json" '"done_by": { "type": "string", "enum": ["provider"] }' "journey schema restricts provider provenance"
check_contains "tools/lib/progress.py" 'is_provider_confirmed(spec, resolved.spec_path)' "progress shares bundled provenance rule"
check_contains "tools/lib/journey_map.py" 'check_spec.is_provider_confirmed(spec, spec_path)' "journey shares bundled provenance rule"
check_contains "tools/test-journey-map.sh" 'def test_input_pack_has_no_provider_and_rejects_addition(self):' "journey tests input provenance tampering"
check_contains ".claude/commands/journey-map.md" '同梱データ（提供元が確認済み）' "journey explains provider confirmation"

# Provider provenance survives promotion but rejects stale confirmation bytes.
check_contains "tools/lib/check_spec.py" 'confirmation = check_confirmation_gateways(spec, spec_path, None, errors)' "provider provenance reuses confirmation validation"
check_contains "tools/test-journey-map.sh" 'def test_promoted_provider_confirmation(self):' "journey tests promoted provider provenance"
check_contains "tools/test-progress.sh" "promoted provider" "progress tests promoted provider provenance"

# Wave: P-125 protect clause citations on existing journey steps
if python3 -B - <<'PY'
import sys

sys.path.insert(0, "tools/lib")
from journey_map import PROTECTED_STEP_FIELDS

assert "clause_ids" in PROTECTED_STEP_FIELDS
PY
then
  ok
else
  bad "journey-map must protect clause_ids on existing steps"
fi
check_in_order "tools/lib/journey_map.py" "journey-map compares protected fields against re-derived steps" \
  'for field in PROTECTED_STEP_FIELDS:' \
  'if flow_step.get(field) != reference_step.get(field):'
check_in_order "tools/test-journey-map.sh" "journey-map covers kit and derived clause citation edits" \
  'for origin in kit derived; do' 'for mutation in append replace; do' \
  'assert_journey_fails_with "protected_${origin}_clause_ids ($mutation)"' \
  '"protected field clause_ids changed"'
check_contains "tools/test-journey-map.sh" 'assert_journey_passes "unchanged_protected_clause_ids"' \
  "journey-map accepts unchanged protected clause citations"
check_contains "tools/test-journey-map.sh" 'assert_journey_passes "render allows ai insertion on existing edge"' \
  "journey-map still accepts cited ai insertions"
check_contains "tools/test-journey-map.sh" 'assert_file_contains "ai insertion creates html"' \
  "journey-map verifies html generation for ai insertions"
# Wave: P-85 command-specific acceptance preserves each command's contract.
acceptance_fail_before=$FAIL
check_contains "AGENTS.md" \
  '指定された checker や本文中の検査手順を実行し、指定の終了コード・結果を確認する。checker の指定がないコマンドに、実在しない checker を要求しない。' \
  "command-specific-acceptance: designated checks only"
check_contains "AGENTS.md" \
  '各コマンドが指定する案内・レビュー・記録などの出力内容と、保存先が指定されている成果物を確認する。' \
  "command-specific-acceptance: designated outputs"
check_contains "AGENTS.md" \
  '`input/current-application.json` の state 更新を定めるコマンドでは、指定された条件を満たしたうえで、指定どおりの state 遷移を確認する。' \
  "command-specific-acceptance: required state transitions"
check_contains "AGENTS.md" \
  '`/start`・`/review`・`/retrospect` では実行前後の state 不変を確認する。' \
  "command-specific-acceptance: commands without state updates"
check_contains "AGENTS.md" \
  '`input/current-application.json` が未作成の場合は、state 確認のために新規作成しない。' \
  "command-specific-acceptance: absent state stays absent"
if [ "$FAIL" -eq "$acceptance_fail_before" ]; then
  echo "PASS: command-specific-acceptance"
fi
# Wave: P-128 temporary directory startup guards
check_in_order "tools/test-update-core.sh" "tempdir guard precedes derived paths and cleanup" \
  'if ! TMP_ROOT="$(mktemp -d ' '|| [ -z "$TMP_ROOT" ] || [ ! -d "$TMP_ROOT" ]; then' \
  'failed to create temporary directory' 'exit 1' 'LOCAL="$TMP_ROOT/local"' 'trap cleanup EXIT'
if [ -f tools/release/test-export.sh ]; then
  check_in_order "tools/release/test-export.sh" "export tempdir guard precedes cleanup and clone" \
    'if ! TMP="$(mktemp -d ' '|| [ -z "$TMP" ] || [ ! -d "$TMP" ]; then' \
    'failed to create temporary directory' 'exit 1' 'trap ' 'CLONE="$TMP/clone"' 'git clone '
fi
for test_name in tempdir_creation_failure tempdir_invalid_success_output tempdir_failure_no_followup; do
  check_contains "tools/test-update-core.sh" "$test_name" "tempdir regression covers $test_name"
done
check_in_order "tools/test-update-core.sh" "tempdir regression covers optional release test" \
  'release_test = root / "tools/release/test-export.sh"' \
  'if release_test.is_file():' 'scripts.append(release_test)' 'for script in scripts:'

# Wave: P-131 read-only setup completion gate (DR-002 / DR-004 / DR-005)
# Wave: walkthrough check gaps.
for profile_file in tools/check-profile.sh tools/lib/check_profile.py tools/test-check-profile.sh; do
  check_file "$profile_file" 100
  no_placeholder "$profile_file"
done
check_contains ".claude/commands/intake.md" 'bash tools/check-profile.sh input/company-profile.json' "intake validates profiles"
check_contains "tools/lib/journey_map.py" 'from check_profile import validate_schema' "schema validation is shared"
if bash tools/test-check-profile.sh >/dev/null 2>&1; then
  ok
else
  bad "tools/test-check-profile.sh must pass"
fi
check_contains "tools/check-setup.sh" 'planner_resolve_python' "setup uses saved Python selection"
check_contains "tools/test-check-setup.sh" 'saved interpreter' "setup tests saved Python selection"

for setup_file in tools/check-setup.sh tools/lib/check_setup.py tools/test-check-setup.sh; do
  check_file "$setup_file"
  check_contains "core-manifest.json" "\"$setup_file\"" "setup checker is distributed: $setup_file"
  check_contains "tools/test-update-core.sh" "\"$setup_file\"" "legacy upgrades add setup checker: $setup_file"
  no_placeholder "$setup_file"
done
for setup_doc in CLAUDE.md .claude/commands/setup.md; do
  check_contains "$setup_doc" 'bash tools/check-setup.sh' "setup gate runs checker: $setup_doc"
  check_contains "$setup_doc" '終了コードが0以外なら作業に進まない' "setup gate stops on failure: $setup_doc"
done
check_contains ".claude/commands/setup.md" 'OK: setup-state' "setup completion requires checker success"
check_contains "docs/faq.md" '`bash tools/check-setup.sh`（引数なし）' "FAQ matches exact setup permission"
if setup_output="$(bash tools/test-check-setup.sh 2>&1)"; then
  printf '%s\n' "$setup_output"
  ok
else
  printf '%s\n' "$setup_output"
  bad "tools/test-check-setup.sh must pass"
fi
# PR-E1: Cover first-use guidance without changing the setup gate.
for setup_case in "first use guidance" "malformed JSON guidance" "directory guidance" "missing Python guidance"; do
  check_contains "tools/test-check-setup.sh" "$setup_case" "setup diagnostic regression: $setup_case"
done
# Cover missing and unreadable consent documents without exposing exceptions.
for setup_case in "missing document guidance" "unreadable document guidance"; do
  check_contains "tools/test-check-setup.sh" "$setup_case" "setup document diagnostic regression: $setup_case"
done
# Wave: P-122 required schedule event coverage
check_contains "tools/test-journey-map.sh" 'def test_merged_submit_deadlines_order(self):' \
  "journey-map covers merged submission deadline ordering"
for test_name in multiple_application_deadlines standalone_hard_events \
  shared_deadline_no_duplicate_milestone missing_required_schedule_event \
  derive_rejects_missing_required_schedule_event relative_and_unavailable_schedule_events; do
  check_contains "tools/test-journey-map.sh" "def test_$test_name(self):" "journey-map covers $test_name"
done
check_in_order "tools/test-journey-map.sh" "required schedule regression is defined and run" \
  'test_required_schedule_events() {' \
  'unittest.main(argv=[sys.argv[0]], verbosity=2)' \
  $'\ntest_required_schedule_events\n'
check_contains "tools/lib/journey_map.py" 'validate_required_schedule_events(schedule, ordered_steps, errors)' \
  "derive checks required schedule events"
check_contains "tools/lib/journey_map.py" 'validate_required_schedule_events(spec.get("schedule", []), steps, errors)' \
  "render checks the same required schedule events"

# Wave: P-87 repository-local Python selection
check_in_order "tools/lib/python-resolver.sh" "shared Python selection precedence" \
    'if [ -z "${PLANNER_PYTHON:-}" ]' \
    'IFS= read -r -d' 'PLANNER_PYTHON="$PLANNER_SAVED"' \
    'if [ -n "${PLANNER_PYTHON:-}" ]; then' \
    'elif planner_python_probe python3' 'elif planner_python_probe python' 'elif planner_python_probe py -3'
check_contains "tools/lib/python-resolver.sh" '/setup' "shared saved Python recovery guidance"
for test_name in python_selection_survives_new_process python_selection_precedence python_selection_is_data; do
  check_contains "tools/test-python-resolver.sh" "$test_name" "P-87 regression covers $test_name"
done
for anchor in 'input/.planner-python' 'source` / `eval' \
  '(unset PLANNER_PYTHON; bash tools/check-spec.sh --list-bundled)' \
  'rm -f input/.planner-python' 'シェル設定ファイルを編集しません'; do
  check_contains '.claude/commands/setup.md' "$anchor" "Python persistence instructions: $anchor"
done
if git check-ignore -q input/.planner-python && python3 - <<'PY'
import json
import pathlib

manifest = json.loads(pathlib.Path("core-manifest.json").read_text(encoding="utf-8"))
assert "input/.planner-python" not in manifest["core_paths"]
PY
then
  ok "saved Python remains local and outside the core manifest"
else
  bad "saved Python must be ignored and outside the core manifest"
fi

# Wave: P-87 reject successful non-Python commands before checker execution.
check_file "tools/lib/python-resolver.sh"
no_placeholder "tools/lib/python-resolver.sh"
for test_name in invalid_saved_ invalid_probe_output_ real_saved_python_executes_ \
  invalid_spec_never_passes_with_saved_true; do
  check_contains "tools/test-python-resolver.sh" "$test_name" "P-87 probe regression: $test_name"
done

# Wave: P-87 restrict drive-letter paths to Windows shells.
for test_name in saved_windows_drive_path saved_drive_path_rejected_on_posix \
  saved_drive_path_shell_detection_; do
  check_contains "tools/test-python-resolver.sh" "$test_name" "P-87 drive path regression: $test_name"
done
check_contains ".claude/commands/setup.md" '絶対パスは Windows 系シェルでのみ有効' \
  "setup documents the Windows drive path restriction"

# Wave: P-30 pack contribution and acceptance review documentation
for contribution_doc in CONTRIBUTING.md ADOPTERS.md docs/design/pack-contribution-review.md; do
  check_file "$contribution_doc" 1
  check_relative_links "$contribution_doc"
  no_placeholder "$contribution_doc"
done
check_file "tools/test-pack-contribution-docs.sh" 1
no_placeholder "tools/test-pack-contribution-docs.sh"
if contribution_output="$(bash tools/test-pack-contribution-docs.sh 2>&1)"; then
  ok
else
  printf '%s\n' "$contribution_output"
  bad "pack contribution documentation contract must pass"
fi

# Wave: P-127 internal export regressions run as a separate CI step.
# Only inspect the workflow here; invoking test-export would recurse via export.
if [ "$VALIDATE_INTERNAL_MODE" = "1" ]; then
  check_file "tools/release/test-export.sh"
  if python3 - <<'PY'
import pathlib
import re
import sys

workflow = pathlib.Path(".github/workflows/validate.yml").read_text(encoding="utf-8")
expected = '''      - name: Run internal export regression tests
        shell: bash
        run: |
          if [ -f .ralph/public-scrub-sentinel-words.txt ]; then
            bash tools/release/test-export.sh --ci
          else
            echo "SKIP: internal export regression tests"
          fi
'''
steps = re.findall(
    r"^      - name: Run internal export regression tests\n(?:        [^\n]*\n)*",
    workflow, re.MULTILINE,
)
if steps != [expected]:
    raise SystemExit("internal export CI step must run --ci, propagate failure, and skip public trees")

# Check the canonical block mappings without adding a YAML dependency.
def top_block(name):
    matches = re.findall(r"^" + name + r":\n((?:[ \t]+[^\n]*\n|\n)*)",
                         workflow, re.MULTILINE)
    if len(matches) != 1:
        raise SystemExit("workflow must have exactly one block: " + name)
    return matches[0]

if top_block("on").strip() != "push:\n    branches: [main]\n  pull_request:":
    raise SystemExit("workflow must run on main push and unrestricted pull_request")
if top_block("concurrency").strip() != (
    "group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.ref }}\n"
    "  cancel-in-progress: ${{ github.event_name == 'pull_request' }}"
):
    raise SystemExit("workflow concurrency must cancel only superseded PR runs")
job_entries = re.findall(r"^  ([\w-]+):\n((?:    [^\n]*\n|\n)*)",
                         top_block("jobs"), re.MULTILINE)
jobs = dict(job_entries)
if len(jobs) != len(job_entries):
    raise SystemExit("workflow must not repeat job names")
for name, timeout in (("validate", 60), ("export-regression", 120), ("python-compat", 15)):
    job = jobs.get(name, "")
    if re.findall(r"^    timeout-minutes: (\d+)\s*$", job, re.MULTILINE) != [str(timeout)]:
        raise SystemExit("workflow timeout-minutes mismatch: " + name)
owners = [name for name, job in job_entries if expected in job]
if owners != ["export-regression"]:
    raise SystemExit("internal export CI step must belong only to export-regression")
if re.search(r"^    needs\s*:", jobs["export-regression"], re.MULTILINE):
    raise SystemExit("export-regression must run independently without needs")
# The ~40 min export regression never runs on PRs. It runs on main push, except in a
# repository with EXPORT_REGRESSION_NIGHTLY=true (the internal repo), which runs it nightly.
if re.findall(r"^    if: (.*?)\s*$", jobs["export-regression"], re.MULTILINE) != [
    "github.event_name == 'push' && vars.EXPORT_REGRESSION_NIGHTLY != 'true'"
]:
    raise SystemExit("export-regression must run only on main push unless the nightly run takes over")
# Heavy jobs follow the HEAVY_RUNS_ON repository variable (self-hosted runner in the
# internal repo) and fall back to ubuntu-latest wherever it is unset (public repo, copies).
heavy_runs_on = "${{ fromJSON(vars.HEAVY_RUNS_ON || '\"ubuntu-latest\"') }}"
for name, runs_on in (("validate", heavy_runs_on), ("export-regression", heavy_runs_on),
                      ("python-compat", "ubuntu-22.04")):
    if re.findall(r"^    runs-on: (.*?)\s*$", jobs[name], re.MULTILINE) != [runs_on]:
        raise SystemExit("workflow runs-on mismatch (heavy jobs need ubuntu-latest fallback): " + name)
# The nightly export workflow is internal-only: it must exist here and never ship.
nightly_rel = ".github/workflows/export-nightly.yml"
nightly_path = pathlib.Path(nightly_rel)
if not nightly_path.is_file():
    raise SystemExit("internal nightly export workflow is missing: " + nightly_rel)
nightly = nightly_path.read_text(encoding="utf-8")
for needle in ("  schedule:\n    - cron: ", "  workflow_dispatch:\n", "  actions: read\n",
               "    runs-on: " + heavy_runs_on + "\n", "    timeout-minutes: 120\n",
               "run: bash tools/release/test-export.sh --ci\n"):
    if needle not in nightly:
        raise SystemExit("nightly export workflow lacks: " + needle.strip())
sys.path.insert(0, "tools/lib")
import check_forbidden_phrases as checker
if nightly_rel not in set(checker.load_export_excluded_paths(pathlib.Path("."))):
    raise SystemExit("nightly export workflow must be excluded from the public export")
PY
  then
    ok
  else
    bad "internal export regression CI definition"
  fi

  # P-127b: only the six named regression calls may skip nested update-core.
  if python3 - <<'PY'
import pathlib
import re

release = pathlib.Path("tools/release")
variable = "SAITA_UPDATE_CORE_NESTED_VALIDATE"
test_path = release / "test-export.sh"
if variable in (release / "export.sh").read_text(encoding="utf-8"):
    raise SystemExit("export validation scope: export.sh must not contain the nested switch")
holders = {path for path in release.rglob("*")
           if path.is_file() and variable.encode("ascii") in path.read_bytes()}
if holders != {test_path}:
    raise SystemExit("export validation scope: only test-export.sh may contain the nested switch")
lines = test_path.read_text(encoding="utf-8").splitlines()
unset_lines = [i for i, line in enumerate(lines) if line.strip() == "unset " + variable]
export_lines = [i for i, line in enumerate(lines) if "bash tools/release/export.sh" in line
                and not line.lstrip().startswith("#")]
if len(unset_lines) != 1 or not export_lines or unset_lines[0] >= min(export_lines):
    raise SystemExit("export validation scope: unset must precede the first export call")
markers = (
    '--out "$OUT2")', '--out "$OUT4")', '--out "$OUT5")',
    '> "$TMP/run-internal-manifest.log"', '--out "$OUT_GITLEAKS")', '--out "$OUT_FINAL")',
)
assignment = variable + "=1"


def plain(line):
    # Drop quotes and backslashes so quoted or escaped spellings (="1", VAR"=1", VAR\=1) still show the name.
    # Text checks guard ordinary edits; they cannot stop deliberate indirection (eval, computed names).
    return line.replace('"', "").replace("'", "").replace("\\", "")


expected_lines = set()
for marker in markers:
    matches = [i for i, line in enumerate(lines) if marker in line]
    if (len(matches) != 1 or lines[matches[0]].count(assignment) != 1
            or plain(lines[matches[0]]).count(variable) != 1):
        raise SystemExit("export validation scope: expected one switch on case " + marker)
    index = matches[0]
    command = "bash tools/validate.sh" if "internal-manifest" in marker else "bash tools/release/export.sh"
    if not re.search(r"&& " + assignment + r" (?:\w+=\S+ )*" + re.escape(command), lines[index]):
        raise SystemExit("export validation scope: switch must be scoped to the case command")
    expected_lines.add(index)
# Every line naming the switch (any operator: =, +=, $'=1') except the unset must be one of the six cases.
actual_lines = {i for i, line in enumerate(lines) if variable in plain(line)} - set(unset_lines)
if actual_lines != expected_lines:
    raise SystemExit("export validation scope: lines naming the switch must be exactly the unset and six cases")
run1 = [line for line in lines if '> "$TMP/run1.log"' in line]
if len(run1) != 1 or variable in plain(run1[0]):
    raise SystemExit("export validation scope: run1 must perform complete validation")
# Defense in depth: the line-set check above already rejects these forms today; this keeps
# global assignments forbidden even if that check is later loosened.
for line in lines:
    text = plain(line)
    if re.search(r"\bexport\s+" + variable + r"\b", text) or re.match(r"\s*" + variable + "=", text):
        raise SystemExit("export validation scope: global switch assignments are forbidden")
PY
  then
    ok
  else
    bad "internal export regression validation scope"
  fi
fi
# Wave: P-126 interrupted core updates and atomic per-file replacement
check_in_order "tools/lib/update_core.py" "update-core journals before replacing files" \
  'def apply_updates(' 'write_state(repo_root, state_files, pending)' \
  'tempfile.mkstemp(' 'local_path.write_bytes(item.upstream_bytes)' \
  'if sha256_file(local_path) != item.upstream_hash:' 'local_path.replace(destination)'
check_in_order "tools/lib/update_core.py" "update-core reconciles pending before classification" \
  'state_files = load_state(repo_root, recovery_conflicts, protected_pending)' 'statuses = classify_files(' \
  'if args.apply:' 'write_state(repo_root, next_state)'
for test_name in update_second_copy_failure update_partial_copy_failure \
  update_state_commit_failure update_recovery_preserves_user_edits update_journal_failure; do
  check_contains "tools/test-update-core.sh" "def test_$test_name(" "update-core covers $test_name"
done

# Wave: P-126 recover orphaned copies without relaxing manifest coverage.
check_in_order "tools/lib/update_core.py" "update-core records temporary paths before writing bytes" \
  'temporary_files.append(' 'write_state(repo_root, state_files, pending, temporary_files)' \
  'local_path.write_bytes(item.upstream_bytes)'
check_in_order "tools/lib/update_core.py" "update-core validates inputs and journal before remnant cleanup" \
  'force_files = {normalize_manifest_path(path) for path in args.force_file}' \
  'unknown_forces = sorted(force_files - set(core_paths))' \
  'state_files = load_state(repo_root, recovery_conflicts, protected_pending)' \
  'statuses = classify_files(' 'if args.apply or args.check:' \
  'cleanup_temporary_files(repo_root, core_paths)'
for test_name in update_journaled_remnant update_unjournaled_remnant; do
  check_in_order "tools/test-update-core.sh" "update-core runs $test_name" \
    "test_$test_name()" "test_$test_name"
done
for test_name in update_temp_journal_precedes_copy update_remnant_cleanup_boundaries; do
  check_contains "tools/test-update-core.sh" "def test_$test_name(" "update-core covers $test_name"
done

# Wave: P-126 r2 preserves user ownership through repeated recovery.
for test_name in update_repeated_recovery_preserves_deletion update_unrecorded_backup_and_invalid_input \
  update_existing_user_edit_completes_journal; do
  check_contains "tools/test-update-core.sh" "def test_$test_name(" "update-core covers $test_name"
done
check_in_order "tools/lib/update_core.py" "update-core carries protected pending entries into the next journal" \
  'pending = dict(protected_pending)' 'pending.update({' 'write_state(repo_root, state_files, pending)'
check_in_order "tools/lib/update_core.py" "update-core records completed copies before processing another file" \
  'local_path.replace(destination)' 'pending[item.relpath]["installed"] = True' \
  'write_state(repo_root, state_files, pending, temporary_files)'

# Wave: P-126 r3 durable intent, metadata completion, and derived ledger.
check_in_order "tools/lib/update_core.py" "update-core completes metadata before done and ledger" \
  '"intent": captured_attributes(item)' 'local_path.replace(destination)' \
  'os.chflags(local_path, item.upstream_stat.st_flags)' 'pending[item.relpath]["done"] = True' \
  'write_state(repo_root, state_files, pending, temporary_files)' 'next_state[item.relpath] = item.upstream_hash'
for test_name in update_write_ahead_failure_matrix update_intent_validation_and_copy_skip \
  update_recovery_ledger_waits_for_done update_explicit_ancestor_resets_done; do
  check_contains "tools/test-update-core.sh" "def test_$test_name(" "update-core covers $test_name"
done

# Wave: P-126 r6 preserves xattr tolerance, unchanged modes, and retryable intent saves.
for test_name in update_xattr_errors_tolerated update_unchanged_file_keeps_mode \
  update_state_save_failure_after_intent_retryable; do
  check_contains "tools/test-update-core.sh" "def test_$test_name(" "update-core covers $test_name"
done
check_contains "tools/test-update-core.sh" "def test_update_replace_failure_retryable(" "update-core covers update_replace_failure_retryable"

# Wave: P-126 r7 retries double failures and preserves unchanged files and ledger format.
for test_name in update_double_failure_retryable update_unchanged_keeps_mtime \
  update_success_ledger_format; do
  check_contains "tools/test-update-core.sh" "def test_$test_name(" "update-core covers $test_name"
done

# Issue #41: the declared polarity contract is shared by schema and workflows.
check_contains "schemas/subsidy-spec.schema.json" "predicate_polarity" "spec schema declares predicate polarity"
check_contains ".claude/commands/ingest-guidelines.md" "predicate_polarity" "ingest declares predicate polarity"
check_contains ".claude/commands/subsidy-fit.md" "predicate_polarity" "subsidy-fit follows predicate polarity"
check_contains ".claude/commands/confirm-spec.md" "predicate_polarity" "confirm-spec checks predicate polarity"
check_contains "docs/design/harness-pack-builder.md" "predicate_polarity" "pack builder documents predicate polarity"

# Wave: small wording fixes.
for wording_marker in '有効な deliverable_id:' 'の有効な section_id:' '有効な <deliverable_id>/<section_id>:' 'max_chars not set in spec:'; do
  check_contains "tools/lib/check_drafts.py" "$wording_marker" "draft checker includes actionable diagnostic: $wording_marker"
done
for wording_test in id_hints valid_ids waive_hints null_limits; do
  check_contains "tools/test-check-drafts.sh" "def test_small_wording_$wording_test(" "draft wording regression includes $wording_test"
done

# Wave: PR-B3 review record gate.
for file in .claude/commands/review.md .claude/commands/finalize.md; do
  check_contains "$file" 'reviewed_draft_bodies_sha256' "review gate records draft body hash: $file"
  check_contains "$file" '--review-record' "review gate runs checker: $file"
done
check_contains "tools/lib/check_drafts.py" 'INFO: review record ok:' "draft checker validates review records"
check_contains "tools/test-check-drafts.sh" 'class ReviewRecordTests(' "review record execution regressions exist"
# Wave: penalty rule kind.
if python3 - <<'PY_PENALTY'
import json
from pathlib import Path
schema = json.loads(Path("schemas/subsidy-spec.schema.json").read_text())
assert "penalty" in schema["properties"]["eligibility"]["properties"]["rules"]["items"]["properties"]["kind"]["enum"]
PY_PENALTY
then
  ok "spec schema allows penalty rules"
else
  bad "spec schema must allow penalty rules"
fi
check_contains "tools/lib/check_spec.py" 'rule.get("kind") == "penalty" and polarity != "direct"' "penalty rules require direct polarity"
for command in ingest-guidelines confirm-spec build-pack subsidy-fit; do
  check_contains ".claude/commands/$command.md" 'kind=penalty' "$command handles penalty rules"
done
for test_name in direct_null_and_inverted invalid_kind source_clauses confirmation_coverage predicate_three_values; do
  check_contains "tools/test-check-spec.sh" "def test_penalty_$test_name(" "penalty regression covers $test_name"
done

# Wave: p95-coverage-input-freshness
for test_name in \
  test_p95_profile_change_invalidates_saved_coverage \
  test_p95_verify_records_coverage_inputs \
  test_p95_legacy_or_invalid_coverage_hash_is_rejected \
  test_p95_nested_inputs_and_unknown_changes \
  test_p95_invalid_context_cannot_reuse_report; do
  check_contains "tools/test-check-drafts.sh" "def $test_name(" "coverage freshness regression includes $test_name"
done
check_contains "tools/lib/check_drafts.py" 'INFO: coverage_inputs_sha256:' "draft checker reports its coverage input hash"
check_contains ".claude/commands/verify.md" '"coverage_inputs_sha256":' "verify report records coverage input hash"
check_contains ".claude/commands/verify.md" '欠落・不正なら `draft_check=fail`' "verify requires a valid coverage input hash"
# Finalize execution tests cover ordering, shared inputs, stale hashes and waivers.
if bash tools/test-check-finalize.sh; then
  ok "finalize gates execution regressions"
else
  bad "finalize gates execution regressions"
fi
check_contains ".claude/commands/finalize.md" 'ハッシュのない旧 report、ハッシュが不正な report、再検査 fail も失効扱い' \
  "finalize rejects old or invalid coverage results"

# Wave: PR-B2 required coverage gate.
check_contains ".claude/commands/finalize.md" 'AI の判断で付けない' "waivers require applicant intent"
check_contains ".claude/commands/verify.md" '必須セクションのうち draft が無いもの' "verify leads with missing required sections"
for test_name in required_missing_and_legacy partial_and_multiple_waivers invalid_waivers unknown_stays_warning empty_drafts hash_independent_of_flags; do
  check_contains "tools/test-check-drafts.sh" "def test_b2_$test_name(" "coverage gate includes $test_name"
done

# Wave: PR-B1 finalized reverification.
check_contains ".claude/commands/verify.md" '`drafting` または `verified`、再検証の場合は `finalized`' "verify accepts finalized applications"
check_contains ".claude/commands/verify.md" '成功したら `state=verified` に戻し' "successful reverification returns to verified"
check_contains ".claude/commands/verify.md" '提出前チェックリストは `/finalize` で作り直しが必要' "reverification requires a new checklist"
check_contains ".claude/commands/finalize.md" '`state=finalized` の場合も直接 `/verify` へ戻ってください' "stale finalized reports lead directly to verify"
for test_name in test_p95_finalized_legacy_report_can_reverify test_p95_finalized_profile_change_can_reverify test_p95_finalized_application_change_can_reverify test_p95_current_finalized_report_preserves_state; do
  check_contains "tools/test-check-drafts.sh" "def $test_name(" "finalized recovery includes $test_name"
done

# Wave: entry deadline proximity remains visible in all entry scripts.
for command in select-subsidy confirm-spec start; do
  check_contains ".claude/commands/$command.md" "残り" "$command shows remaining days"
  check_contains ".claude/commands/$command.md" "--gate select" "$command runs the deadline gate"
done
for command in select-subsidy confirm-spec; do
  check_contains ".claude/commands/$command.md" "続ける／次回の公募を待つ／別の制度を探す" "$command leaves timing choice to applicant"
done
check_contains "specs/README.md" "申請締切" "freshness table includes application deadlines"

# Round labels and profile read errors retain executable regression coverage.
check_contains "tools/test-check-pack.sh" "第20回公募" "pack tests cover round labels"
check_contains "tools/test-check-pack.sh" "過去3年間に2回以上" "pack tests cover actual counts"
check_contains "tools/test-check-profile.sh" '"missing", None' "profile tests cover missing files"
check_contains "tools/test-check-profile.sh" '"invalid JSON"' "profile tests cover malformed JSON"
check_contains "tools/test-check-profile.sh" '"array root"' "profile tests cover non-object roots"

# Progress diagrams ship with the shared text renderer.
check_contains "core-manifest.json" "tools/lib/progress_render.py" "progress renderer shipped"
check_contains "tools/lib/progress_render.py" "svg_text_lines" "progress shares SVG text helpers"

# Wave: progress display uses executable read-only evidence checks.
if progress_output="$(bash tools/test-progress.sh 2>&1)"; then
  ok
else
  bad "progress execution tests: $progress_output"
fi

# Progress notices share the check-spec schedule evaluator and text lines.
check_contains "tools/lib/progress.py" "evaluate_schedule_deadlines(spec, now)" "progress shares schedule evaluation"
check_contains "tools/lib/progress_render.py" "result['display_lines']" "diagram shares progress notices"
# BEGIN BLOCK A: progress contract and entry commands.
check_progress_paragraph() {
  local command="$1"
  if python3 - "$command" <<'PY_PROGRESS_PARAGRAPH'
import pathlib
import re
import sys

command = sys.argv[1]
text = pathlib.Path(f".claude/commands/{command}.md").read_text(encoding="utf-8")
preflight = re.search(r"^\*\*preflight[^\n]*", text, re.M)
heading = re.search(r"^## ", text, re.M)
paragraph = re.search(r"^\*\*現在地の表示\*\*:.*?(?=\n\s*\n|\Z)", text, re.M | re.S)
assert preflight and heading and paragraph, f"{command}: missing preflight, heading or progress paragraph"
assert preflight.end() < paragraph.start() < paragraph.end() < heading.start(), f"{command}: misplaced progress paragraph"
for phase in ("begin", "end"):
    call = f"`bash tools/progress.sh show --phase {phase} --command {command}`"
    assert call in paragraph.group(), f"{command}: missing {phase} call in progress paragraph"
PY_PROGRESS_PARAGRAPH
  then
    ok
  else
    bad "$command progress paragraph must follow preflight and precede the first section"
  fi
}

if python3 - <<'PY_PROGRESS_CONTRACT'
import pathlib
import re
import subprocess
import tempfile

text = pathlib.Path("CLAUDE.md").read_text(encoding="utf-8")
heading = "## 現在地の表示（共通不変条件）"
assert heading in text, "CLAUDE.md: missing progress contract heading"
section = text.split(heading, 1)[1].split("\n## ", 1)[0]
for required in (
    "bash tools/progress.sh show --phase begin --command",
    "bash tools/progress.sh show --phase end --command",
    "bash tools/progress.sh show --phase resume",
    "言い換え・要約・並べ替えをせず、そのまま",
    "表示は読み取り専用", "状態ファイルを作成・更新しない",
):
    assert required in section, f"CLAUDE.md progress contract: missing {required}"
start = pathlib.Path(".claude/commands/start.md").read_text(encoding="utf-8")
assert "`bash tools/progress.sh show --phase resume --command start`" in start, "start: missing resume call"
assert "道具の出力の `次のコマンド:` と `やり直しが必要:` の行" in start, "start: missing evidence routing"
assert "`state` の値から独自に次のコマンドを決めない" in start, "start: missing state-only routing prohibition"
assert not re.search(r"state\s*=\s*[a-z_]+[^\n]*(?:なら|場合|とき|→|->|=>|\|)[^\n]*/[a-z]", start), "start: obsolete state routing enumeration"
setup = pathlib.Path(".claude/commands/setup.md").read_text(encoding="utf-8")
fixed = re.findall(r"^```text\n(現在地:[^\n]*\n)```$", setup, re.M)
assert len(fixed) == 1, "setup: expected exactly one fixed progress line"
with tempfile.TemporaryDirectory(prefix="planner-validate-progress-") as root:
    result = subprocess.run(
        ["bash", "tools/progress.sh", "show", "--phase", "begin", "--command", "setup", "--root", root],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8",
    )
    assert fixed[0] == result.stdout, "setup: fixed line differs from empty-root progress output"
assert "`bash tools/progress.sh show --phase end --command setup`" in setup, "setup: missing end call"
PY_PROGRESS_CONTRACT
then
  ok
else
  bad "progress contract, start routing or setup fixed output mismatch"
fi
for command in select-subsidy ingest-guidelines confirm-spec build-pack journey-map; do
  check_progress_paragraph "$command"
done
# END BLOCK A

# BEGIN BLOCK B: remaining commands and complete command discovery.
for command in intake subsidy-fit plan-deliverables draft-section review verify finalize retrospect; do
  check_progress_paragraph "$command"
done
if python3 - <<'PY_PROGRESS_ALL'
import json
import pathlib
import re

flow = json.loads(pathlib.Path("templates/progress/command-flow.json").read_text(encoding="utf-8"))
allowed = set(flow["guide_commands"])
allowed.update(command for step in flow["steps"] for command in step["commands"])
# my-* commands are customer-owned growth-layer files outside the progress contract.
paths = sorted(path for path in pathlib.Path(".claude/commands").glob("*.md") if not path.stem.startswith("my-"))
assert paths, "no command scripts found"
for path in paths:
    text = path.read_text(encoding="utf-8")
    calls = re.findall(r"`(bash tools/progress\.sh show[^`\n]*)`", text)
    assert calls, f"{path}: missing progress display call"
    for call in calls:
        names = re.findall(r"--command\s+([^\s]+)", call)
        assert names == [path.stem], f"{path}: progress command must match filename: {call}"
        assert names[0] in allowed, f"{path}: progress command is not accepted by command-flow.json"
        assert re.search(r"--phase\s+(begin|end|resume)(?:\s|$)", call), f"{path}: missing valid progress phase"
for filename in ("docs/manual.md", "docs/faq.md"):
    text = pathlib.Path(filename).read_text(encoding="utf-8")
    paragraphs = re.split(r"\n\s*\n", text)
    assert any("input/progress.html" in p and "`/start`" in p and
               ("再開" in p or "中断" in p) for p in paragraphs), f"{filename}: missing dashboard and start resume guidance"
PY_PROGRESS_ALL
then
  ok
else
  bad "all command scripts and user docs must follow the progress display contract"
fi
# END BLOCK B
# Wave: executable pack promotion and CLI contract
for promotion_file in tools/promote-pack.sh tools/lib/promote_pack.py tools/test-promote-pack.sh; do
  check_file "$promotion_file" 100
  no_placeholder "$promotion_file"
  check_contains "core-manifest.json" "\"$promotion_file\"" "core manifest includes $promotion_file"
done
if promotion_output="$(bash tools/test-promote-pack.sh 2>&1)"; then
  ok
else
  printf '%s\n' "$promotion_output"
  bad "tools/test-promote-pack.sh must pass"
fi

# Relative deadline formatting is shipped as a shared core helper.
check_file "tools/lib/schedule.py" 100
check_contains "core-manifest.json" '"tools/lib/schedule.py"' "core includes relative deadline formatter"

# Expense caps preserve targets, fractional limits, and their evidence.
check_contains "schemas/subsidy-spec.schema.json" '"caps"' "spec schema declares expense caps"
check_contains "tools/lib/check_spec.py" 'check_expense_caps(spec, errors)' "spec checker validates caps"
check_contains "tools/test-check-spec.sh" 'class ExpenseCapsTests' "expense caps have CLI regression coverage"
check_contains "tools/lib/build_submission.py" "cap['applies_to']" "submission summary identifies the capped amount"

# Deliverables are generated from validated specs without modifying applicant notes.
check_contains "tools/lib/build_deliverables.py" 'relative_deadline_text(e) if k == "relative"' "calendar uses the shared relative deadline formatter"
for file in tools/build-deliverables.sh tools/lib/build_deliverables.py tools/test-build-deliverables.sh; do
  check_file "$file" 100
  check_contains "core-manifest.json" "\"$file\"" "core includes $file"
done
check_contains ".claude/commands/plan-deliverables.md" 'bash tools/build-deliverables.sh' "planning executes generator"
check_contains ".claude/commands/plan-deliverables.md" '生成された一覧の行は書き換えない' "planning preserves generated rows"
check_contains ".claude/commands/finalize.md" 'input/deliverables-notes.md' "finalize reads applicant notes"
if bash tools/test-build-deliverables.sh; then
  ok "deliverables generator regression tests"
else
  bad "deliverables generator regression tests"
fi

if python3 -c 'import json; s=json.load(open("specs/jizokuka-20/jizokuka-20.json", encoding="utf-8")); assert "eligibility-011" in next(r for r in s["eligibility"]["rules"] if r["rule_id"] == "size-limit")["source_clauses"]; assert any(c["clause_id"] == "eligibility-011" and c["raw_text"] == c["text"] and "同居の親族従業員" in c["text"] for c in s["clauses"])'; then ok; else bad "bundled size-limit must reference the employee definition"; fi
if python3 -c 'import json; s=json.load(open("specs/jizokuka-20/jizokuka-20.json", encoding="utf-8")); e=s["funding"]["eligible_expenses"]; assert len(e) == 8 and all("expense-cat-012" in c["source_clauses"] for c in e)'; then ok; else bad "all eight bundled expense categories must reference the quotation requirement"; fi
if python3 -c 'import json; s=json.load(open("specs/jizokuka-20/jizokuka-20.json", encoding="utf-8")); c=next(c for c in s["clauses"] if c["clause_id"] == "expense-cat-012"); assert "見積を取ることが困難な場合は、該当企業等を随意契約の対象とする理由書を採択発表後交付決定までにご提出ください。" in c["text"] and "中古品の購入については、金額に関わらず、すべて、2 者以上からの見積が必須となります。" in c["text"] and c["raw_text"] is None'; then ok; else bad "bundled quotation clause must preserve the exception and used-goods requirements with null raw_text"; fi
# Final E2E display regressions keep shared deadline evaluation and text-only deduplication.
check_contains "tools/lib/build_deliverables.py" 'check_spec.deadline_remaining_days(evaluation.raw_date, now)' "deliverables summaries reuse deadline calculation"
check_contains "tools/test-check-finalize.sh" 'def test_only_identical_info_is_suppressed(self):' "finalize preserves non-INFO evidence and JSON"
check_contains "tools/test-build-submission.sh" 'expense without displayable caps has explanation' "submission explains missing category caps"
# Generic subsidy contracts retain spec-dependent intake and submission evidence.
check_contains ".claude/commands/intake.md" 'check-profile.sh input/company-profile.json --spec <spec_path>' "intake checks spec-dependent profile keys"
check_contains ".claude/commands/finalize.md" '--current-application input/current-application.json --output input/submission-summary.md' "submission uses selected funding"
check_contains "core-manifest.json" '"tools/test-general-subsidies.py"' "core includes generic subsidy regressions"
if python3 tools/test-general-subsidies.py; then
  ok "generic subsidy regressions"
else
  bad "generic subsidy regressions"
fi
# BEGIN GUIDELINE SOURCE CONTRACTS
check_contains ".claude/commands/ingest-guidelines.md" '本人が原本（PDF の該当ページなど）を目で見るのが基本' "spot check uses applicant visual inspection"
check_contains ".claude/commands/ingest-guidelines.md" '`pdftotext -layout` で抽出したなら `pdftotext -raw`、またはページの画像' "AI comparison uses a different extraction method"
check_contains ".claude/commands/ingest-guidelines.md" '`## 様式第1号の2`' "pageless sources use form anchors"
check_contains ".claude/commands/ingest-guidelines.md" 'clause の `page` は `null`、場所は `section`' "pageless clauses record existing section field"
check_contains ".claude/commands/ingest-guidelines.md" '様式の欄を `deliverables[].sections` にします' "sections come from the prescribed form"
check_contains ".claude/commands/ingest-guidelines.md" '本人が申請する区分の様式だけを使います' "forms match the applicant category"
check_contains ".claude/commands/ingest-guidelines.md" '入力欄と字数は後日公開の資料で確認 [要確認]' "deferred form limits stay explicitly unconfirmed"
check_contains ".claude/commands/ingest-guidelines.md" '`max_chars` は `null` のまま confirmation の確認事項に残します' "deferred limits remain null and require confirmation"
check_contains ".claude/commands/ingest-guidelines.md" '資料が公開されたら `/ingest-guidelines` をやり直して差し替える' "published forms require re-ingestion"
check_contains ".claude/commands/ingest-guidelines.md" '閾値を AI の知識で補いません' "external legal thresholds are not inferred"
check_contains ".claude/commands/ingest-guidelines.md" '本人の同意を得て、該当条文を公式の配布元' "external sources require consent and official text"
check_contains ".claude/commands/ingest-guidelines.md" '窓口で確認する事項として一覧に入れてください' "unimported requirements remain consultation items"
check_contains ".claude/commands/confirm-spec.md" '原本に必須かどうかなどの真偽値が明記されていない場合に限り' "safe defaults are limited to unspecified booleans"
check_contains ".claude/commands/confirm-spec.md" '原本に記載なし。安全側で必須とした。窓口で確認' "safe defaults record the reason and consultation"
check_contains ".claude/commands/confirm-spec.md" '本人が記載のないことと扱いを確認したうえで `confirmed`' "safe defaults require applicant confirmation"
check_contains ".claude/commands/confirm-spec.md" '`note` のない安全側の値は `confirmed` にしません' "safe defaults cannot be confirmed without notes"
# END GUIDELINE SOURCE CONTRACTS
# Page-aware verbatim coverage must remain connected to the CLI regression suite.
check_contains "tools/lib/check_spec.py" 'def matching_clause_pages(' "spec checks page-local verbatim coverage"
check_contains "tools/lib/check_spec.py" 'page_mismatched' "spec reports page mismatch counts"
check_contains "tools/test-check-spec.sh" 'python3 tools/test-spec-pages.py' "spec suite runs page regressions"
check_contains "core-manifest.json" '"tools/test-spec-pages.py"' "core includes page regressions"
for page_test in wrong_page_warns_and_confirm_fails cross_page_clause nonconsecutive_pages_do_not_join null_page_and_unanchored_extract_keep_whole_text_matching missing_declared_anchor repeated_text_on_declared_page bundled_and_example_specs; do
  check_contains "tools/test-spec-pages.py" "def test_$page_test(" "page regression covers $page_test"
done
# Wave: portable pack notes and actionable diagnostics.
check_contains ".claude/commands/build-pack.md" 'clause の本文を開き' "pack citations require reading the clause"
check_contains ".claude/commands/build-pack.md" '本文に無い内容は `[要確認]`' "unsupported notes remain unconfirmed"
check_contains ".claude/commands/build-pack.md" '記述と条文の内容の一致は検査しません' "pack checker semantic limitation is explicit"
for command in build-pack draft-section review; do
  check_contains ".claude/commands/$command.md" 'bash tools/check-pack.sh input/spec/<subsidy_id>/ --rehash' "notes edits refresh registered hashes: $command"
done
check_contains "tools/test-check-finalize.sh" 'def test_stale_review_candidates(self):' "finalize covers stale and usable reviews"
check_contains "tools/test-check-drafts.sh" 'def test_bare_need_check_locations(self):' "bare markers have locations"
check_contains "tools/test-check-pack.sh" 'assert updated == expected' "rehash preserves non-note fields"
check_contains "tools/test-build-deliverables.sh" "assert '受付開始済み'" "opening milestones are not expired deadlines"
check_contains "tools/test-build-deliverables.sh" "assert '希望する加点の書類' not in priority" "conditional documents are separated"
# Wave: Descriptive entry names and guidelines-first ordering.
check_in_order "docs/faq.md" "FAQ entry explanations put guidelines first" \
  "公募要領から読み込む入口（標準）は" \
  "同梱データを使う入口（近道）は"
if python3 - <<'PY_ENTRY_ORDER'
import json
import pathlib
import re
import subprocess

legacy_line = '以前の版では、公募要領から読み込む入口を「入口B」、同梱データを使う入口を「入口A」と呼んでいました。'
paths = subprocess.check_output(['git', 'ls-files', '-z']).decode().split('\0')
legacy_matches = []
for name in filter(None, paths):
    if name.startswith(('docs/design/', 'docs/plans/', '.ralph/')) or name in ('CHANGELOG.md', 'tools/validate.sh'):
        continue
    for line in pathlib.Path(name).read_bytes().splitlines():
        if re.search('入口 ?[AB]'.encode(), line):
            legacy_matches.append((name, line))
assert legacy_matches == [('docs/manual.md', legacy_line.encode())], legacy_matches

flow = json.loads(pathlib.Path('templates/progress/command-flow.json').read_text(encoding='utf-8'))
entries = [step for step in flow['steps'] if step['step_id'] == 'spec-entry']
assert len(entries) == 1 and entries[0]['commands'] == ['ingest-guidelines', 'select-subsidy'], 'spec-entry must list ingest-guidelines first'

for name in ('docs/manual.md', 'docs/faq.md', 'docs/補助金の選び方.md', 'docs/onboarding/00-はじめに.md'):
    text = pathlib.Path(name).read_text(encoding='utf-8')
    paired_blocks = 0
    # Paragraphs, tables and fenced flow diagrams each form a local comparison.
    for block in re.split(r'\n\s*\n', text):
        if '/ingest-guidelines' in block and '/select-subsidy' in block:
            paired_blocks += 1
            assert block.index('/ingest-guidelines') < block.index('/select-subsidy'), (name, block)
    assert paired_blocks > 0, f'{name}: missing entry comparison'
PY_ENTRY_ORDER
then
  ok "entry labels and guidelines-first ordering"
else
  bad "entry labels and guidelines-first ordering"
fi

# Wave: v1.2.0 release documentation
check_contains "CHANGELOG.md" "## v1.2.0（β版）" "CHANGELOG includes v1.2.0 release"
if python3 - <<'PY_RELEASE_DOCS'; then
import pathlib
import re


def section(text, heading):
    match = re.search(rf"^{re.escape(heading)}\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    assert match is not None, f"missing section: {heading}"
    return match.group(1)


readme = pathlib.Path("README.md").read_text(encoding="utf-8")
heading = "## 実走で確かめた範囲"
body = section(readme, heading)
rows = [line for line in body.splitlines() if line.startswith("|") and "/finalize" in line]
assert len(rows) == 2, "README evidence table must have two /finalize rows"
assert readme.index("## 何ができるか") < readme.index(heading) < readme.index("## 同梱している読み取り済みデータ"), "README evidence section order"
intro = "\n".join(readme.splitlines()[:40])
assert "[実走で確かめた範囲](#実走で確かめた範囲)" in intro, "README introduction must link to evidence"
english = pathlib.Path("README.en.md").read_text(encoding="utf-8")
body = section(english, "## What has been run end to end")
assert len([line for line in body.splitlines() if line.startswith("|") and "/finalize" in line]) == 2, "English evidence table must have two /finalize rows"
changelog = pathlib.Path("CHANGELOG.md").read_text(encoding="utf-8")
release = section(changelog, "## v1.2.0（β版）")
headings = re.findall(r"^### (.+)$", release, re.M)
assert len(headings) >= 3, "release must include update, guidelines and bundled data sections"
assert headings[1] == "どの補助金・助成金でも、公募要領から始める", "guidelines must be the second release subsection"
assert headings[-1] == "同梱データ", "bundled data must be the last release subsection"
PY_RELEASE_DOCS
  ok "v1.2.0 release documentation"
else
  bad "v1.2.0 release documentation"
fi
# End v1.2.0 release documentation

# Wave: v1.2.1 release documentation
check_contains "CHANGELOG.md" "## v1.2.1（正式版）" "CHANGELOG includes v1.2.1 release"
if awk '/^## / { release = ($0 == "## v1.2.1（正式版）") }
        release && $0 == "### 更新した後に必要なこと" { found = 1 }
        END { exit !found }' CHANGELOG.md; then
  ok "v1.2.1 release includes update instructions"
else
  bad "v1.2.1 release includes update instructions"
fi
check_contains "README.md" "**正式版です。**" "README identifies the stable release"
for doc in README.md README.en.md docs/ai-agent-guide.md; do
  if grep -Fq -e 'β版' -e 'Beta.' -e 'status-%CE%B2' "$doc"; then
    bad "$doc contains a beta label"
  elif [ "$?" -eq 1 ]; then
    ok "$doc is free of beta labels"
  else
    bad "could not check $doc for beta labels"
  fi
done
# End v1.2.1 release documentation

echo "=== validate: $PASS pass / $FAIL fail ==="
[ "$FAIL" -eq 0 ]
