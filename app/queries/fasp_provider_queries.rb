# frozen_string_literal: true

module FaspProviderQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, base_url, confirmed, contact_email, delivery_last_failed_at,
    fediverse_account, name, privacy_policy, provider_public_key_pem,
    remote_identifier, server_private_key_pem, sign_in_url, created_at, updated_at
  SQL

  Find = one 'SELECT {columns} FROM fasp_providers WHERE id = :id LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM fasp_providers'

  AdminList = many 'SELECT {columns} FROM fasp_providers ORDER BY confirmed ASC, created_at DESC, id DESC'

  Rows = many <<~SQL
    SELECT {columns} FROM fasp_providers
    WHERE (:confirmed::boolean IS NULL OR confirmed = :confirmed::boolean)
      AND (:id::bigint IS NULL OR id = :id::bigint)
    ORDER BY id ASC
  SQL

  WithCapability = many <<~SQL
    SELECT p.id, p.base_url, p.confirmed, p.contact_email, p.delivery_last_failed_at,
           p.fediverse_account, p.name, p.privacy_policy, p.provider_public_key_pem,
           p.remote_identifier, p.server_private_key_pem, p.sign_in_url, p.created_at, p.updated_at
    FROM fasp_providers p
    WHERE EXISTS (
      SELECT 1 FROM fasp_capabilities c
      WHERE c.fasp_provider_id = p.id AND c.name = :capability_name AND c.enabled = TRUE
    )
      AND (:confirmed::boolean IS NULL OR p.confirmed = :confirmed::boolean)
      AND (:id::bigint IS NULL OR p.id = :id::bigint)
    ORDER BY p.id ASC
  SQL

  Insert = one <<~SQL
    INSERT INTO fasp_providers
      (base_url, confirmed, contact_email, delivery_last_failed_at, fediverse_account,
       name, privacy_policy, provider_public_key_pem, remote_identifier,
       server_private_key_pem, sign_in_url, created_at, updated_at)
    VALUES
      (:base_url, :confirmed, :contact_email, :delivery_last_failed_at, :fediverse_account,
       :name, :privacy_policy, :provider_public_key_pem, :remote_identifier,
       :server_private_key_pem, :sign_in_url, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE fasp_providers
    SET base_url = :base_url, confirmed = :confirmed, contact_email = :contact_email,
        delivery_last_failed_at = :delivery_last_failed_at,
        fediverse_account = :fediverse_account, name = :name,
        privacy_policy = :privacy_policy, provider_public_key_pem = :provider_public_key_pem,
        remote_identifier = :remote_identifier, server_private_key_pem = :server_private_key_pem,
        sign_in_url = :sign_in_url, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM fasp_providers WHERE id = :id'
end
