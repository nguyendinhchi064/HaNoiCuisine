# Vulnerability triage — first CI release

| | |
|---|---|
| Image | `ghcr.io/nguyendinhchi064/hanoicuisine/api@sha256:9e56724b03a5c6ef3429926333a07085072e9b89f611cea6f32e3b08665adbda` |
| Source | `08cd6892a678e355c633417459ca5e6f1c79f13b` (app 0.2.0) |
| CI run | https://github.com/nguyendinhchi064/HaNoiCuisine/actions/runs/46532635887 |
| Scanner | Trivy 0.73.0, `--severity HIGH,CRITICAL --ignore-unfixed` (only findings that have a fix) |
| Policy result | `PASS-WITH-REVIEW`: 0 fixed CRITICAL, 19 fixed HIGH (22 findings) |
| Triaged | 2026-11-30, by Dinh Chi NGUYEN |

The policy fails the build only on a fixable CRITICAL. Fixable HIGH findings
need a human decision, recorded here: **fix now**, or **accept for now** with a
reason and a next step.

## Decisions

| Package (installed → fixed) | CVEs | Where it comes from | Reachable in this app? | Decision |
|---|---|---|---|---|
| `python-multipart` 0.0.20 → 0.0.30 | CVE-2026-24486, CVE-2026-42561, CVE-2026-53539 | direct dependency (form parsing) | **Yes**: the SQLAdmin login form and FastAPI form bodies are parsed by it, reachable through the proxy | **Fix now**: pinned to 0.0.30 |
| `pyasn1` 0.4.8 → ≥ 0.6.5 | CVE-2026-119194/119195/119196/119197, CVE-2026-30922, CVE-2026-59884/59885/59886 | transitive, via `python-jose` (`rsa`) | Low: JWTs are HS256, no ASN.1 key is parsed from user input | **Fix now**: `python-jose` 3.4.0 → 3.5.0 and `pyasn1>=0.6.5` |
| Debian base: `openssl`, `libssl3t64`, `openssl-provider-legacy`, `zlib1g`, `libzstd1`, `libpcre2-8-0`, `apt`, `libapt-pkg7.0` | CVE-2026-84782, CVE-2026-85091, CVE-2026-124851, CVE-2026-103111, CVE-2026-109518 | `python:3.12-slim` base image (course digest from September) | OpenSSL/zlib: yes (TLS to OpenWeather, compression). apt: no (never run in the container) | **Fix now**: refresh the base digest with `bash scripts/pin-images.sh --python` |
| `starlette` 0.47.3 → 0.49.1 / 1.1.0 / 1.3.1 | CVE-2025-62727, CVE-2026-48818, CVE-2026-54283 | transitive, via `fastapi` 0.116.1, which caps `starlette<0.48` | Yes in principle: CVE-2025-62727 is a Range-header DoS in `FileResponse`/`StaticFiles`; SQLAdmin serves its static files that way | **Accept for now**: the fix needs a FastAPI upgrade to a Starlette 1.x line and a SQLAdmin compatibility check — a separate change with its own tests. Exposure is limited: the API is reachable only through nginx on 127.0.0.1, with memory, CPU and PID limits. Next step: upgrade FastAPI + SQLAdmin together, re-run tests, verify and scan. |

## Verification after the fix

1. `bash scripts/lock-deps.sh` and `bash scripts/pin-images.sh --python`, commit the locks, `versions.env` and the Dockerfile.
2. `make test && make policy`, then `make up && make verify` locally.
3. PR → green validate → merge → new CI release.
4. The new `scan-policy.txt` should list only the three Starlette CVEs as fixable HIGH; record the new digest and result below.

| Release | Digest | fixed_critical | fixed_high | Notes |
|---|---|---|---|---|
| 1 (this triage) | `sha256:9e56724b…adbda` | 0 | 19 | baseline |
| 2 (after fix) | `[sha256:____]` | `[_]` | `[_]` | expected: Starlette only |
