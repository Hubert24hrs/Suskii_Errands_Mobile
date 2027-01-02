# RB-16 — Field-encryption keys: escrow, rotation, a missing key, a failed integrity check

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | Routine rotation and escrow: none. `ERR_ENCRYPTION_KEY_UNAVAILABLE` in production: SEV2 (the features that seal or open stop working). `ERR_CIPHERTEXT_INVALID`: SEV1 security incident (RB-01, and RB-07 if personal data could be read) |
| Last rehearsed | **2026-10-13, locally** (CLI stack, real sealed rows): §2 rotation including step 3, §4 a missing KEK, §5 a tampered and a misplaced ciphertext, and `vault.create_secret` for the escrow restore. **2026-10-25, staging**: §1 escrow to GCP Secret Manager, read back and matched. **Not** rehearsed: a restore from Secret Manager, or a cross-project restore. Do those on staging before any real access note exists |
| Related | [ADR-0018](../adr/0018-field-encryption-in-the-database.md), [ADR-0007](../adr/0007-encryption-without-pgsodium.md), [RB-10](RB-10-key-rotation.md) (inventory), [RB-09](RB-09-backup-restore.md) (restore), migration `20260929120000_field_encryption.sql` |

## What exists

| Thing | Where | Notes |
|---|---|---|
| KEK `suskii_field_kek_v<n>` | Supabase Vault (`vault.secrets`), encrypted under Vault's root key outside the database | 64 hex characters (32 bytes). `private.field_keks` names the current one |
| Data keys | `private.field_data_keys`, wrapped by the KEK | One per `(class, version)`. Classes today: `access_note`, `trusted_contact_phone`, `identity_number`, `police_certificate`, `organization_registration`, `vehicle_plate`, `kyc_payload` (2026-10-12), `payout_account`, `organization_tax_id`, `contact_phone` (2026-12-21, OD-79), `identity_details` (2026-12-30, ADR-0070: the first name, the surname and the birth date of an ID), and a `bidx_<class>` index key for each class that needs a lookup or has to recognise a value. `select distinct class from private.field_data_keys` lists them all |
| Sealed fields | `saved_places.access_note_ciphertext`, `private.request_access_notes.ciphertext`, `trusted_contacts.phone_ciphertext`, `kyc.identity_documents.id_number_ciphertext`, and beside it `first_name_ciphertext`, `last_name_ciphertext` and `date_of_birth_ciphertext` (filled only while the switch `kyc.id_details` is on, RB-13), `kyc.police_clearances.certificate_number_ciphertext`, `organizations.registration_number_ciphertext`, `organizations.tax_id_ciphertext`, `payout_accounts.account_ciphertext`, `vehicles.plate_ciphertext`, `kyc.kyc_step_payloads.payload_ciphertext`, `private.contact_phones.phone_ciphertext` | Each blob names its data-key version |
| Blind indexes | the `*_blind_index` columns beside them. **`bidx_identity_details` has none**: it only makes the fingerprint by which `submit_identity` recognises a form that is sent again, so nobody can be looked up by a name or a birth date | HMAC-SHA-256 under the class's `bidx_` key at **version 1, always**. See §3 |

Nothing outside the database needs a key, and no client role can execute `private.seal` or `private.open`.

## 1. Escrow the KEK (once per environment, before real data)

A Vault secret is readable only inside its own project. **Restoring a dump into a different project (RB-09 into a fresh project, or a region move) restores ciphertext that nobody can open**, unless the KEK is escrowed. Do this for staging and production before the first real user. It needs GCP Secret Manager, which needs GCP billing (timeline action 1).

- **New environment (preferred).** Generate the key outside the database and create the secret *before* the first `db push`. The migration keeps an existing `suskii_field_kek_v1` and does not create one:
  ```bash
  KEK=$(openssl rand -hex 32)
  printf %s "$KEK" | gcloud secrets create suskii-field-kek-v1 --data-file=- --project <env-project>
  psql "$DB_URL" -c "select vault.create_secret('$KEK', 'suskii_field_kek_v1', 'Field-encryption KEK (ADR-0018)')"
  unset KEK
  ```
- **Existing environment.** Read it once as `postgres` and store it in Secret Manager:
  `select decrypted_secret from vault.decrypted_secrets where name = 'suskii_field_kek_v1'`
  Never paste it into a ticket, a chat or a shell history that is kept.
  `python supabase/tools/escrow_kek.py <project-ref> <gcp-project>` does this in one process, using
  your Supabase CLI login. It reads the KEK, checks it is 64 hex characters, adds it to
  `suskii-field-kek-v1`, then reads it back and compares. The value never reaches the screen, a
  file or a shell pipe, and Windows PowerShell pipes add a line ending (RB-10).

After a restore into another project: create the same Vault secret there (same name, same value, from Secret Manager) **before** anything calls `private.seal`. Then check with `select private.field_kek(1) is not null`.

## 2. Rotate the KEK (yearly, or at once on suspected exposure)

```sql
select private.rotate_field_kek();   -- returns the new version, e.g. 2
```

This creates `suskii_field_kek_v<new>` in Vault, re-wraps every data key under it in one transaction, retires the old version and writes `field_kek.rotated` to `audit.log`. No ciphertext changes.

