-- Cover the shop and both participant foreign keys from 095. The participant
-- indexes also support retiring active questions on membership and block changes.
CREATE INDEX home_item_check_shop ON ritc.home_item_check(household_id,shop_id);
CREATE INDEX home_item_check_shopper ON ritc.home_item_check(household_id,shopper_id);
CREATE INDEX home_item_check_recipient ON ritc.home_item_check(household_id,recipient_id);
