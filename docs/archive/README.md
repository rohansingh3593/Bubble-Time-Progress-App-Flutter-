# Momentum documentation archive

[Current Momentum documentation](../README.md)

## Planning and design

These documents record the earlier product and engineering plans, including the hosted backend preserved on `feature/future-backend`.

- [Product requirements](planning/product-requirements.md)
- [Implementation roadmap](planning/implementation-roadmap.md)
- [Technical design](../design.md)
- [Repository analysis and implementation evidence](../details.md)

## Phase reports

| Phase | Report | Supporting evidence |
| --- | --- | --- |
| 01 | [Data integrity](audits/phase-01-data-integrity.md) | |
| 02 | [Security hardening](audits/phase-02-security.md) | |
| 03 | [Backward compatibility](audits/phase-03-backward-compatibility.md) | [Synthetic upgrade receipts](audits/evidence/phase-03/) |
| 04 | [Functional correctness](audits/phase-04-functional-correctness.md) | [Synthetic offline upgrade receipt](audits/evidence/phase-04/synthetic-direct-offline.json) |
| 05 | [Error handling](audits/phase-05-error-handling.md) | |
| 06 | [Feature completeness](audits/phase-06-feature-completeness.md) | |
| 07 | [Code quality](audits/phase-07-code-quality.md) | [Synthetic upgrade receipts](audits/evidence/phase-07/) |
| 08 | [Performance qualification](../performance/phase08/README.md) | [Raw measurements](../performance/phase08/) |
| 09 | [UI and UX](../ui_ux/phase09/UI_UX_PHASE_09.md) | [Gallery](../ui_ux/phase09/reports/GALLERY.md) and [validation](../ui_ux/phase09/reports/VALIDATION.md) |
| 10 | [Test coverage](../testing/phase10/TEST_COVERAGE_PHASE_10.md) | [Execution report](../testing/phase10/TEST_EXECUTION_REPORT.md), [coverage comparison](../testing/phase10/COVERAGE_COMPARISON.md), [requirements traceability](../testing/phase10/REQUIREMENTS_TRACEABILITY.md), and [remaining gaps](../testing/phase10/REMAINING_TEST_GAPS.md) |
| 11 | [Production readiness](audits/phase-11-production-readiness.md) | [Release limitations recorded in the audit](audits/phase-11-release-limitations.md) and [MongoDB restore receipt](../testing/phase11/mongo-recovery.json) |

## Other audits

- [Defensive security and reliability follow-up](audits/defensive-security-follow-up.md)
- [Targeted remediation for F01–F04](audits/final-audit-remediation.md)
- [Flutter and sync QA](audits/flutter-and-sync-qa.md)
- [Original UI and UX audit](audits/ui-ux-audit.md)

## Early app guides

- [Original quick start](legacy/quick-start.md)
- [Task management guide](legacy/task-management-guide.md)
- [Task management implementation report](legacy/implementation-complete.md)
- [Implementation summary](legacy/implementation-summary.md)
- [Task management requirements verification](legacy/requirements-verification.md)
