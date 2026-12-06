-- =====================================================================
--  Restaurant IMS - presentation demo data (part 2 of restaurant_ims_demo.sql)
--
--  Users (staff ID / password):
--    Inventory managers : INV001 Kavya Menon      / manager123
--                         INV002 Rahul Verma      / manager456
--    Receptionists      : REC001 Priya Nair       / rec123
--                         REC002 Ananya Rao       / reception1
--                         REC003 Vikram Shetty    / reception2
--    Kitchen staff      : KIT001 Chef Arjun Rao   / kit123
--                         KIT002 Meena Pillai     / kitchen01
--                         KIT003 Rohan Das        / kitchen02
--                         KIT004 Farah Khan       / kitchen03   (disabled, to show that feature)
--
--  Food storage: 28 items (12 hot-storage fresh items, 16 cold-storage dry, packaged and
--  long-life items), each with a shelf life, current batches with expiry dates, and four
--  weeks of history: deliveries, completed orders, end-of-day moves to the sustainability
--  section and weekly clearances. Dates are relative to today, so the data always looks
--  current, and "Reset demo data" in the app rebuilds it.
-- =====================================================================
SET search_path = rims, public;

-- ---------------------------------------------------------------------
--  Users
-- ---------------------------------------------------------------------
-- clear the small built-in demo first (its orders point at the old demo users)
TRUNCATE rims.inventory_log, rims.sustainability_items, rims.order_items, rims.orders, rims.stock_batches RESTART IDENTITY CASCADE;
DELETE FROM rims.staff;
INSERT INTO rims.staff (staff_id, full_name, role, password_hash, is_active, created_at, last_login_at, password_changed_at) VALUES
    ('INV001', 'Kavya Menon',    'manager',      crypt('manager123', gen_salt('bf')), TRUE,  now() - interval '120 days', now() - interval '35 minutes', NULL),
    ('INV002', 'Rahul Verma',    'manager',      crypt('manager456', gen_salt('bf')), TRUE,  now() - interval '64 days',  now() - interval '1 day 3 hours', NULL),
    ('REC001', 'Priya Nair',     'receptionist', crypt('rec123',     gen_salt('bf')), TRUE,  now() - interval '118 days', now() - interval '20 minutes', NULL),
    ('REC002', 'Ananya Rao',     'receptionist', crypt('reception1', gen_salt('bf')), TRUE,  now() - interval '75 days',  now() - interval '2 days 6 hours', NULL),
    ('REC003', 'Vikram Shetty',  'receptionist', crypt('reception2', gen_salt('bf')), TRUE,  now() - interval '30 days',  now() - interval '1 day 1 hour', now() - interval '12 days'),
    ('KIT001', 'Chef Arjun Rao', 'kitchen',      crypt('kit123',     gen_salt('bf')), TRUE,  now() - interval '118 days', now() - interval '15 minutes', NULL),
    ('KIT002', 'Meena Pillai',   'kitchen',      crypt('kitchen01',  gen_salt('bf')), TRUE,  now() - interval '90 days',  now() - interval '5 hours', NULL),
    ('KIT003', 'Rohan Das',      'kitchen',      crypt('kitchen02',  gen_salt('bf')), TRUE,  now() - interval '41 days',  now() - interval '1 day 2 hours', NULL),
    ('KIT004', 'Farah Khan',     'kitchen',      crypt('kitchen03',  gen_salt('bf')), FALSE, now() - interval '200 days', now() - interval '47 days', NULL);

