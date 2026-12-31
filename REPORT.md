# Release verification: v0.6.0-signed

**Local pre-release verification: PASS. Live workflow and release verification: BLOCKED.**

Local checks completed in this lane:

- `python3 scripts/validate_inputs.py --root .` — exit 0, `PASS`; all 11 workflow action references match the pinned SHAs, required inputs are present, and no symlinks were found.
- `python3 scripts/check_secret_hygiene.py --root .` — exit 0, `PASS`; 33 files scanned, no findings.
- `python3 scripts/acceptance_gate.py --root . --pre-release` — exit 0, `PASS` (`release_tooling` and `validate_inputs`).
- Static wrapper check — exit 0, `PASS`; required pinned WiX extension and `LicenseRtf` invocation fragments are present, with zero `check_msi.py` or `check-msi.ps1` references.
- Evidence-bundle temp-dir dry-run using `data/evidence.json`, `data/upstream-manifest.json`, and `data/reviews.json` — exit 0; generated `evidence.json`, `evidence-bundle.json`, and `SHA256SUMS`. The temporary directory was automatically cleaned up.
- Post-check workspace scan — zero symlinks and zero untracked files/artifacts.

No live workflow run was triggered or observed. `git remote -v` returned no configured remote, `gh auth status` exited 1 with “You are not logged into any GitHub hosts,” and this executor lane is explicitly prohibited from running `git push`. Therefore remote `main` and the workflow's presence there were not verified; no run ID or conclusion is available; and the `v0.6.0-signed` release assets were not downloaded or verified. The exact blocker and machine-readable local results are in [release-verification-report.json](release-verification-report.json).
