-- Requires 051. Synthetic users and all changes roll back.
BEGIN;
SELECT set_config('test.personal.pro',gen_random_uuid()::TEXT,TRUE),
 set_config('test.personal.owner',gen_random_uuid()::TEXT,TRUE),
 set_config('test.personal.member',gen_random_uuid()::TEXT,TRUE);
INSERT INTO auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
SELECT current_setting('test.personal.'||key)::UUID,'personal-plan-smoke-'||gen_random_uuid()||'@example.invalid',
 jsonb_build_object('plan',CASE key WHEN 'pro' THEN 'pro' WHEN 'owner' THEN 'enterprise' ELSE 'free' END,
 'subscription_status','active'),'{}'::JSONB
FROM unnest(ARRAY['pro','owner','member']) items(key);
INSERT INTO access_assignments(user_id,plan_id,status,valid_until,limit_overrides)
VALUES(current_setting('test.personal.pro')::UUID,'pro','active',now()+INTERVAL '1 day','{"checksPerDay":123}');
SELECT set_config('request.jwt.claim.sub',current_setting('test.personal.pro'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ DECLARE snapshot JSONB; BEGIN
 snapshot:=current_personal_entitlement_v1();
 IF snapshot->>'plan'<>'pro' OR snapshot->>'entitlement_scope'<>'personal'
 OR snapshot->>'organization_id' IS NOT NULL OR snapshot->'limits'->>'checksPerDay'<>'123' THEN
   RAISE EXCEPTION 'Personal Pro assignment or overrides were lost'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.personal.owner'),TRUE);
SET LOCAL ROLE authenticated;
SELECT set_config('test.personal.org',create_organization_v2('Personal isolation fixture')::TEXT,TRUE);
RESET ROLE;
INSERT INTO organization_members(organization_id,user_id,role)
VALUES(current_setting('test.personal.org')::UUID,current_setting('test.personal.member')::UUID,'employee');
SELECT set_config('request.jwt.claim.sub',current_setting('test.personal.member'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ DECLARE snapshot JSONB; BEGIN
 IF current_entitlement_v4()->>'plan'<>'enterprise' THEN RAISE EXCEPTION 'Fixture has no Enterprise workspace'; END IF;
 snapshot:=current_personal_entitlement_v1();
 IF snapshot->>'plan'<>'free' OR snapshot->>'entitlement_scope'<>'personal' OR snapshot->>'organization_id' IS NOT NULL THEN
   RAISE EXCEPTION 'Corporate Enterprise leaked into personal workspace'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.personal.pro'),TRUE);
UPDATE access_assignments SET status='paused',valid_until=now()-INTERVAL '1 second'
WHERE user_id=current_setting('test.personal.pro')::UUID;
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF current_personal_entitlement_v1()->>'subscription_status'<>'paused' THEN RAISE EXCEPTION 'Expired assignment was hidden'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF has_function_privilege('anon','current_personal_entitlement_v1()','EXECUTE') THEN RAISE EXCEPTION 'Anonymous personal tariff access'; END IF;
END $$;
SELECT 'PASS: personal Pro, overrides, corporate isolation, expiry and authentication' AS result;
ROLLBACK;
