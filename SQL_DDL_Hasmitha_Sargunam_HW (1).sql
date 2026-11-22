/*
 SQL DDL HOMEWORK - AUCTION HOUSE (PostgreSQL 15+)
 Author: Hasmitha Sargunam

 HOW TO RUN
   psql -U postgres -f SQL_DDL_Hasmitha_Sargunam_HW.sql
   (In pgAdmin/DBeaver: create the database by hand, connect, run from CREATE SCHEMA on.)
   The script can be run many times: no errors, no duplicate rows.
   PostgreSQL 15+ is needed because of UNIQUE NULLS NOT DISTINCT in category.

 CHANGES TO THE LOGICAL MODEL (diagram updated accordingly)
   1. record_ts column added to every table (required by the task, audit only).
   2. Four "date > 2000-01-01" checks added (participant, item, auction, fee_schedule).
   3. No data types were changed.

 3NF
   Every non-key column depends on the key, the whole key and nothing but the key.
   Histories (roles, addresses, ownership, lot status, fees) are separate tables.
   Prices and fees are not copied into sale/payment, they come from bid and fee_schedule.
   Surrogate keys are GENERATED ALWAYS AS IDENTITY, so only the database creates ids.

 DATA TYPES - RISK OF A WRONG CHOICE
   integer/smallint/bigint: too small overflows and inserts fail; too big wastes space.
   varchar(n): no limit lets junk in; a limit that is too short rejects valid data.
   numeric(12,2) for money: float gives rounding errors, so totals would be wrong.
   date / timestamptz: timestamptz keeps exact moments across time zones (who bid first);
     text or plain timestamp would break ordering.
   char(2) country code: free text would allow 'Lithuania', 'LTU', 'lt'.
   smallint for year/lot number/percent: a text type would accept values like 'abc'.

 WHY DDL ORDER MATTERS
   A foreign key needs the parent table to exist already. Parents come first:
   participant, role -> participant_role, participant_address -> category -> item
   -> item_ownership, item_appraisal -> auction -> lot -> lot_status_history, bid
   -> fee_schedule -> sale -> payment.
   Wrong order gives: ERROR: relation "auction_house.participant" does not exist.
   The same for data: a child row inserted before its parent fails with
   "violates foreign key constraint".

 IF A FOREIGN KEY IS MISSING
   Orphan rows appear (a bid on a lot that does not exist), parents can be deleted
   while children still use them, JOINs silently lose rows, and the data
   cannot be trusted.
*/

-- ---------------------------------------------------------------------------
-- 1. DATABASE AND SCHEMA
-- ---------------------------------------------------------------------------
-- CREATE DATABASE has no IF NOT EXISTS, so \gexec runs it only when needed.
SELECT 'CREATE DATABASE auction_house_db'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'auction_house_db')\gexec

\connect auction_house_db

CREATE SCHEMA IF NOT EXISTS auction_house;
SET search_path TO auction_house, public;

-- ---------------------------------------------------------------------------
-- 2. TABLES (parents first)
-- ---------------------------------------------------------------------------

-- Tables that reference nothing

