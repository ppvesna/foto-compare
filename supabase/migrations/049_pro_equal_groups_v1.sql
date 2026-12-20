-- Pro groups belong to individual subscribers, never to an organization.
-- Every membership has the same role. Existing Enterprise chat stays unchanged.
BEGIN;

CREATE OR REPLACE FUNCTION has_personal_pro_v1(target_user UUID)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE metadata JSONB; valid_until TIMESTAMPTZ;
BEGIN
  SELECT raw_app_meta_data INTO metadata FROM auth.users WHERE id = target_user;
  IF COALESCE(metadata->>'plan', '') <> 'pro'
     OR COALESCE(metadata->>'subscription_status', '') NOT IN ('active', 'trialing', 'grace') THEN
    RETURN FALSE;
  END IF;
  BEGIN
    valid_until := NULLIF(metadata->>'access_valid_until', '')::TIMESTAMPTZ;
  EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN RETURN FALSE;
  END;
  RETURN valid_until IS NULL OR valid_until > now();
END;
$$;

CREATE OR REPLACE FUNCTION can_access_chat_group_v1(target_group UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM chat_groups AS chat
    WHERE chat.id = target_group AND NOT chat.is_deleted AND
      CASE WHEN COALESCE(chat.scope_key LIKE 'pro:%', FALSE) THEN
        chat.organization_id IS NULL AND has_personal_pro_v1(auth.uid()) AND EXISTS (
          SELECT 1 FROM chat_group_members AS member
          WHERE member.group_id = chat.id AND member.user_id = auth.uid()
        )
      ELSE (
        (chat.kind = 'job_internal' AND chat.job_id IS NOT NULL AND is_internal_production_user_v1(chat.job_id))
        OR (chat.kind = 'job' AND chat.job_id IS NOT NULL AND can_view_production_job_v1(chat.job_id))
        OR (chat.job_id IS NULL AND chat.kind IN ('organization', 'service')
            AND chat.organization_id IS NOT NULL
            AND has_organization_role_v2(chat.organization_id, ARRAY['owner','admin','employee']))
        OR (chat.job_id IS NULL AND chat.kind NOT IN ('organization', 'service')
            AND (chat.created_by = auth.uid() OR EXISTS (
              SELECT 1 FROM chat_group_members AS member
              WHERE member.group_id = chat.id AND member.user_id = auth.uid())))
      ) END
  );
$$;

CREATE OR REPLACE FUNCTION pro_search_contacts_v1(search_text TEXT DEFAULT '', result_limit INTEGER DEFAULT 30)
RETURNS TABLE(user_id UUID, display_name TEXT, nickname TEXT, role_label TEXT, can_add_to_team BOOLEAN)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE query TEXT := ltrim(lower(trim(COALESCE(search_text, ''))),'@');
BEGIN
  IF NOT has_personal_pro_v1(auth.uid()) THEN RAISE EXCEPTION 'Personal Pro subscription required'; END IF;
  -- No global directory dump: search is opt-in by a published nickname.
  IF length(query) < 2 THEN RETURN; END IF;
  RETURN QUERY SELECT profile.user_id, COALESCE(profile.display_name,''), COALESCE(profile.nickname,''),
    'Участник Pro'::TEXT, TRUE
  FROM user_profiles AS profile
  WHERE profile.user_id <> auth.uid() AND has_personal_pro_v1(profile.user_id)
    AND left(lower(COALESCE(profile.nickname,'')), length(ltrim(query,'@'))) = ltrim(query,'@')
  ORDER BY lower(profile.nickname)
  LIMIT LEAST(GREATEST(COALESCE(result_limit,30),1),100);
END;
$$;

CREATE OR REPLACE FUNCTION pro_create_group_v1(team_name TEXT, member_user_ids UUID[] DEFAULT '{}'::UUID[])
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE selected_group UUID := gen_random_uuid(); members UUID[]; clean_name TEXT := trim(COALESCE(team_name,''));
BEGIN
  IF NOT has_personal_pro_v1(auth.uid()) THEN RAISE EXCEPTION 'Personal Pro subscription required'; END IF;
  IF length(clean_name) NOT BETWEEN 2 AND 80 THEN RAISE EXCEPTION 'Group name must contain 2-80 characters'; END IF;
  SELECT array_agg(DISTINCT member) INTO members
    FROM unnest(array_append(COALESCE(member_user_ids,'{}'::UUID[]),auth.uid())) AS item(member);
  IF cardinality(members) < 2 OR EXISTS (
    SELECT 1 FROM unnest(members) AS item(member) WHERE member IS NULL OR NOT has_personal_pro_v1(member)
  ) THEN RAISE EXCEPTION 'Select users with active personal Pro subscriptions'; END IF;
  INSERT INTO chat_groups(id,organization_id,name,kind,created_by,scope_key)
    VALUES(selected_group,NULL,clean_name,'group',auth.uid(),'pro:group:'||selected_group::TEXT);
  INSERT INTO chat_group_members(group_id,user_id,role)
    SELECT selected_group,member,'member' FROM unnest(members) AS item(member);
  RETURN selected_group;
