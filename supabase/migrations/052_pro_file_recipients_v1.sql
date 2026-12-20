-- Emails are disclosed only within a Pro conversation when sharing an author's file.
BEGIN;
CREATE FUNCTION pro_file_recipients_v1(target_group UUID)
RETURNS TABLE(email TEXT,display_name TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF NOT has_personal_pro_v1(auth.uid()) OR NOT can_access_chat_group_v1(target_group)
   OR NOT EXISTS(SELECT 1 FROM chat_groups WHERE id=target_group AND organization_id IS NULL
     AND scope_key LIKE 'pro:%' AND kind IN ('group','direct')) THEN RAISE EXCEPTION 'Pro conversation access denied'; END IF;
 RETURN QUERY SELECT lower(u.email)::TEXT,COALESCE(NULLIF(p.display_name,''),NULLIF(p.nickname,''),'Участник Pro')::TEXT
   FROM chat_group_members m JOIN auth.users u ON u.id=m.user_id LEFT JOIN user_profiles p ON p.user_id=m.user_id
   WHERE m.group_id=target_group AND m.user_id<>auth.uid() AND u.email IS NOT NULL AND u.email_confirmed_at IS NOT NULL
     AND has_personal_pro_v1(m.user_id)
   ORDER BY lower(u.email);
END $$;
REVOKE ALL ON FUNCTION pro_file_recipients_v1(UUID) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION pro_file_recipients_v1(UUID) TO authenticated;
COMMIT;
