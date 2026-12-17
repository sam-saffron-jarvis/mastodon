# frozen_string_literal: true

module AccountPersistence
  module Queries
    extend Qsql::Queries

    # Local pin limits and availability changes both serialize on the account.
    LockAccount = one <<~SQL
      SELECT id, requested_deletion_at, suspended_at, suspension_origin
      FROM accounts WHERE id = :id FOR NO KEY UPDATE
    SQL

    InsertColumns = %w(
      actor_type also_known_as attribution_domains avatar_content_type avatar_description
      avatar_file_name avatar_file_size avatar_remote_url avatar_storage_schema_version
      avatar_updated_at collections_url created_at discoverable display_name domain
      feature_approval_policy featured_collection_url fields followers_url following_url
      header_content_type header_description header_file_name header_file_size
      header_remote_url header_storage_schema_version header_updated_at hide_collections
      id_scheme inbox_url indexable last_webfingered_at locked memorial moved_to_account_id
      note outbox_url protocol public_key requested_deletion_at requested_review_at
      reviewed_at sensitized_at shared_inbox_url show_featured show_media show_media_replies
      silenced_at suspended_at suspension_origin trendable updated_at uri url username
    ).freeze

    ColumnBinds = InsertColumns.to_h do |column|
      bind = case column
             when 'fields' then ':fields::jsonb'
             when 'also_known_as', 'attribution_domains' then ":#{column}::varchar[]"
             else ":#{column}"
             end
      [column, bind]
    end.freeze

    UpdateAssignments = ColumnBinds.except('created_at').map do |column, bind|
      "#{column} = CASE WHEN '#{column}' = ANY(:changed::text[]) THEN #{bind} ELSE #{column} END"
    end.join(', ').freeze

    # Saving a profile must not restore an earlier suspension, account move,
    # deletion request or other field that this caller did not change.
    Update = one <<~SQL
      UPDATE accounts SET #{UpdateAssignments}
      WHERE id = :id RETURNING id, updated_at
    SQL

    InsertValues = ColumnBinds.values.join(', ').freeze

    Insert = one <<~SQL
      INSERT INTO accounts (#{InsertColumns.join(', ')})
      VALUES (#{InsertValues})
      RETURNING id, created_at, updated_at
    SQL

    InsertWithId = one <<~SQL
      INSERT INTO accounts (id, #{InsertColumns.join(', ')})
      VALUES (:id, #{InsertValues})
      RETURNING id, created_at, updated_at
    SQL
  end
end
