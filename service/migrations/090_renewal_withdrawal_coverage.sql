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
