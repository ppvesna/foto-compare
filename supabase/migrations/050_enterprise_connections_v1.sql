-- Per-organization connectors. Secrets stay in Vault; browsers receive scoped,
-- two-minute tickets, never connector secrets or the platform JWT for forwarding.
BEGIN;
CREATE TABLE enterprise_connections (
 organization_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
 kind TEXT NOT NULL CHECK(kind IN ('storage','agent')),
 endpoint TEXT NOT NULL,
 secret_id UUID NOT NULL,
 verified_at TIMESTAMPTZ,
 enabled BOOLEAN NOT NULL DEFAULT FALSE,
 updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
 PRIMARY KEY(organization_id,kind)
);
CREATE TABLE enterprise_asset_owners (
 organization_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
 asset_key TEXT NOT NULL,
 owner_user_id UUID NOT NULL REFERENCES auth.users(id),
 PRIMARY KEY(organization_id,asset_key)
);
ALTER TABLE enterprise_asset_owners ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON enterprise_asset_owners FROM anon,authenticated;
ALTER TABLE enterprise_connections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON enterprise_connections FROM anon, authenticated;

CREATE FUNCTION require_enterprise_connection_access_v1(target_organization UUID, management BOOLEAN DEFAULT FALSE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE metadata JSONB; valid_until TIMESTAMPTZ;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM organization_members
   WHERE organization_id=target_organization AND user_id=auth.uid()
   AND (NOT management OR role IN ('owner','admin'))) THEN RAISE EXCEPTION 'Organization access denied'; END IF;
 SELECT u.raw_app_meta_data INTO metadata FROM organization_members m JOIN auth.users u ON u.id=m.user_id
 WHERE m.organization_id=target_organization AND m.role='owner';
 BEGIN valid_until:=NULLIF(metadata->>'access_valid_until','')::TIMESTAMPTZ;
 EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN RAISE EXCEPTION 'Enterprise subscription required'; END;
 IF COALESCE(metadata->>'plan','')<>'enterprise' OR COALESCE(metadata->>'subscription_status','') NOT IN ('active','trialing','grace')
   OR (valid_until IS NOT NULL AND valid_until<=now()) THEN RAISE EXCEPTION 'Enterprise subscription required'; END IF;
END $$;

