# Native Client Memory reads

UI_DELIVERY_EVIDENCE_VERSION: 1
FLOW_BY_FLOW: PASS: Staff select an authorized workspace, open a contact or Client Memory, and read the records permitted by the original row authority.
PAIGE_UI_DESIGN: PASS: Applied the project design and evidence requirements to the existing components, selected-workspace context and data states.
MATERIAL_FLOW_CHANGE: YES: Restores the existing authorized read on a source-built database.
FLOW_PROTOTYPE: UNVERIFIED: The existing design and actions were examined in source. Authenticated browser execution remains open.
PURPOSE_AUDIENCE_PRIMARY_ACTION: PASS: Staff read authorized memory in the workspace they selected.
VISUAL_DIRECTION: PASS: Existing panels, labels, components and layout carry the same presentation.
AUTOMATED_EVIDENCE: PASS: PostgreSQL 16 loopback reproduced the initial missing grant and the hosted explicit-actor helper denial. The corrected caller-scoped policy passed 19 original and additional assertions with synthetic identity and membership helpers.
STATIC_EVIDENCE: PASS: Independent review of the exact migration, test and query changes confirmed the seven-column projection, original row policies and denial controls.
RENDERED_EVIDENCE: UNVERIFIED: The candidate has not been exercised in an authenticated rendered session.
BEHAVIORAL_EVIDENCE: UNVERIFIED: Local PostgreSQL checked reads and denials. The UI sequence requires a signed-in environment.
AUTHENTICATED_RUNTIME: UNVERIFIED: Native hosted database and two signed-in workspace checks remain open for this candidate.
KEYBOARD_FOCUS: UNVERIFIED: A live keyboard pass remains open on the existing panels.
ZOOM_REFLOW: UNVERIFIED: Reflow remains to be checked on the authenticated existing surface.
REDUCED_MOTION: NOT_APPLICABLE: The source changes only query and database authorization.
STATE_COVERAGE: PASS: Database fixtures exercise workspace selection, granted access, foreign access, metadata denial, lack of assignment and linked-only customer access.
TRUTHFUL_STATE_LABELS: PASS: This is development evidence for a read contract. The gate for hosted and authenticated delivery remains open.
SOLO_UI: YES: Client Memory and the staff Contact Detail are used in the authenticated workspace.
SOLO_1536X770_PAIGE_CLOSED: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_1536X770_PAIGE_OPEN: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_1366X768_PAIGE_CLOSED: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_1366X768_PAIGE_OPEN: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_1024X768_PAIGE_CLOSED: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_1024X768_PAIGE_OPEN: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_900X1000_PAIGE_CLOSED: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
SOLO_900X1000_PAIGE_OPEN: UNVERIFIED: Local qualification exercised PostgreSQL role and row behavior. This viewport needs a browser session in an authorized workspace.
UNVERIFIED: Hosted native replay, signed-in browser scope and a second Solo control workspace remain open.

OWNER_INTENT: Restore native reads for existing Client Memory while preserving the reviewed tenant boundary.
MUST_NOT_HAPPEN: A foreign workspace, customer-only session, or browser metadata query receives private staff memory.
MUST_PRESERVE: Existing components, row policies, memory writers and original tenant-placement checks.
ACCEPTANCE_CRITERIA: Authorized staff see the expected records after selecting a valid workspace, and equivalent foreign or customer-only reads return no rows.
MOTION_PURPOSE: NONE: The query and policy correction adds no motion.
PROTECTED_SEAMS: Original memory writes, tenant immutability, role and assignment boundaries, and the portal's existing projected context.

INTERNAL_BUILD_IDENTITY: 8e4154ff03aa45843adbf6fb258528f292b2b725; deployment=isolated-postgresql16-client-memory; environment=local; migrations=PROOF_OWED(Hosted replay of 20271204001000_native_client_memory_read); edge=NOT_APPLICABLE; evidence=supabase/tests/client_memory_tenant_scope.sql
RELEASE_CHANNEL: development: Exact source and synthetic PostgreSQL role proof.
RELEASE_CLASSIFICATION: internal-only: Native Client Memory read qualification.
CUSTOMER_RELEASE_IDENTITY: none: Internal development qualification.
RELEASE_NOTE_REQUIRED: NO: The customer release decision follows product qualification.
RELEASE_TRUTH_BOUNDARY: PROOF OWED: The existing authenticated memory reading interaction requires hosted native, signed-in workspace and production qualification.
RELEASE_RECOVERY: position=Use the preceding verified application and database release position or an authorized forward migration; reference=https://linear.app/paigeagentai/issue/ANT-176
