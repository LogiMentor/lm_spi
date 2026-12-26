# Contributing

Contributions must keep the public interface, implementation, verification,
constraints, and README contract aligned.

## Workflow

1. Start from an up-to-date branch and keep each change focused.
2. Update the documented behavior whenever the public contract or integration
   requirements change.
3. Implement the smallest coherent change that satisfies that contract.
4. Add deterministic, self-checking verification for applicable protocol
   modes, bit orders, word widths, reset, clock-domain crossings, handshakes,
   continuous transfers, underflow, and bus-release behavior.
5. Run the native regression and repository hygiene tools and review the
   complete diff.
6. Open a pull request that explains the problem, chosen behavior, commands
   run, and reproducible evidence.

Install the repository-managed hooks once per clone:

```bash
bash tools/install_git_hooks.sh
```

or, from PowerShell:

```powershell
./tools/install_git_hooks.ps1
```

## Required local checks

After staging a proposed change, run:

```powershell
./tools/check_repo_hygiene.ps1 -Mode Full
./tools/check_repo_hygiene.ps1 -Mode Staged
./tools/check_repo_hygiene.ps1 -Mode Tracked
./tools/check_repo_hygiene.ps1 -Mode History -RevisionRange main..HEAD
./sim/run_ghdl.ps1
./sim/test_run_ghdl.ps1
python sim/run_first_word_regression.py
python sim/test_run_first_word_regression.py
git diff --check
git diff --cached --check
```

and, from Bash:

```bash
bash tools/check_repo_hygiene.sh --full
bash tools/check_repo_hygiene.sh --staged
bash tools/check_repo_hygiene.sh --tracked-paths
bash tools/check_repo_hygiene.sh --history --revision-range main..HEAD
bash sim/run_ghdl.sh
bash sim/test_run_ghdl.sh
python3 sim/run_first_word_regression.py
python3 sim/test_run_first_word_regression.py
git diff --check
git diff --cached --check
```

Replace `main` with the actual pull-request base when necessary. Full mode
checks tracked and non-ignored public content, Staged checks the proposed index
content and configured identity, Tracked checks repository path policy, and
History checks commit identities, messages, paths, and public content over the
requested revision range. Do not bypass or dilute these policies.

The GHDL runners execute the complete self-checking master and slave
regressions and VHDL-93 synthesis checks. The two runners are front ends to the same verification
contract and must remain behaviorally aligned.

## VHDL policy

All VHDL must follow
[`LM_VHDL_coding_standard.md`](LM_VHDL_coding_standard.md). Synthesizable RTL
uses IEEE libraries only, explicit and safe arithmetic, clock enables instead
of derived clocks, and no vendor primitives. Use a conservative
VHDL-93/VHDL-2002-compatible subset where practical. VHDL-2008 is permitted
for testbenches and verification infrastructure; the current native runners
analyze the repository with VHDL-2008.

[`README.md`](README.md) defines the user-facing interface contract, while
[`constraints/README.md`](constraints/README.md) defines integration-specific
clock-domain-crossing and timing guidance. Resolve any disagreement among the
documentation, RTL, and verification deliberately in the same change.

## Verification and review

Do not weaken, disable, or bypass a test merely to obtain a passing result.
Fix the implementation, fix a genuine test defect without reducing coverage,
or update the documented contract through review.

Pull requests should:

- identify affected interfaces, clock domains, and requirements;
- include applicable tests for normal, boundary, reset, backpressure,
  continuous-transfer, underflow, and invalid-configuration behavior;
- preserve all four SPI modes, both bit orders, both slave-select polarities,
  MISO release, and the documented transmit handshake unless an intentional
  contract change is reviewed;
- remain vendor independent;
- include commands, results, and actual measurements;
- avoid generated artifacts, private references, and unrelated changes.

## Release-candidate checklist

Before proposing a release candidate, confirm:

- the complete Bash and PowerShell GHDL regressions and synthesis checks pass;
- the slave first-word regression and its defect detection tests pass;
- Bash and PowerShell Full, Staged, Tracked, and History hygiene checks pass;
- the working tree and index contain only the intended changes;
- the Unreleased changelog describes the candidate accurately;
- public files retain appropriate copyright, SPDX, and Apache-2.0 treatment;
- every required continuous-integration check succeeds;
- no generated simulator work library, executable, object, waveform, log, or
  temporary validation artifact remains.
