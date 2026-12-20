-- Run in a transaction after migration 049. All test users and changes roll back.
BEGIN;
SELECT set_config('test.pro.a',gen_random_uuid()::TEXT,TRUE),
       set_config('test.pro.b',gen_random_uuid()::TEXT,TRUE),
       set_config('test.pro.c',gen_random_uuid()::TEXT,TRUE),
       set_config('test.pro.free',gen_random_uuid()::TEXT,TRUE),
       set_config('test.pro.enterprise',gen_random_uuid()::TEXT,TRUE);
INSERT INTO auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
SELECT current_setting('test.pro.'||key)::UUID,'pro-smoke-'||key||'-'||gen_random_uuid()::TEXT||'@example.invalid',
  jsonb_build_object('plan',CASE WHEN key='free' THEN 'free' WHEN key='enterprise' THEN 'enterprise' ELSE 'pro' END,
    'subscription_status','active','access_valid_until',now()+INTERVAL '1 day'), '{}'::JSONB
FROM unnest(ARRAY['a','b','c','free','enterprise']) AS items(key);
INSERT INTO user_profiles(user_id,email,nickname,display_name)
SELECT current_setting('test.pro.'||key)::UUID,(SELECT email FROM auth.users WHERE id=current_setting('test.pro.'||key)::UUID),'pro_'||substring(current_setting('test.pro.'||key) from 1 for 8),'Test Pro'
FROM unnest(ARRAY['a','b','c','free','enterprise']) AS items(key)
ON CONFLICT(user_id) DO UPDATE SET nickname=EXCLUDED.nickname, display_name=EXCLUDED.display_name;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.a'),TRUE);
SET LOCAL ROLE authenticated;
SELECT set_config('test.pro.group',pro_create_group_v1('Pro smoke',ARRAY[
  current_setting('test.pro.b')::UUID])::TEXT,TRUE);
DO $$ BEGIN
 IF (SELECT count(*) FROM pro_list_members_v1(current_setting('test.pro.group')::UUID))<>2 THEN
   RAISE EXCEPTION 'A two-person Pro group was not created'; END IF;
 IF EXISTS(SELECT 1 FROM pro_search_contacts_v1('')) THEN RAISE EXCEPTION 'Empty search lists personal directory'; END IF;
 IF NOT EXISTS(SELECT 1 FROM pro_search_contacts_v1('pro_'||substring(current_setting('test.pro.b') from 1 for 8))
   WHERE user_id=current_setting('test.pro.b')::UUID AND can_add_to_team) THEN RAISE EXCEPTION 'Pro peer not found by nickname'; END IF;
 IF EXISTS(SELECT 1 FROM chat_group_members WHERE group_id=current_setting('test.pro.group')::UUID AND role<>'member') THEN
   RAISE EXCEPTION 'Pro groups must have equal member roles'; END IF;
 IF NOT EXISTS(SELECT 1 FROM pro_list_threads_v1() WHERE thread_id=current_setting('test.pro.group')::UUID AND can_manage) THEN
   RAISE EXCEPTION 'Creator cannot manage own Pro group'; END IF;
 BEGIN
   PERFORM create_organization_v2('Forbidden corporate workspace');
   RAISE EXCEPTION 'Pro user created an Enterprise organization';
 EXCEPTION WHEN raise_exception THEN
   IF SQLERRM <> 'An organization requires Enterprise access' THEN RAISE; END IF;
 END;

END $$;
INSERT INTO chat_messages(organization_id,group_id,sender_id,message_type,text)
VALUES(NULL,current_setting('test.pro.group')::UUID,auth.uid(),'text','Synthetic Pro hello'),
      (NULL,current_setting('test.pro.group')::UUID,auth.uid(),'text','https://files.example.invalid/pro-smoke');