CREATE FUNCTION enterprise_connections_v1(target_organization UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE result JSONB;
BEGIN
 PERFORM require_enterprise_connection_access_v1(target_organization);
 SELECT COALESCE(jsonb_agg(jsonb_build_object('kind',kind,'endpoint',endpoint,'enabled',enabled,
   'verified_at',verified_at)),'[]'::JSONB) INTO result FROM enterprise_connections WHERE organization_id=target_organization;
 RETURN result;
END $$;

CREATE FUNCTION save_enterprise_connection_v1(target_organization UUID, connection_kind TEXT, connection_endpoint TEXT,
 connection_secret TEXT DEFAULT '', connection_enabled BOOLEAN DEFAULT FALSE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE existing enterprise_connections%ROWTYPE; vault_id UUID; clean_url TEXT:=rtrim(trim(connection_endpoint),'/'); changed BOOLEAN;
BEGIN
 PERFORM require_enterprise_connection_access_v1(target_organization,TRUE);
 IF connection_kind NOT IN ('storage','agent') OR connection_kind IS NULL THEN RAISE EXCEPTION 'Invalid connector kind'; END IF;
 -- A connector base URL, not an arbitrary resource URL. No credentials/query/fragment.
 IF clean_url !~ '^https://[a-zA-Z0-9][a-zA-Z0-9.:-]*(/[a-zA-Z0-9_~-]+)*$' OR length(clean_url)>500 THEN
   RAISE EXCEPTION 'An HTTPS connector base URL is required'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(target_organization::TEXT||connection_kind,0));
 SELECT * INTO existing FROM enterprise_connections WHERE organization_id=target_organization AND kind=connection_kind FOR UPDATE;
 changed:=existing.organization_id IS NULL OR existing.endpoint<>clean_url OR COALESCE(connection_secret,'')<>'';
 IF COALESCE(connection_secret,'')<>'' THEN
   IF length(connection_secret)<32 OR length(connection_secret)>256 THEN RAISE EXCEPTION 'Connector secret must contain 32-256 characters'; END IF;
   IF existing.secret_id IS NULL THEN
     SELECT vault.create_secret(connection_secret) INTO vault_id;
   ELSE
     PERFORM vault.update_secret(existing.secret_id,connection_secret);
     vault_id:=existing.secret_id;
   END IF;
 ELSE vault_id:=existing.secret_id;
 END IF;
 IF vault_id IS NULL THEN RAISE EXCEPTION 'Connector secret is required'; END IF;
 IF connection_enabled AND (changed OR existing.verified_at IS NULL) THEN RAISE EXCEPTION 'Verify the connector before enabling'; END IF;
 INSERT INTO enterprise_connections(organization_id,kind,endpoint,secret_id,enabled,verified_at)
 VALUES(target_organization,connection_kind,clean_url,vault_id,connection_enabled,
   CASE WHEN changed THEN NULL ELSE existing.verified_at END)
 ON CONFLICT(organization_id,kind) DO UPDATE SET endpoint=EXCLUDED.endpoint,secret_id=EXCLUDED.secret_id,
 enabled=EXCLUDED.enabled,verified_at=EXCLUDED.verified_at,updated_at=now();
END $$;

CREATE FUNCTION enterprise_connection_ticket_v1(target_organization UUID, connection_kind TEXT, operation TEXT,
 asset_id TEXT DEFAULT NULL, scope_type TEXT DEFAULT NULL, target_job UUID DEFAULT NULL, target_thread UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE config enterprise_connections%ROWTYPE; secret TEXT; payload JSONB; encoded TEXT; ticket TEXT; selected_asset_key TEXT;
BEGIN
 PERFORM require_enterprise_connection_access_v1(target_organization,operation='health');
 IF connection_kind NOT IN ('storage','agent') OR operation NOT IN ('health','upload','download','delete','compare')
    OR connection_kind IS NULL OR operation IS NULL THEN RAISE EXCEPTION 'Invalid connector operation'; END IF;
 SELECT * INTO config FROM enterprise_connections WHERE organization_id=target_organization AND kind=connection_kind;
 IF NOT FOUND OR (operation NOT IN ('health','download') AND NOT config.enabled) OR (operation='download' AND config.verified_at IS NULL) THEN RAISE EXCEPTION 'Enterprise connector is not enabled'; END IF;
 IF operation<>'health' THEN
   IF connection_kind='agent' THEN
     IF operation<>'compare' OR NOT can_write_production_job_asset_v1(target_organization::TEXT,target_job::TEXT) THEN
       RAISE EXCEPTION 'Inspection access denied'; END IF;
   ELSE
     IF operation NOT IN ('upload','download','delete') OR asset_id IS NULL OR asset_id !~ '^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,179}$' THEN RAISE EXCEPTION 'Invalid asset'; END IF;
     IF scope_type='organizationChat' THEN
       IF NOT EXISTS(SELECT 1 FROM chat_groups WHERE id=target_thread AND organization_id=target_organization
         AND can_access_chat_group_v1(id)) THEN RAISE EXCEPTION 'Chat access denied'; END IF;
       selected_asset_key:='organizations/'||target_organization||'/chats/'||target_thread||'/'||asset_id;
     ELSIF scope_type IN ('organizationJob','organizationJobReference','organizationJobChat','organizationJobInternalChat') THEN
       IF NOT can_view_production_job_asset_v1(target_organization::TEXT,target_job::TEXT)
         OR (operation<>'download' AND scope_type IN ('organizationJob','organizationJobReference') AND NOT can_write_production_job_asset_v1(target_organization::TEXT,target_job::TEXT))
         OR (scope_type IN ('organizationJobReference','organizationJobInternalChat') AND NOT (
           has_organization_role_v2(target_organization,ARRAY['owner','admin']) OR is_internal_production_user_v1(target_job)))
         THEN RAISE EXCEPTION 'Job asset access denied'; END IF;
       selected_asset_key:='organizations/'||target_organization||'/jobs/'||target_job||'/'||
         CASE scope_type WHEN 'organizationJobReference' THEN 'references/' WHEN 'organizationJobChat' THEN 'chat/'
           WHEN 'organizationJobInternalChat' THEN 'chat-internal/' ELSE '' END||asset_id;
     ELSE RAISE EXCEPTION 'An organization asset scope is required'; END IF;
     IF operation='upload' THEN
       INSERT INTO enterprise_asset_owners(organization_id,asset_key,owner_user_id)
         VALUES(target_organization,selected_asset_key,auth.uid()) ON CONFLICT DO NOTHING;
     END IF;
     IF operation IN ('upload','delete') AND NOT EXISTS(SELECT 1 FROM enterprise_asset_owners AS owned
       WHERE owned.organization_id=target_organization AND owned.asset_key=selected_asset_key AND owned.owner_user_id=auth.uid()) THEN
       RAISE EXCEPTION 'Asset belongs to another author'; END IF;
   END IF;
 END IF;
 SELECT decrypted_secret INTO secret FROM vault.decrypted_secrets WHERE id=config.secret_id;
 IF secret IS NULL THEN RAISE EXCEPTION 'Connector credential is unavailable'; END IF;
 payload:=jsonb_build_object('v',1,'iss','trimatrix','aud',config.endpoint,'sub',auth.uid(),'org',target_organization,
   'kind',connection_kind,'op',operation,'key',selected_asset_key,'nonce',gen_random_uuid(),'exp',floor(extract(epoch FROM now()))::BIGINT+120);
 encoded:=rtrim(translate(replace(encode(convert_to(payload::TEXT,'UTF8'),'base64'),E'\n',''),'+/','-_'),'=');
 ticket:=encoded||'.'||encode(extensions.hmac(convert_to(encoded,'UTF8'),convert_to(secret,'UTF8'),'sha256'),'hex');
 RETURN jsonb_build_object('endpoint',config.endpoint,'ticket',ticket,'key',selected_asset_key);
END $$;

CREATE FUNCTION verify_enterprise_connection_v1(target_organization UUID, connection_kind TEXT, health_ticket TEXT, proof TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE config enterprise_connections%ROWTYPE; secret TEXT; encoded TEXT; payload JSONB; expected TEXT;
BEGIN
 PERFORM require_enterprise_connection_access_v1(target_organization,TRUE);
 SELECT * INTO config FROM enterprise_connections WHERE organization_id=target_organization AND kind=connection_kind FOR UPDATE;
 SELECT decrypted_secret INTO secret FROM vault.decrypted_secrets WHERE id=config.secret_id;
 IF health_ticket IS NULL OR proof IS NULL OR length(health_ticket)>4000 OR health_ticket !~ '^[A-Za-z0-9_-]+[.][a-f0-9]{64}$' THEN RAISE EXCEPTION 'Invalid health ticket'; END IF;
 encoded:=split_part(health_ticket,'.',1);
 IF secret IS NULL OR split_part(health_ticket,'.',2)<>encode(extensions.hmac(convert_to(encoded,'UTF8'),convert_to(secret,'UTF8'),'sha256'),'hex') THEN
   RAISE EXCEPTION 'Invalid health ticket'; END IF;
 payload:=convert_from(decode(translate(encoded,'-_','+/')||repeat('=',(4-length(encoded)%4)%4),'base64'),'UTF8')::JSONB;
 IF payload IS NULL OR payload->>'v' IS NULL OR payload->>'nonce' IS NULL OR payload->>'exp' IS NULL OR payload->>'aud' IS DISTINCT FROM config.endpoint OR payload->>'org' IS DISTINCT FROM target_organization::TEXT OR payload->>'sub' IS DISTINCT FROM auth.uid()::TEXT
   OR payload->>'kind' IS DISTINCT FROM connection_kind OR payload->>'op' IS DISTINCT FROM 'health' OR (payload->>'exp')::BIGINT<extract(epoch FROM now()) THEN
   RAISE EXCEPTION 'Expired or mismatched health ticket'; END IF;
 expected:=encode(extensions.hmac(convert_to('trimatrix-connector-v1:'||(payload->>'nonce')||':'||connection_kind,'UTF8'),convert_to(secret,'UTF8'),'sha256'),'hex');
 IF proof IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Connector proof is invalid'; END IF;
 UPDATE enterprise_connections SET verified_at=now(),updated_at=now() WHERE organization_id=target_organization AND kind=connection_kind;
END $$;
REVOKE ALL ON FUNCTION require_enterprise_connection_access_v1(UUID,BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION enterprise_connections_v1(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION save_enterprise_connection_v1(UUID,TEXT,TEXT,TEXT,BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION enterprise_connection_ticket_v1(UUID,TEXT,TEXT,TEXT,TEXT,UUID,UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION verify_enterprise_connection_v1(UUID,TEXT,TEXT,TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION enterprise_connections_v1(UUID), save_enterprise_connection_v1(UUID,TEXT,TEXT,TEXT,BOOLEAN),
 enterprise_connection_ticket_v1(UUID,TEXT,TEXT,TEXT,TEXT,UUID,UUID), verify_enterprise_connection_v1(UUID,TEXT,TEXT,TEXT) TO authenticated;
COMMIT;
