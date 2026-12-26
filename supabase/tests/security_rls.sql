-- SmartGate RLS/security regression suite.
--
-- Run against the smartgate-qa-test project (NEVER the live project) after
-- running supabase/functions/seed-test-fixtures once, which creates the 7
-- sample users from the master test plan. Safe to re-run any number of times —
-- everything happens inside one transaction that is rolled back at the end,
-- so no fixture data this file creates is ever actually committed.
--
-- Run it with: npm run test:security (wraps this file, see scripts/test-security.js)
-- or paste it directly into the Supabase SQL Editor / psql.
--
-- Each assertion either passes silently or raises an exception naming exactly
-- which check failed, so a CI failure or a manual run both point straight at
-- the broken invariant.

begin;

create or replace function pg_temp._assert(cond boolean, msg text) returns void
language plpgsql as $$
begin
    if not cond then
        raise exception 'FAIL: %', msg;
    end if;
end;
$$;
-- 0058 revoked the default PUBLIC execute grant on every new function in every
-- schema (not just public), so pg_temp._assert() no longer gets it for free --
-- this file switches to `authenticated`/`anon` roles below via `set local role`
-- to run assertions as each test persona, and needs an explicit grant to keep
-- calling its own helper under those roles.
grant execute on function pg_temp._assert(boolean, text) to authenticated, anon;

-- Resolve the 7 sample users' ids once, by phone (not hardcoded UUIDs, so this
-- file works against any project the seed function has run on).
do $$
declare
    v_super_admin uuid := (select id from public.profiles where phone = '919999900000');
    v_admin       uuid := (select id from public.profiles where phone = '919999900001');
    v_owner       uuid := (select id from public.profiles where phone = '919999900002');
    v_tenant      uuid := (select id from public.profiles where phone = '919999900003');
    v_guard       uuid := (select id from public.profiles where phone = '919999900004');
    v_vendor      uuid := (select id from public.profiles where phone = '919999900005');
    v_staff       uuid := (select id from public.profiles where phone = '919999900006');
    v_demo_residency uuid := '00000000-0000-0000-0000-000000000001';
    v_unit_a101 uuid;
    v_unit_b201 uuid;
    v_hub_id uuid;
    v_test_visit uuid := gen_random_uuid();
    v_rows int;
