ALTER TABLE cloud_accounts
    ADD COLUMN contact_name VARCHAR(160) NOT NULL DEFAULT '' AFTER display_name,
    ADD COLUMN email VARCHAR(254) NULL AFTER contact_name,
    ADD COLUMN phone VARCHAR(32) NULL AFTER email,
    ADD COLUMN address VARCHAR(500) NOT NULL DEFAULT '' AFTER phone,
    ADD COLUMN notes VARCHAR(1000) NOT NULL DEFAULT '' AFTER address,
    ADD COLUMN requested_plan VARCHAR(48) NOT NULL DEFAULT 'unassigned' AFTER notes;

UPDATE cloud_accounts SET contact_name = display_name WHERE contact_name = '';

ALTER TABLE cloud_users
    MODIFY COLUMN email VARCHAR(254) NULL,
    MODIFY COLUMN email_key VARCHAR(254) NULL,
    MODIFY COLUMN display_name VARCHAR(160) NOT NULL,
    ADD COLUMN username VARCHAR(80) NULL AFTER id,
    ADD COLUMN username_key VARCHAR(80) NULL AFTER username,
    ADD COLUMN phone VARCHAR(32) NULL AFTER email_key,
    ADD COLUMN phone_key VARCHAR(32) NULL AFTER phone;

UPDATE cloud_users
SET username = CONCAT('user-', id), username_key = CONCAT('user-', id)
WHERE username_key IS NULL;

ALTER TABLE cloud_users
    MODIFY COLUMN username VARCHAR(80) NOT NULL,
    MODIFY COLUMN username_key VARCHAR(80) NOT NULL,
    ADD UNIQUE KEY uq_cloud_users_username_key (username_key),
    ADD UNIQUE KEY uq_cloud_users_phone_key (phone_key);
