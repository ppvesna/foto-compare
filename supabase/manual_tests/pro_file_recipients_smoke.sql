-- Requires 052–053. Every fixture and group rolls back; no emails are sent.
BEGIN;
SELECT set_config('test.files.a',gen_random_uuid()::TEXT,TRUE),
 set_config('test.files.b',gen_random_uuid()::TEXT,TRUE),set_config('test.files.c',gen_random_uuid()::TEXT,TRUE);
INSERT INTO auth.users(id,email,email_confirmed_at,raw_app_meta_data,raw_user_meta_data)
SELECT current_setting('test.files.'||key)::UUID,'file-sharing-'||gen_random_uuid()||'@example.invalid',now(),
 '{"plan":"pro","subscription_status":"active"}'::JSONB,'{}'::JSONB
FROM unnest(ARRAY['a','b','c']) items(key);
SELECT set_config('request.jwt.claim.sub',current_setting('test.files.a'),TRUE);
SET LOCAL ROLE authenticated;
SELECT set_config('test.files.group',pro_create_group_v1('File sharing fixture',ARRAY[current_setting('test.files.b')::UUID])::TEXT,TRUE);
DO $$ BEGIN
 BEGIN
   PERFORM pro_file_recipients_v1(current_setting('test.files.group')::UUID);
   RAISE EXCEPTION 'Private email exposed without recipient consent';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Recipients have not enabled cloud file sharing' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.files.b'),TRUE);
SET LOCAL ROLE authenticated;
SELECT set_personal_cloud_share_email_v1('published-cloud@example.invalid');
DO $$ BEGIN
 IF personal_cloud_share_email_v1() IS DISTINCT FROM 'published-cloud@example.invalid' THEN RAISE EXCEPTION 'Own sharing profile not saved'; END IF;
 BEGIN
   PERFORM 1 FROM personal_cloud_sharing_profiles;
   RAISE EXCEPTION 'Direct sharing profile table access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.files.a'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF (SELECT count(*) FROM pro_file_recipients_v1(current_setting('test.files.group')::UUID))<>1 THEN
   RAISE EXCEPTION 'Recipients do not contain exactly the peer'; END IF;
 IF (SELECT email FROM pro_file_recipients_v1(current_setting('test.files.group')::UUID)) IS DISTINCT FROM 'published-cloud@example.invalid' THEN
   RAISE EXCEPTION 'Wrong sharing email or private Auth email exposed'; END IF;
 IF personal_cloud_share_email_v1() IS NOT NULL THEN RAISE EXCEPTION 'Own profile lookup leaked peer profile'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.files.c'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
   PERFORM pro_file_recipients_v1(current_setting('test.files.group')::UUID);
   RAISE EXCEPTION 'Outsider received member emails';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pro conversation access denied' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.files.a'),TRUE);
SET LOCAL ROLE authenticated;
SELECT pro_update_group_v1(current_setting('test.files.group')::UUID,'Updated fixture',ARRAY[current_setting('test.files.c')::UUID]);
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.files.b'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
   PERFORM pro_file_recipients_v1(current_setting('test.files.group')::UUID);
   RAISE EXCEPTION 'Removed member received emails';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pro conversation access denied' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF has_function_privilege('anon','pro_file_recipients_v1(UUID)','EXECUTE') THEN RAISE EXCEPTION 'Anonymous email access'; END IF;
END $$;
SELECT 'PASS: sharing recipients restricted to current Pro conversation' AS result;
ROLLBACK;
