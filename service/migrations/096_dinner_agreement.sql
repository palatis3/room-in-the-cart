-- The two adults share a shortlist and a single proposed schedule. There is no
-- record of a private vote, a reason or the responding planner's availability.
CREATE TABLE ritc.dinner_agreement (
  household_id uuid NOT NULL, shop_id uuid NOT NULL, agreement_id uuid NOT NULL,
  round_id uuid NOT NULL DEFAULT gen_random_uuid(),
  shopper_id uuid NOT NULL, planner_id uuid NOT NULL CHECK (planner_id <> shopper_id),
  shop_revision integer NOT NULL, authority_epoch integer NOT NULL,
  grant_revision integer NOT NULL, pair_revision integer NOT NULL,
  created_at timestamptz NOT NULL, expires_at timestamptz NOT NULL,
  occurrence_ids uuid[], source_revisions integer[], days date[], shopper_days date[],
  proposal jsonb, approved boolean NOT NULL DEFAULT false, withdrawn boolean NOT NULL DEFAULT false,
  PRIMARY KEY (household_id,shop_id,agreement_id),
  FOREIGN KEY (household_id,shop_id) REFERENCES ritc.shop ON DELETE CASCADE,
  FOREIGN KEY (household_id,shopper_id) REFERENCES ritc.billing_seat(household_id,member_id) ON DELETE CASCADE,
  FOREIGN KEY (household_id,planner_id) REFERENCES ritc.billing_seat(household_id,member_id) ON DELETE CASCADE,
  CHECK (expires_at > created_at AND expires_at <= created_at + interval '192 hours'),
  CHECK ((withdrawn AND occurrence_ids IS NULL AND source_revisions IS NULL AND days IS NULL
          AND shopper_days IS NULL AND proposal IS NULL)
      OR (NOT withdrawn AND occurrence_ids IS NOT NULL AND source_revisions IS NOT NULL
          AND days IS NOT NULL AND shopper_days IS NOT NULL
          AND cardinality(occurrence_ids) BETWEEN 1 AND 21
          AND cardinality(source_revisions)=cardinality(occurrence_ids)
          AND cardinality(days) BETWEEN 1 AND 7 AND shopper_days <@ days)),
  CHECK (proposal IS NULL OR (jsonb_typeof(proposal)='array' AND jsonb_array_length(proposal)=cardinality(days))),
  CHECK (NOT approved OR proposal IS NOT NULL)
);
CREATE INDEX dinner_agreement_shopper ON ritc.dinner_agreement(household_id,shopper_id);
CREATE INDEX dinner_agreement_planner ON ritc.dinner_agreement(household_id,planner_id);
CREATE INDEX dinner_agreement_expiry ON ritc.dinner_agreement(expires_at);
ALTER TABLE ritc.dinner_agreement ENABLE ROW LEVEL SECURITY;
ALTER TABLE ritc.dinner_agreement FORCE ROW LEVEL SECURITY;
CREATE POLICY participants ON ritc.dinner_agreement TO ritc_app
  USING (expires_at>statement_timestamp() AND household_id::text=(SELECT current_setting('app.household_id',true))
    AND (SELECT current_setting('app.content_viewer',true)) IN (shopper_id::text,planner_id::text))
  WITH CHECK (household_id::text=(SELECT current_setting('app.household_id',true))
    AND (SELECT current_setting('app.content_viewer',true)) IN (shopper_id::text,planner_id::text));
CREATE POLICY only_shopper_starts ON ritc.dinner_agreement AS RESTRICTIVE FOR INSERT TO ritc_app
  WITH CHECK (shopper_id::text=(SELECT current_setting('app.content_viewer',true)));
GRANT SELECT, INSERT(household_id,shop_id,agreement_id,shopper_id,planner_id,shop_revision,authority_epoch,
  grant_revision,pair_revision,created_at,expires_at,occurrence_ids,source_revisions,days,shopper_days),
  UPDATE(proposal,approved,withdrawn) ON ritc.dinner_agreement TO ritc_app;

-- Retain only a replay marker after withdrawal. A delayed original shortlist
-- cannot restore the publication even after the same permissions return.
CREATE FUNCTION ritc.dinner_agreement_transition() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF NEW.withdrawn THEN
    NEW.occurrence_ids=NULL;
    NEW.source_revisions=NULL;
    NEW.days=NULL;
    NEW.shopper_days=NULL;
    NEW.proposal=NULL;
    NEW.approved=false;
  ELSIF OLD.withdrawn OR
        (NEW.proposal IS DISTINCT FROM OLD.proposal AND
          (OLD.proposal IS NOT NULL OR current_setting('app.content_viewer',true) IS DISTINCT FROM OLD.planner_id::text)) OR
        (NEW.approved IS DISTINCT FROM OLD.approved AND
          (OLD.proposal IS NULL OR OLD.approved OR current_setting('app.content_viewer',true) IS DISTINCT FROM OLD.shopper_id::text)) THEN
    RAISE EXCEPTION 'Invalid dinner agreement transition' USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ritc.dinner_agreement_transition() FROM PUBLIC;
CREATE TRIGGER dinner_agreement_transition BEFORE UPDATE OF proposal,approved,withdrawn ON ritc.dinner_agreement
  FOR EACH ROW EXECUTE FUNCTION ritc.dinner_agreement_transition();