Then:
1. Escrow the new version (section 1, "existing environment"). Rotation creates a KEK that exists only in Vault until you do.
2. Verify: `select class, version, kek_version from private.field_data_keys` shows the new version everywhere, and a known note still opens through the app.
3. Only then remove the old Vault entry: `delete from vault.secrets where name = 'suskii_field_kek_v<old>'`. Keep the escrowed copy until the next backup that postdates the rotation has been verified (RB-09), because older backups still need it.

**Backout.** If the call fails, its transaction rolled back and nothing changed. If it committed and the new KEK turns out to be unusable (for example, escrow failed and the Vault entry was damaged), the old KEK is still in Vault because step 3 has not happened yet. Restore the new entry from wherever it can be read, or rotate again with `rotate_field_kek()`, which re-wraps from whatever is current. Never hand-edit `private.field_data_keys`.

## 3. Rotate a data key (when a class's key may have been exposed)

```sql
select private.create_field_data_key('access_note');   -- new version for new seals
```

**Never rotate a `bidx_` key.** `private.blind_index` always uses version 1, because a new index key would stop every existing row from matching (two accounts with one identity would both be accepted). Rotating the KEK re-wraps the index keys and leaves their bytes unchanged, which is all an exposure of the KEK needs. If an index key itself is believed exposed, the fix is a migration that recomputes every index under a new class name, written and rehearsed for the purpose.

Old blobs keep opening under their version. To retire an old version completely, re-seal its rows (open, seal) in a migration written for that purpose, then delete the old row from `private.field_data_keys`. That is rarely worth doing: a data key is only ever usable together with the KEK that wraps it.

## 4. `ERR_ENCRYPTION_KEY_UNAVAILABLE`

**Symptoms.** Saving a place with a note, setting a request's note or revealing one fails. Function logs show the code. Features that do not seal are unaffected.

**Diagnosis.**
- `select * from private.field_keks` shows the current KEK's `secret_name`.
- `select name from vault.secrets where name like 'suskii_field_kek_%'` shows whether that secret exists.
- If the secret exists, check it is 64 hex characters (a pasted value with a newline fails the check).
- `select class, max(version) from private.field_data_keys group by class` shows whether the class has a data key.

**Fix.** Restore the Vault secret from escrow (section 1). If the class has no data key, the migration that introduced the class did not run; apply it. **Never generate a new KEK to "fix" a missing one**: every existing data key is wrapped by the lost one, so a new KEK opens nothing.

**If the KEK is lost and was never escrowed**, every sealed field in that environment is unrecoverable. Access notes are re-entered by customers (they are short-lived by design). Contact numbers (OD-79) are asked for again: delete the rows in `private.contact_phones` and set `profiles.contact_phone_set_at` to NULL, and every app and the website ask at the next launch. For any future class that holds something the platform must keep, such as identity or payout numbers, this is an RB-07 assessment and a user communication, not an ops fix.

## 5. `ERR_CIPHERTEXT_INVALID`

Only the database's own functions write ciphertext. A blob that fails its integrity check was therefore altered, truncated, or copied onto a row it was not sealed for. **Treat it as a security incident (RB-01):**
1. Record which table and row (the function that raised it names the class; the request or place id is its context).
2. Check `audit.log` and the Postgres logs for direct writes to that table by anything other than the sealing functions.
3. If other rows are affected, assume the database owner role is compromised and start RB-07.

Do not "fix" the row by re-sealing a guess.

## Communication

- Rotation: none externally.
- Lost KEK: customers whose notes are gone see an empty note and re-enter it. Say so in the app release notes if many are affected.
- Integrity failure: RB-01 comms.

## Rehearsal record

| Date | Environment | What ran | Result | Findings |
|---|---|---|---|---|
| 2026-10-13 | Local CLI stack (PostgreSQL 17.6, Vault), with the rows the end-to-end suite seals (a trusted contact's number, a business registration number) | §2: `rotate_field_kek()` v1 → v2, the verify query, `audit.log`, then step 3 (old Vault entry deleted). §4: the current KEK deleted inside a rolled-back transaction. §5: one byte of a ciphertext changed, and a ciphertext opened under another row's context, both rolled back | Rotation re-wrapped all 13 data keys and changed no ciphertext; both values opened before and after, and after the old entry was gone. §4 raised `ERR_ENCRYPTION_KEY_UNAVAILABLE` and the §4 diagnosis query named the missing secret. §5 raised `ERR_CIPHERTEXT_INVALID` both times. `vault.create_secret` and `vault.decrypted_secrets` work for `postgres`, which the escrow steps need | The `postgres` role may delete a Vault secret but not update one, so "restore the entry" (§1, §4) means **create** it again with `vault.create_secret` under the same name, never rename or edit one |
| 2026-10-25 | Staging (`suskii-staging`) | §1 "existing environment", via `supabase/tools/escrow_kek.py`. The KEK came from the migrations, so the "new environment" path was missed for this project | `suskii-field-kek-v1` version 1 in Secret Manager; read back and matched | The CLI's `db query --output-format json` prints a bare list in a terminal and `{"rows": [...]}` when it detects an agent. The tool pins `--agent no` and accepts both. Secret Manager writes are the owner's to run: auto mode refuses them to an agent |
| — | Staging | Restore from Secret Manager; cross-project restore | — | Next: needs a scratch project, which on the Free plan means pausing another |

