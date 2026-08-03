-- Durable detector obligations for explicitly declared consequential events.
--
-- A stored Nostr event enters the consequential set only by carrying the exact
-- `["consequential", "true"]` marker. Such an event MUST carry at least one
-- exact `obligation` tag. This trigger projects every declared obligation in
-- the same transaction as the event insert; malformed or unprojectable
-- declarations reject the event rather than leaving a silent handoff.

CREATE TABLE detector_obligation (
    community_id                  UUID        NOT NULL REFERENCES communities(id),
    obligation_id                 UUID        NOT NULL DEFAULT gen_random_uuid(),
    obligation_type               TEXT        NOT NULL,
    subject_ref                   TEXT        NOT NULL CHECK (length(subject_ref) BETWEEN 1 AND 512),
    target_event_created_at       TIMESTAMPTZ,
    target_event_id               BYTEA,
    expected_actor_ref            TEXT,
    expected_effect_ref           TEXT,
    victim_ref                    TEXT,
    cause_ref                     TEXT,
    opened_by_event_created_at    TIMESTAMPTZ NOT NULL,
    opened_by_event_id            BYTEA       NOT NULL,
    opened_at                     TIMESTAMPTZ NOT NULL,
    due_at                        TIMESTAMPTZ NOT NULL,
    satisfied_by_event_created_at TIMESTAMPTZ,
    satisfied_by_event_id         BYTEA,
    superseded_by_event_created_at TIMESTAMPTZ,
    superseded_by_event_id        BYTEA,
    current_state                 TEXT        NOT NULL DEFAULT 'OPEN',
    created_at                    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at                    TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    PRIMARY KEY (community_id, obligation_id),
    FOREIGN KEY (community_id, opened_by_event_created_at, opened_by_event_id)
        REFERENCES events (community_id, created_at, id) ON DELETE RESTRICT,
    FOREIGN KEY (community_id, target_event_created_at, target_event_id)
        REFERENCES events (community_id, created_at, id) ON DELETE RESTRICT,
    FOREIGN KEY (community_id, satisfied_by_event_created_at, satisfied_by_event_id)
        REFERENCES events (community_id, created_at, id) ON DELETE RESTRICT,
    FOREIGN KEY (community_id, superseded_by_event_created_at, superseded_by_event_id)
        REFERENCES events (community_id, created_at, id) ON DELETE RESTRICT,
    CHECK (obligation_type IN (
        'RECIPIENT_PROCESSED_RECEIPT',
        'SENSOR_HEARTBEAT',
        'EXPECTED_RUN',
        'ACTIVATION_CANARY',
        'EXPECTED_CAUSAL_EFFECT'
    )),
    CHECK (due_at > opened_at),
    CHECK (current_state IN ('OPEN', 'SATISFIED', 'EXPIRED', 'SUPERSEDED')),
    CHECK ((target_event_created_at IS NULL) = (target_event_id IS NULL)),
    CHECK ((satisfied_by_event_created_at IS NULL) = (satisfied_by_event_id IS NULL)),
    CHECK ((superseded_by_event_created_at IS NULL) = (superseded_by_event_id IS NULL)),
    CHECK (
        (obligation_type = 'RECIPIENT_PROCESSED_RECEIPT'
            AND target_event_id IS NOT NULL
            AND expected_actor_ref ~ '^[0-9a-f]{64}$'
            AND expected_effect_ref IS NULL
            AND victim_ref IS NULL
            AND cause_ref IS NULL)
        OR (obligation_type = 'EXPECTED_CAUSAL_EFFECT'
            AND target_event_id IS NOT NULL
            AND expected_actor_ref IS NULL
            AND expected_effect_ref IS NOT NULL
            AND victim_ref IS NOT NULL
            AND cause_ref IS NOT NULL
            AND victim_ref <> cause_ref)
        OR (obligation_type IN ('SENSOR_HEARTBEAT', 'EXPECTED_RUN', 'ACTIVATION_CANARY')
            AND target_event_id IS NULL
            AND expected_actor_ref IS NULL
            AND expected_effect_ref IS NULL
            AND victim_ref IS NULL
            AND cause_ref IS NULL)
    ),
    CHECK (
        (current_state = 'OPEN'
            AND satisfied_by_event_id IS NULL
            AND superseded_by_event_id IS NULL)
        OR (current_state = 'SATISFIED'
            AND satisfied_by_event_id IS NOT NULL
            AND superseded_by_event_id IS NULL)
        OR (current_state = 'EXPIRED'
            AND satisfied_by_event_id IS NULL
            AND superseded_by_event_id IS NULL)
        OR (current_state = 'SUPERSEDED'
            AND satisfied_by_event_id IS NULL
            AND superseded_by_event_id IS NOT NULL)
    )
);

