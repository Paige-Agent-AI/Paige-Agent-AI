# UI delivery evidence for OAuth sign-in recovery

UI_DELIVERY_EVIDENCE_VERSION: 1
FLOW_BY_FLOW: PASS: A signed-out visitor sees the generic failure, chooses Try signing in again, reaches sign-in, and starts a fresh callback in login mode. The Auth login recovery regression test exercises the complete retry.
PAIGE_UI_DESIGN: PASS: The project PAIGE UI Design skill, quality gates, and review references govern the verified existing Auth recovery and sign-in pages. The route uses the existing semantic headings, buttons, and visual tokens.
MATERIAL_FLOW_CHANGE: YES: Corrects the transition from a failed OAuth callback to existing-account sign-in during the Router upgrade.
FLOW_PROTOTYPE: UNVERIFIED: The exact candidate is exercised in the local app with synthetic OAuth. A separate design prototype was not needed to confirm the established retry intent.
PURPOSE_AUDIENCE_PRIMARY_ACTION: PASS: Let a signed-out user recover from a failed identity-provider callback and continue signing in to an existing account.
VISUAL_DIRECTION: PASS: Uses the existing sign-in and recovery components and styles. The source correction reads the query and fragment from the same router location.
AUTOMATED_EVIDENCE: PASS: Auth.loginRecovery, GmailCallback.result, Welcome.provider.integration and canonical-public-route passed 52 tests on the exact candidate.
STATIC_EVIDENCE: PASS: Independent non-author review matched Auth.tsx blob a548a86beccc1a8d66e118f738f485f05b6a5d82. The two Research failures also reproduce with the original dependencies on canonical main.
RENDERED_EVIDENCE: PASS: Local Chromium captures show the existing identity failure and sign-in views before and after retry at widths 1440 and 320, in the existing Auth theme.
BEHAVIORAL_EVIDENCE: PASS: Local Chromium submitted a synthetic failed callback, activated retry by keyboard, observed the cleared fragment and login URL, and captured a Google authorization request for the login callback with account selection.
AUTHENTICATED_RUNTIME: UNVERIFIED: The loopback test used a synthetic auth origin and stopped at the provider authorization request. A real provider session, Solo entitlement read, and signed-in landing require the approved product path.
KEYBOARD_FOCUS: PASS: Tab selected Try signing in again and Enter completed retry at both widths.
ZOOM_REFLOW: PASS: The document fit at 320 and 1440 CSS pixels through the tested retry. Separate browser zoom proof remains open.
REDUCED_MOTION: PASS: Chromium used the reduced-motion preference through both tested viewports and the retry.
STATE_COVERAGE: PASS: Existing callback failure, recovery action, login render, cleared error and new Google callback intent were exercised.
TRUTHFUL_STATE_LABELS: PASS: The failure keeps raw provider detail private. The test stops at the synthetic provider authorization request.
SOLO_UI: NO: This is the signed-out Auth entry before the Solo shell is mounted.
UNVERIFIED: Real Google authentication, the signed-in tenant and entitlement path, and production serving need the existing authenticated Solo acceptance and release path.

OWNER_INTENT: Keep an existing account holder on the ordinary sign-in path after a failed provider callback. This is a prelaunch flow.
MUST_NOT_HAPPEN: An explicit sign-in retry sends an existing account holder to signup or reveals private provider error detail.
MUST_PRESERVE: Existing login and signup choices, original OAuth provider and callback policy, and the approved Auth presentation.
ACCEPTANCE_CRITERIA: Retry renders Welcome back, clears the hash, uses mode=login, and requests Google's existing-account selection.
MOTION_PURPOSE: NONE: The source correction introduces no motion.
PROTECTED_SEAMS: Failed provider callback, privacy-safe error, login recovery, and fresh Google callback intent were tested. Signed-in session and tenant/entitlement are outside the synthetic provider boundary.

INTERNAL_BUILD_IDENTITY: 2c30ed2c94d33f1d150d4cbec08d29063cc0c792; deployment=local-auth-recovery-vite; environment=local; migrations=NOT_APPLICABLE; edge=NOT_APPLICABLE; evidence=src/pages/Auth.loginRecovery.test.tsx and the local Chromium retry record
RELEASE_CHANNEL: development: Exact source review and local candidate qualification on draft PR #3410.
RELEASE_CLASSIFICATION: patch: Restores the intended OAuth retry behavior during production dependency remediation.
CUSTOMER_RELEASE_IDENTITY: none: Prelaunch qualification.
RELEASE_NOTE_REQUIRED: NO: Internal patch qualification only at this stage.
RELEASE_TRUTH_BOUNDARY: PARTIAL: Exact local sign-in retry and callback intent are proved. Hosted parity, authenticated Solo and production release remain gated.
RELEASE_RECOVERY: position=Return to the preceding verified product build if the integrated patch regresses authentication; reference=https://linear.app/paigeagentai/issue/ANT-178#comment-6ab74c04-cb9a-4c40-aed4-48a7b640cdf7
