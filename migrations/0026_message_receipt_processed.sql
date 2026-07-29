-- Processed message receipts: append-only kind:9045 events plus a convergent
-- current projection per (target event, participant).

CREATE TABLE message_receipt_processed (
    community_id                UUID NOT NULL REFERENCES communities(id),
    target_event_created_at     TIMESTAMPTZ NOT NULL,
    target_event_id             BYTEA NOT NULL,
    target_channel_id           UUID,
    participant_pubkey          BYTEA NOT NULL,
    author_pubkey               BYTEA NOT NULL,
    receipt_event_created_at    TIMESTAMPTZ NOT NULL,
    receipt_event_id            BYTEA NOT NULL,
    supersedes_event_id         BYTEA,
    created_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (community_id, target_event_id, participant_pubkey),
    FOREIGN KEY (community_id, target_channel_id) REFERENCES channels (community_id, id)
);

CREATE UNIQUE INDEX idx_message_receipt_processed_source
    ON message_receipt_processed (community_id, receipt_event_id);
CREATE INDEX idx_message_receipt_processed_participant
    ON message_receipt_processed (community_id, participant_pubkey, receipt_event_created_at DESC);