begin
    if v_super_admin is null or v_admin is null or v_owner is null or v_tenant is null or v_guard is null then
        raise exception 'Seed fixtures not found — run supabase/functions/seed-test-fixtures first (see README).';
    end if;

    select id into v_unit_a101 from public.units where building_id = v_demo_residency and label = 'A-101';
    select id into v_unit_b201 from public.units where building_id = v_demo_residency and label = 'B-201';
    select id into v_hub_id from public.buildings where join_code = 'HUB12345';

    -- Fixture: one pending visit at A-101, created by the guard.
    insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
    values (v_test_visit, v_demo_residency, v_unit_a101, '+919998887777', 'RLS Test Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);

    -----------------------------------------------------------------
    -- 1. Regression: unit_members self-referencing RLS recursion
    --    (0017_fix_unit_members_rls_recursion.sql)
    --    Updated by 0044_fix_society_directory_visibility.sql: the member
    --    directory is building-wide by design, so an approved member now
    --    sees every unit_members row in their OWN building (both A-101 and
    --    B-201 here), not just their own row -- the thing this assertion
    --    must still rule out is seeing a DIFFERENT building's rows (the hub).
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        (select count(*) from public.unit_members) = 2,
        'unit_members: Owner Shah should see both Demo Residency rows (building-wide directory, no recursion error)'
    );
    perform pg_temp._assert(
        not exists (
            select 1 from public.unit_members um join public.units u on u.id = um.unit_id
            where u.building_id = v_hub_id
        ),
        'SECURITY REGRESSION: Owner Shah (Demo Residency) can see unit_members rows from the Business Hub'
    );
    reset role;

    -----------------------------------------------------------------
    -- 1d. profiles_select_building_peers (0004) was fixed once by 0045
    --     (its bm1/bm2 subquery was blocked by building_members' own RLS,
    --     so it silently never worked for a non-admin caller) and then
    --     REMOVED entirely by 0050: peers over-corrected into full-row
    --     access to email/phone/is_super_admin, so direct profiles access
    --     for a peer is now zero rows, period -- everything a peer
    --     legitimately needs (name, flat, conditionally phone) is served
    --     through the SECURITY DEFINER functions asserted below instead.
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        not exists (select 1 from public.profiles where id = v_tenant),
        'SECURITY REGRESSION: Owner Shah can read Tenant Mehta''s profiles row directly (email/phone/is_super_admin must only be served through get_profile_contact/get_building_directory)'
    );
    perform pg_temp._assert(
        not exists (select 1 from public.profiles where id = v_staff),
        'SECURITY REGRESSION: Owner Shah (Demo Residency) can see Reception Desai''s profile (Business Hub, not a peer)'
    );
    reset role;

    -----------------------------------------------------------------
    -- 1e. Regression: peer contact/directory functions (0050-0053)
    --     Owner Shah has not opted in to share_phone (default off) and is
    --     not admin/committee/guard, so Tenant Mehta's phone must come back
    --     null everywhere except her own self-view -- but her name/flat must
    --     still resolve, and vendors must never get the general directory.
    -----------------------------------------------------------------
    perform pg_temp._assert(
        (select phone from public.get_profile_contact(v_tenant, v_demo_residency)) is null,
        'get_profile_contact: Tenant Mehta''s phone must be null to Owner Shah (share_phone defaults off, Owner is not admin/committee/guard)'
    );
    perform pg_temp._assert(
        (select full_name from public.get_profile_contact(v_tenant, v_demo_residency)) is not null,
        'get_profile_contact: Tenant Mehta''s name must still resolve to Owner Shah (peers)'
    );
    perform pg_temp._assert(
        (select count(*) from public.get_building_directory(v_demo_residency)) = 2,
        'get_building_directory: Owner Shah should see both Demo Residency members (self + Tenant Mehta)'
    );
    perform pg_temp._assert(
        not exists (select 1 from public.get_profile_names(array[v_tenant]) where full_name is null),
        'get_profile_names: Tenant Mehta''s name should resolve for Owner Shah (peer lookup)'
    );
    reset role;

    perform set_config('request.jwt.claims', json_build_object('sub', v_vendor, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        (select count(*) from public.get_building_directory(v_demo_residency)) = 0,
        'SECURITY REGRESSION: a vendor can read the building directory (vendors get only their own assigned-job contacts)'
    );
    perform pg_temp._assert(
        not exists (select 1 from public.unit_members),
        'SECURITY REGRESSION: a vendor can read unit_members (the resident roster), not just their own assigned jobs'
    );
    reset role;

    -----------------------------------------------------------------
    -- 1b. Regression: a resident cannot reassign their own unit_members row
    --     to a different unit/building or change their relation
    --     (0023_fix_unit_members_self_update_scope.sql)
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        update public.unit_members set unit_id = v_unit_a101, relation = 'owner' where profile_id = v_tenant;
        perform pg_temp._assert(false, 'SECURITY REGRESSION: tenant was able to reassign themselves to a different unit/relation');
    exception when others then
        null; -- expected
    end;
    update public.unit_members set is_primary = true where profile_id = v_tenant;
    perform pg_temp._assert(
        (select unit_id from public.unit_members where profile_id = v_tenant) = v_unit_b201,
        'tenant unit_id must be unchanged after the blocked reassignment attempt'
    );
    reset role;
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.unit_members set relation = 'tenant' where profile_id = v_tenant;
    perform pg_temp._assert(
        (select relation from public.unit_members where profile_id = v_tenant) = 'tenant',
        'admin should still be able to edit any unit_members column'
    );
    reset role;

    -----------------------------------------------------------------
    -- 1c. Regression: a removed/rejected member loses unit-scoped access
    --     immediately, even though their unit_members row is left untouched
    --     (0026_require_approved_membership_everywhere.sql)
    -----------------------------------------------------------------
    declare
        v_b201_visit_id uuid := gen_random_uuid();
    begin
        insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_b201_visit_id, v_demo_residency, v_unit_b201, '+919991112222', 'B201 Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);

        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        perform pg_temp._assert(
            (select count(*) from public.visits where id = v_b201_visit_id) = 1,
            'tenant should see their own unit visit while still an approved member'
        );
        reset role;

        update public.building_members set status = 'rejected' where profile_id = v_tenant and building_id = v_demo_residency;
        perform pg_temp._assert(
            exists (select 1 from public.unit_members where profile_id = v_tenant),
            'sanity check: the stale unit_members row must still exist after rejection (this is what used to leak access)'
        );

        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        perform pg_temp._assert(
            (select count(*) from public.visits where id = v_b201_visit_id) = 0,
            'SECURITY REGRESSION: a rejected member can still see their former unit''s visits'
        );
        reset role;

        -- Restore for the rest of the suite.
        update public.building_members set status = 'approved' where profile_id = v_tenant and building_id = v_demo_residency;
    end;

    -----------------------------------------------------------------
    -- 2. Regression: guard cannot approve a visitor alone
    --    (0018_fix_guard_cannot_approve_alone.sql)
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        update public.visits set status = 'approved', responded_by = v_guard where id = v_test_visit;
        perform pg_temp._assert(false, 'SECURITY REGRESSION: guard was able to approve a visit alone');
    exception when others then
        -- Caught by one of two independent layers now: the RLS policy
        -- (guard's WITH CHECK only allows inside/exited/expired) or the new
        -- visit_approvals-required trigger check, whichever the planner
        -- evaluates first. Either is a correct deny.
        null; -- expected
    end;
    reset role;

    -- Guard's legitimate actions must still work: approve (as the resident —
    -- visit_approvals must now be inserted BEFORE the visits update, per
    -- 0025's new trigger requirement), then Allow Entry and Exit (as the guard).
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into public.visit_approvals (visit_id, profile_id, decision) values (v_test_visit, v_owner, 'approved');
    update public.visits set status = 'approved', responded_by = v_owner, responded_at = now() where id = v_test_visit;
    reset role;

    perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.visits set status = 'inside', entry_by = v_guard, entry_at = now() where id = v_test_visit;
    perform pg_temp._assert(
        (select status from public.visits where id = v_test_visit) = 'inside',
        'guard should still be able to Allow Entry on an approved visit'
    );
    update public.visits set status = 'exited', exit_by = v_guard, exit_at = now() where id = v_test_visit;
    perform pg_temp._assert(
        (select status from public.visits where id = v_test_visit) = 'exited',
        'guard should still be able to mark Exit'
    );
    reset role;

    -----------------------------------------------------------------
    -- 2b. Regression: guard cannot INSERT a visit pre-set to 'inside'
    --     (0019_fix_visit_insert_status_bypass.sql) — the status
    --     state-machine trigger only fires on UPDATE, never INSERT, so this
    --     is a distinct bug from 2. above, not the same one re-tested.
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by, entry_at, entry_by)
        values (gen_random_uuid(), v_demo_residency, v_unit_a101, '+919997776666', 'Fake Preapproved Visitor', 'guest', 'test/path.jpg', 'inside', v_guard, now(), v_guard);
        perform pg_temp._assert(false, 'SECURITY REGRESSION: guard was able to insert a visit already marked inside, with no resident ever involved');
    exception when insufficient_privilege then
        null; -- expected
    end;
    -- Legitimate path must still work: a guard creating a normal pending visit.
    insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
    values (gen_random_uuid(), v_demo_residency, v_unit_a101, '+919996665555', 'Normal Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);
    reset role;

    -----------------------------------------------------------------
    -- 2c. Regression: a visit can only start 'approved' via
    --     create_preapproved_visit(), and only with a REAL backing record
    --     (0025_fix_visit_approved_insert_and_approval_record.sql)
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (gen_random_uuid(), v_demo_residency, v_unit_a101, '+919995554444', 'Fake Gate Pass Visitor', 'guest', 'test/path.jpg', 'approved', v_guard);
        perform pg_temp._assert(false, 'SECURITY REGRESSION: guard was able to raw-insert an approved visit with no backing record');
    exception when insufficient_privilege then
        null; -- expected
    end;
    begin
        perform public.create_preapproved_visit(
            gen_random_uuid(), v_demo_residency, v_unit_a101, null,
            '+919995554444', 'Fake Pass Visitor', 'guest', null, 1, null, null, null, null, null, 'test/path.jpg',
            null, gen_random_uuid()
        );
        perform pg_temp._assert(false, 'SECURITY REGRESSION: create_preapproved_visit accepted a nonexistent gate pass');
    exception when others then
        null; -- expected
    end;
    reset role;

    declare
        v_pass_id uuid := gen_random_uuid();
        v_preapproved_visit_id uuid := gen_random_uuid();
    begin
        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        insert into public.gate_passes (id, building_id, unit_id, created_by, visitor_name, visitor_phone, code, mode, valid_from, valid_until, max_uses)
        values (v_pass_id, v_demo_residency, v_unit_a101, v_owner, 'Real Guest', '+919994443333', 'TESTCODE', 'one_time', now() - interval '1 hour', now() + interval '1 day', 1);
        reset role;

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        perform public.create_preapproved_visit(
            v_preapproved_visit_id, v_demo_residency, v_unit_a101, null,
            '+919994443333', 'Real Guest', 'guest', null, 1, null, null, null, null, null, 'test/path.jpg',
            null, v_pass_id
        );
        reset role;

        perform pg_temp._assert(
            (select status from public.visits where id = v_preapproved_visit_id) = 'approved',
            'create_preapproved_visit with a real, valid gate pass should succeed'
        );
        perform pg_temp._assert(
            (select uses_count from public.gate_passes where id = v_pass_id) = 1,
            'create_preapproved_visit should consume the gate pass (uses_count incremented)'
        );
    end;

    -----------------------------------------------------------------
    -- 3. First-answer-wins: a second responder's update affects 0 rows
    -----------------------------------------------------------------
    insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
    values (gen_random_uuid(), v_demo_residency, v_unit_a101, '+919998887778', 'Race Test Visitor', 'guest', 'test/path.jpg', 'pending', v_guard)
    returning id into v_test_visit;

    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into public.visit_approvals (visit_id, profile_id, decision) values (v_test_visit, v_owner, 'approved');
    update public.visits set status = 'approved', responded_by = v_owner where id = v_test_visit;
    reset role;

    -- A second "responder" (simulated as the same unit's owner again, since
    -- that's the only linked unit_member in this fixture) tries to respond
    -- again now that status is no longer 'pending' — must affect 0 rows.
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.visits set status = 'rejected', responded_by = v_owner where id = v_test_visit;
    get diagnostics v_rows = row_count;
    perform pg_temp._assert(v_rows = 0, 'first-answer-wins: a second response to an already-answered visit must affect 0 rows');
    reset role;

    -----------------------------------------------------------------
    -- 4. Cross-tenant isolation: Demo Business Hub staff cannot see
    --    Demo Residency's visits/units/building_members
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        (select count(*) from public.visits where building_id = v_demo_residency) = 0,
        'cross-tenant: Demo Business Hub staff must not see Demo Residency visits'
    );
    perform pg_temp._assert(
        (select count(*) from public.units where building_id = v_demo_residency) = 0,
        'cross-tenant: Demo Business Hub staff must not see Demo Residency units'
    );
    perform pg_temp._assert(
        (select count(*) from public.building_members where building_id = v_demo_residency) = 0,
        'cross-tenant: Demo Business Hub staff must not see Demo Residency building_members'
    );
    reset role;

    -----------------------------------------------------------------
    -- 5. A brand-new, unlinked profile sees zero buildings
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        (select count(*) from public.buildings) = 0,
        'a profile with no approved building_members row must see zero buildings'
    );
    reset role;

    -----------------------------------------------------------------
    -- 6. Vendor cannot read the member/visitor directory
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_vendor, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        (select count(*) from public.visitors where building_id = v_demo_residency) = 0,
        'vendor must not be able to read the visitor/repeat-visitor directory'
    );
    reset role;

    -----------------------------------------------------------------
    -- 7a. Regression: a normal user cannot grant themselves super admin
    --     (0020_fix_profile_privilege_escalation.sql) — the most severe
    --     finding of the pass. RLS is row-level, not column-level, so the
    --     fix is a column-level GRANT, not a policy change; verify both the
    --     escalation is blocked AND the legitimate self-edit still works.
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        update public.profiles set is_super_admin = true where id = v_tenant;
        perform pg_temp._assert(false, 'SECURITY REGRESSION: an ordinary user was able to grant themselves is_super_admin');
    exception when insufficient_privilege then
        null; -- expected
    end;
    update public.profiles set full_name = 'Tenant Mehta' where id = v_tenant;
    perform pg_temp._assert(
        (select is_super_admin from public.profiles where id = v_tenant) = false,
        'tenant must still not be super admin after the blocked attempt'
    );
    -- 0026: preferred_language must be self-editable (0020's grant list
    -- excluding it was an unintended side effect, not a deliberate restriction).
    update public.profiles set preferred_language = 'gu' where id = v_tenant;
    perform pg_temp._assert(
        (select preferred_language from public.profiles where id = v_tenant) = 'gu',
        'tenant should be able to update their own preferred_language'
    );
    begin
        update public.profiles set phone = '919990009999' where id = v_tenant;
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a user was able to change their own phone');
    exception when insufficient_privilege then
        null; -- expected
    end;
    reset role;

    -----------------------------------------------------------------
    -- 7b. Regression: the audit log cannot be written directly or edited or
    --     deleted, even by an admin (section 7: "Edit or delete the audit
    --     log") -- 0048 removed the original self-service audit_logs_insert
    --     policy (any authenticated user could insert as long as
    --     actor_id = themselves, which is the opposite of an audit trail);
    --     only the SECURITY DEFINER write_audit_log() trigger path may create
    --     a row now, so this also confirms a real trigger-driven event still
    --     produces one.
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    set local role authenticated;
    declare
        v_log_id uuid;
    begin
        begin
            insert into public.audit_logs (building_id, actor_id, action, entity, entity_id)
            values (v_demo_residency, v_admin, 'test_action', 'test_entity', gen_random_uuid());
            perform pg_temp._assert(false, 'SECURITY REGRESSION: an admin was able to insert an audit_logs row directly (bypassing the trigger-only write path)');
        exception when insufficient_privilege then
            null; -- expected: only write_audit_log() may insert now
        end;

        -- A real trigger-driven event (admin blocks a test phone number) must
        -- still produce a row, proving the lockdown didn't also break
        -- legitimate writes -- blocked_people is simplest here since it has
        -- no extra status-transition prerequisites to satisfy, unlike visits.
        insert into public.blocked_people (building_id, phone, reason, added_by)
        values (v_demo_residency, '+919000000001', 'security_rls.sql fixture', v_admin);
        select id into v_log_id from public.audit_logs
            where entity = 'blocked_people' and action = 'blocked_added'
              and building_id = v_demo_residency
            order by created_at desc limit 1;

        perform pg_temp._assert(
            v_log_id is not null,
            'audit_logs: blocking a test phone number as admin should have produced a blocked_added row via the trigger'
        );

        begin
            update public.audit_logs set action = 'tampered' where id = v_log_id;
            get diagnostics v_rows = row_count;
            perform pg_temp._assert(v_rows = 0, 'SECURITY REGRESSION: an admin was able to edit an audit_logs row');
        exception when insufficient_privilege then
            null; -- also an acceptable deny outcome -- UPDATE is revoked outright, not just RLS-filtered
        end;

        begin
            delete from public.audit_logs where id = v_log_id;
            get diagnostics v_rows = row_count;
            perform pg_temp._assert(v_rows = 0, 'SECURITY REGRESSION: an admin was able to delete an audit_logs row');
        exception when insufficient_privilege then
            null; -- also an acceptable deny outcome -- DELETE is revoked outright, not just RLS-filtered
        end;

        perform pg_temp._assert(
            (select action from public.audit_logs where id = v_log_id) = 'blocked_added',
            'audit_logs row must be unchanged after the blocked tamper attempts'
        );
    end;
    reset role;

    -----------------------------------------------------------------
    -- 7c. Regression: units self-update recursion + column scope
    --     (0021_fix_units_update_member_recursion_and_scope.sql)
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.units set occupancy_status = 'rented' where id = v_unit_a101;
    perform pg_temp._assert(
        (select occupancy_status from public.units where id = v_unit_a101) = 'rented',
        'owner should still be able to toggle their own unit occupancy_status (no recursion)'
    );
    begin
        update public.units set label = 'HACKED-UNIT', building_id = v_hub_id where id = v_unit_a101;
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a unit member was able to change label/building_id on their own unit');
    exception when others then
        null; -- expected (enforce_units_member_update_scope trigger raises a plain exception)
    end;
    reset role;
    -- Admin must retain full edit rights.
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.units set label = 'A-101' where id = v_unit_a101;
    perform pg_temp._assert(
        (select label from public.units where id = v_unit_a101) = 'A-101',
        'admin should still be able to edit any unit column'
    );
    reset role;

    -----------------------------------------------------------------
    -- 7d. Regression: a resident cannot forge an already-"confirmed" payment
    --     (0022_fix_payment_insert_status_forge.sql). The core guarantee —
    --     submitting a payment reference must NOT mark the bill as paid —
    --     already held structurally (nothing auto-syncs bills.status from
    --     payments.status); this closes the smaller but real gap where the
    --     payment audit trail itself could be forged.
    -----------------------------------------------------------------
    declare
        v_bill_id uuid := gen_random_uuid();
    begin
        insert into public.bills (id, building_id, unit_id, bill_type, period_label, amount, status)
        values (v_bill_id, v_demo_residency, v_unit_a101, 'maintenance', 'Dec 2026', 1500, 'unpaid');

        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.payments (bill_id, submitted_by, payment_method, txn_reference, status, confirmed_by, confirmed_at)
            values (v_bill_id, v_owner, 'upi', 'FAKE123', 'confirmed', v_owner, now());
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a resident was able to forge an already-confirmed payment');
        exception when insufficient_privilege then
            null; -- expected
        end;
        insert into public.payments (bill_id, submitted_by, payment_method, txn_reference)
        values (v_bill_id, v_owner, 'upi', 'REAL456');
        perform pg_temp._assert(
            (select status from public.bills where id = v_bill_id) = 'unpaid',
            'a submitted payment must never, by itself, mark the bill as paid'
        );
        reset role;
    end;

    -----------------------------------------------------------------
    -- 8. request_join_by_code: invalid code rejected, admin role rejected,
    --    valid code + resident role succeeds as a pending request
    -----------------------------------------------------------------
    perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        perform public.request_join_by_code('NOTAREALCODE', 'tenant');
        perform pg_temp._assert(false, 'request_join_by_code should reject an invalid code');
    exception when others then
        null; -- expected
    end;
    begin
        perform public.request_join_by_code('HUB12345', 'admin');
        perform pg_temp._assert(false, 'request_join_by_code must never grant admin/committee via a public code');
    exception when others then
        null; -- expected
    end;
    perform public.request_join_by_code('HUB12345', 'vendor');
    perform pg_temp._assert(
        exists (
            select 1 from public.building_members
            where profile_id = v_tenant and building_id = v_hub_id and role = 'vendor' and status = 'pending'
        ),
        'request_join_by_code with a valid code + allowed role should file a pending request'
    );
    reset role;

    -----------------------------------------------------------------
    -- 9. Regression: full-table audit findings
    --    (0027 service_requests, 0028 gate_passes, 0029 messages,
    --     0030 calls, 0031 event_bookings)
    -----------------------------------------------------------------
    declare
        v_cat_id uuid := gen_random_uuid();
        v_vendor_id uuid := gen_random_uuid();
        v_sr_id uuid := gen_random_uuid();
    begin
        insert into public.service_categories (id, building_id, name) values (v_cat_id, v_demo_residency, 'Plumber Test');
        insert into public.vendors (id, building_id, name, phone, profile_id) values (v_vendor_id, v_demo_residency, 'Test Vendor', '+919990001111', v_vendor);
        insert into public.service_requests (id, building_id, unit_id, category_id, description, status, created_by, vendor_id)
        values (v_sr_id, v_demo_residency, v_unit_a101, v_cat_id, 'Leaking tap', 'accepted', v_owner, v_vendor_id);

        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.service_requests (building_id, unit_id, description, status, created_by)
            values (v_demo_residency, v_unit_a101, 'Fake fixed', 'completed', v_owner);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a resident inserted a pre-completed service request');
        exception when insufficient_privilege then
            null;
        end;
        reset role;

        perform set_config('request.jwt.claims', json_build_object('sub', v_vendor, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            update public.service_requests set rating = 5, unit_id = v_unit_b201 where id = v_sr_id;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: vendor rated themselves / hijacked unit_id');
        exception when others then
            null;
        end;
        update public.service_requests set status = 'on_the_way', on_the_way_at = now() where id = v_sr_id;
        perform pg_temp._assert(
            (select status from public.service_requests where id = v_sr_id) = 'on_the_way',
            'vendor should still be able to progress a service request through its legitimate statuses'
        );
        reset role;
    end;

    declare
        v_pass_id uuid := gen_random_uuid();
        v_rows2 int;
    begin
        insert into public.gate_passes (id, building_id, unit_id, created_by, visitor_name, visitor_phone, code, mode, valid_from, valid_until, max_uses, uses_count, status)
        values (v_pass_id, v_demo_residency, v_unit_a101, v_owner, 'Used Guest', '+919993332222', 'USEDCODE2', 'one_time', now() - interval '2 days', now() - interval '1 day', 1, 1, 'expired');

        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        update public.gate_passes set status = 'active', uses_count = 0 where id = v_pass_id;
        get diagnostics v_rows2 = row_count;
        perform pg_temp._assert(v_rows2 = 0, 'SECURITY REGRESSION: an expired one-time gate pass was resurrected');
        reset role;
    end;

    declare
        v_conv_id uuid := gen_random_uuid();
        v_msg_id uuid := gen_random_uuid();
    begin
        insert into public.conversations (id, building_id, member_a, member_b) values (v_conv_id, v_demo_residency, least(v_owner, v_tenant), greatest(v_owner, v_tenant));
        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        insert into public.messages (id, conversation_id, sender_id, body) values (v_msg_id, v_conv_id, v_owner, 'Original message');
        reset role;

        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            update public.messages set body = 'TAMPERED' where id = v_msg_id;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a recipient tampered with the sender''s message body');
        exception when others then
            null;
        end;
        update public.messages set read_at = now() where id = v_msg_id;
        reset role;
        perform pg_temp._assert(
            (select body from public.messages where id = v_msg_id) = 'Original message',
            'message body must be unchanged after the blocked tamper attempt'
        );
    end;

    declare
        v_call_id uuid := gen_random_uuid();
    begin
        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.calls (building_id, caller_id, callee_id, call_type, room_name, status, answered_at, duration_seconds)
            values (v_demo_residency, v_owner, v_tenant, 'voice', 'call-fake', 'answered', now(), 600);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a pre-faked answered call was accepted');
        exception when insufficient_privilege then
            null;
        end;
        insert into public.calls (id, building_id, caller_id, callee_id, call_type, room_name, status)
        values (v_call_id, v_demo_residency, v_owner, v_tenant, 'voice', 'call-real', 'ringing');
        reset role;

        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        update public.calls set status = 'answered', answered_at = now() where id = v_call_id;
        reset role;
        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        update public.calls set status = 'ended', ended_at = now(), duration_seconds = 42 where id = v_call_id;
        reset role;
        perform pg_temp._assert(
            (select status from public.calls where id = v_call_id) = 'ended',
            'legitimate ring->answer->end call flow should still work'
        );
    end;

    declare
        v_event_id uuid := gen_random_uuid();
    begin
        insert into public.events (id, building_id, name, event_at, seat_limit) values (v_event_id, v_demo_residency, 'Test Event', now() + interval '7 days', 10);
        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.event_bookings (event_id, unit_id, profile_id, seats) values (v_event_id, v_unit_a101, v_tenant, 1);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a booking was attributed to a unit the caller has no connection to');
        exception when insufficient_privilege then
            null;
        end;
        insert into public.event_bookings (event_id, unit_id, profile_id, seats) values (v_event_id, v_unit_b201, v_tenant, 1);
        reset role;
    end;

    -- ========== Section 10: user-reported round 2 (0032-0035) ==========

    -- 10a (0032): event_bookings_select widened to a building-wide "who's
    -- attending" list, mirroring a fix already live on the real smartgate
    -- project. A unit member who did NOT make a booking should now be able
    -- to see another unit's booking for the same event (previously only the
    -- booker or an admin could).
    declare
        v_event_id uuid := gen_random_uuid();
        v_booking_count int;
    begin
        insert into public.events (id, building_id, name, event_at, seat_limit)
        values (v_event_id, v_demo_residency, 'Section 10 Event', now() + interval '7 days', 10);
        insert into public.event_bookings (event_id, unit_id, profile_id, seats)
        values (v_event_id, v_unit_a101, v_owner, 1);

        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        select count(*) into v_booking_count from public.event_bookings where event_id = v_event_id and profile_id = v_owner;
        reset role;
        perform pg_temp._assert(
            v_booking_count = 1,
            'event_bookings_select should let any approved building member see another unit''s booking (0032 parity fix)'
        );
    end;

    -- 10b (0033): visits column lock. A guard must not be able to rewrite
    -- visitor identity/destination fields, and the server (not the client)
    -- must own responded_by/entry_by/exit_by and their timestamps.
    declare
        v_visit_id uuid := gen_random_uuid();
    begin
        insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_visit_id, v_demo_residency, v_unit_a101, '+919000001001', 'Section 10 Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);

        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            update public.visits set visitor_phone = '+919999999999' where id = v_visit_id;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: resident rewrote visitor_phone on a pending visit');
        exception when others then
            null;
        end;
        insert into public.visit_approvals (visit_id, profile_id, decision) values (v_visit_id, v_owner, 'approved');
        update public.visits set status = 'approved', responded_by = v_tenant, responded_at = now() where id = v_visit_id;
        reset role;
        perform pg_temp._assert(
            (select responded_by from public.visits where id = v_visit_id) = v_owner,
            'SECURITY REGRESSION: server did not override a forged responded_by with the real caller'
        );

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            update public.visits set unit_id = v_unit_b201, visitor_name = 'Hacked Name' where id = v_visit_id;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: guard rewrote unit_id/visitor_name on an approved visit');
        exception when others then
            null;
        end;
        update public.visits set status = 'inside', entry_by = v_vendor, entry_at = '2020-01-01' where id = v_visit_id;
        reset role;
        perform pg_temp._assert(
            (select entry_by from public.visits where id = v_visit_id) = v_guard
            and (select entry_at from public.visits where id = v_visit_id) > now() - interval '1 minute',
            'SECURITY REGRESSION: server did not override a forged entry_by/entry_at with the real caller/time'
        );

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            update public.visits set entry_by = v_vendor where id = v_visit_id;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: guard retroactively edited entry_by with no status change');
        exception when others then
            null;
        end;
        reset role;

        perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
        set local role authenticated;
        update public.visits set visitor_name = 'Admin Corrected Name' where id = v_visit_id;
        reset role;
        perform pg_temp._assert(
            (select visitor_name from public.visits where id = v_visit_id) = 'Admin Corrected Name',
            'admin should still have full override power on visits (0018 design, unchanged by 0033)'
        );
    end;

    -- 10c (0034): approval by phone must require a real named approved
    -- member, must only be callable by a guard/admin, and must correctly
    -- attribute the decision to the named resident while recording who
    -- actually took the call.
    declare
        v_visit_id uuid := gen_random_uuid();
        v_owner_name text;
    begin
        select full_name into v_owner_name from public.profiles where id = v_owner;
        insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_visit_id, v_demo_residency, v_unit_a101, '+919000001002', 'Phone Approval Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);

        perform set_config('request.jwt.claims', json_build_object('sub', v_vendor, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            perform public.approve_visit_by_phone(v_visit_id, 'approved', v_owner_name);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a vendor was able to record a phone approval');
        exception when others then
            null;
        end;
        reset role;

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            perform public.approve_visit_by_phone(v_visit_id, 'approved', 'Totally Fake Person');
            perform pg_temp._assert(false, 'SECURITY REGRESSION: approve_visit_by_phone accepted a nonexistent approver name');
        exception when others then
            null;
        end;
        perform public.approve_visit_by_phone(v_visit_id, 'approved', lower(v_owner_name));
        reset role;

        perform pg_temp._assert(
            (select status from public.visits where id = v_visit_id) = 'approved'
            and (select responded_by from public.visits where id = v_visit_id) = v_owner,
            'a valid phone approval should approve the visit and attribute it to the named resident'
        );
        perform pg_temp._assert(
            exists (
                select 1 from public.visit_approvals
                where visit_id = v_visit_id and profile_id = v_owner and decision = 'approved'
                  and method = 'phone' and recorded_by = v_guard
            ),
            'visit_approvals should record method=phone and recorded_by=the guard who took the call'
        );
    end;

    -- 10d (0035): create_preapproved_visit must reject a blocked visitor and
    -- a daily_help pass outside its allowed hours (including a window that
    -- wraps past midnight), and must still succeed within a valid window.
    declare
        v_blocked_phone text := '+919888877776';
        v_dh_out_id uuid := gen_random_uuid();
        v_dh_wrap_id uuid := gen_random_uuid();
        v_local_now time := (now() at time zone 'Asia/Kolkata')::time;
    begin
        insert into public.blocked_people (building_id, phone, reason, added_by)
        values (v_demo_residency, v_blocked_phone, 'Section 10 block', v_owner);
        insert into public.daily_help (id, building_id, unit_id, name, phone, allowed_from, allowed_to, status, created_by)
        values (v_dh_out_id, v_demo_residency, v_unit_a101, 'Section10 Off Hours', '+919888800011',
            (v_local_now + interval '3 hours')::time, (v_local_now + interval '4 hours')::time, 'active', v_owner);
        insert into public.daily_help (id, building_id, unit_id, name, phone, allowed_from, allowed_to, status, created_by)
        values (v_dh_wrap_id, v_demo_residency, v_unit_a101, 'Section10 Wrap Hours', '+919888800012',
            (v_local_now - interval '1 hour')::time, (v_local_now + interval '1 hour')::time, 'active', v_owner);

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            perform public.create_preapproved_visit(
                gen_random_uuid(), v_demo_residency, v_unit_a101, null, v_blocked_phone, 'Blocked Guy', 'guest',
                null, 1, null, null, null, null, null, 'test/path.jpg', null, gen_random_uuid()
            );
            perform pg_temp._assert(false, 'SECURITY REGRESSION: create_preapproved_visit let a blocked visitor through');
        exception when others then
            null;
        end;
        begin
            perform public.create_preapproved_visit(
                gen_random_uuid(), v_demo_residency, v_unit_a101, null, '+919888800011', 'Section10 Off Hours',
                'daily_help', null, 1, null, null, null, null, null, 'test/path.jpg', v_dh_out_id, null
            );
            perform pg_temp._assert(false, 'SECURITY REGRESSION: create_preapproved_visit let a daily_help visit through outside allowed hours');
        exception when others then
            null;
        end;
        perform public.create_preapproved_visit(
            gen_random_uuid(), v_demo_residency, v_unit_a101, null, '+919888800012', 'Section10 Wrap Hours',
            'daily_help', null, 1, null, null, null, null, null, 'test/path.jpg', v_dh_wrap_id, null
        );
        reset role;
        perform pg_temp._assert(
            (select status from public.visits where daily_help_id = v_dh_wrap_id) = 'approved',
            'a midnight-wraparound allowed-hours window that covers "now" should still succeed'
        );
    end;

    -- ========== Section 11: user-reported round 3 (0036-0039) ==========

    -- 11a (0036): no function in public may have more than one overload --
    -- guards against the exact drift class that produced the stray
    -- 16-argument create_preapproved_visit.
    -- Excludes functions owned by an extension (pg_depend deptype='e') --
    -- pgcrypto legitimately ships several same-named, multi-signature
    -- functions (e.g. pgp_sym_decrypt_bytea/2 and /3), and depending on how
    -- a given environment loads it, those can land in `public` rather than
    -- a separate `extensions` schema (this happens in the PGlite replay
    -- harness, scripts/test-migration-replay.mjs). Only hand-authored
    -- functions in this schema should ever have exactly one signature.
    perform pg_temp._assert(
        not exists (
            select 1 from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public'
              and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
            group by p.proname having count(*) > 1
        ),
        'SECURITY REGRESSION: a function in public has more than one overload (stray signature drift)'
    );

    -- 11b (0037): a direct client insert into visit_approvals must not be able
    -- to set method/recorded_by/approver_name -- those three may only ever be
    -- set by approve_visit_by_phone(), which bypasses this policy entirely.
    declare
        v_visit_id uuid := gen_random_uuid();
    begin
        insert into public.visits (id, building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_visit_id, v_demo_residency, v_unit_a101, '+919000003001', 'Section 11 Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);

        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.visit_approvals (visit_id, profile_id, decision, method, recorded_by, approver_name)
            values (v_visit_id, v_owner, 'approved', 'phone', v_guard, 'Owner Shah');
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a resident forged a phone-method approval via direct insert');
        exception when others then
            null;
        end;
        insert into public.visit_approvals (visit_id, profile_id, decision) values (v_visit_id, v_owner, 'approved');
        reset role;
        perform pg_temp._assert(
            (select method from public.visit_approvals where visit_id = v_visit_id and profile_id = v_owner) = 'app',
            'a normal in-app approval insert should still succeed with method defaulting to app'
        );
    end;

    -- 11c (0038): blocked-list phone matching must be format-independent, and
    -- must now also apply to a normal (non-preapproved) pending visit insert,
    -- not just create_preapproved_visit().
    declare
        v_blocked_id uuid;
    begin
        insert into public.blocked_people (building_id, phone, reason, added_by)
        values (v_demo_residency, '9888877001', 'Section 11 block (bare 10-digit)', v_owner)
        returning id into v_blocked_id;

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;

        -- same person, three different formats, must all match the bare-10-digit block
        begin
            insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
            values (v_demo_residency, v_unit_a101, '+919888877001', 'Blocked E164', 'guest', 'test/path.jpg', 'pending', v_guard);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a normal visit insert let a blocked +91-format visitor through');
        exception when insufficient_privilege then
            null;
        end;
        begin
            insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
            values (v_demo_residency, v_unit_a101, '919888877001', 'Blocked bare 91', 'guest', 'test/path.jpg', 'pending', v_guard);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a normal visit insert let a blocked bare-91-format visitor through');
        exception when insufficient_privilege then
            null;
        end;

        -- an unrelated visitor must still be insertable (the check isn't overly broad)
        insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_demo_residency, v_unit_a101, '+919888877002', 'Not Blocked', 'guest', 'test/path.jpg', 'pending', v_guard);
        reset role;

        begin
            perform public.create_preapproved_visit(
                gen_random_uuid(), v_demo_residency, v_unit_a101, null, '9888877001', 'Blocked via RPC', 'guest',
                null, 1, null, null, null, null, null, 'test/path.jpg', null, gen_random_uuid()
            );
            perform pg_temp._assert(false, 'SECURITY REGRESSION: create_preapproved_visit let a blocked bare-10-digit visitor through');
        exception when others then
            null;
        end;
    end;

    -- 11d (0039): a server-side trigger (not client JS) must exist on
    -- visit_approvals to notify the unit on a phone approval.
    perform pg_temp._assert(
        exists (
            select 1 from pg_trigger t
            join pg_class c on c.oid = t.tgrelid
            where c.relname = 'visit_approvals' and t.tgname = 'trg_notify_unit_on_phone_approval' and not t.tgisinternal
        ),
        'SECURITY REGRESSION: no server-side trigger notifies the unit on a phone approval'
    );

    -- ========== Section 12: new-building defaults (0040) ==========
    -- A newly created building must come with a gate, delivery companies, and
    -- service categories -- otherwise guard-entry/service-request flows are
    -- unusable until someone manually seeds them (as only the one hardcoded
    -- sample building ever had, via 0007/0013).
    declare
        v_new_building_id uuid;
    begin
        insert into public.buildings (name, type, address) values ('Section 12 Test Building', 'residential', 'Test Address')
        returning id into v_new_building_id;

        perform pg_temp._assert(
            (select count(*) from public.gates where building_id = v_new_building_id) = 1,
            'a new building should be auto-seeded with exactly one default gate'
        );
        perform pg_temp._assert(
            (select count(*) from public.delivery_companies where building_id = v_new_building_id) = 7,
            'a new building should be auto-seeded with the default delivery company list'
        );
        perform pg_temp._assert(
            (select count(*) from public.service_categories where building_id = v_new_building_id) = 13,
            'a new building should be auto-seeded with the default service category list'
        );
    end;

    -- ========== Section 13: explicit replay-parity tests (0041 follow-up) ==========
    -- Requested directly: a rejected member must get zero rows from
    -- my_unit_ids() ITSELF (section 1c already tests the downstream effect
    -- via visits; this tests the function's own return set directly), and
    -- is_my_vendor_request() must exist and must never be callable by anon.
    declare
        v_unit_count int;
    begin
        update public.building_members set status = 'rejected' where profile_id = v_tenant and building_id = v_demo_residency;

        perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
        set local role authenticated;
        select count(*) into v_unit_count from public.my_unit_ids();
        reset role;

        perform pg_temp._assert(
            v_unit_count = 0,
            'SECURITY REGRESSION: my_unit_ids() returned rows for a rejected building member'
        );

        update public.building_members set status = 'approved' where profile_id = v_tenant and building_id = v_demo_residency;
    end;

    perform pg_temp._assert(
        exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'is_my_vendor_request'),
        'is_my_vendor_request() must exist'
    );

    set local role anon;
    begin
        perform public.is_my_vendor_request(gen_random_uuid());
        perform pg_temp._assert(false, 'SECURITY REGRESSION: anon was able to call is_my_vendor_request()');
    exception when insufficient_privilege then
        null;
    end;
    reset role;

    -- ========== Section 13: 0058 harden_audit_photo_privacy ==========

    -- 13a. write_audit_log() must be uncallable by anon AND by a normal
    -- logged-in user -- it is reachable ONLY from inside the SECURITY
    -- DEFINER audit triggers, never directly.
    set local role anon;
    begin
        perform public.write_audit_log(v_demo_residency, v_admin, 'forged', 'profiles', gen_random_uuid(), null, null);
        perform pg_temp._assert(false, 'SECURITY REGRESSION: anon was able to call write_audit_log() directly');
    exception when insufficient_privilege then
        null;
    end;
    reset role;

    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        perform public.write_audit_log(v_demo_residency, v_owner, 'forged', 'profiles', gen_random_uuid(), null, null);
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a normal logged-in user (Owner Shah) was able to call write_audit_log() directly');
    exception when insufficient_privilege then
        null;
    end;
    reset role;

    -- 13b. A visit cannot be created without a photo.
    perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_demo_residency, v_unit_a101, '+919000000099', 'No Photo Test', 'guest', null, 'pending', v_guard);
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a visit was created with no photo');
    exception when others then
        perform pg_temp._assert(sqlerrm like '%visitor photo is required%', 'unexpected error on no-photo visit insert: ' || sqlerrm);
    end;
    begin
        insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_demo_residency, v_unit_a101, '+919000000099', 'Empty Photo Test', 'guest', '', 'pending', v_guard);
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a visit was created with an empty-string photo');
    exception when others then
        perform pg_temp._assert(sqlerrm like '%visitor photo is required%', 'unexpected error on empty-photo visit insert: ' || sqlerrm);
    end;
    reset role;

    -- 13c. A guard or admin cannot clear an existing photo; only a service-role
    -- caller with no auth.uid() (the cleanup job) can.
    declare
        v_photo_test_visit uuid;
    begin
        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
        values (v_demo_residency, v_unit_a101, '+919000000098', 'Photo Lock Test', 'guest', 'test/photo-lock.jpg', 'pending', v_guard)
        returning id into v_photo_test_visit;

        begin
            update public.visits set photo_path = null where id = v_photo_test_visit;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a guard was able to clear a visit photo');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%photo cannot be changed or removed%', 'unexpected error on guard photo-clear: ' || sqlerrm);
        end;

        perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
        begin
            update public.visits set photo_path = null where id = v_photo_test_visit;
            perform pg_temp._assert(false, 'SECURITY REGRESSION: an admin was able to clear a visit photo');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%photo cannot be changed or removed%', 'unexpected error on admin photo-clear: ' || sqlerrm);
        end;
        reset role;

        -- The cleanup job runs with the service role and no JWT at all --
        -- simulated here by clearing the JWT claims (auth.uid() reads null)
        -- while running as the ambient connection role, which satisfies the
        -- trigger's `current_user in ('service_role', 'postgres')` escape hatch
        -- exactly as a real service-role connection would.
        perform set_config('request.jwt.claims', '{}', true);
        update public.visits set photo_path = null where id = v_photo_test_visit;
        perform pg_temp._assert(
            (select photo_path from public.visits where id = v_photo_test_visit) is null,
            'the cleanup job (service role, no auth.uid()) should be able to clear a visit photo'
        );
    end;

    -- 13d. Phone numbers do not leak between buildings: passing a DIFFERENT
    -- building's id than the one the viewee actually belongs to must return
    -- false, even for a caller who legitimately administers that other
    -- building.
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        public.profile_phone_visible(v_staff, v_demo_residency) = false,
        'SECURITY REGRESSION: profile_phone_visible() returned true for Reception Desai (Business Hub) against Demo Residency''s building id'
    );
    reset role;

    -- 13e. A vendor cannot list residents -- building_members_select_peer now
    -- only ever surfaces admin/committee/guard rows (plus the vendor's own row
    -- via the separate self policy) to a vendor, never a tenant/landlord/staff
    -- row belonging to someone else.
    perform set_config('request.jwt.claims', json_build_object('sub', v_vendor, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform pg_temp._assert(
        (select count(*) from public.building_members where building_id = v_demo_residency and role in ('tenant', 'landlord') and profile_id <> v_vendor) = 0,
        'SECURITY REGRESSION: Vendor Kumar can list resident (tenant/landlord) rows in building_members'
    );
    perform pg_temp._assert(
        (select count(*) from public.building_members where building_id = v_demo_residency and role in ('admin', 'guard')) > 0,
        'a vendor should still see the office/guard contacts in building_members'
    );
    reset role;

    -- 13f. Adding a member is logged. admin-add-member (the real add-member
    -- path) authenticates the calling admin via their own JWT, then performs
    -- the actual insert with the SERVICE ROLE (building_members has no
    -- "admin inserts for someone else" policy -- only self-insert -- so this
    -- is the only way an admin adds a member directly). That means auth.uid()
    -- is null at insert time and the real admin's id is passed explicitly as
    -- approved_by instead -- simulated here the same way, by clearing the JWT
    -- claims before the insert.
    declare
        v_new_member_id uuid;
        v_logged_actor uuid;
    begin
        perform set_config('request.jwt.claims', '{}', true);
        insert into public.building_members (building_id, profile_id, role, status, approved_by)
        values (v_demo_residency, v_staff, 'tenant', 'approved', v_admin)
        returning id into v_new_member_id;

        select actor_id into v_logged_actor from public.audit_logs
            where entity = 'building_members' and entity_id = v_new_member_id and action = 'member_added'
            order by created_at desc limit 1;

        perform pg_temp._assert(v_logged_actor is not null, 'adding a member should write a member_added audit_logs row');
        perform pg_temp._assert(
            v_logged_actor = v_admin,
            'audit actor for a member add should resolve to the real admin via approved_by (no auth.uid() under service role) -- got ' || coalesce(v_logged_actor::text, 'null')
        );
    end;

    -- 13g. The audit actor is the real logged-in user -- when an admin
    -- approves/updates a member directly under THEIR OWN authenticated
    -- session (building_members_update_admin allows this), auth.uid() is
    -- real and must win over a stale/different approved_by value in the same
    -- statement, which is exactly the bug 0058 fixed (the old trigger used
    -- coalesce(approved_by, auth.uid()) -- approved_by first).
    declare
        v_logged_actor uuid;
    begin
        perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
        set local role authenticated;
        update public.building_members set role = 'landlord', approved_by = v_super_admin
            where building_id = v_demo_residency and profile_id = v_staff;
        reset role;

        select actor_id into v_logged_actor from public.audit_logs
            where entity = 'building_members' and action = 'member_updated'
              and (after->>'role') = 'landlord'
            order by created_at desc limit 1;

        perform pg_temp._assert(
            v_logged_actor = v_admin,
            'SECURITY REGRESSION: audit actor should be the real logged-in admin, not the (different) approved_by value written in the same statement -- got ' || coalesce(v_logged_actor::text, 'null')
        );
    end;

    -- 13h. Completeness net: anon must never be able to execute ANY
    -- SECURITY DEFINER function in public, full stop -- not just the ones
    -- this file remembers to name individually.
    declare
        f record;
        v_leaky_functions text[] := '{}';
    begin
        for f in
            select p.oid, p.proname, pg_get_function_identity_arguments(p.oid) as args
            from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prosecdef
        loop
            if has_function_privilege('anon', f.oid, 'EXECUTE') then
                v_leaky_functions := array_append(v_leaky_functions, f.proname || '(' || f.args || ')');
            end if;
        end loop;

        perform pg_temp._assert(
            array_length(v_leaky_functions, 1) is null,
            'SECURITY REGRESSION: anon can execute these SECURITY DEFINER functions: ' || array_to_string(v_leaky_functions, ', ')
        );
    end;

    -- ========== Section 14: 0060 enforce_building_boundaries ==========

    -- 14a. A guard cannot create a visit for another building's flat: the
    -- visit's own building_id is the guard's real (Demo Residency) building
    -- -- so any building-membership RLS check passes -- but unit_id points at
    -- a unit that actually belongs to the Business Hub building.
    declare
        v_hub_unit_id uuid;
    begin
        select id into v_hub_unit_id from public.units where building_id = v_hub_id and label = 'Shop G-01';
        perform pg_temp._assert(v_hub_unit_id is not null, 'fixture problem: Business Hub unit "Shop G-01" not found');

        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by)
            values (v_demo_residency, v_hub_unit_id, '+919000000097', 'Cross Building Visitor', 'guest', 'test/path.jpg', 'pending', v_guard);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a visit was created for a unit belonging to a different building');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%unit does not belong to this building%', 'unexpected error on cross-building visit insert: ' || sqlerrm);
        end;
        reset role;

        -- 14b. Same boundary, mirrored across gate passes, SOS alerts, bills,
        -- vehicles and service requests -- all driven by the same generic
        -- trigger (0060's DO block attaches it to every table with both a
        -- unit_id and a building_id column).
        perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
        set local role authenticated;

        begin
            insert into public.gate_passes (building_id, unit_id, created_by, visitor_name, visitor_phone, code, mode, valid_from, valid_until, max_uses)
            values (v_demo_residency, v_hub_unit_id, v_owner, 'Cross Building Guest', '+919000000096', 'XBUILD01', 'one_time', now(), now() + interval '1 day', 1);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a gate pass was created for a unit belonging to a different building');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%unit does not belong to this building%', 'unexpected error on cross-building gate_passes insert: ' || sqlerrm);
        end;

        begin
            insert into public.sos_alerts (building_id, unit_id, raised_by) values (v_demo_residency, v_hub_unit_id, v_owner);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: an SOS alert was created for a unit belonging to a different building');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%unit does not belong to this building%', 'unexpected error on cross-building sos_alerts insert: ' || sqlerrm);
        end;

        begin
            insert into public.vehicles (building_id, unit_id, profile_id, plate_number)
            values (v_demo_residency, v_hub_unit_id, v_owner, 'GJ01XB0001');
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a vehicle was created for a unit belonging to a different building');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%unit does not belong to this building%', 'unexpected error on cross-building vehicles insert: ' || sqlerrm);
        end;

        begin
            insert into public.service_requests (building_id, unit_id, description, created_by)
            values (v_demo_residency, v_hub_unit_id, 'Cross building request', v_owner);
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a service request was created for a unit belonging to a different building');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%unit does not belong to this building%', 'unexpected error on cross-building service_requests insert: ' || sqlerrm);
        end;
        reset role;

        -- bills can only ever be inserted by a building admin (bills_write_admin) --
        -- same trigger, exercised under the role that can actually reach it.
        perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
        set local role authenticated;
        begin
            insert into public.bills (building_id, unit_id, bill_type, period_label, amount, status)
            values (v_demo_residency, v_hub_unit_id, 'maintenance', 'Section14 Cross Building', 1200, 'unpaid');
            perform pg_temp._assert(false, 'SECURITY REGRESSION: a bill was created for a unit belonging to a different building');
        exception when others then
            perform pg_temp._assert(sqlerrm like '%unit does not belong to this building%', 'unexpected error on cross-building bills insert: ' || sqlerrm);
        end;
        reset role;
    end;

    -- 14c. A new visit cannot arrive with answer/entry/exit fields already
    -- filled in -- enforce_new_visit() must null them out on INSERT whenever
    -- a real user (not the service role) is the one creating it.
    declare
        v_forged_visit uuid;
    begin
        perform set_config('request.jwt.claims', json_build_object('sub', v_guard, 'role', 'authenticated')::text, true);
        set local role authenticated;
        insert into public.visits (building_id, unit_id, visitor_phone, visitor_name, visit_type, photo_path, status, created_by,
            responded_by, responded_at, entry_by, entry_at, exit_by, exit_at)
        values (v_demo_residency, v_unit_a101, '+919000000095', 'Prefilled Fields Test', 'guest', 'test/path.jpg', 'pending', v_guard,
            v_owner, now(), v_guard, now(), v_guard, now())
        returning id into v_forged_visit;
        reset role;

        perform pg_temp._assert(
            (select responded_by is null and responded_at is null and entry_by is null and entry_at is null
                    and exit_by is null and exit_at is null
             from public.visits where id = v_forged_visit),
            'SECURITY REGRESSION: a new visit was inserted with answer/entry/exit fields already filled in'
        );
    end;

    -- 14d. Chat/calls require two approved members of the SAME building --
    -- Super Admin (v_super_admin) is never inserted into building_members at
    -- all (the role is a global profiles.is_super_admin flag, not a
    -- per-building membership -- confirmed nowhere else in this file), so a
    -- Demo-Residency-scoped conversation/call naming him must be rejected.
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.conversations (building_id, member_a, member_b)
        values (v_demo_residency, least(v_owner, v_super_admin), greatest(v_owner, v_super_admin));
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a conversation was created with someone who is not an approved building member');
    exception when others then
        perform pg_temp._assert(sqlerrm like '%approved members of this building%', 'unexpected error on conversation insert with a non-member: ' || sqlerrm);
    end;
    begin
        insert into public.calls (building_id, caller_id, callee_id, call_type, room_name, status)
        values (v_demo_residency, v_owner, v_super_admin, 'voice', 'call-non-member', 'ringing');
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a call was created with someone who is not an approved building member');
    exception when others then
        perform pg_temp._assert(sqlerrm like '%approved members of this building%', 'unexpected error on call insert with a non-member: ' || sqlerrm);
    end;
    reset role;

    -- 14e. A vendor may contact only the office (admin/committee/guard) and
    -- their own customers -- reusing the real Section 7-area fixture where
    -- Vendor Kumar is already assigned to Owner Shah's "Leaking tap" service
    -- request, so Owner Shah is a genuine existing customer here.
    perform set_config('request.jwt.claims', json_build_object('sub', v_vendor, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into public.calls (building_id, caller_id, callee_id, call_type, room_name, status)
    values (v_demo_residency, v_vendor, v_owner, 'voice', 'call-vendor-customer', 'ringing');
    insert into public.calls (building_id, caller_id, callee_id, call_type, room_name, status)
    values (v_demo_residency, v_vendor, v_admin, 'voice', 'call-vendor-office-admin', 'ringing');
    insert into public.calls (building_id, caller_id, callee_id, call_type, room_name, status)
    values (v_demo_residency, v_vendor, v_guard, 'voice', 'call-vendor-office-guard', 'ringing');
    begin
        insert into public.calls (building_id, caller_id, callee_id, call_type, room_name, status)
        values (v_demo_residency, v_vendor, v_tenant, 'voice', 'call-vendor-not-customer', 'ringing');
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a vendor was able to call a resident who is neither the office nor their own customer');
    exception when others then
        perform pg_temp._assert(sqlerrm like '%Vendors can contact only the office, guards and their own customers%', 'unexpected error on vendor-to-non-customer call insert: ' || sqlerrm);
    end;
    reset role;
    perform pg_temp._assert(
        (select count(*) from public.calls where room_name in ('call-vendor-customer', 'call-vendor-office-admin', 'call-vendor-office-guard')) = 3,
        'a vendor calling their own customer, an admin, or a guard should all succeed'
    );

    -- 14f. Nobody can request the admin or committee role for themselves --
    -- Reception Desai (approved elsewhere, but not yet a member of Demo
    -- Residency at all) tries to self-register there as admin/committee.
    perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.building_members (building_id, profile_id, role, status) values (v_demo_residency, v_staff, 'admin', 'pending');
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a user was able to self-request the admin role');
    exception when insufficient_privilege then
        null;
    end;
    begin
        insert into public.building_members (building_id, profile_id, role, status) values (v_demo_residency, v_staff, 'committee', 'pending');
        perform pg_temp._assert(false, 'SECURITY REGRESSION: a user was able to self-request the committee role');
    exception when insufficient_privilege then
        null;
    end;
    -- not overly broad: a legitimate self-registration role must still work.
    insert into public.building_members (building_id, profile_id, role, status) values (v_demo_residency, v_staff, 'guard', 'pending');
    reset role;
    perform pg_temp._assert(
        exists (select 1 from public.building_members where building_id = v_demo_residency and profile_id = v_staff and role = 'guard' and status = 'pending'),
        'a legitimate self-registration (pending guard) should still succeed after the admin/committee lockdown'
    );

    raise notice 'ALL SECURITY ASSERTIONS PASSED';
end $$;

rollback;
