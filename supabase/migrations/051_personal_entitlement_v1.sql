-- A personal workspace must not infer Free from RLS-filtered assignment rows.
-- Return only the authenticated user's own plan, regardless of organization.
BEGIN;
CREATE FUNCTION current_personal_entitlement_v1()
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public AS $$
DECLARE current_user_id UUID:=auth.uid(); metadata JSONB; assignment access_assignments%ROWTYPE;
 selected_plan access_plans%ROWTYPE; plan_name TEXT; status_name TEXT; valid_until JSONB;
 entitlements JSONB; limits JSONB;
BEGIN
 IF current_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 SELECT raw_app_meta_data INTO metadata FROM auth.users WHERE id=current_user_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Authenticated user was not found'; END IF;
 SELECT * INTO assignment FROM access_assignments WHERE user_id=current_user_id;
 plan_name:=COALESCE(assignment.plan_id,metadata->>'plan','free');
 SELECT * INTO selected_plan FROM access_plans WHERE id=plan_name;
 IF assignment.id IS NOT NULL THEN
   status_name:=assignment.status;
   valid_until:=to_jsonb(assignment.valid_until);
   entitlements:=COALESCE(assignment.entitlement_overrides,selected_plan.entitlements);
   limits:=COALESCE(selected_plan.limits,'{}'::JSONB)||COALESCE(assignment.limit_overrides,'{}'::JSONB);
 ELSE
   status_name:=COALESCE(metadata->>'subscription_status',CASE WHEN plan_name='free' THEN 'active' ELSE '' END);
   valid_until:=metadata->'access_valid_until';
   entitlements:=COALESCE(metadata->'entitlements',selected_plan.entitlements);
   limits:=COALESCE(metadata->'limits',selected_plan.limits);
 END IF;
 RETURN jsonb_build_object('plan',plan_name,'personal_plan',plan_name,'entitlement_scope','personal',
   'organization_id',NULL,'subscription_status',status_name,'access_valid_until',valid_until,
   'entitlements',entitlements,'limits',limits);
END $$;
REVOKE ALL ON FUNCTION current_personal_entitlement_v1() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION current_personal_entitlement_v1() TO authenticated;
COMMIT;
