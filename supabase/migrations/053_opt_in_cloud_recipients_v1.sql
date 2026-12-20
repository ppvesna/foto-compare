-- Sharing uses only an email the recipient explicitly publishes for cloud files.
-- Private Auth emails must never become a group-directory lookup side effect.
BEGIN;
CREATE TABLE personal_cloud_sharing_profiles (
 user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
 share_email TEXT,
 updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE personal_cloud_sharing_profiles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON personal_cloud_sharing_profiles FROM PUBLIC,anon,authenticated;
CREATE FUNCTION personal_cloud_share_email_v1()
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 RETURN (SELECT share_email FROM personal_cloud_sharing_profiles WHERE user_id=auth.uid());
END $$;
CREATE FUNCTION set_personal_cloud_share_email_v1(published_email TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE clean_email TEXT:=NULLIF(lower(trim(published_email)),'');
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 IF clean_email IS NOT NULL AND NOT has_personal_pro_v1(auth.uid()) THEN RAISE EXCEPTION 'Personal Pro subscription required'; END IF;
 IF clean_email IS NOT NULL AND (length(clean_email)>254 OR clean_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$') THEN
   RAISE EXCEPTION 'A valid cloud sharing email is required'; END IF;
 INSERT INTO personal_cloud_sharing_profiles(user_id,share_email) VALUES(auth.uid(),clean_email)
 ON CONFLICT(user_id) DO UPDATE SET share_email=EXCLUDED.share_email,updated_at=now();
END $$;
CREATE OR REPLACE FUNCTION pro_file_recipients_v1(target_group UUID)
RETURNS TABLE(email TEXT,display_name TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF NOT has_personal_pro_v1(auth.uid()) OR NOT can_access_chat_group_v1(target_group)
   OR NOT EXISTS(SELECT 1 FROM chat_groups WHERE id=target_group AND organization_id IS NULL
     AND scope_key LIKE 'pro:%' AND kind IN ('group','direct')) THEN RAISE EXCEPTION 'Pro conversation access denied'; END IF;
 IF EXISTS(SELECT 1 FROM chat_group_members m LEFT JOIN personal_cloud_sharing_profiles s ON s.user_id=m.user_id
   WHERE m.group_id=target_group AND m.user_id<>auth.uid() AND has_personal_pro_v1(m.user_id) AND s.share_email IS NULL) THEN
   RAISE EXCEPTION 'Recipients have not enabled cloud file sharing'; END IF;
 RETURN QUERY SELECT s.share_email,COALESCE(NULLIF(p.display_name,''),NULLIF(p.nickname,''),'Участник Pro')::TEXT
   FROM chat_group_members m JOIN personal_cloud_sharing_profiles s ON s.user_id=m.user_id
     LEFT JOIN user_profiles p ON p.user_id=m.user_id
   WHERE m.group_id=target_group AND m.user_id<>auth.uid() AND s.share_email IS NOT NULL AND has_personal_pro_v1(m.user_id)
   ORDER BY s.share_email;
END $$;
REVOKE ALL ON FUNCTION personal_cloud_share_email_v1(),set_personal_cloud_share_email_v1(TEXT) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION personal_cloud_share_email_v1(),set_personal_cloud_share_email_v1(TEXT) TO authenticated;
COMMIT;