-- ---------------------------------------------------------------------
--  Food storage and four weeks of history
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION rims.seed_demo_data() RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_recs     TEXT[] := ARRAY(SELECT staff_id FROM rims.staff WHERE role = 'receptionist' AND is_active ORDER BY staff_id);
    v_cooks    TEXT[] := ARRAY(SELECT staff_id FROM rims.staff WHERE role = 'kitchen' AND is_active ORDER BY staff_id);
    v_mgrs     TEXT[] := ARRAY(SELECT staff_id FROM rims.staff WHERE role = 'manager' AND is_active ORDER BY staff_id);
    v_names    TEXT[] := ARRAY['Meera Iyer','Karan Shah','Anita D''Souza','Rohit Menon','Sneha Kulkarni','Arjun Nair',
                               'Divya Reddy','Imran Sheikh','Pooja Hegde','Sanjay Gupta','Lakshmi Iyer','Nikhil Jain',
                               'Ritu Malhotra','Aditya Bhat','Fatima Ali','Suresh Kumar','Neha Joshi','Rahul Desai',
                               'Kavitha Rao','Deepak Verma','Shreya Ghosh','Manoj Pillai','Asha Thomas','Varun Kapoor'];
    v_day      INTEGER;
    v_date     DATE;
    v_orders   INTEGER;
    v_order    TEXT;
    v_at       TIMESTAMPTZ;
    v_done     TIMESTAMPTZ;
    v_lines    INTEGER;
    v_item     RECORD;
    v_qty      INTEGER;
    v_left     INTEGER;
    v_restock  INTEGER;
    v_pop_total NUMERIC;
    v_newer    DATE;
    v_older    DATE;
    i          INTEGER;
    j          INTEGER;
