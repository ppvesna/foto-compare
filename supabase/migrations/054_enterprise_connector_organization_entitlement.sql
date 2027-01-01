-- Enterprise connectors follow the selected organization's subscription,
-- not the owner's personal plan. Keep the legacy metadata fallback only when
-- an organization has no explicit access assignment, as in current_entitlement_v4.
BEGIN;

CREATE OR REPLACE FUNCTION require_enterprise_connection_access_v1(target_organization UUID, management BOOLEAN DEFAULT FALSE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE metadata JSONB; assignment access_assignments%ROWTYPE;
 effective_plan TEXT; effective_status TEXT; valid_until TIMESTAMPTZ;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM organization_members
   WHERE organization_id=target_organization AND user_id=auth.uid()
   AND (NOT management OR role IN ('owner','admin'))) THEN RAISE EXCEPTION 'Organization access denied'; END IF;

 SELECT * INTO assignment FROM access_assignments WHERE organization_id=target_organization;
 IF assignment.id IS NOT NULL THEN
   effective_plan:=assignment.plan_id;
   effective_status:=assignment.status;
   valid_until:=assignment.valid_until;
 ELSE
   SELECT u.raw_app_meta_data INTO metadata FROM organization_members m JOIN auth.users u ON u.id=m.user_id
   WHERE m.organization_id=target_organization AND m.role='owner';
   effective_plan:=metadata->>'plan';
   effective_status:=metadata->>'subscription_status';
   BEGIN valid_until:=NULLIF(metadata->>'access_valid_until','')::TIMESTAMPTZ;
   EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN RAISE EXCEPTION 'Enterprise subscription required'; END;
 END IF;
 IF COALESCE(effective_plan,'')<>'enterprise' OR COALESCE(effective_status,'') NOT IN ('active','trialing','grace')
   OR (valid_until IS NOT NULL AND valid_until<=now()) THEN RAISE EXCEPTION 'Enterprise subscription required'; END IF;
END $$;

COMMIT;
