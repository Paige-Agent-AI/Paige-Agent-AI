# Native affiliate referral access

UI_DELIVERY_EVIDENCE_VERSION: 1
FLOW_BY_FLOW: PASS: Reviewed the My Referrals panel, the Affiliates operator funnel, tier editor, and payout dialog against the SQL contract.
PAIGE_UI_DESIGN: PASS: The existing signed-in screens still own their loading, data, and error states. The query repair retains their established layout and actions.
MATERIAL_FLOW_CHANGE: YES: Restores existing affiliate and operator reads on a source-built database.
FLOW_PROTOTYPE: UNVERIFIED: The current interaction was examined in source. Signed-in browser execution remains open.
PURPOSE_AUDIENCE_PRIMARY_ACTION: PASS: Affiliates read their own referral totals. Operators read the funnel, edit commission rates, and record payouts.
VISUAL_DIRECTION: PASS: The existing components and presentation are used without rendering changes.
AUTOMATED_EVIDENCE: PASS: An isolated PostgreSQL 16 fixture with the original affiliate tables, views, and policies reproduced the missing grant and passed the focused referral authorization cases after the migration. The full managed and hosted database replay remains open.
STATIC_EVIDENCE: PASS: Genuine independent review of the four exact source files verified the existing row authority, browser projections, private aggregate, owner operations, and privacy denials.
RENDERED_EVIDENCE: UNVERIFIED: The signed-in referral and operator panels have not been rendered against this candidate.
BEHAVIORAL_EVIDENCE: UNVERIFIED: SQL proves the role and readback behavior. The browser sequence remains open.
AUTHENTICATED_RUNTIME: UNVERIFIED: No live or hosted authenticated browser result exists for this candidate.
KEYBOARD_FOCUS: UNVERIFIED: The existing controls need a signed-in keyboard pass.
ZOOM_REFLOW: UNVERIFIED: Reflow remains to be verified in the existing panels.
REDUCED_MOTION: NOT_APPLICABLE: The patch changes query projections and database authorization.
STATE_COVERAGE: PASS: Synthetic SQL exercises affiliate, unrelated authenticated user, revoked legacy administrator, operator, anonymous and foreign-row denial. Duplicate conversions count once and restricted raw fields stay private.
TRUTHFUL_STATE_LABELS: PASS: Local source qualification, hosted database qualification, browser proof and product release are tracked separately.
SOLO_UI: YES: The existing My Referrals panel is used in a signed-in Solo workspace.
SOLO_1536X770_PAIGE_CLOSED: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_1536X770_PAIGE_OPEN: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_1366X768_PAIGE_CLOSED: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_1366X768_PAIGE_OPEN: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_1024X768_PAIGE_CLOSED: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_1024X768_PAIGE_OPEN: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_900X1000_PAIGE_CLOSED: UNVERIFIED: Signed-in Solo browser evidence remains open.
SOLO_900X1000_PAIGE_OPEN: UNVERIFIED: Signed-in Solo browser evidence remains open.
UNVERIFIED: Hosted native replay, original membership and final-owner triggers in the full schema, signed-in Solo and operator browser proof, and realtime updates.

OWNER_INTENT: Reopen scoped referral records and the operator funnel on the native database.
MUST_NOT_HAPPEN: An affiliate can read a peer's referrals, a referred person's identifier, billing provider identifiers, or operator notes.
MUST_PRESERVE: Existing invoker views, affiliate and owner row policies, application decisions, payout operations and UI controls.
ACCEPTANCE_CRITERIA: Affiliates see their own counts, operators see permitted rollups and saved payouts, and duplicate conversions count once.
MOTION_PURPOSE: NONE: The data contract change introduces no motion.
PROTECTED_SEAMS: Original self and owner row policies, caller claims, native positive and negative tests, and private conversion identifiers.

INTERNAL_BUILD_IDENTITY: 0f5197e605944ef61a1168cd48a648c9388cd530; deployment=isolated-postgresql16-referral; environment=local; migrations=PROOF_OWED(Hosted native replay of 20271204001100_native_affiliate_referral_access); edge=NOT_APPLICABLE; evidence=supabase/tests/analytics_referral_authorization.sql
RELEASE_CHANNEL: development: Exact source with isolated PostgreSQL role and payout evidence.
RELEASE_CLASSIFICATION: internal-only: Native affiliate qualification.
CUSTOMER_RELEASE_IDENTITY: none: This source candidate has not been released.
RELEASE_NOTE_REQUIRED: NO: Customer release remains a separate product action.
RELEASE_TRUTH_BOUNDARY: PROOF OWED: Hosted native qualification and authenticated product proof remain open.
RELEASE_RECOVERY: position=Use the verified preceding application and database release position or a reviewed forward migration; reference=https://linear.app/paigeagentai/issue/ANT-176