BEGIN
    TRUNCATE inventory_log, sustainability_items, order_items, orders, stock_batches, inventory_items RESTART IDENTITY CASCADE;
    TRUNCATE order_drafts RESTART IDENTITY;
    PERFORM setval('order_number_seq', 1001, false);
    PERFORM setseed(0.42);   -- same "random" data every time

    -- Items. daily = typical delivery per day (hot) or per week (cold); use = most one order line takes
    CREATE TEMP TABLE demo_items (
        item_id TEXT, name TEXT, storage TEXT, unit TEXT, low INTEGER, shelf INTEGER, edible BOOLEAN,
        delivery INTEGER, use_max INTEGER, stock INTEGER, popular INTEGER
    ) ON COMMIT DROP;
    INSERT INTO demo_items VALUES
        -- hot storage: fresh, delivered every morning, leftovers leave at the end of the day
        ('I1',  'Spinach',           'Hot', 'kg',     4,   3, TRUE,  12, 2, 0, 3),
        ('I2',  'Chicken Breast',    'Hot', 'kg',     8,   2, TRUE,  24, 3, 0, 6),
        ('I3',  'Paneer',            'Hot', 'kg',     5,   3, TRUE,  14, 2, 0, 5),
        ('I4',  'Mutton',            'Hot', 'kg',     4,   2, TRUE,  10, 2, 0, 3),
        ('I5',  'Fresh Coriander',   'Hot', 'bunch',  5,   3, TRUE,  15, 2, 0, 4),
        ('I6',  'Prawns',            'Hot', 'kg',     3,   2, TRUE,   8, 2, 0, 2),
        ('I7',  'Tomatoes',          'Hot', 'kg',     6,   5, TRUE,  18, 3, 0, 5),
        ('I8',  'Fresh Cream',       'Hot', 'litre',  3,   4, TRUE,   8, 1, 0, 3),
        ('I9',  'Curd',              'Hot', 'kg',     4,   3, TRUE,  10, 2, 0, 3),
        ('I10', 'Green Chillies',    'Hot', 'kg',     1,   5, TRUE,   3, 1, 0, 2),
        ('I11', 'Seer Fish',         'Hot', 'kg',     3,   2, TRUE,   8, 2, 0, 2),
        ('I12', 'Mint',              'Hot', 'bunch',  3,   3, TRUE,   8, 1, 0, 2),
        -- cold storage: dry, packaged and long-life, delivered about once a week
        ('C1',  'Potatoes',          'Cold','kg',    15,  60, TRUE,  60, 3, 55, 4),
        ('C2',  'Onions',            'Cold','kg',    20,  30, TRUE,  80, 4, 70, 6),
        ('C3',  'Basmati Rice',      'Cold','kg',    25, 365, TRUE,  90, 3, 85, 7),
        ('C4',  'Atta (Wheat Flour)','Cold','kg',    20, 180, TRUE,  70, 3, 60, 5),
        ('C5',  'Toor Dal',          'Cold','kg',    10, 365, TRUE,  35, 2, 30, 4),
        ('C6',  'Sunflower Oil',     'Cold','litre', 15, 270, TRUE,  45, 2, 40, 4),
        ('C7',  'Ghee',              'Cold','kg',     5, 180, TRUE,  15, 1, 14, 3),
        ('C8',  'Garam Masala',      'Cold','pack',   5, 365, TRUE,  20, 1, 18, 3),
        ('C9',  'Canned Tomatoes',   'Cold','can',   12, 730, TRUE,  48, 2, 30, 2),
        ('C10', 'Packaged Pasta',    'Cold','pack',  10, 365, TRUE,  40, 2, 33, 2),
        ('C11', 'Sugar',             'Cold','kg',    10, 365, TRUE,  25, 1, 22, 2),
        ('C12', 'Salt',              'Cold','kg',     5, 730, TRUE,  10, 1,  9, 2),
        ('C13', 'Carrots',           'Cold','kg',     6,  21, TRUE,  25, 2, 18, 3),
        ('C14', 'Apples',            'Cold','kg',     8,  21, TRUE,  30, 2, 26, 2),
        ('C15', 'Cashews',           'Cold','kg',     3, 180, TRUE,  10, 1,  4, 2),
        ('C16', 'Paper Napkins',     'Cold','pack',  10, NULL, FALSE, 50, 2, 40, 0);

    SELECT sum(popular) INTO v_pop_total FROM demo_items;
    -- fresh items: low-stock level = about a quarter of a normal day's use
    UPDATE demo_items SET low = greatest(1, round(0.25 * 44.0 * popular / v_pop_total * (use_max + 1) / 2.0)::int)
    WHERE storage = 'Hot';
    INSERT INTO inventory_items (item_id, name, storage, quantity, unit, low_stock_level, shelf_life_days, is_edible)
    SELECT item_id, name, storage::storage_type, 0, unit, low, shelf, edible FROM demo_items;

    -- running stock while replaying history (cold items start where the simulation says)
    CREATE TEMP TABLE demo_stock (item_id TEXT PRIMARY KEY, qty INTEGER, last_restock DATE) ON COMMIT DROP;
    -- (+10 potatoes and +4 apples become the two old batches the controller moves at start-up)
    INSERT INTO demo_stock
    SELECT item_id, CASE WHEN storage = 'Cold' THEN stock + delivery + CASE item_id WHEN 'C1' THEN 10 WHEN 'C14' THEN 4 ELSE 0 END ELSE 0 END,
           current_date - 28
    FROM demo_items;
    -- opening stock four weeks ago
    INSERT INTO inventory_log (item_id, change, qty_after, reason, staff_id, logged_at)
    SELECT item_id, qty, qty, 'RESTOCK', v_mgrs[1], (current_date - 28) + time '09:00'
    FROM demo_stock WHERE qty > 0;

    FOR v_day IN REVERSE 27..0 LOOP
        v_date := current_date - v_day;

        -- 08:30 deliveries: every hot item, and cold items that are running low
        FOR v_item IN SELECT d.*, s.qty AS on_hand FROM demo_items d JOIN demo_stock s USING (item_id) ORDER BY d.item_id LOOP
            v_restock := 0;
            IF v_item.storage = 'Hot' THEN
                -- about 25% more than a day's expected use: ~44 order lines a day, shared by popularity
                v_restock := greatest(2, round(1.25 * 44.0 * v_item.popular / v_pop_total
                                               * (v_item.use_max + 1) / 2.0 * (0.85 + random() * 0.3))::int);
            ELSIF v_item.on_hand <= v_item.low * 1.6 AND v_day > 0 THEN
                v_restock := v_item.delivery;
            END IF;
            IF v_restock > 0 THEN
                UPDATE demo_stock SET qty = qty + v_restock, last_restock = v_date WHERE item_id = v_item.item_id;
                INSERT INTO inventory_log (item_id, change, qty_after, reason, staff_id, logged_at)
                SELECT v_item.item_id, v_restock, qty, 'RESTOCK',
                       v_mgrs[1 + floor(random() * greatest(array_length(v_mgrs, 1), 1))::int],
                       v_date + time '08:30' + random() * interval '40 minutes'
                FROM demo_stock WHERE item_id = v_item.item_id;
            END IF;
        END LOOP;

        -- orders through the day (fewer today, and only up to now)
        v_orders := CASE WHEN v_day = 0 THEN 12
                         WHEN extract(isodow FROM v_date) IN (6, 7) THEN 26 + floor(random() * 8)::int
                         ELSE 16 + floor(random() * 8)::int END;
        FOR i IN 1..v_orders LOOP
            v_at := CASE WHEN v_day = 0 THEN now() - (v_orders - i) * interval '14 minutes' - interval '3 minutes'
                         ELSE v_date + time '11:30' + (i - 1) * (interval '11 hours' / v_orders) + random() * interval '20 minutes' END;
            v_done := v_at + interval '12 minutes' + random() * interval '14 minutes';
            v_order := 'ORD' || nextval('order_number_seq');
            INSERT INTO orders (order_id, customer_name, status, created_by, created_at, eta, completed_at, completed_by)
            VALUES (v_order, v_names[1 + floor(random() * array_length(v_names, 1))::int],
                    CASE WHEN v_day = 0 AND i > v_orders - 2 THEN 'Pending'::order_status
                         WHEN v_day = 0 AND i > v_orders - 4 THEN 'Preparing'::order_status
                         ELSE 'Completed'::order_status END,
                    v_recs[1 + floor(random() * greatest(array_length(v_recs, 1), 1))::int],
                    v_at, v_at + interval '20 minutes',
                    CASE WHEN v_day = 0 AND i > v_orders - 4 THEN NULL ELSE v_done END,
                    CASE WHEN v_day = 0 AND i > v_orders - 4 THEN NULL
                         ELSE v_cooks[1 + floor(random() * greatest(array_length(v_cooks, 1), 1))::int] END);

            v_lines := 1 + floor(random() * 3)::int;
            FOR j IN 1..v_lines LOOP
                -- popular items come up more often
                SELECT d.*, s.qty AS on_hand INTO v_item
                FROM demo_items d JOIN demo_stock s USING (item_id)
                WHERE d.popular > 0 AND NOT EXISTS (SELECT 1 FROM order_items oi WHERE oi.order_id = v_order AND oi.item_id = d.item_id)
                ORDER BY -ln(1 - random()) / d.popular LIMIT 1;   -- picked in proportion to popularity
                v_qty := least(1 + floor(random() * v_item.use_max)::int, v_item.on_hand);
                CONTINUE WHEN v_qty < 1;
                INSERT INTO order_items (order_id, item_id, quantity) VALUES (v_order, v_item.item_id, v_qty);
                IF NOT (v_day = 0 AND i > v_orders - 4) THEN
                    UPDATE demo_stock SET qty = qty - v_qty WHERE item_id = v_item.item_id;
                    INSERT INTO inventory_log (item_id, change, qty_after, reason, order_id, staff_id, logged_at)
                    SELECT v_item.item_id, -v_qty, qty, 'ORDER_COMPLETED', v_order,
                           (SELECT completed_by FROM orders WHERE order_id = v_order), v_done
                    FROM demo_stock WHERE item_id = v_item.item_id;
                END IF;
            END LOOP;
            IF NOT EXISTS (SELECT 1 FROM order_items WHERE order_id = v_order) THEN
                INSERT INTO order_items (order_id, item_id, quantity) VALUES (v_order, 'C3', 1);
                UPDATE demo_stock SET qty = qty - 1 WHERE item_id = 'C3';
            END IF;
        END LOOP;

        -- Yesterday's closing stock count found less than the system showed (spillage, spoilage):
        -- three items end up low, so the Overview has something to flag
        IF v_day = 1 THEN
            FOR v_item IN SELECT s.item_id, s.qty, t.target FROM demo_stock s
                          JOIN (VALUES ('C15', 2), ('C7', 4), ('C12', 4)) AS t(item_id, target) USING (item_id) LOOP
                CONTINUE WHEN v_item.qty <= v_item.target;
                UPDATE demo_stock SET qty = v_item.target WHERE item_id = v_item.item_id;
                INSERT INTO inventory_log (item_id, change, qty_after, reason, staff_id, logged_at)
                VALUES (v_item.item_id, v_item.target - v_item.qty, v_item.target, 'MANUAL_ADJUSTMENT', v_mgrs[1], v_date + time '22:30');
            END LOOP;
        END IF;

        -- 23:00 end of day (not today yet): hot leftovers go to the sustainability section
        IF v_day > 0 THEN
            FOR v_item IN SELECT d.*, s.qty AS on_hand FROM demo_items d JOIN demo_stock s USING (item_id)
                          WHERE d.storage = 'Hot' AND s.qty > 0 ORDER BY d.item_id LOOP
                v_left := v_item.on_hand;
                UPDATE demo_stock SET qty = 0 WHERE item_id = v_item.item_id;
                INSERT INTO inventory_log (item_id, change, qty_after, reason, logged_at)
                VALUES (v_item.item_id, -v_left, 0, 'MOVED_TO_SUSTAINABILITY', v_date + time '23:00');
                INSERT INTO sustainability_items (item_id, description, quantity, unit, category, reason, moved_at)
                VALUES (v_item.item_id, v_item.name || ' (received ' || to_char(v_date, 'DD Mon') || ')', v_left, v_item.unit,
                        CASE WHEN random() < 0.8 THEN 'edible' ELSE 'biodegradable' END::sust_category,
                        'end_of_day', v_date + time '23:00');
            END LOOP;
            -- now and then: packaging and kitchen waste logged by hand
            IF random() < 0.35 THEN
                INSERT INTO sustainability_items (description, quantity, unit, category, reason, moved_at, moved_by)
                VALUES ((ARRAY['Cardboard delivery boxes','Used cooking oil','Vegetable peels','Plastic crates (damaged)','Glass jars'])[1 + floor(random() * 5)::int],
                        2 + floor(random() * 6)::int,
                        'pcs', (ARRAY['non_biodegradable','biodegradable','biodegradable','non_biodegradable','non_biodegradable'])[1 + floor(random() * 5)::int]::sust_category,
                        'manual', v_date + time '22:00', v_mgrs[1]);
            END IF;
        END IF;
    END LOOP;

    -- weekly clearances: everything moved before each clearance went to charity / fertilizer / recycling
    FOR i IN 1..3 LOOP
        UPDATE sustainability_items
        SET cleared_at = (current_date - (i * 7 - 4)) + time '10:00',
            cleared_by = v_mgrs[1],
            used_for = CASE category WHEN 'edible' THEN 'charity'::sust_use
                                     WHEN 'biodegradable' THEN 'fertilizer'::sust_use
                                     ELSE 'recycling'::sust_use END
        WHERE cleared_at IS NULL AND moved_at < (current_date - (i * 7 - 4)) + time '10:00'
          AND moved_at >= (current_date - (i * 7 + 3)) + time '10:00';
    END LOOP;
    UPDATE sustainability_items
    SET cleared_at = (current_date - 25) + time '10:00', cleared_by = v_mgrs[1],
        used_for = CASE category WHEN 'edible' THEN 'charity'::sust_use WHEN 'biodegradable' THEN 'fertilizer'::sust_use ELSE 'recycling'::sust_use END
    WHERE cleared_at IS NULL AND moved_at < (current_date - 25) + time '10:00';

    -- Batches now in stock. Hot: today's delivery minus today's use. Cold: what's left,
    -- split into an older and a newer delivery so expiry dates differ.
    FOR v_item IN SELECT d.*, s.qty AS on_hand, s.last_restock FROM demo_items d JOIN demo_stock s USING (item_id)
                  WHERE s.qty > 0 ORDER BY d.item_id LOOP
        IF v_item.storage = 'Hot' THEN
            INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
            VALUES (v_item.item_id, v_item.on_hand, current_date, current_date + v_item.shelf, v_mgrs[1]);
        ELSE
            -- the two old batches for the controller (counted in the history above)
            IF v_item.item_id = 'C1' THEN
                INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
                VALUES ('C1', 10, current_date - 32, current_date + 28, v_mgrs[1]);
                v_item.on_hand := v_item.on_hand - 10;
            ELSIF v_item.item_id = 'C14' THEN
                INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
                VALUES ('C14', 4, current_date - 22, current_date - 1, v_mgrs[1]);
                v_item.on_hand := v_item.on_hand - 4;
            END IF;
            v_qty := CASE WHEN v_item.on_hand >= 8 THEN v_item.on_hand / 3 ELSE 0 END;
            -- delivery dates: recent enough to be under 30 days old and still within shelf life
            v_newer := greatest(v_item.last_restock, current_date - 6);
            v_older := greatest(v_item.last_restock - 9, current_date - 25);
            IF v_item.shelf IS NOT NULL AND v_older + v_item.shelf < current_date + 5 THEN
                v_older := current_date + 5 - v_item.shelf;
            END IF;
            IF v_older >= v_newer THEN v_older := v_newer - 3; END IF;
            IF v_qty > 0 THEN
                INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
                VALUES (v_item.item_id, v_qty, v_older,
                        CASE WHEN v_item.shelf IS NOT NULL THEN v_older + v_item.shelf END, v_mgrs[1]);
            END IF;
            INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
            VALUES (v_item.item_id, v_item.on_hand - v_qty, v_newer,
                    CASE WHEN v_item.shelf IS NOT NULL THEN v_newer + v_item.shelf END, v_mgrs[1]);
        END IF;
    END LOOP;

    -- Suppliers (optional): most deliveries name one; paper napkins don't, to show it can be left empty
    UPDATE stock_batches SET supplier = CASE
        WHEN item_id IN ('I2', 'I4', 'I6', 'I11') THEN 'Coastal Fresh Meats & Seafood'
        WHEN item_id IN ('I3', 'I8', 'I9') THEN 'Sunrise Dairy Co-op'
        WHEN item_id IN ('I1', 'I5', 'I7', 'I10', 'I12', 'C13', 'C14') THEN 'Green Valley Farms'
        WHEN item_id IN ('C8', 'C15') THEN 'Spice Route Traders'
        WHEN item_id = 'C16' THEN NULL
        ELSE 'Metro Wholesale Traders' END;
    -- the older potato and onion deliveries came from the farm instead of the wholesaler
    UPDATE stock_batches SET supplier = 'Green Valley Farms'
    WHERE batch_id IN (SELECT min(batch_id) FROM stock_batches WHERE item_id IN ('C1', 'C2') GROUP BY item_id);

    -- Two unfinished orders, saved automatically: REC001 sees theirs restored on Take Order
    INSERT INTO order_drafts (customer, items, saved_by, created_at, updated_at) VALUES
        ('Table 4 - Sharma family',
         '[{"itemId":"I3","name":"Paneer","qty":2,"unit":"kg"},{"itemId":"C3","name":"Basmati Rice","qty":2,"unit":"kg"}]',
         v_recs[1], now() - interval '25 minutes', now() - interval '25 minutes'),
        ('Phone order - Ravi',
         '[{"itemId":"I2","name":"Chicken Breast","qty":1,"unit":"kg"}]',
         v_recs[array_length(v_recs, 1)], now() - interval '8 minutes', now() - interval '8 minutes');