-- Keep unrelated grocery changes independent. Changing or erasing any source
-- dinner retires the schedule, including an already approved one.
CREATE FUNCTION ritc.retire_dinner_agreements() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
BEGIN
  IF TG_TABLE_NAME IN ('shared_meal_revision','meal_recovery_revision') THEN
    IF TG_OP='DELETE' THEN
      UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn
        AND household_id=OLD.household_id AND shop_id=OLD.shop_id AND OLD.occurrence_id=ANY(occurrence_ids);
    ELSE
      UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn
        AND household_id=NEW.household_id AND shop_id=NEW.shop_id AND NEW.occurrence_id=ANY(occurrence_ids);
    END IF;
  ELSIF TG_TABLE_NAME='shop' THEN
    -- A frozen or placed basket still needs its approved cook assignments.
    UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn
      AND household_id=OLD.household_id AND shop_id=OLD.shop_id
      AND (OLD.authority_epoch<>NEW.authority_epoch OR OLD.shopper_id<>NEW.shopper_id
           OR NEW.phase='closed' OR (NEW.phase<>'draft' AND NOT approved));
  ELSIF TG_TABLE_NAME='meal_planner' THEN
    UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn
      AND household_id=OLD.household_id AND shop_id=OLD.shop_id;
  ELSIF TG_TABLE_NAME='member' THEN
    UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn
      AND household_id=NEW.household_id AND NEW.member_id IN (shopper_id,planner_id);
  ELSIF TG_TABLE_NAME='moderation_block' THEN
    UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn AND household_id=NEW.household_id
      AND NEW.viewer_id IN (shopper_id,planner_id) AND NEW.author_id IN (shopper_id,planner_id);
  ELSIF TG_TABLE_NAME='billing_state' THEN
    UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn AND household_id=NEW.household_id;
  ELSIF ritc.is_final_restore_segment(NEW.run_id) THEN
    UPDATE ritc.dinner_agreement SET withdrawn=true WHERE NOT withdrawn;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION ritc.retire_dinner_agreements() FROM PUBLIC;
CREATE TRIGGER retire_agreement_on_meal AFTER INSERT OR UPDATE OF meal OR DELETE ON ritc.shared_meal_revision
  FOR EACH ROW EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_agreement_on_recovery AFTER INSERT OR UPDATE OF current_meal OR DELETE ON ritc.meal_recovery_revision
  FOR EACH ROW EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_agreement_on_shop AFTER UPDATE OF shopper_id,authority_epoch,phase ON ritc.shop
  FOR EACH ROW WHEN (OLD.phase<>NEW.phase OR OLD.authority_epoch<>NEW.authority_epoch OR OLD.shopper_id<>NEW.shopper_id)
  EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_agreement_on_grant AFTER UPDATE OR DELETE ON ritc.meal_planner
  FOR EACH ROW EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_agreement_on_member AFTER UPDATE OF kind,state,can_contribute,organizer ON ritc.member
  FOR EACH ROW WHEN (OLD.kind='adult' AND OLD.state='active' AND (NEW.kind<>'adult' OR NEW.state<>'active'
    OR ((OLD.can_contribute OR OLD.organizer) AND NOT NEW.can_contribute AND NOT NEW.organizer)))
  EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_agreement_on_block AFTER INSERT ON ritc.moderation_block
  FOR EACH ROW EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_agreement_on_lapse AFTER UPDATE OF subscription ON ritc.billing_state
  FOR EACH ROW WHEN (NEW.subscription->>'status' IN ('revoked','expired','billingRetry'))
  EXECUTE FUNCTION ritc.retire_dinner_agreements();
CREATE TRIGGER retire_restored_agreements AFTER UPDATE OF phase ON ritc.privacy_restore_run
  FOR EACH ROW WHEN (NEW.phase='local_app_erased' AND OLD.phase IS DISTINCT FROM NEW.phase)
  EXECUTE FUNCTION ritc.retire_dinner_agreements();

ALTER FUNCTION ritc.maintenance_prepare_auth(integer) RENAME TO maintenance_prepare_before_agreements;
REVOKE ALL ON FUNCTION ritc.maintenance_prepare_before_agreements(integer) FROM ritc_worker;
CREATE FUNCTION ritc.maintenance_prepare_auth(batch_size integer)
RETURNS TABLE(expired_queued integer,emails_cleared integer,auth_purged integer,rates_purged integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  WITH expired AS (
    SELECT household_id,shop_id,agreement_id FROM ritc.dinner_agreement WHERE expires_at<=statement_timestamp()
    ORDER BY expires_at FOR UPDATE SKIP LOCKED LIMIT greatest(1,least(batch_size,100))
  )
  DELETE FROM ritc.dinner_agreement a USING expired e
    WHERE (a.household_id,a.shop_id,a.agreement_id)=(e.household_id,e.shop_id,e.agreement_id);
  RETURN QUERY SELECT * FROM ritc.maintenance_prepare_before_agreements(batch_size);
END $$;
REVOKE ALL ON FUNCTION ritc.maintenance_prepare_auth(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ritc.maintenance_prepare_auth(integer) TO ritc_worker;
