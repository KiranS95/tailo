# Tailo V104 — Users/Customers, family and measurements

### Upgrade the existing deployment
1. Before making schema changes, create a Neon recovery point/branch if available under the approved plan. Use the migration owner in the existing tailo-dev / production database.
2. Run db/migrations/004_customers_measurements.sql once. It is additive and grants only the new customer API function to the existing tailo_boutique_runtime role. No new PostgreSQL role, database, Worker, OAuth client or secret is needed.
3. Verify:
    SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;
   Expected 001_foundation, 002_super_admin, 003_boutique_access, 004_customers_measurements.
4. Verify least privilege:
    SELECT has_function_privilege('tailo_boutique_runtime','tailo.v104_customers(text,uuid,text,jsonb)','EXECUTE') AS boutique_access,
           has_function_privilege('tailo_public_runtime','tailo.v104_customers(text,uuid,text,jsonb)','EXECUTE') AS public_access,
           has_function_privilege('tailo_admin_runtime','tailo.v104_customers(text,uuid,text,jsonb)','EXECUTE') AS admin_access,
           has_table_privilege('tailo_boutique_runtime','tailo.customer_measurements','SELECT') AS direct_measurements_read;
   Expected true, false, false, false.
5. Extract the repository ZIP and upload its contents into the existing GitHub main branch root, including hidden config files. Wait for the Cloudflare build to be Ready. Do not delete or rotate existing secrets. Check /api/health returns release V104-customers-measurements.
6. Verify /admin, /boutique and KiMis Digital About work as before.

### Pilot acceptance
Use fictional records only during technical testing. Login to the existing boutique workspace. Confirm the V104 footer and menus.

1. Measurement templates > Copy default template > Blouse. Confirm v1 and editable fields; customize based on actual tailor requirements before recording real measurements. Default templates are illustrative starting points, not verified tailoring standards.
2. Users / Customers > Register customer. Sample: Ananya Rao, Main Branch, optional contact number (use synthetic/blank), email/address optional. Record consent only when representing a test scenario; real customers require actual permission.
3. Open customer, confirm Self profile auto-created. Add family members e.g. Isha Rao (child) and Ravi Rao (spouse) for synthetic testing.
4. New measurement: select Self and Blouse v1. Enter bust 34, waist 28, shoulder 14, blouse length 16 inches. Optional fields may be blank. Save. Open history and check v1.
5. Save another reading for Self with bust 35. Confirm v2 and v1 remains 34. Create one measurement for a different family member and confirm independently numbered versions.
6. On template page, publish a new version adding a field or changing a range. Capture a new measurement, verify old records still display original definition and unit. Verify blank required values, invalid decimal precision, out-of-range values and future dates are rejected.
7. Archive a family member and customer (owner only for customer status); previous history remains. Reactivate when appropriate.
8. Staff role test: a role with customers.manage can access only its assigned branch customer records. A tailor role with orders.manage only cannot access customer endpoints. Super Admin does not view private customer records. Test with a genuinely authorized pilot account; no need to add external account solely for testing if not available.

### Decisions / boundaries
- Manual staff registration creates a tenant-local customer profile with a stable customer code and optional contact details. The code is generated from the customer UUID; no assumptions about a business numbering scheme. Phone numbers are normalized to E.164, with 10-digit Indian numbers prefixed +91; phone/email is contact information only, not credential or automatic account claim. Shared phone numbers are allowed; search existing records before creation. Customer login/self-registration and verified claim/recovery are not part of this increment.
- All family profiles are local to the boutique/customer and no member requires a login. Self profile is generated on customer creation; edit its name through the customer form. Customer consent must be recorded before new family/measurements, including legal guardian permission when applicable. This is a staff-recorded consent flag/audit event, not a full signed consent document or legal policy acceptance system. Future verified family linking and consent workflow require explicit design.
- Templates are system presets copied into a boutique or custom owner-defined templates. The UI supports English/Kannada labels, unit, stable field code, min/max, precision, instructions, ordering, required flag and immutable published versions. One unit (inches or cm) per template version; no automatic conversion. Built-in preset data is provisional pending boutique feedback. Intermediate business-template inheritance is future work.
- Measurements are immutable, with exact template version and recorded actor/time/date. New versions are per family member and garment template; archived records remain readable under the same access checks. V105 order items must reference the immutable measurement id. No deletion endpoint.
- Staff customer permission is checked at each request and branch access is separately verified; branch transfer is not implemented in this release (branch remains fixed after registration). Owner endpoints alone manage template versions and customer status.
- V103 staff role live creation was confirmed by Kiran; live staff invitation/login/revocation and About editor validation are still pending. V104 local tests are not a substitute for live acceptance.
- Subscription billing, self-service customer/student portal, orders, courses/videos, inventory and finance remain later increments. No paid services are provisioned.

### Rollback
Roll back Cloudflare to the known working V103 deployment if necessary. Migration 004 is additive; no rollback SQL/deletion is required. Preserve all records.
