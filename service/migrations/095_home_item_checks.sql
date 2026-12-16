-- Free, addressed shelf questions are independent of named planning seats.
-- Only the reviewed item name is shared. Withdrawals retain an opaque replay
-- marker until expiry, preventing delayed retries from reviving the question.
CREATE TABLE ritc.home_item_check (
 household_id uuid NOT NULL, shop_id uuid NOT NULL, check_id uuid NOT NULL,
 shopper_id uuid NOT NULL, recipient_id uuid NOT NULL CHECK (recipient_id <> shopper_id),
 authority_epoch integer NOT NULL, item text CHECK (length(item) BETWEEN 1 AND 120),
 asked_at timestamptz NOT NULL, expires_at timestamptz NOT NULL,
 answer text CHECK (answer IN ('enough','low','unsure')),
 quantity integer CHECK (quantity BETWEEN 0 AND 9999), answered_at timestamptz,
 decision text CHECK (decision IN ('buy','skip')),
 PRIMARY KEY(household_id,check_id),
 FOREIGN KEY(household_id,shop_id) REFERENCES ritc.shop ON DELETE CASCADE,
 FOREIGN KEY(household_id,shopper_id) REFERENCES ritc.member ON DELETE CASCADE,
 FOREIGN KEY(household_id,recipient_id) REFERENCES ritc.member ON DELETE CASCADE,
 CHECK(expires_at > asked_at AND expires_at <= asked_at + interval '2 hours'),
 CHECK((answer IS NULL) = (answered_at IS NULL)),
 CHECK(answer IS NULL OR (item IS NOT NULL AND answered_at >= asked_at AND answered_at < expires_at)),
 CHECK(answer IS NOT NULL OR (decision IS NULL AND quantity IS NULL))
);
CREATE INDEX home_item_check_expiry ON ritc.home_item_check(expires_at);
ALTER TABLE ritc.home_item_check ENABLE ROW LEVEL SECURITY;
ALTER TABLE ritc.home_item_check FORCE ROW LEVEL SECURITY;
CREATE POLICY participants ON ritc.home_item_check TO ritc_app
 USING (expires_at>statement_timestamp() AND household_id::text=(SELECT current_setting('app.household_id',true)) AND
   (SELECT current_setting('app.content_viewer',true)) IN (shopper_id::text,recipient_id::text))
 WITH CHECK (household_id::text=(SELECT current_setting('app.household_id',true)) AND
   (SELECT current_setting('app.content_viewer',true)) IN (shopper_id::text,recipient_id::text));
GRANT SELECT,INSERT,UPDATE(item,answer,quantity,answered_at,decision) ON ritc.home_item_check TO ritc_app;

ALTER TABLE ritc.moderation_case DROP CONSTRAINT moderation_case_source_kind_check,
 ADD CHECK(source_kind IN ('request','clarification','instruction','suggestion','cookCopy','productReference','substitution','pickingRow','cookStep','mealIdea','mealChange','fallbackRecipe','homeItem'));

CREATE FUNCTION ritc.retire_home_item_checks() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
BEGIN
 IF TG_TABLE_NAME='member' THEN
  UPDATE ritc.home_item_check SET item=NULL,answer=NULL,quantity=NULL,answered_at=NULL,decision=NULL
   WHERE household_id=NEW.household_id AND NEW.member_id IN (shopper_id,recipient_id) AND item IS NOT NULL;
 ELSIF TG_TABLE_NAME='moderation_block' THEN
  UPDATE ritc.home_item_check SET item=NULL,answer=NULL,quantity=NULL,answered_at=NULL,decision=NULL
   WHERE household_id=NEW.household_id AND NEW.viewer_id IN (shopper_id,recipient_id)
     AND NEW.author_id IN (shopper_id,recipient_id) AND item IS NOT NULL;
 ELSIF TG_TABLE_NAME='shop' THEN
  UPDATE ritc.home_item_check SET item=NULL,answer=NULL,quantity=NULL,answered_at=NULL,decision=NULL
   WHERE household_id=NEW.household_id AND shop_id=NEW.shop_id AND item IS NOT NULL;
 ELSIF ritc.is_final_restore_segment(NEW.run_id) THEN
  UPDATE ritc.home_item_check SET item=NULL,answer=NULL,quantity=NULL,answered_at=NULL,decision=NULL WHERE item IS NOT NULL;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ritc.retire_home_item_checks() FROM PUBLIC;
CREATE TRIGGER retire_home_checks_after_revocation AFTER UPDATE OF kind,state,can_contribute,organizer ON ritc.member
 FOR EACH ROW WHEN (OLD.kind='adult' AND OLD.state='active' AND
    (NEW.kind<>'adult' OR NEW.state<>'active' OR
     ((OLD.can_contribute OR OLD.organizer) AND NOT NEW.can_contribute AND NOT NEW.organizer)))
 EXECUTE FUNCTION ritc.retire_home_item_checks();
CREATE TRIGGER retire_home_checks_after_block AFTER INSERT ON ritc.moderation_block
 FOR EACH ROW EXECUTE FUNCTION ritc.retire_home_item_checks();
CREATE TRIGGER retire_home_checks_after_checkout AFTER UPDATE OF phase,authority_epoch,shopper_id ON ritc.shop
 FOR EACH ROW WHEN (OLD.phase='draft' AND (NEW.phase<>'draft' OR NEW.authority_epoch<>OLD.authority_epoch OR NEW.shopper_id<>OLD.shopper_id))
 EXECUTE FUNCTION ritc.retire_home_item_checks();
CREATE TRIGGER retire_restored_home_checks AFTER UPDATE OF phase ON ritc.privacy_restore_run
 FOR EACH ROW WHEN (NEW.phase='local_app_erased' AND OLD.phase IS DISTINCT FROM NEW.phase)
 EXECUTE FUNCTION ritc.retire_home_item_checks();

ALTER FUNCTION ritc.maintenance_prepare_auth(integer) RENAME TO maintenance_prepare_before_home_checks;
REVOKE ALL ON FUNCTION ritc.maintenance_prepare_before_home_checks(integer) FROM ritc_worker;
CREATE FUNCTION ritc.maintenance_prepare_auth(batch_size integer)
RETURNS TABLE(expired_queued integer,emails_cleared integer,auth_purged integer,rates_purged integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 WITH expired AS (
  SELECT household_id,check_id FROM ritc.home_item_check WHERE expires_at<=statement_timestamp()
  ORDER BY expires_at FOR UPDATE SKIP LOCKED LIMIT greatest(1,least(batch_size,100))
 )
 DELETE FROM ritc.home_item_check c USING expired e
 WHERE (c.household_id,c.check_id)=(e.household_id,e.check_id);
 RETURN QUERY SELECT * FROM ritc.maintenance_prepare_before_home_checks(batch_size);
END $$;
REVOKE ALL ON FUNCTION ritc.maintenance_prepare_auth(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ritc.maintenance_prepare_auth(integer) TO ritc_worker;
