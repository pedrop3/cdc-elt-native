CREATE TABLE customers (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name        TEXT        NOT NULL,
    plan_tier   TEXT        NOT NULL CHECK (plan_tier IN ('basic', 'pro', 'enterprise')),
    city        TEXT        NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE vehicles (
    id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    plate     TEXT NOT NULL UNIQUE,
    model     TEXT NOT NULL,
    category  TEXT NOT NULL CHECK (category IN ('car', 'van', 'truck', 'motorcycle')),
    status    TEXT NOT NULL DEFAULT 'available'
              CHECK (status IN ('available', 'in_use', 'maintenance', 'retired'))
);

CREATE TABLE trips (
    id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id  BIGINT        NOT NULL REFERENCES customers (id),
    vehicle_id   BIGINT        NOT NULL REFERENCES vehicles (id),
    started_at   TIMESTAMPTZ   NOT NULL,
    ended_at     TIMESTAMPTZ,
    km           NUMERIC(10, 2) CHECK (km >= 0),
    city         TEXT          NOT NULL,
    CHECK (ended_at IS NULL OR ended_at >= started_at)
);

CREATE INDEX idx_trips_customer_id ON trips (customer_id);
CREATE INDEX idx_trips_vehicle_id ON trips (vehicle_id);

CREATE TABLE invoices (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id   BIGINT      NOT NULL REFERENCES customers (id),
    period        DATE        NOT NULL CHECK (EXTRACT(DAY FROM period) = 1),
    amount_cents  BIGINT      NOT NULL CHECK (amount_cents >= 0),
    status        TEXT        NOT NULL DEFAULT 'open'
                  CHECK (status IN ('open', 'paid', 'overdue', 'canceled')),
    paid_at       TIMESTAMPTZ,
    UNIQUE (customer_id, period),
    CHECK ((status = 'paid') = (paid_at IS NOT NULL))
);