END $$;

SELECT rims.seed_demo_data();

-- ---------------------------------------------------------------------
--  Views for presenting the data in pgAdmin (right-click a view → View/Edit Data)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW rims.demo_food_storage AS
SELECT i.item_id AS "ID", i.name AS "Item", i.storage AS "Storage", i.quantity AS "In stock", i.unit AS "Unit",
       i.low_stock_level AS "Low-stock level",
       CASE WHEN i.quantity = 0 THEN 'Out of stock' WHEN i.quantity <= i.low_stock_level THEN 'Low' ELSE 'OK' END AS "Status",
       i.shelf_life_days AS "Shelf life (days)", i.is_edible AS "Edible",
       (SELECT count(*) FROM rims.stock_batches b WHERE b.item_id = i.item_id AND b.is_active) AS "Batches",
       (SELECT min(expires_on) FROM rims.stock_batches b WHERE b.item_id = i.item_id AND b.is_active) AS "Next expiry"
FROM rims.inventory_items i WHERE i.is_active
ORDER BY i.storage, i.name;

CREATE OR REPLACE VIEW rims.demo_batches AS
SELECT b.batch_id AS "Batch", i.name AS "Item", i.storage AS "Storage", b.quantity AS "Quantity", i.unit AS "Unit",
       b.received_on AS "Received", coalesce(b.supplier, '-') AS "Supplier",
       b.expires_on AS "Expires", b.expires_on - current_date AS "Days left",
       s.full_name AS "Received by"