RESET ROLE;
-- An active Pro subscription without membership must not reveal the group or messages.
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.c'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM chat_messages WHERE group_id=current_setting('test.pro.group')::UUID) THEN
   RAISE EXCEPTION 'Uninvited Pro user can read group messages'; END IF;
 BEGIN
   INSERT INTO chat_messages(group_id,sender_id,message_type,text)
   VALUES(current_setting('test.pro.group')::UUID,auth.uid(),'text','Denied outsider message');
   RAISE EXCEPTION 'Uninvited Pro user can post';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.b'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF (SELECT count(*) FROM chat_messages WHERE group_id=current_setting('test.pro.group')::UUID)<>2
    OR NOT EXISTS(SELECT 1 FROM chat_messages WHERE group_id=current_setting('test.pro.group')::UUID
      AND text='https://files.example.invalid/pro-smoke') THEN RAISE EXCEPTION 'Peer cannot read message and author file link'; END IF;
 INSERT INTO chat_messages(group_id,sender_id,message_type,text)
 VALUES(current_setting('test.pro.group')::UUID,auth.uid(),'text','Synthetic Pro reply');
 BEGIN
   INSERT INTO chat_messages(group_id,sender_id,message_type,text)
   VALUES(current_setting('test.pro.group')::UUID,current_setting('test.pro.a')::UUID,'text','Denied sender spoof');
   RAISE EXCEPTION 'Member impersonated peer';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.a'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM chat_messages WHERE group_id=current_setting('test.pro.group')::UUID
     AND sender_id=current_setting('test.pro.b')::UUID AND text='Synthetic Pro reply') THEN
   RAISE EXCEPTION 'Creator cannot read peer reply'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.b'),TRUE);
SET LOCAL ROLE authenticated;
SELECT pro_update_group_v1(current_setting('test.pro.group')::UUID,'Renamed by peer',ARRAY[
  current_setting('test.pro.b')::UUID,current_setting('test.pro.c')::UUID]);
SELECT pro_archive_group_v1(current_setting('test.pro.group')::UUID,TRUE);
SELECT pro_archive_group_v1(current_setting('test.pro.group')::UUID,FALSE);
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pro_list_threads_v1() WHERE thread_id=current_setting('test.pro.group')::UUID
    AND thread_name='Renamed by peer' AND can_manage) THEN RAISE EXCEPTION 'Peer does not have equal management rights'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.a'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF can_access_chat_group_v1(current_setting('test.pro.group')::UUID) THEN RAISE EXCEPTION 'Removed creator retains group access'; END IF;
 IF EXISTS(SELECT 1 FROM chat_groups WHERE id=current_setting('test.pro.group')::UUID) THEN RAISE EXCEPTION 'RLS leaks removed creator group'; END IF;
 IF EXISTS(SELECT 1 FROM chat_messages WHERE group_id=current_setting('test.pro.group')::UUID) THEN RAISE EXCEPTION 'Removed creator can read messages'; END IF;
 BEGIN
   INSERT INTO chat_messages(group_id,sender_id,message_type,text)
   VALUES(current_setting('test.pro.group')::UUID,auth.uid(),'text','Denied former creator message');
   RAISE EXCEPTION 'Removed creator can post';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.free'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF can_access_chat_group_v1(current_setting('test.pro.group')::UUID) THEN RAISE EXCEPTION 'Start user has Pro access'; END IF;
 BEGIN
   PERFORM pro_create_group_v1('Forbidden',ARRAY[current_setting('test.pro.b')::UUID]);
   RAISE EXCEPTION 'Start user created a Pro group';
 EXCEPTION WHEN raise_exception THEN
   IF SQLERRM <> 'Personal Pro subscription required' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;
UPDATE auth.users SET raw_app_meta_data=raw_app_meta_data ||
  jsonb_build_object('access_valid_until',now()-INTERVAL '1 second')
  WHERE id=current_setting('test.pro.b')::UUID;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.b'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF can_access_chat_group_v1(current_setting('test.pro.group')::UUID) THEN RAISE EXCEPTION 'Expired Pro retains group access'; END IF;
 IF EXISTS(SELECT 1 FROM chat_messages WHERE group_id=current_setting('test.pro.group')::UUID) THEN RAISE EXCEPTION 'Expired Pro can read messages'; END IF;
 BEGIN
   INSERT INTO chat_messages(group_id,sender_id,message_type,text)
   VALUES(current_setting('test.pro.group')::UUID,auth.uid(),'text','Denied expired Pro message');
   RAISE EXCEPTION 'Expired Pro can post';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.pro.enterprise'),TRUE);
SET LOCAL ROLE authenticated;
SELECT set_config('test.pro.organization',create_organization_v2('Enterprise smoke')::TEXT,TRUE);
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM organization_members WHERE organization_id=current_setting('test.pro.organization')::UUID
    AND user_id=auth.uid() AND role='owner') THEN RAISE EXCEPTION 'Enterprise owner was not created'; END IF;
END $$;
RESET ROLE;
SELECT 'PASS: two-person Pro group, nickname search, equal management, two-way messages, author link, sender integrity, membership isolation, expiry and Enterprise gate' AS result;
ROLLBACK;
