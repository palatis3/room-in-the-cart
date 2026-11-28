-- An explicit withdrawal removes the route and reports an aggregate loss for a
-- bound payer whose last verified Apple state is an active Mexican annual term.
-- Membership and contact changes use the same household transaction as checkout.
CREATE FUNCTION ritc.withdraw_renewal_contact(h uuid,p uuid) RETURNS void
 LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog SET row_security=off AS $$
 WITH removed AS (
  DELETE FROM ritc.renewal_contact c USING ritc.member m
  WHERE (c.household_id,c.purchaser_id)=(h,p)
   AND h::text=current_setting('app.household_id',true) AND p=ritc.content_viewer()
   AND (m.household_id,m.member_id)=(h,p) AND m.kind='adult' AND m.state='active' AND m.erased_at IS NULL
  RETURNING c.household_id,c.purchaser_id,c.original_id,c.sandbox_only
 ) SELECT ritc.note_renewal_route_loss(count(*))
 FROM removed c JOIN ritc.billing_state b ON (b.household_id,b.purchaser_id)=(c.household_id,c.purchaser_id)
 WHERE NOT c.sandbox_only AND b.subscription->>'originalTransactionID'=c.original_id
  AND b.subscription->>'environment'='Production' AND b.subscription->>'mxAnnual'='true'
  AND b.subscription->>'status'='active'
$$;
REVOKE ALL ON FUNCTION ritc.withdraw_renewal_contact(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ritc.withdraw_renewal_contact(uuid,uuid) TO ritc_app;

-- The daily check at 08:00 UTC also needs losses from after the previous check.
CREATE OR REPLACE FUNCTION ritc.renewal_housekeeping(prune boolean) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog SET row_security=off AS $$
DECLARE utc_day date := (now() AT TIME ZONE 'UTC')::date;
BEGIN
 IF prune THEN
  DELETE FROM ritc.renewal_dispatch WHERE purge_at<=now();
  DELETE FROM ritc.renewal_contact WHERE original_id IS NULL AND enrolled_at<=now()-interval '30 days';
  DELETE FROM ritc.renewal_contact c WHERE c.original_id IS NOT NULL AND NOT EXISTS(
   SELECT 1 FROM ritc.billing_state b WHERE (b.household_id,b.purchaser_id)=(c.household_id,c.purchaser_id)
   AND b.subscription->>'originalTransactionID'=c.original_id AND b.subscription->>'environment'='Production'
   AND b.subscription->>'mxAnnual'='true' AND (b.subscription->>'status'='active'
    OR (b.subscription->>'purchasedAt')::bigint<c.observed_purchase_ms
    OR (b.subscription->>'signedAt')::bigint<c.observed_signed_ms));
  DELETE FROM ritc.renewal_route_loss WHERE day<=utc_day-30;
 END IF;
 RETURN (SELECT coalesce(sum(count),0) FROM ritc.renewal_route_loss WHERE day BETWEEN utc_day-1 AND utc_day);
END $$;