FROM rims.stock_batches b JOIN rims.inventory_items i USING (item_id) LEFT JOIN rims.staff s ON s.staff_id = b.created_by
WHERE b.is_active
ORDER BY b.expires_on NULLS LAST, i.name;

CREATE OR REPLACE VIEW rims.demo_users AS
SELECT s.staff_id AS "Staff ID", s.full_name AS "Name",
       CASE s.role WHEN 'manager' THEN 'Inventory manager' WHEN 'kitchen' THEN 'Kitchen staff' ELSE 'Receptionist' END AS "Role",
       CASE WHEN s.is_active THEN 'Active' ELSE 'Disabled' END AS "Status",
       s.created_at::date AS "Joined", s.last_login_at AS "Last signed in",
       (SELECT count(*) FROM rims.orders o WHERE o.created_by = s.staff_id) AS "Orders taken",
       (SELECT count(*) FROM rims.orders o WHERE o.completed_by = s.staff_id) AS "Orders completed",
       (SELECT count(*) FROM rims.inventory_log l WHERE l.staff_id = s.staff_id AND l.reason = 'RESTOCK') AS "Deliveries recorded"
FROM rims.staff s
ORDER BY s.role DESC, s.staff_id;

CREATE OR REPLACE VIEW rims.demo_orders AS
SELECT o.order_id AS "Order", o.customer_name AS "Customer", o.status AS "Status", o.created_at AS "Placed",
       o.completed_at AS "Completed", r.full_name AS "Taken by", k.full_name AS "Cooked by",
       (SELECT string_agg(i.name || ' x' || oi.quantity, ', ' ORDER BY i.name)
        FROM rims.order_items oi JOIN rims.inventory_items i USING (item_id) WHERE oi.order_id = o.order_id) AS "Items"
FROM rims.orders o LEFT JOIN rims.staff r ON r.staff_id = o.created_by LEFT JOIN rims.staff k ON k.staff_id = o.completed_by
ORDER BY o.created_at DESC;

CREATE OR REPLACE VIEW rims.demo_sustainability AS
SELECT x.moved_at::date AS "Moved on", x.description AS "What", x.quantity AS "Quantity", x.unit AS "Unit",
       x.category AS "Category", x.reason AS "Why", x.used_for AS "Went to", x.cleared_at::date AS "Cleared on"
FROM rims.sustainability_items x
ORDER BY x.moved_at DESC;

-- Quick summary
SELECT 'Items' AS "What", count(*)::text AS "Count" FROM rims.inventory_items
UNION ALL SELECT 'Batches in stock', count(*)::text FROM rims.stock_batches WHERE is_active
UNION ALL SELECT 'Orders (4 weeks)', count(*)::text FROM rims.orders
UNION ALL SELECT 'Stock movements', count(*)::text FROM rims.inventory_log
UNION ALL SELECT 'Sustainability entries', count(*)::text FROM rims.sustainability_items
UNION ALL SELECT 'Users', count(*)::text FROM rims.staff;
