-- Canvas App sync server: initial schema (draft, docs/ROADMAP.md).
-- The server stores ciphertext, public keys and minimal account metadata only.
-- No passwords, no email addresses, no task text.

CREATE TABLE accounts (
  id            UUID PRIMARY KEY,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  identity_key  BYTEA NOT NULL,          -- IK public (signing); fingerprint = safety code
  encrypt_key   BYTEA NOT NULL,          -- EK public, signed by IK
  ek_signature  BYTEA NOT NULL,
  storage_bytes BIGINT NOT NULL DEFAULT 0
);

CREATE TABLE passkeys (
  credential_id BYTEA PRIMARY KEY,
  account_id    UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  public_key    BYTEA NOT NULL,
  sign_count    BIGINT NOT NULL DEFAULT 0,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Sign in with Apple / Google: identity only (subject id, never the email).
CREATE TABLE oidc_identities (
  issuer     TEXT NOT NULL,
  subject    TEXT NOT NULL,
  account_id UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  PRIMARY KEY (issuer, subject)
);

CREATE TABLE devices (
  id          UUID PRIMARY KEY,
  account_id  UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  public_key  BYTEA NOT NULL,            -- Secure Enclave / WebCrypto P-256
  name_sealed BYTEA,                     -- device name, encrypted to the account
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  revoked_at  TIMESTAMPTZ
);

-- Opaque tokens, stored hashed. Reusing a rotated refresh token revokes the family.
CREATE TABLE sessions (
  token_hash  BYTEA PRIMARY KEY,
  family      UUID NOT NULL,
  account_id  UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  device_id   UUID REFERENCES devices ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('access', 'refresh')),
  expires_at  TIMESTAMPTZ NOT NULL,
  used_at     TIMESTAMPTZ
);
CREATE INDEX sessions_family ON sessions (family);

-- Account Key wrapped to a device, the passkey PRF output or the recovery code.
CREATE TABLE key_wraps (
  account_id  UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('device', 'passkey_prf', 'recovery_code')),
  ref         TEXT NOT NULL,             -- device id or credential id; '' for recovery
  key_version INT  NOT NULL,
  wrapped     BYTEA NOT NULL,
  PRIMARY KEY (account_id, kind, ref, key_version)
);

-- A vault is one personal store or one shared list.
CREATE TABLE vaults (
  id         UUID PRIMARY KEY,
  kind       TEXT NOT NULL CHECK (kind IN ('personal', 'shared')),
  owner_id   UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  latest_seq BIGINT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE vault_members (
  vault_id   UUID NOT NULL REFERENCES vaults ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  role       TEXT NOT NULL CHECK (role IN ('owner', 'member')),
  PRIMARY KEY (vault_id, account_id)
);

-- Shared-list key, per epoch, wrapped to each member's EK.
CREATE TABLE vault_key_wraps (
  vault_id    UUID NOT NULL REFERENCES vaults ON DELETE CASCADE,
  account_id  UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  key_version INT  NOT NULL,
  wrapped     BYTEA NOT NULL,
  PRIMARY KEY (vault_id, account_id, key_version)
);

CREATE TABLE records (
  vault_id    UUID   NOT NULL REFERENCES vaults ON DELETE CASCADE,
  id          TEXT   NOT NULL,            -- HMAC(K_id, local id)
  seq         BIGINT NOT NULL,
  key_version INT    NOT NULL,
  ciphertext  BYTEA  NOT NULL CHECK (octet_length(ciphertext) <= 65536),
  PRIMARY KEY (vault_id, id)
);
CREATE INDEX records_since ON records (vault_id, seq);

-- Last versions of each record for recovery from client bugs (pruned to 5 / 30 days).
CREATE TABLE record_history (
  vault_id    UUID   NOT NULL,
  id          TEXT   NOT NULL,
  seq         BIGINT NOT NULL,
  key_version INT    NOT NULL,
  ciphertext  BYTEA  NOT NULL,
  replaced_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (vault_id, id, seq)
);

-- Single-use; the invite secret lives in the URL fragment and never reaches the server.
CREATE TABLE invites (
  id          UUID PRIMARY KEY,
  vault_id    UUID NOT NULL REFERENCES vaults ON DELETE CASCADE,
  created_by  UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  secret_hash BYTEA NOT NULL,
  expires_at  TIMESTAMPTZ NOT NULL,
  used_by     UUID REFERENCES accounts ON DELETE SET NULL,
  used_at     TIMESTAMPTZ
);

-- Slack captures sealed to the user's EK on arrival (30-day TTL).
CREATE TABLE inbox (
  id          UUID PRIMARY KEY,
  account_id  UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  sealed      BYTEA NOT NULL,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  claimed_by  UUID REFERENCES devices ON DELETE SET NULL
);
CREATE INDEX inbox_account ON inbox (account_id, received_at);

CREATE TABLE slack_installs (
  team_id          TEXT PRIMARY KEY,
  bot_token_sealed BYTEA NOT NULL,       -- encrypted with a server key
  installed_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE slack_links (
  team_id    TEXT NOT NULL REFERENCES slack_installs ON DELETE CASCADE,
  user_id    TEXT NOT NULL,
  account_id UUID NOT NULL REFERENCES accounts ON DELETE CASCADE,
  PRIMARY KEY (team_id, user_id)
);

-- Security events without content or raw IP addresses.
CREATE TABLE audit_events (
  id         BIGSERIAL PRIMARY KEY,
  account_id UUID REFERENCES accounts ON DELETE CASCADE,
  kind       TEXT NOT NULL,
  at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