CREATE TABLE IF NOT EXISTS participant (
    participant_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    first_name     varchar(60)  NOT NULL,
    last_name      varchar(60)  NOT NULL,
    email          varchar(120) NOT NULL UNIQUE,   -- one e-mail = one participant
    phone          varchar(25),
    registered_at  timestamptz  NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS role (
    role_id   smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    role_name varchar(30) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS fee_schedule (
    fee_schedule_id       smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    buyer_premium_pct     numeric(5,2) NOT NULL CHECK (buyer_premium_pct BETWEEN 0 AND 100),
    seller_commission_pct numeric(5,2) NOT NULL CHECK (seller_commission_pct BETWEEN 0 AND 100),
    valid_from            date NOT NULL,
    valid_to              date,
    CONSTRAINT ck_fee_schedule_period CHECK (valid_to IS NULL OR valid_to > valid_from)
);

-- Category points to itself (parent category)
CREATE TABLE IF NOT EXISTS category (
    category_id        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent_category_id integer REFERENCES category (category_id),
    category_name      varchar(80) NOT NULL,
    CONSTRAINT ck_category_not_own_parent
        CHECK (parent_category_id IS NULL OR parent_category_id <> category_id),
    -- NULLS NOT DISTINCT: two top-level categories cannot have the same name
    CONSTRAINT uq_category_name_per_parent
        UNIQUE NULLS NOT DISTINCT (parent_category_id, category_name)
);

-- Tables that depend on the ones above

CREATE TABLE IF NOT EXISTS participant_role (
    participant_id integer  NOT NULL REFERENCES participant (participant_id),
    role_id        smallint NOT NULL REFERENCES role (role_id),
    valid_from     date     NOT NULL DEFAULT CURRENT_DATE,
    valid_to       date,
    PRIMARY KEY (participant_id, role_id, valid_from),
    CONSTRAINT ck_participant_role_period CHECK (valid_to IS NULL OR valid_to > valid_from)
);

CREATE TABLE IF NOT EXISTS participant_address (
    participant_address_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    participant_id integer      NOT NULL REFERENCES participant (participant_id),
    country_code   char(2)      NOT NULL CHECK (country_code ~ '^[A-Z]{2}$'),
    city           varchar(80)  NOT NULL,
    street_line    varchar(120) NOT NULL,
    postal_code    varchar(15)  NOT NULL,
    valid_from     date         NOT NULL DEFAULT CURRENT_DATE,
    valid_to       date,
    CONSTRAINT ck_participant_address_period CHECK (valid_to IS NULL OR valid_to > valid_from)
);

CREATE TABLE IF NOT EXISTS item (
    item_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category_id   integer      NOT NULL REFERENCES category (category_id),
    title         varchar(150) NOT NULL,
    description   text,
    creation_year smallint CHECK (creation_year BETWEEN 0 AND 2100),
    registered_at timestamptz  NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS auction (
    auction_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    auctioneer_id integer      NOT NULL REFERENCES participant (participant_id),
    title         varchar(150) NOT NULL,
    format        varchar(10)  NOT NULL CHECK (format IN ('LIVE', 'ONLINE')),  -- only these values
    starts_at     timestamptz  NOT NULL,
    ends_at       timestamptz  NOT NULL,
    CONSTRAINT ck_auction_time CHECK (ends_at > starts_at)
);

-- Tables that depend on item / auction

CREATE TABLE IF NOT EXISTS item_ownership (
    item_ownership_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    item_id    integer NOT NULL REFERENCES item (item_id),
    owner_id   integer NOT NULL REFERENCES participant (participant_id),
    valid_from date    NOT NULL DEFAULT CURRENT_DATE,
    valid_to   date,
    CONSTRAINT ck_item_ownership_period CHECK (valid_to IS NULL OR valid_to > valid_from)
);

CREATE TABLE IF NOT EXISTS item_appraisal (
    appraisal_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    item_id       integer       NOT NULL REFERENCES item (item_id),
    appraiser_id  integer       NOT NULL REFERENCES participant (participant_id),
    estimate_low  numeric(12,2) NOT NULL CHECK (estimate_low >= 0),   -- cannot be negative
    estimate_high numeric(12,2) NOT NULL,
    appraised_at  timestamptz   NOT NULL DEFAULT now(),
    CONSTRAINT ck_item_appraisal_range CHECK (estimate_high >= estimate_low)
);

CREATE TABLE IF NOT EXISTS lot (
    lot_id        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    auction_id    integer       NOT NULL REFERENCES auction (auction_id),
    item_id       integer       NOT NULL REFERENCES item (item_id),
    lot_number    smallint      NOT NULL CHECK (lot_number > 0),
    start_price   numeric(12,2) NOT NULL CHECK (start_price >= 0),     -- cannot be negative
    reserve_price numeric(12,2),
    bid_increment numeric(12,2) NOT NULL DEFAULT 10 CHECK (bid_increment > 0),
    CONSTRAINT ck_lot_reserve CHECK (reserve_price IS NULL OR reserve_price >= start_price),
    CONSTRAINT uq_lot_number_per_auction UNIQUE (auction_id, lot_number),
    CONSTRAINT uq_item_once_per_auction  UNIQUE (auction_id, item_id)
);

-- Tables that depend on lot

CREATE TABLE IF NOT EXISTS lot_status_history (
    lot_id     integer     NOT NULL REFERENCES lot (lot_id),
    changed_at timestamptz NOT NULL DEFAULT now(),
    status     varchar(12) NOT NULL
        CHECK (status IN ('SCHEDULED', 'OPEN', 'SOLD', 'UNSOLD', 'WITHDRAWN')),
    PRIMARY KEY (lot_id, changed_at)
);

CREATE TABLE IF NOT EXISTS bid (
    bid_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    lot_id    integer       NOT NULL REFERENCES lot (lot_id),
    bidder_id integer       NOT NULL REFERENCES participant (participant_id),
    amount    numeric(12,2) NOT NULL CHECK (amount > 0),
    placed_at timestamptz   NOT NULL DEFAULT now(),
    CONSTRAINT uq_bid_amount_per_lot UNIQUE (lot_id, amount),
    -- target of the composite FK in sale
    CONSTRAINT uq_bid_with_lot       UNIQUE (bid_id, lot_id)
);

-- sale needs lot, bid and fee_schedule

CREATE TABLE IF NOT EXISTS sale (
    sale_id         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    lot_id          integer     NOT NULL UNIQUE REFERENCES lot (lot_id),
    winning_bid_id  bigint      NOT NULL UNIQUE,
    fee_schedule_id smallint    NOT NULL REFERENCES fee_schedule (fee_schedule_id),
    sold_at         timestamptz NOT NULL DEFAULT now(),
    -- the winning bid must belong to the same lot
    CONSTRAINT fk_sale_winning_bid_same_lot
        FOREIGN KEY (winning_bid_id, lot_id) REFERENCES bid (bid_id, lot_id)
);

-- payment needs sale (last)

CREATE TABLE IF NOT EXISTS payment (
    payment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sale_id    integer       NOT NULL REFERENCES sale (sale_id),
    amount     numeric(12,2) NOT NULL CHECK (amount > 0),
    method     varchar(15)   NOT NULL CHECK (method IN ('CARD', 'BANK_TRANSFER', 'CASH')),
    paid_at    timestamptz   NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- 3. INDEXES
-- ---------------------------------------------------------------------------
-- Partial unique indexes: only one current (valid_to IS NULL) row allowed
CREATE UNIQUE INDEX IF NOT EXISTS ux_participant_role_open
    ON participant_role (participant_id, role_id) WHERE valid_to IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_participant_address_current
    ON participant_address (participant_id) WHERE valid_to IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_item_ownership_current
    ON item_ownership (item_id) WHERE valid_to IS NULL;

-- Indexes for foreign keys that are joined often
CREATE INDEX IF NOT EXISTS ix_bid_lot_amount ON bid (lot_id, amount DESC);
CREATE INDEX IF NOT EXISTS ix_bid_bidder     ON bid (bidder_id);
CREATE INDEX IF NOT EXISTS ix_item_category  ON item (category_id);
CREATE INDEX IF NOT EXISTS ix_lot_item       ON lot (item_id);
CREATE INDEX IF NOT EXISTS ix_payment_sale   ON payment (sale_id);

-- ---------------------------------------------------------------------------
-- 4. CHECK CONSTRAINTS ADDED AFTER THE TABLES
-- ---------------------------------------------------------------------------
-- DROP IF EXISTS before ADD, so the script can run again.

-- Date must be after 2000-01-01.
-- Stops: wrong dates such as 1900-01-01 or 1970-01-01 from bad imports.
-- Without it: impossible dates would break reports and fee lookups.
ALTER TABLE participant  DROP CONSTRAINT IF EXISTS ck_participant_registered_after_2000;
ALTER TABLE participant  ADD CONSTRAINT ck_participant_registered_after_2000
    CHECK (registered_at > TIMESTAMPTZ '2000-01-01 00:00:00+00');

ALTER TABLE item         DROP CONSTRAINT IF EXISTS ck_item_registered_after_2000;
ALTER TABLE item         ADD CONSTRAINT ck_item_registered_after_2000
    CHECK (registered_at > TIMESTAMPTZ '2000-01-01 00:00:00+00');

ALTER TABLE auction      DROP CONSTRAINT IF EXISTS ck_auction_starts_after_2000;
ALTER TABLE auction      ADD CONSTRAINT ck_auction_starts_after_2000
    CHECK (starts_at > TIMESTAMPTZ '2000-01-01 00:00:00+00');

ALTER TABLE fee_schedule DROP CONSTRAINT IF EXISTS ck_fee_schedule_valid_from_after_2000;
ALTER TABLE fee_schedule ADD CONSTRAINT ck_fee_schedule_valid_from_after_2000
    CHECK (valid_from > DATE '2000-01-01');

/*
 WHAT EACH CONSTRAINT PREVENTS

 Not negative (estimate_low, start_price, bid_increment, bid.amount, payment.amount):
   stops negative or zero prices and payments.
   Without it a bid of -500 would be saved and totals / "highest bid" would be wrong.

 Specific values only (auction.format, lot status, payment.method, country_code):
   stops 'Live', 'on-line', 'cash money', 'lt'.
   Without it, filters and reports would split into dirty groups and miss rows.

 UNIQUE (email, role_name, lot number per auction, item per auction, bid amount per lot,
   sale.lot_id, sale.winning_bid_id):
   stops duplicate accounts, repeated lot numbers, the same bid twice, a lot sold twice.
   Without it one lot could be sold to two buyers.

 NOT NULL (names, email, prices, amounts, auction dates, winning_bid_id):
   stops rows with missing mandatory data (a bid without an amount, a sale without a bid).
   Without it NULL values slip through even the CHECKs (NULL > 0 is unknown, not false).

 Period / range checks (valid_to > valid_from, ends_at > starts_at, reserve >= start,
   estimate_high >= estimate_low, percent 0..100): stop impossible periods and prices.
*/

-- ---------------------------------------------------------------------------
-- 5. SAMPLE DATA
-- ---------------------------------------------------------------------------
-- How consistency is kept:
--   * Parents are inserted before children (same order as the DDL).
--   * No ids are hardcoded. Every foreign key is found by a natural key
--     (email, role name, item title, auction title + lot number) with a JOIN,
--     so a child row always points to the right parent.
--   * The winning bid is the highest bid of the lot, the fee schedule is the one
--     valid on the sale date, the payment is bid + buyer premium.
--   * Dates are relative to now(), so the data stays valid on any run date.
--   * Duplicates are avoided with ON CONFLICT DO NOTHING or WHERE NOT EXISTS.

INSERT INTO role (role_name)
VALUES ('BIDDER'), ('SELLER'), ('AUCTIONEER'), ('APPRAISER')
ON CONFLICT (role_name) DO NOTHING;

INSERT INTO participant (first_name, last_name, email, phone)
VALUES ('Alice',  'Vance',   'alice.vance@example.com',   '+370 600 11111'),
       ('Bruno',  'Keller',  'bruno.keller@example.com',  '+49 170 2222222'),
       ('Chloe',  'Martin',  'chloe.martin@example.com',  NULL),
       ('Daniel', 'Okoye',   'daniel.okoye@example.com',  '+44 7700 900333'),
       ('Elena',  'Petrova', 'elena.petrova@example.com', '+371 2000 4444'),
       ('Farid',  'Haddad',  'farid.haddad@example.com',  '+33 6 12 34 56 78')
ON CONFLICT (email) DO NOTHING;

INSERT INTO participant_role (participant_id, role_id)
SELECT p.participant_id, r.role_id
FROM (VALUES ('alice.vance@example.com',   'SELLER'),
             ('bruno.keller@example.com',  'BIDDER'),
             ('chloe.martin@example.com',  'BIDDER'),
             ('chloe.martin@example.com',  'SELLER'),
             ('daniel.okoye@example.com',  'AUCTIONEER'),
             ('elena.petrova@example.com', 'APPRAISER'),
             ('farid.haddad@example.com',  'BIDDER')) AS v (email, role_name)
JOIN participant p ON p.email = v.email
JOIN role r        ON r.role_name = v.role_name
WHERE NOT EXISTS (SELECT 1
                  FROM participant_role pr
                  WHERE pr.participant_id = p.participant_id
                    AND pr.role_id = r.role_id);

INSERT INTO participant_address (participant_id, country_code, city, street_line, postal_code)
SELECT p.participant_id, v.country_code, v.city, v.street_line, v.postal_code
FROM (VALUES ('alice.vance@example.com',  'LT', 'Vilnius', 'Gedimino pr. 10',   '01103'),
             ('bruno.keller@example.com', 'DE', 'Berlin',  'Torstrasse 5',      '10119'),
             ('daniel.okoye@example.com', 'GB', 'London',  'Baker Street 221',  'NW1 6XE'),
             ('farid.haddad@example.com', 'FR', 'Paris',   'Rue de Rivoli 20',  '75001'))
      AS v (email, country_code, city, street_line, postal_code)
JOIN participant p ON p.email = v.email
WHERE NOT EXISTS (SELECT 1
                  FROM participant_address a
                  WHERE a.participant_id = p.participant_id
                    AND a.valid_to IS NULL);

-- Categories: top level first, then children (parent found by name)
INSERT INTO category (parent_category_id, category_name)
SELECT NULL, v.category_name
FROM (VALUES ('Art'), ('Antiques'), ('Jewelry')) AS v (category_name)
WHERE NOT EXISTS (SELECT 1
                  FROM category c
                  WHERE c.parent_category_id IS NULL
                    AND c.category_name = v.category_name);

INSERT INTO category (parent_category_id, category_name)
SELECT parent.category_id, v.child_name
FROM (VALUES ('Art',      'Paintings'),
             ('Art',      'Sculpture'),
             ('Antiques', 'Furniture')) AS v (parent_name, child_name)
JOIN category parent
  ON parent.category_name = v.parent_name
 AND parent.parent_category_id IS NULL
WHERE NOT EXISTS (SELECT 1
                  FROM category c
                  WHERE c.parent_category_id = parent.category_id
                    AND c.category_name = v.child_name);

INSERT INTO item (category_id, title, description, creation_year)
SELECT c.category_id, v.title, v.description, v.creation_year
FROM (VALUES ('Paintings', 'Sunset over the Harbour', 'Oil on canvas, signed lower right', 1887),
             ('Sculpture', 'Bronze Horse',            'Cast bronze on marble base',        1920),
             ('Furniture', 'Oak Writing Desk',        'Victorian desk with leather top',   1850),
             ('Jewelry',   'Sapphire Ring',           'Platinum ring with a 3 ct sapphire', 1935))
      AS v (category_name, title, description, creation_year)
JOIN category c ON c.category_name = v.category_name
WHERE NOT EXISTS (SELECT 1 FROM item i WHERE i.title = v.title);

INSERT INTO item_ownership (item_id, owner_id)
SELECT i.item_id, p.participant_id
FROM (VALUES ('Sunset over the Harbour', 'alice.vance@example.com'),
             ('Bronze Horse',            'alice.vance@example.com'),
             ('Oak Writing Desk',        'chloe.martin@example.com'),
             ('Sapphire Ring',           'chloe.martin@example.com')) AS v (title, email)
JOIN item i        ON i.title = v.title
JOIN participant p ON p.email = v.email
WHERE NOT EXISTS (SELECT 1
                  FROM item_ownership o
                  WHERE o.item_id = i.item_id
                    AND o.valid_to IS NULL);

INSERT INTO item_appraisal (item_id, appraiser_id, estimate_low, estimate_high)
SELECT i.item_id, p.participant_id, v.estimate_low, v.estimate_high
FROM (VALUES ('Sunset over the Harbour', 700,  1000),
             ('Bronze Horse',            350,   500),
             ('Oak Writing Desk',        150,   300),
             ('Sapphire Ring',           900,  1400)) AS v (title, estimate_low, estimate_high)
JOIN item i        ON i.title = v.title
JOIN participant p ON p.email = 'elena.petrova@example.com'
WHERE NOT EXISTS (SELECT 1
                  FROM item_appraisal ap
                  WHERE ap.item_id = i.item_id
                    AND ap.appraiser_id = p.participant_id);

-- One finished auction (30 days ago) and one upcoming auction
INSERT INTO auction (auctioneer_id, title, format, starts_at, ends_at)
SELECT p.participant_id, v.title, v.format, v.starts_at, v.ends_at
FROM (VALUES ('Autumn Fine Art Sale',    'LIVE',
              date_trunc('day', now()) - INTERVAL '30 days' + INTERVAL '10 hours',
              date_trunc('day', now()) - INTERVAL '30 days' + INTERVAL '16 hours'),
             ('Winter Online Antiques',  'ONLINE',
              date_trunc('day', now()) + INTERVAL '14 days',
              date_trunc('day', now()) + INTERVAL '21 days')) AS v (title, format, starts_at, ends_at)
JOIN participant p ON p.email = 'daniel.okoye@example.com'
WHERE NOT EXISTS (SELECT 1 FROM auction a WHERE a.title = v.title);

INSERT INTO lot (auction_id, item_id, lot_number, start_price, reserve_price, bid_increment)
SELECT a.auction_id, i.item_id, v.lot_number, v.start_price, v.reserve_price, v.bid_increment
FROM (VALUES ('Autumn Fine Art Sale',   'Sunset over the Harbour', 1,  500,  800, 50),
             ('Autumn Fine Art Sale',   'Bronze Horse',            2,  300,  400, 25),
             ('Winter Online Antiques', 'Oak Writing Desk',        1,  200, NULL, 10),
             ('Winter Online Antiques', 'Sapphire Ring',           2, 1000, 1200, 50))
      AS v (auction_title, item_title, lot_number, start_price, reserve_price, bid_increment)
JOIN auction a ON a.title = v.auction_title
JOIN item i    ON i.title = v.item_title
ON CONFLICT (auction_id, lot_number) DO NOTHING;

-- Every lot is SCHEDULED 14 days before its auction
INSERT INTO lot_status_history (lot_id, changed_at, status)
SELECT l.lot_id, a.starts_at - INTERVAL '14 days', 'SCHEDULED'
FROM lot l
JOIN auction a ON a.auction_id = l.auction_id
WHERE NOT EXISTS (SELECT 1
                  FROM lot_status_history h
                  WHERE h.lot_id = l.lot_id
                    AND h.status = 'SCHEDULED');

-- Lots of the finished auction: OPEN at the start, SOLD at the end
INSERT INTO lot_status_history (lot_id, changed_at, status)
SELECT l.lot_id,
       CASE s.status WHEN 'OPEN' THEN a.starts_at ELSE a.ends_at END,
       s.status
FROM lot l
JOIN auction a ON a.auction_id = l.auction_id
              AND a.title = 'Autumn Fine Art Sale'
CROSS JOIN (VALUES ('OPEN'), ('SOLD')) AS s (status)
WHERE NOT EXISTS (SELECT 1
                  FROM lot_status_history h
                  WHERE h.lot_id = l.lot_id
                    AND h.status = s.status);

INSERT INTO bid (lot_id, bidder_id, amount, placed_at)
SELECT l.lot_id, p.participant_id, v.amount, a.starts_at + v.offset_min * INTERVAL '1 minute'
FROM (VALUES ('Autumn Fine Art Sale', 1, 'bruno.keller@example.com', 550, 15),
             ('Autumn Fine Art Sale', 1, 'chloe.martin@example.com', 600, 30),
             ('Autumn Fine Art Sale', 1, 'bruno.keller@example.com', 850, 60),
             ('Autumn Fine Art Sale', 2, 'farid.haddad@example.com', 300, 20),
             ('Autumn Fine Art Sale', 2, 'chloe.martin@example.com', 325, 40),
             ('Autumn Fine Art Sale', 2, 'farid.haddad@example.com', 450, 70))
      AS v (auction_title, lot_number, email, amount, offset_min)
JOIN auction a     ON a.title = v.auction_title
JOIN lot l         ON l.auction_id = a.auction_id AND l.lot_number = v.lot_number
JOIN participant p ON p.email = v.email
ON CONFLICT (lot_id, amount) DO NOTHING;

INSERT INTO fee_schedule (buyer_premium_pct, seller_commission_pct, valid_from, valid_to)
SELECT v.buyer_premium_pct, v.seller_commission_pct, v.valid_from, v.valid_to
FROM (VALUES (20.00, 10.00, DATE '2020-01-01', DATE '2025-12-31'),
             (22.00, 12.00, DATE '2026-01-01', CAST(NULL AS date)))
      AS v (buyer_premium_pct, seller_commission_pct, valid_from, valid_to)
WHERE NOT EXISTS (SELECT 1 FROM fee_schedule f WHERE f.valid_from = v.valid_from);

-- Sale = highest bid of each lot, fee schedule valid on the closing date
INSERT INTO sale (lot_id, winning_bid_id, fee_schedule_id, sold_at)
SELECT l.lot_id, b.bid_id, f.fee_schedule_id, a.ends_at
FROM lot l
JOIN auction a ON a.auction_id = l.auction_id
              AND a.title = 'Autumn Fine Art Sale'
JOIN bid b     ON b.lot_id = l.lot_id
              AND b.amount = (SELECT MAX(b2.amount) FROM bid b2 WHERE b2.lot_id = l.lot_id)
JOIN fee_schedule f ON f.valid_from <= a.ends_at::date
                   AND (f.valid_to IS NULL OR f.valid_to >= a.ends_at::date)
WHERE NOT EXISTS (SELECT 1 FROM sale s WHERE s.lot_id = l.lot_id);

-- Payment = winning bid + buyer premium, paid 2 days after the sale
INSERT INTO payment (sale_id, amount, method, paid_at)
SELECT s.sale_id,
       ROUND(b.amount * (1 + f.buyer_premium_pct / 100), 2),
       v.method,
       s.sold_at + INTERVAL '2 days'
FROM sale s
JOIN bid b          ON b.bid_id = s.winning_bid_id
JOIN fee_schedule f ON f.fee_schedule_id = s.fee_schedule_id
JOIN lot l          ON l.lot_id = s.lot_id
JOIN (VALUES (1, 'BANK_TRANSFER'), (2, 'CARD')) AS v (lot_number, method)
  ON v.lot_number = l.lot_number
WHERE NOT EXISTS (SELECT 1 FROM payment p WHERE p.sale_id = s.sale_id);

-- ---------------------------------------------------------------------------
-- 6. record_ts COLUMN (added after the data was loaded)
-- ---------------------------------------------------------------------------
-- NOT NULL DEFAULT current_date fills the existing rows automatically.
-- IF NOT EXISTS lets the script run again.
ALTER TABLE participant         ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE role                ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE participant_role    ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE participant_address ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE category            ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE item                ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE item_ownership      ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE item_appraisal      ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE auction             ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE lot                 ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE lot_status_history  ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE bid                 ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE fee_schedule        ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE sale                ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;
ALTER TABLE payment             ADD COLUMN IF NOT EXISTS record_ts date NOT NULL DEFAULT current_date;

-- ---------------------------------------------------------------------------
-- 7. CHECKS
-- ---------------------------------------------------------------------------
-- record_ts must be filled in every row of every table
DO $$
DECLARE
    r        record;
    null_cnt bigint;
BEGIN
    FOR r IN SELECT table_name
             FROM information_schema.columns
             WHERE table_schema = 'auction_house'
               AND column_name = 'record_ts'
    LOOP
        EXECUTE format('SELECT count(*) FROM auction_house.%I WHERE record_ts IS NULL', r.table_name)
           INTO null_cnt;
        IF null_cnt > 0 THEN
            RAISE EXCEPTION 'Table % has % rows with empty record_ts', r.table_name, null_cnt;
        END IF;
    END LOOP;
    RAISE NOTICE 'record_ts is filled in all rows of all tables';
END
$$;

-- Row count per table (at least 2 each, 20+ in total)
SELECT t.table_name,
       (xpath('/row/c/text()',
              query_to_xml(format('SELECT count(*) AS c FROM %I.%I', t.table_schema, t.table_name),
                           false, true, '')))[1]::text::int AS row_count
FROM information_schema.tables t
WHERE t.table_schema = 'auction_house'
  AND t.table_type = 'BASE TABLE'
ORDER BY t.table_name;
