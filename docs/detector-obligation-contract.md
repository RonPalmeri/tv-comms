# Detector Obligation Contract

This contract defines the first bounded Bedrock obligation register on the
production Buzz relay. It does not add a stream spine, queue, subscription,
outbox, notification policy, or workflow engine.

## Declaring a consequential event

A stored Nostr event is consequential only when it carries exactly one marker:

```json
["consequential", "true"]
```

Every consequential event must carry at least one `obligation` tag. The relay
database projects all of those tags into `detector_obligation` in the same
transaction as the event insert. A missing, malformed, or unknown declaration
rejects the event. An `obligation` tag without the marker is also rejected.

This makes the declared set fail closed. It does not infer that an unmarked
event was consequential; a producer that omits the marker has not registered
an obligation, so later absence remains `UNKNOWN`.

## Five obligation types

All tag values are strings. `due_at_unix` is an absolute Unix timestamp in
seconds, and it must be later than the database-observed event receipt time.

### Recipient processed receipt

```json
["obligation", "RECIPIENT_PROCESSED_RECEIPT", "subject_ref", "due_at_unix", "expected_actor_hex"]
```

The consequential event itself is the receipt target. `expected_actor_hex` is
the lowercase 32-byte Nostr pubkey expected to issue kind 9045. The existing
validated kind-9045 transaction marks a matching open obligation satisfied only
when the receipt projection was admitted no later than the deadline.

### Sensor heartbeat

```json
["obligation", "SENSOR_HEARTBEAT", "subject_ref", "due_at_unix"]
```

### Expected run

```json
["obligation", "EXPECTED_RUN", "subject_ref", "due_at_unix"]
```

### Activation canary

```json
["obligation", "ACTIVATION_CANARY", "subject_ref", "due_at_unix"]
```

### Expected causal effect

```json
["obligation", "EXPECTED_CAUSAL_EFFECT", "subject_ref", "due_at_unix", "expected_effect_ref", "victim_ref", "cause_ref"]
```

`victim_ref` and `cause_ref` must be nonempty and different. The consequential
event itself is the target whose expected effect is being registered.

## Authority and proof limits

- The immutable Nostr event is the registration authority; the table is a
  trigger-owned projection.
- Direct insert, update, or delete of projection rows is rejected. Lifecycle
  transitions must be driven by a stored event or validated receipt projection.
- A present kind-9045 row is recipient self-attestation only. It is not proof of
  correct work, agreement, principal authority, or a hard gate.
- Absence has meaning only for an explicitly registered obligation after its
  deadline. This slice stores the five obligation types and converges matching
  processed receipts; expiry evaluation and notification escalation are later
  consumers of this register.