CREATE INDEX detector_obligation_due
    ON detector_obligation (due_at, community_id)
    WHERE current_state = 'OPEN';
CREATE INDEX detector_obligation_target_actor
    ON detector_obligation (community_id, target_event_id, expected_actor_ref)
    WHERE obligation_type = 'RECIPIENT_PROCESSED_RECEIPT';

REVOKE INSERT, UPDATE, DELETE ON detector_obligation FROM PUBLIC;

-- Projection rows are mutable only through another trigger. Direct runtime
-- INSERT/UPDATE/DELETE fails even for code that accidentally reaches the table.
CREATE FUNCTION guard_detector_obligation_projection() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF pg_trigger_depth() < 2 OR TG_OP = 'DELETE' THEN
        RAISE EXCEPTION
            'detector_obligation is trigger-owned; append a consequential or lifecycle event'
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
END
$$;

CREATE TRIGGER detector_obligation_projection_guard
BEFORE INSERT OR UPDATE OR DELETE ON detector_obligation
FOR EACH ROW EXECUTE FUNCTION guard_detector_obligation_projection();

-- Obligation tag forms (all values are strings):
--   receipt:  ["obligation", TYPE, subject_ref, due_at_unix, expected_actor_hex]
--   liveness: ["obligation", TYPE, subject_ref, due_at_unix]
--   causal:   ["obligation", TYPE, subject_ref, due_at_unix,
--              expected_effect_ref, victim_ref, cause_ref]
CREATE FUNCTION project_detector_obligations_from_event() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    consequential_count INTEGER;
    obligation_count INTEGER;
    obligation_tag JSONB;
    obligation_type_value TEXT;
    subject_value TEXT;
    due_text TEXT;
    due_value TIMESTAMPTZ;
    expected_actor_value TEXT;
    expected_effect_value TEXT;
    victim_value TEXT;
    cause_value TEXT;
