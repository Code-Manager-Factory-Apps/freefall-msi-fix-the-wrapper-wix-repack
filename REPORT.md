# Release verification: v0.6.0-signed

**Local pre-release verification: PASS. Live workflow and release verification: BLOCKED.**

Local checks completed in this lane:

- `python3 scripts/validate_inputs.py --root .` — exit 0, `PASS`; `.github/workflows/build-signed-msi.yml` is restored from `4df5e13e` (and `validate_inputs.py` now fails closed if it is absent), all 11 workflow action references match the pinned SHAs, all 12 required files are present, and no symlinks were found.
- `python3 scripts/check_secret_hygiene.py --root .` — exit 0, `PASS`; 32 files scanned, no findings.
- `python3 scripts/acceptance_gate.py --root . --pre-release` — exit 0, `PASS` (`release_tooling` and `validate_inputs`).
- Static wrapper check — exit 0, `PASS`; required pinned WiX 5.0.2 extension and `LicenseRtf` invocation fragments are present, `private_key_purged = true` and `build-sign-meta.json` are written only after confirming both certificate and CNG/CAPI private-key deletion, with zero `check_msi.py` or `check-msi.ps1` references.
- Evidence-bundle temp-dir dry-run using `data/evidence.json`, `data/upstream-manifest.json`, and `data/reviews.json` — exit 0; generated `evidence.json`, `evidence-bundle.json`, and `SHA256SUMS`. The temporary directory was automatically cleaned up.
- Post-check workspace scan — zero symlinks and zero untracked temp artifacts.

No live workflow run was triggered or observed from this workspace. The local tree has no configured Git remote and `gh auth status` exited 1 (“You are not logged into any GitHub hosts”), while public GitHub queries confirm prior runs `52990042901` and `52990191231` failed on `4df5e13e` and release `v0.6.0-signed` does not exist yet. Therefore remote `main` publication, a green workflow run ID/conclusion, and verified byte sizes for `Freefall-windows-x64.msi` and `Freefall-v0.6.0-SelfSigned.cer` remain blocked until an authenticated push to `main` runs the restored workflow. The exact blocker and machine-readable local results are in [release-verification-report.json](release-verification-report.json).