END;
$$;

CREATE OR REPLACE FUNCTION pro_update_group_v1(target_group UUID,team_name TEXT,member_user_ids UUID[])
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE members UUID[]; clean_name TEXT := trim(COALESCE(team_name,''));
BEGIN
  PERFORM 1 FROM chat_groups WHERE id=target_group AND kind='group'
    AND organization_id IS NULL AND scope_key LIKE 'pro:group:%' FOR UPDATE;
  IF NOT FOUND OR NOT can_access_chat_group_v1(target_group) THEN RAISE EXCEPTION 'Pro group access denied'; END IF;
  IF length(clean_name) NOT BETWEEN 2 AND 80 THEN RAISE EXCEPTION 'Group name must contain 2-80 characters'; END IF;
  SELECT array_agg(DISTINCT member) INTO members
    FROM unnest(array_append(COALESCE(member_user_ids,'{}'::UUID[]),auth.uid())) AS item(member);
  IF cardinality(members) < 2 OR EXISTS (
    SELECT 1 FROM unnest(members) AS item(member)
    WHERE member IS NULL OR (NOT has_personal_pro_v1(member) AND NOT EXISTS (
      SELECT 1 FROM chat_group_members WHERE group_id=target_group AND user_id=member))
  ) THEN RAISE EXCEPTION 'New members need active personal Pro subscriptions'; END IF;
  UPDATE chat_groups SET name=clean_name,updated_at=now() WHERE id=target_group;
  DELETE FROM chat_group_members WHERE group_id=target_group AND NOT(user_id=ANY(members));
  INSERT INTO chat_group_members(group_id,user_id,role)
    SELECT target_group,member,'member' FROM unnest(members) AS item(member)
    ON CONFLICT(group_id,user_id) DO UPDATE SET role='member';
END;
$$;