BEGIN
    IF jsonb_typeof(NEW.tags) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'event tags must be a JSON array' USING ERRCODE = 'check_violation';
    END IF;

    SELECT count(*) INTO consequential_count
    FROM jsonb_array_elements(NEW.tags) AS item(tag)
    WHERE jsonb_typeof(tag) = 'array' AND tag->>0 = 'consequential';

    SELECT count(*) INTO obligation_count
    FROM jsonb_array_elements(NEW.tags) AS item(tag)
    WHERE jsonb_typeof(tag) = 'array' AND tag->>0 = 'obligation';

    IF consequential_count = 0 AND obligation_count = 0 THEN
        RETURN NULL;
    END IF;

    IF consequential_count <> 1 OR NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(NEW.tags) AS item(tag)
        WHERE tag = '["consequential", "true"]'::jsonb
    ) THEN
        RAISE EXCEPTION 'consequential event requires exactly ["consequential","true"]'
            USING ERRCODE = 'check_violation';
    END IF;
    IF obligation_count = 0 THEN
        RAISE EXCEPTION 'consequential event requires at least one obligation tag'
            USING ERRCODE = 'check_violation';
    END IF;

    FOR obligation_tag IN
        SELECT tag FROM jsonb_array_elements(NEW.tags) AS item(tag)
        WHERE jsonb_typeof(tag) = 'array' AND tag->>0 = 'obligation'
    LOOP
        obligation_type_value := obligation_tag->>1;
        subject_value := obligation_tag->>2;
        due_text := obligation_tag->>3;
        expected_actor_value := NULL;
        expected_effect_value := NULL;
        victim_value := NULL;
        cause_value := NULL;

        IF subject_value IS NULL OR length(subject_value) NOT BETWEEN 1 AND 512 THEN
            RAISE EXCEPTION 'obligation subject_ref must contain 1..512 characters'
                USING ERRCODE = 'check_violation';
        END IF;
        IF due_text IS NULL OR due_text !~ '^[0-9]{1,12}$' THEN
            RAISE EXCEPTION 'obligation due_at must be Unix seconds'
                USING ERRCODE = 'check_violation';
        END IF;
        due_value := to_timestamp(due_text::BIGINT);

        CASE obligation_type_value
            WHEN 'RECIPIENT_PROCESSED_RECEIPT' THEN
                IF jsonb_array_length(obligation_tag) <> 5 THEN
                    RAISE EXCEPTION 'receipt obligation requires 5 tag elements'
                        USING ERRCODE = 'check_violation';
                END IF;
                expected_actor_value := lower(obligation_tag->>4);
                IF expected_actor_value !~ '^[0-9a-f]{64}$' THEN
                    RAISE EXCEPTION 'receipt expected_actor_ref must be a 32-byte lowercase hex pubkey'
                        USING ERRCODE = 'check_violation';
                END IF;
            WHEN 'SENSOR_HEARTBEAT', 'EXPECTED_RUN', 'ACTIVATION_CANARY' THEN
                IF jsonb_array_length(obligation_tag) <> 4 THEN
                    RAISE EXCEPTION 'liveness obligation requires 4 tag elements'
                        USING ERRCODE = 'check_violation';
                END IF;
            WHEN 'EXPECTED_CAUSAL_EFFECT' THEN
                IF jsonb_array_length(obligation_tag) <> 7 THEN
                    RAISE EXCEPTION 'causal obligation requires 7 tag elements'
                        USING ERRCODE = 'check_violation';
                END IF;
                expected_effect_value := obligation_tag->>4;
                victim_value := obligation_tag->>5;
                cause_value := obligation_tag->>6;
                IF expected_effect_value = '' OR victim_value = '' OR cause_value = ''
                   OR victim_value = cause_value
                THEN
                    RAISE EXCEPTION 'causal obligation requires nonempty effect and distinct victim/cause'
                        USING ERRCODE = 'check_violation';
                END IF;
            ELSE
                RAISE EXCEPTION 'unknown detector obligation type: %', obligation_type_value
                    USING ERRCODE = 'check_violation';
        END CASE;

        INSERT INTO detector_obligation (
            community_id, obligation_type, subject_ref,
            target_event_created_at, target_event_id, expected_actor_ref,
            expected_effect_ref, victim_ref, cause_ref,
            opened_by_event_created_at, opened_by_event_id, opened_at, due_at
        ) VALUES (
            NEW.community_id, obligation_type_value, subject_value,
            CASE WHEN obligation_type_value IN (
                'RECIPIENT_PROCESSED_RECEIPT', 'EXPECTED_CAUSAL_EFFECT'
            ) THEN NEW.created_at END,
            CASE WHEN obligation_type_value IN (
                'RECIPIENT_PROCESSED_RECEIPT', 'EXPECTED_CAUSAL_EFFECT'
            ) THEN NEW.id END,
            expected_actor_value, expected_effect_value, victim_value, cause_value,
            NEW.created_at, NEW.id, NEW.received_at, due_value
        );
    END LOOP;

    RETURN NULL;
END
$$;

CREATE TRIGGER events_project_detector_obligations
AFTER INSERT ON events
FOR EACH ROW EXECUTE FUNCTION project_detector_obligations_from_event();

-- The existing kind:9045 path writes this projection only after signer,
-- target, tenant, channel, membership, and supersession validation. Converge a
-- matching open receipt obligation in that same receipt transaction.
CREATE FUNCTION satisfy_detector_obligation_from_processed_receipt() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE detector_obligation
    SET current_state = 'SATISFIED',
        satisfied_by_event_created_at = NEW.receipt_event_created_at,
        satisfied_by_event_id = NEW.receipt_event_id,
        updated_at = NOW()
    WHERE community_id = NEW.community_id
      AND obligation_type = 'RECIPIENT_PROCESSED_RECEIPT'
      AND current_state = 'OPEN'
      AND target_event_created_at = NEW.target_event_created_at
      AND target_event_id = NEW.target_event_id
      AND expected_actor_ref = encode(NEW.participant_pubkey, 'hex')
      AND NEW.updated_at > opened_at
      AND NEW.updated_at <= due_at;
    RETURN NULL;
END
$$;

CREATE TRIGGER message_receipt_processed_satisfy_obligation
AFTER INSERT OR UPDATE ON message_receipt_processed
FOR EACH ROW EXECUTE FUNCTION satisfy_detector_obligation_from_processed_receipt();
