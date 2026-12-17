BEGIN;
INSERT INTO accounts (id, username, id_scheme, created_at, updated_at) VALUES
  (7301, 'reblog_http_actor', 1, '2026-12-01', '2026-12-01'),
  (7302, 'reblog_http_author', 1, '2026-12-01', '2026-12-01');
INSERT INTO account_stats (account_id, statuses_count, last_status_at, created_at, updated_at) VALUES
  (7301, 0, NULL, '2026-12-01', '2026-12-01'),
  (7302, 1, '2026-12-01', '2026-12-01', '2026-12-01');
INSERT INTO users (id, account_id, email, approved, confirmed_at, current_sign_in_at, last_sign_in_at, locale, created_at, updated_at)
SELECT id, id, 'reblog-http-' || id || '@fixture.invalid', true, '2026-12-01', '2026-12-08 23:55', '2026-12-08 23:55', 'en', '2026-12-01', '2026-12-01'
FROM (VALUES (7301), (7302)) AS fixture(id);
INSERT INTO user_roles (id, permissions, position, created_at, updated_at) VALUES (-99, 65536, -1, '2026-12-01', '2026-12-01');
INSERT INTO oauth_access_tokens (resource_owner_id, token, scopes, created_at, last_used_at)
VALUES (7301, 'synthetic-reblog-http', 'write:statuses', '2026-12-01', '2026-12-08 23:55');
INSERT INTO conversations (id, parent_account_id, parent_status_id, created_at, updated_at)
VALUES (7304, 7302, 7303, '2026-12-01', '2026-12-01');
INSERT INTO statuses (id, account_id, conversation_id, text, visibility, local, language, uri, created_at, updated_at)
VALUES (7303, 7302, 7304, 'Local public reblog target', 0, true, 'en', 'https://mastodon.qsql.test/ap/users/7302/statuses/7303', '2026-12-01', '2026-12-01');
INSERT INTO status_stats (status_id, created_at, updated_at) VALUES (7303, '2026-12-01', '2026-12-01');
COMMIT;