CREATE OR REPLACE FUNCTION pro_list_members_v1(target_group UUID)
RETURNS TABLE(user_id UUID,display_name TEXT,nickname TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF NOT can_access_chat_group_v1(target_group) OR NOT EXISTS (
    SELECT 1 FROM chat_groups WHERE id=target_group AND organization_id IS NULL AND scope_key LIKE 'pro:%'
  ) THEN RAISE EXCEPTION 'Pro group access denied'; END IF;
  RETURN QUERY SELECT member.user_id,COALESCE(profile.display_name,''),COALESCE(profile.nickname,'')
    FROM chat_group_members AS member LEFT JOIN user_profiles AS profile ON profile.user_id=member.user_id
    WHERE member.group_id=target_group ORDER BY lower(COALESCE(profile.nickname,''));
END;
$$;

CREATE OR REPLACE FUNCTION pro_archive_group_v1(target_group UUID,archived BOOLEAN DEFAULT TRUE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF NOT can_access_chat_group_v1(target_group) OR NOT EXISTS (
    SELECT 1 FROM chat_groups WHERE id=target_group AND kind='group'
    AND organization_id IS NULL AND scope_key LIKE 'pro:group:%'
  ) THEN RAISE EXCEPTION 'Pro group access denied'; END IF;
  UPDATE chat_groups SET archived_at=CASE WHEN archived THEN now() ELSE NULL END,
    updated_at=now() WHERE id=target_group;
END;
$$;

CREATE OR REPLACE FUNCTION pro_open_direct_v1(target_user UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE selected_group UUID; direct_scope TEXT;
BEGIN
  IF target_user IS NULL OR target_user=auth.uid() OR NOT has_personal_pro_v1(auth.uid())
    OR NOT has_personal_pro_v1(target_user) THEN RAISE EXCEPTION 'Personal Pro subscription required'; END IF;
  direct_scope:='pro:direct:'||LEAST(auth.uid()::TEXT,target_user::TEXT)||':'||GREATEST(auth.uid()::TEXT,target_user::TEXT);
  INSERT INTO chat_groups(organization_id,name,kind,created_by,scope_key)
    VALUES(NULL,'Личный диалог','direct',auth.uid(),direct_scope)
    ON CONFLICT(scope_key) WHERE scope_key IS NOT NULL DO UPDATE SET is_deleted=FALSE
    RETURNING id INTO selected_group;
  INSERT INTO chat_group_members(group_id,user_id,role)
    VALUES(selected_group,auth.uid(),'member'),(selected_group,target_user,'member')
    ON CONFLICT(group_id,user_id) DO NOTHING;
  RETURN selected_group;
END;
$$;

CREATE OR REPLACE FUNCTION pro_list_threads_v1()
RETURNS TABLE(thread_id UUID,thread_name TEXT,thread_kind TEXT,organization_id UUID,
  job_id UUID,updated_at TIMESTAMPTZ,customer_shared BOOLEAN,can_manage_customer_access BOOLEAN,
  job_status TEXT,job_stage TEXT,job_flow_state TEXT,customer_name TEXT,unread_count BIGINT,
  archived_at TIMESTAMPTZ,can_manage BOOLEAN)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF NOT has_personal_pro_v1(auth.uid()) THEN RAISE EXCEPTION 'Personal Pro subscription required'; END IF;
  INSERT INTO chat_thread_reads(group_id,user_id,last_read_at)
    SELECT chat.id,auth.uid(),now() FROM chat_groups AS chat
    WHERE (chat.scope_key LIKE 'pro:%' OR chat.scope_key='personal:'||auth.uid()::TEXT) AND can_access_chat_group_v1(chat.id)
    ON CONFLICT(group_id,user_id) DO NOTHING;
  RETURN QUERY SELECT chat.id,
    CASE WHEN chat.kind='direct' AND chat.scope_key LIKE 'pro:direct:%' THEN COALESCE((SELECT COALESCE(NULLIF(p.display_name,''),p.nickname)
      FROM chat_group_members AS m JOIN user_profiles AS p ON p.user_id=m.user_id
      WHERE m.group_id=chat.id AND m.user_id<>auth.uid() LIMIT 1),'Личный диалог') ELSE chat.name END,
    chat.kind,chat.organization_id,chat.job_id,chat.updated_at,FALSE,FALSE,
    ''::TEXT,''::TEXT,''::TEXT,''::TEXT,
    (SELECT count(*) FROM chat_messages AS message WHERE message.group_id=chat.id AND NOT message.is_deleted
      AND message.sender_id IS DISTINCT FROM auth.uid()
      AND message.created_at>COALESCE((SELECT last_read_at FROM chat_thread_reads
        WHERE group_id=chat.id AND user_id=auth.uid()),'-infinity'::TIMESTAMPTZ)),
    chat.archived_at,(chat.kind='group' AND chat.scope_key LIKE 'pro:group:%')
    FROM chat_groups AS chat WHERE chat.organization_id IS NULL AND
      (chat.scope_key LIKE 'pro:%' OR chat.scope_key='personal:'||auth.uid()::TEXT)
      AND can_access_chat_group_v1(chat.id) ORDER BY chat.updated_at DESC;
END;
$$;

REVOKE ALL ON FUNCTION has_personal_pro_v1(UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_search_contacts_v1(TEXT,INTEGER) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_create_group_v1(TEXT,UUID[]) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_update_group_v1(UUID,TEXT,UUID[]) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_list_members_v1(UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_archive_group_v1(UUID,BOOLEAN) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_open_direct_v1(UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION pro_list_threads_v1() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION has_personal_pro_v1(UUID),pro_search_contacts_v1(TEXT,INTEGER),
  pro_create_group_v1(TEXT,UUID[]),pro_update_group_v1(UUID,TEXT,UUID[]),pro_list_members_v1(UUID),
  pro_archive_group_v1(UUID,BOOLEAN),pro_open_direct_v1(UUID),pro_list_threads_v1() TO authenticated;
-- New corporate organizations require Enterprise; existing memberships are preserved.
CREATE OR REPLACE FUNCTION create_organization_v2(
  requested_name TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  current_user_id UUID := auth.uid();
  current_plan TEXT;
  current_status TEXT;
  current_valid_until TIMESTAMPTZ;
  new_organization_id UUID;
BEGIN
  IF current_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT
    COALESCE(raw_app_meta_data ->> 'plan', 'free'),
    COALESCE(raw_app_meta_data ->> 'subscription_status', ''),
    CASE
      WHEN COALESCE(raw_app_meta_data ->> 'access_valid_until', '') = ''
        THEN NULL
      ELSE (raw_app_meta_data ->> 'access_valid_until')::TIMESTAMPTZ
    END
  INTO current_plan, current_status, current_valid_until
  FROM auth.users
  WHERE id = current_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Authenticated user was not found';
  END IF;

  IF current_plan <> 'enterprise' THEN
    RAISE EXCEPTION 'An organization requires Enterprise access';
  END IF;

  IF current_status NOT IN ('active', 'trialing', 'grace') THEN
    RAISE EXCEPTION 'The subscription is not active';
  END IF;

  IF current_valid_until IS NOT NULL AND current_valid_until <= now() THEN
    RAISE EXCEPTION 'The subscription has expired';
  END IF;

  IF length(trim(requested_name)) < 2 THEN
    RAISE EXCEPTION 'Organization name is required';
  END IF;

  IF EXISTS (
    SELECT 1 FROM organization_members WHERE user_id = current_user_id
  ) THEN
    RAISE EXCEPTION 'The current user already belongs to an organization';
  END IF;

  INSERT INTO organizations(name, created_by)
  VALUES (trim(requested_name), current_user_id)
  RETURNING id INTO new_organization_id;

  INSERT INTO organization_members(organization_id, user_id, role)
  VALUES (new_organization_id, current_user_id, 'owner');

  UPDATE user_profiles
  SET organization_name = trim(requested_name), updated_at = now()
  WHERE user_id = current_user_id;

  RETURN new_organization_id;
END;
$$;
COMMIT;
