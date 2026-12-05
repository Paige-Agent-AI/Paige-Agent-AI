## UI delivery summary

User job, audience, primary action, and visual direction:

## Skill use and flow evidence

- Qualified finder or equivalent used, selected skills, how they were applied, and observed results or links:
- Flow and UI delivery evidence in the existing record:
- Material flow change: yes/no and reason:
- Actual prototype evidence or the specific unrun verification boundary:

## Scope and collisions

- Affected flows:
- Regression flows:
- Active-owner/file collision result:
- Explicit exclusions:
- Backend/edge/migration change that alters a visible flow with no UI file? Declare it with a `Visible-Flow-Impact: yes` commit trailer so CI routes it to the evidence gate (see the UI delivery standard, "Backend-to-visible routing"):

## Capability routing

State "not applicable" and why, rather than inventing a record. An honest N/A is always acceptable;
a fabricated row never is. (Rule: Master Reference → "Capability Portfolio — the One Paige Operating
Platform rule"; map: `docs/doctrine/paige-capability-portfolio.md`.)

- Portfolio family / domain owner:
- Shared Harness seams used (Gateway/kernel, Spine capability key, action-risk class + autonomy lane,
  approval gate, event bus or durable job, `record_capability_run` / Rail) — and any the change
  deliberately does not touch:
- Provider / connection status (Integration Capability Registry entry read + updated in this commit,
  or "no provider"). Listed is never connected:
- Current truth label after this change (`LIVE` / `PARTIAL` / `UNAVAILABLE` / `UNVERIFIED` /
  `PROOF_OWED`) and the contract that supports it:
- Proof obtained vs proof owed — name what stays owed and to whom:
- Canonical records updated in this commit (Binding Ledger row / Integration Registry entry / Spine
  registry / Rail-receipt contract / Harness Completion Map / tier matrix), or explicit N/A per record:
- Nothing duplicated: this change creates no second Harness, authority engine, tool registry, job
  system, browser system, evidence stream, provider registry, memory, or orchestrator:

## Evidence record

Link the non-template record added under `docs/evidence/ui-delivery/`:

- Automated:
- Static:
- Rendered:
- Behavioral:
- Authenticated runtime:
- `UNVERIFIED`:

For Solo UI, link all required viewports with PAIGE closed/open and identify the affected plus known-good tenant contexts.

## States and accessibility

Describe applicable first-use, loading, empty, validation, success, refusal, error, retry, cancellation, close/Back, permission, destructive, and workspace-switch behavior. Record keyboard/focus, zoom/reflow, reduced motion, labels/errors/status, actual scroll owner, clipping, and reachability.

## Truth check

List every `LIVE`, `PARTIAL`, `UNAVAILABLE`, and `UNVERIFIED` claim and the contract/evidence supporting it. Do not treat this template or its checkboxes as proof.

## Release

<!-- RELEASE_GOVERNANCE_POLICY — read docs/doctrine/release-governance-and-customer-update-policy.md -->

- Internal build identity: exact head SHA; deployment ID/environment when known; migrations; edge status; evidence:
- Release channel and classification:
- Customer release identity: none, or proposed version + name + owner-decision reference
- Release-note requirement, audience/tier, benefits, limitations, owner action, rollback/recovery:
- Exact `LIVE` / `PARTIAL` / `UNAVAILABLE` / `PROOF OWED` claims:
- Second Brain + Master Reference updated, or exact collision-safe handoff:
