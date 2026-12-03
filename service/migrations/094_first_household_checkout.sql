-- One outstanding first checkout per household. After verified binding only the
-- Apple token mapping remains, for renewals, redelivery and second-device restore.
CREATE TABLE ritc.billing_first_checkout (
 household_id uuid PRIMARY KEY,
 purchaser_id uuid NOT NULL,
 request_id uuid,
 sheet_admitted boolean NOT NULL DEFAULT false,
 purchase_token uuid NOT NULL UNIQUE,
 FOREIGN KEY (household_id,purchaser_id) REFERENCES ritc.billing_account ON DELETE CASCADE
);
ALTER TABLE ritc.billing_first_checkout ENABLE ROW LEVEL SECURITY;
ALTER TABLE ritc.billing_first_checkout FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_scope ON ritc.billing_first_checkout
 USING (household_id::text=(SELECT current_setting('app.household_id',true)))
 WITH CHECK (household_id::text=(SELECT current_setting('app.household_id',true)));
CREATE POLICY verified_apple_notification_route ON ritc.billing_first_checkout FOR SELECT
 USING (purchase_token::text=(SELECT current_setting('app.billing_token',true)));
GRANT SELECT,INSERT,DELETE,UPDATE(request_id,sheet_admitted) ON ritc.billing_first_checkout TO ritc_app;
