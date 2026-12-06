-- Erase every account except the two demo accounts (REC001 and KIT001), so you can
-- create accounts again from scratch. Run it in pgAdmin's Query Tool on restaurant_ims.
--
-- Keeps: the demo accounts, all items, stock, batches, orders, reports and sustainability
-- entries. Orders and stock changes made by an erased account stay; they just no longer
-- show who made them.
-- This can't be undone. Close the app on every computer first.
BEGIN;
SET search_path = rims, public;

CREATE TEMP TABLE erased ON COMMIT DROP AS
    SELECT staff_id FROM rims.staff WHERE staff_id NOT IN ('REC001', 'KIT001');

UPDATE rims.orders SET created_by = NULL WHERE created_by IN (SELECT staff_id FROM erased);
UPDATE rims.orders SET completed_by = NULL WHERE completed_by IN (SELECT staff_id FROM erased);
UPDATE rims.inventory_log SET staff_id = NULL WHERE staff_id IN (SELECT staff_id FROM erased);
UPDATE rims.stock_batches SET created_by = NULL WHERE created_by IN (SELECT staff_id FROM erased);
UPDATE rims.sustainability_items SET moved_by = NULL WHERE moved_by IN (SELECT staff_id FROM erased);
UPDATE rims.sustainability_items SET cleared_by = NULL WHERE cleared_by IN (SELECT staff_id FROM erased);
UPDATE rims.staff SET approved_by = NULL WHERE approved_by IN (SELECT staff_id FROM erased);
DELETE FROM rims.staff WHERE staff_id IN (SELECT staff_id FROM erased);

COMMIT;

-- Should list only REC001 and KIT001
SELECT staff_id, full_name, role FROM rims.staff ORDER BY staff_id;
