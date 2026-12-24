-- This anonymous, fixed-vocabulary inbox has no joins to the household schema.
-- Only the functions below can touch it. Never persist bearer credentials.
CREATE TABLE ritc.guest_errand (
 owner_hash text PRIMARY KEY CHECK (owner_hash ~ '^[a-f0-9]{64}$'),
 guest_hash text UNIQUE CHECK (guest_hash ~ '^[a-f0-9]{64}$' AND guest_hash <> owner_hash),
 expires_at timestamptz NOT NULL,
 items jsonb, answers jsonb,
 CHECK (items IS NULL OR jsonb_array_length(items) BETWEEN 1 AND 12),
 CHECK (answers IS NULL OR jsonb_array_length(answers) BETWEEN 1 AND 12),
 CHECK ((items IS NULL) = (guest_hash IS NULL) AND (items IS NULL OR answers IS NULL))
);
CREATE INDEX guest_errand_expiry ON ritc.guest_errand(expires_at);
CREATE TABLE ritc.guest_errand_limit (
 bucket text PRIMARY KEY, hits integer NOT NULL, expires_at timestamptz NOT NULL
);
CREATE INDEX guest_errand_limit_expiry ON ritc.guest_errand_limit(expires_at);
ALTER TABLE ritc.guest_errand ENABLE ROW LEVEL SECURITY;
ALTER TABLE ritc.guest_errand FORCE ROW LEVEL SECURITY;
ALTER TABLE ritc.guest_errand_limit ENABLE ROW LEVEL SECURITY;
ALTER TABLE ritc.guest_errand_limit FORCE ROW LEVEL SECURITY;
REVOKE ALL ON ritc.guest_errand,ritc.guest_errand_limit FROM PUBLIC,ritc_app;

-- Count across instances. Rejected requests also consume their quota.
CREATE FUNCTION ritc.errand_quota(bucket_key text, ceiling integer, seconds integer)
RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
 INSERT INTO ritc.guest_errand_limit AS q VALUES (bucket_key,1,clock_timestamp()+make_interval(secs=>seconds))
 ON CONFLICT(bucket) DO UPDATE SET
  hits=CASE WHEN q.expires_at<=statement_timestamp() THEN 1 ELSE least(q.hits+1,ceiling+1) END,
  expires_at=CASE WHEN q.expires_at<=statement_timestamp() THEN excluded.expires_at ELSE q.expires_at END
 RETURNING hits<=ceiling;
$$;

CREATE FUNCTION ritc.errand_exchange(action text, credential text, new_guest text, payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
DECLARE e ritc.guest_errand;
BEGIN
 IF action='create' THEN
  INSERT INTO ritc.guest_errand(owner_hash,guest_hash,expires_at,items)
   VALUES(credential,new_guest,clock_timestamp()+interval '1 hour',payload)
   RETURNING * INTO e;
  RETURN jsonb_build_object('expires',floor(extract(epoch FROM e.expires_at)));
 END IF;
 IF action IN ('open','reply') THEN
  SELECT * INTO e FROM ritc.guest_errand WHERE guest_hash=credential FOR UPDATE;
 ELSE
  SELECT * INTO e FROM ritc.guest_errand WHERE owner_hash=credential FOR UPDATE;
 END IF;
 -- Read the clock after obtaining the lock, even for an already waiting edit.
 IF NOT FOUND OR e.expires_at<=clock_timestamp() OR (e.items IS NULL AND e.answers IS NULL) THEN RETURN NULL; END IF;
 IF action='open' THEN
  RETURN jsonb_build_object('items',e.items,'expires',floor(extract(epoch FROM e.expires_at)));
 ELSIF action='reply' AND jsonb_array_length(payload)=jsonb_array_length(e.items)
     AND payload <@ '["found","short","skipped"]'::jsonb THEN
  UPDATE ritc.guest_errand SET guest_hash=NULL,items=NULL,answers=payload WHERE owner_hash=e.owner_hash;
 ELSIF action='review' THEN
  RETURN jsonb_build_object('answers',e.answers,'expires',floor(extract(epoch FROM e.expires_at)));
 ELSIF action='revoke' OR (action='accept' AND e.answers=payload) THEN
  -- Keep an empty replay marker through expiry.
  UPDATE ritc.guest_errand SET guest_hash=NULL,items=NULL,answers=NULL WHERE owner_hash=e.owner_hash;
 ELSE RETURN NULL;
 END IF;
 RETURN jsonb_build_object('closed',true);
END $$;
REVOKE ALL ON FUNCTION ritc.errand_quota(text,integer,integer),ritc.errand_exchange(text,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ritc.errand_quota(text,integer,integer),ritc.errand_exchange(text,text,text,jsonb) TO ritc_app;

-- Wipe outstanding anonymous links on a database restore, including withdrawn
-- links that might otherwise reappear from a backup.
CREATE FUNCTION ritc.erase_restored_errands() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
BEGIN
 IF ritc.is_final_restore_segment(NEW.run_id) THEN DELETE FROM ritc.guest_errand; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ritc.erase_restored_errands() FROM PUBLIC;
CREATE TRIGGER retire_restored_errands AFTER UPDATE OF phase ON ritc.privacy_restore_run
 FOR EACH ROW WHEN (NEW.phase='local_app_erased' AND OLD.phase IS DISTINCT FROM NEW.phase)
 EXECUTE FUNCTION ritc.erase_restored_errands();

ALTER FUNCTION ritc.maintenance_prepare_auth(integer) RENAME TO maintenance_prepare_before_errands;
REVOKE ALL ON FUNCTION ritc.maintenance_prepare_before_errands(integer) FROM ritc_worker;
CREATE FUNCTION ritc.maintenance_prepare_auth(batch_size integer)
RETURNS TABLE(expired_queued integer,emails_cleared integer,auth_purged integer,rates_purged integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
BEGIN
 DELETE FROM ritc.guest_errand WHERE owner_hash IN
  (SELECT owner_hash FROM ritc.guest_errand WHERE expires_at<=statement_timestamp()
   ORDER BY expires_at FOR UPDATE SKIP LOCKED LIMIT 10000);
 DELETE FROM ritc.guest_errand_limit WHERE bucket IN
  (SELECT bucket FROM ritc.guest_errand_limit WHERE expires_at<=statement_timestamp()
   ORDER BY expires_at FOR UPDATE SKIP LOCKED LIMIT 10000);
 RETURN QUERY SELECT * FROM ritc.maintenance_prepare_before_errands(batch_size);
END $$;
REVOKE ALL ON FUNCTION ritc.maintenance_prepare_auth(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ritc.maintenance_prepare_auth(integer) TO ritc_worker;
