-- Transaction-only synthetic fixtures. No production connector credentials.
BEGIN;
SELECT set_config('test.ent.owner',gen_random_uuid()::TEXT,TRUE),
 set_config('test.ent.peer',gen_random_uuid()::TEXT,TRUE),
 set_config('test.ent.outsider',gen_random_uuid()::TEXT,TRUE);
INSERT INTO auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
SELECT current_setting('test.ent.'||key)::UUID,'enterprise-smoke-'||gen_random_uuid()||'@example.invalid',
 jsonb_build_object('plan',CASE WHEN key='owner' THEN 'enterprise' ELSE 'pro' END,'subscription_status','active'), '{}'
FROM unnest(ARRAY['owner','peer','outsider']) items(key);
SELECT set_config('request.jwt.claim.sub',current_setting('test.ent.owner'),TRUE);
SET LOCAL ROLE authenticated;
SELECT set_config('test.ent.org',create_organization_v2('Connector smoke')::TEXT,TRUE);
-- Legacy organizations without an explicit assignment remain compatible.
SELECT enterprise_connections_v1(current_setting('test.ent.org')::UUID);
RESET ROLE;
-- The owner is personally Pro, but the organization has its own Enterprise plan.
UPDATE auth.users SET raw_app_meta_data=jsonb_build_object('plan','pro','subscription_status','active')
WHERE id=current_setting('test.ent.owner')::UUID;
INSERT INTO access_assignments(organization_id,plan_id,status,valid_until)
VALUES(current_setting('test.ent.org')::UUID,'enterprise','active',now()+interval '1 day');
INSERT INTO organization_members(organization_id,user_id,role)
VALUES(current_setting('test.ent.org')::UUID,current_setting('test.ent.peer')::UUID,'employee');
INSERT INTO production_jobs(organization_id,number,number_key,requested_customer_name,created_by)
VALUES(current_setting('test.ent.org')::UUID,'Connector fixture','connector fixture','Test customer',current_setting('test.ent.owner')::UUID)
RETURNING set_config('test.ent.job',id::TEXT,TRUE);
SET LOCAL ROLE authenticated;
SELECT save_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage','https://connector.example.invalid',repeat('test',10));
DO $$ DECLARE ticket JSONB; encoded TEXT; payload JSONB; proof TEXT; output JSONB; BEGIN
 BEGIN
   PERFORM save_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage','https://connector.example.invalid','',TRUE);
   RAISE EXCEPTION 'Enabled without verification';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Verify the connector before enabling' THEN RAISE; END IF; END;
 BEGIN
   PERFORM verify_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage',NULL,NULL);
   RAISE EXCEPTION 'Null proof accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Invalid health ticket' THEN RAISE; END IF; END;
 ticket:=enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','health');
 encoded:=split_part(ticket->>'ticket','.',1);
 payload:=convert_from(decode(translate(encoded,'-_','+/')||repeat('=',(4-length(encoded)%4)%4),'base64'),'UTF8')::JSONB;
 proof:=encode(extensions.hmac(convert_to('trimatrix-connector-v1:'||(payload->>'nonce')||':storage','UTF8'),convert_to(repeat('test',10),'UTF8'),'sha256'),'hex');
 BEGIN
   PERFORM verify_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage',ticket->>'ticket',repeat('0',64));
   RAISE EXCEPTION 'Forged proof accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Connector proof is invalid' THEN RAISE; END IF; END;
 PERFORM verify_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage',ticket->>'ticket',proof);
 PERFORM save_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage','https://connector.example.invalid','',TRUE);
 output:=enterprise_connections_v1(current_setting('test.ent.org')::UUID);
 IF output::TEXT LIKE '%testtest%' OR output::TEXT LIKE '%secret%' OR NOT (output->0->>'enabled')::BOOLEAN THEN
   RAISE EXCEPTION 'Status leaks credential or did not enable'; END IF;
 ticket:=enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','upload','enterprise-v1-example.png','organizationJob',current_setting('test.ent.job')::UUID);
 IF ticket->>'key' NOT LIKE 'organizations/%/jobs/%/enterprise-v1-example.png' THEN RAISE EXCEPTION 'Wrong asset path'; END IF;
 BEGIN
   PERFORM enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','upload','../escape','organizationJob',current_setting('test.ent.job')::UUID);
   RAISE EXCEPTION 'Traversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Invalid asset' THEN RAISE; END IF; END;
 -- Disabling prevents new writes; old marked files can still be downloaded.
 PERFORM save_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage','https://connector.example.invalid','',FALSE);
 PERFORM enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','download','enterprise-v1-example.png','organizationJob',current_setting('test.ent.job')::UUID);
 BEGIN
   PERFORM enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','upload','example','organizationJob',current_setting('test.ent.job')::UUID);
   RAISE EXCEPTION 'Disabled upload accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Enterprise connector is not enabled' THEN RAISE; END IF; END;
 PERFORM save_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage','https://connector.example.invalid','',TRUE);
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.ent.peer'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 PERFORM enterprise_connections_v1(current_setting('test.ent.org')::UUID);
 BEGIN
   PERFORM save_enterprise_connection_v1(current_setting('test.ent.org')::UUID,'storage','https://evil.example.invalid',repeat('evil',10));
   RAISE EXCEPTION 'Employee changed configuration';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Organization access denied' THEN RAISE; END IF; END;
 BEGIN
   PERFORM enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','download','example','organizationJob',current_setting('test.ent.job')::UUID);
   RAISE EXCEPTION 'Employee accessed unassigned job';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Job asset access denied' THEN RAISE; END IF; END;
 BEGIN
   PERFORM 1 FROM enterprise_connections;
   RAISE EXCEPTION 'Direct access to connection table';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
UPDATE organization_members SET role='admin' WHERE organization_id=current_setting('test.ent.org')::UUID AND user_id=current_setting('test.ent.peer')::UUID;
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
   PERFORM enterprise_connection_ticket_v1(current_setting('test.ent.org')::UUID,'storage','upload','enterprise-v1-example.png','organizationJob',current_setting('test.ent.job')::UUID);
   RAISE EXCEPTION 'Peer overwrote another author asset';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Asset belongs to another author' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('test.ent.outsider'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
   PERFORM enterprise_connections_v1(current_setting('test.ent.org')::UUID);
   RAISE EXCEPTION 'Outsider read Enterprise configuration';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Organization access denied' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
-- An explicit non-Enterprise or expired organization assignment must not fall
-- back to Enterprise personal metadata on the owner.
UPDATE auth.users SET raw_app_meta_data=jsonb_build_object('plan','enterprise','subscription_status','active')
WHERE id=current_setting('test.ent.owner')::UUID;
UPDATE access_assignments SET plan_id='pro'
WHERE organization_id=current_setting('test.ent.org')::UUID;
SELECT set_config('request.jwt.claim.sub',current_setting('test.ent.owner'),TRUE);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
   PERFORM enterprise_connections_v1(current_setting('test.ent.org')::UUID);
   RAISE EXCEPTION 'Personal Enterprise overrode organization Pro';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Enterprise subscription required' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
UPDATE access_assignments SET plan_id='enterprise',valid_until=now()-interval '1 day'
WHERE organization_id=current_setting('test.ent.org')::UUID;
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
   PERFORM enterprise_connections_v1(current_setting('test.ent.org')::UUID);
   RAISE EXCEPTION 'Expired organization subscription accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Enterprise subscription required' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SELECT 'Enterprise connector permission checks passed' AS result;
ROLLBACK;
