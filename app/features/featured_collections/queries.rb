# frozen_string_literal: true

module FeaturedCollections
  module Queries
    extend Qsql::Queries

    ByUri = one 'SELECT * FROM collections WHERE uri = :uri'
    OwnedByUri = one 'SELECT * FROM collections WHERE account_id = :account_id AND uri = :uri'
    OwnedById = one 'SELECT * FROM collections WHERE account_id = :account_id AND id = :id'
    OwnedCount = value 'SELECT count(*) FROM collections WHERE account_id = :account_id'
    OwnedPage = many <<~SQL
      SELECT * FROM collections WHERE account_id = :account_id /*public_only*/
      ORDER BY created_at DESC, id DESC LIMIT :limit OFFSET :offset
    SQL
    OwnedPage.optional(:public_only, 'AND discoverable')
    FeaturingPage = many <<~SQL
      SELECT c.* FROM collection_items i JOIN collections c ON c.id = i.collection_id
      WHERE i.account_id = :account_id ORDER BY c.id LIMIT :limit OFFSET :offset
    SQL
    MemberCount = value 'SELECT COUNT(*) FROM collection_items WHERE collection_id = :collection_id'
    LockCollectionMembership = one 'SELECT id FROM collections WHERE id = :collection_id FOR NO KEY UPDATE'
    LockMembershipAccountKey = one 'SELECT id FROM accounts WHERE id = :account_id FOR KEY SHARE'

    SlotCount = value <<~SQL
      SELECT count(*) FROM collection_items WHERE collection_id = :collection_id AND state IN (0, 1)
    SQL

    MemberById = one 'SELECT * FROM collection_items WHERE collection_id = :collection_id AND id = :id'
    MemberByUri = one 'SELECT * FROM collection_items WHERE collection_id = :collection_id AND uri = :uri'
    CuratedMember = one <<~SQL
      SELECT i.* FROM collection_items i JOIN collections c ON c.id = i.collection_id
      WHERE c.account_id = :account_id AND i.id = :id
    SQL
    AcceptedMember = one <<~SQL
      SELECT * FROM collection_items WHERE account_id = :account_id AND id = :id AND state = :accepted
    SQL
    LocalApproval = one <<~SQL
      SELECT i.* FROM collection_items i JOIN accounts a ON a.id = i.account_id
      WHERE i.collection_id = :collection_id AND i.account_id = :account_id AND a.domain IS NULL
        AND i.state = :accepted AND i.uri IS NULL
    SQL
    PruneMissing = column <<~SQL
      DELETE FROM collection_items WHERE collection_id = :collection_id
        AND (uri <> ALL(:uris::text[]) OR (uri IS NULL AND cardinality(:uris::text[]) = 0))
      RETURNING id
    SQL

    CollectionItemsFeaturingAccount = many <<~SQL
      SELECT ci.* FROM collection_items ci WHERE ci.account_id = :account_id ORDER BY ci.id ASC
    SQL

    CuratedCollectionItems = many <<~SQL
      SELECT ci.* FROM collections c JOIN collection_items ci ON ci.collection_id = c.id
      WHERE c.account_id = :account_id AND ci.account_id = :featured_account_id ORDER BY ci.id ASC
    SQL

    FirstCollection = one 'SELECT * FROM collections ORDER BY id ASC LIMIT 1'
    LastCollection = one 'SELECT * FROM collections ORDER BY id DESC LIMIT 1'
    CountCollections = value 'SELECT COUNT(*) FROM collections'
    CountCollectionItems = value 'SELECT COUNT(*) FROM collection_items'

    FindCollection = one 'SELECT * FROM collections WHERE id = :id'
    InsertCollection = one <<~SQL
      INSERT INTO collections (id, description, description_html, discoverable, item_count, language, local,
                               name, original_number_of_items, sensitive, uri, url, account_id, tag_id,
                               created_at, updated_at)
      VALUES (COALESCE(:id::bigint, timestamp_id('collections')), :description, :description_html, :discoverable, :item_count, :language, :local,
              :name, :original_number_of_items, :sensitive, :uri, :url, :account_id, :tag_id,
              :created_at, :updated_at) RETURNING *
    SQL
    UpdateCollection = one <<~SQL
      UPDATE collections SET description = :description, description_html = :description_html,
        discoverable = :discoverable, language = :language, local = :local,
        name = :name, original_number_of_items = :original_number_of_items, sensitive = :sensitive,
        uri = :uri, url = :url, account_id = CASE WHEN :change_account::boolean THEN :account_id ELSE account_id END,
        tag_id = :tag_id, updated_at = :updated_at
      WHERE id = :id RETURNING *
    SQL
    DeleteCollection = exec 'DELETE FROM collections WHERE id = :id'
    CollectionItemsFor = many 'SELECT * FROM collection_items WHERE collection_id = :collection_id ORDER BY position ASC, id ASC'
    CollectionsByAccount = many 'SELECT * FROM collections WHERE account_id = :account_id ORDER BY id DESC'
    CollectionsByIds = many(<<~SQL).skip_if_empty(:ids)
      SELECT * FROM collections WHERE id = ANY(:ids::bigint[]) ORDER BY id
    SQL

    LocalFeatureRequest = one <<~SQL
      SELECT i.* FROM collection_items i JOIN collections c ON c.id = i.collection_id
      WHERE c.local AND i.account_id = :account_id AND i.activity_uri = :activity_uri
      LIMIT 1
    SQL
    LocalFeatureAuthorization = one <<~SQL
      SELECT i.* FROM collection_items i JOIN collections c ON c.id = i.collection_id
      WHERE c.local AND i.account_id = :account_id AND i.approval_uri = :approval_uri
      LIMIT 1
    SQL
    FindCollectionItem = one 'SELECT * FROM collection_items WHERE id = :id'
    InsertCollectionItem = one <<~SQL
      INSERT INTO collection_items (id, activity_uri, approval_last_verified_at, approval_uri, object_uri,
                                    position, state, uri, account_id, collection_id, created_at, updated_at)
      VALUES (COALESCE(:id::bigint, timestamp_id('collection_items')), :activity_uri, :approval_last_verified_at, :approval_uri, :object_uri,
              :position, :state, :uri, :account_id, :collection_id, :created_at, :updated_at)
      RETURNING *
    SQL
    UpdateCollectionItem = one <<~SQL
      UPDATE collection_items SET
        activity_uri = CASE WHEN 'activity_uri' = ANY(:fields::text[]) THEN :activity_uri ELSE activity_uri END,
        approval_last_verified_at = CASE WHEN 'approval_last_verified_at' = ANY(:fields::text[]) THEN :approval_last_verified_at ELSE approval_last_verified_at END,
        approval_uri = CASE WHEN 'approval_uri' = ANY(:fields::text[]) THEN :approval_uri ELSE approval_uri END,
        object_uri = CASE WHEN 'object_uri' = ANY(:fields::text[]) THEN :object_uri ELSE object_uri END,
        position = CASE WHEN 'position' = ANY(:fields::text[]) THEN :position ELSE position END,
        state = CASE WHEN 'state' = ANY(:fields::text[]) THEN :state ELSE state END,
        uri = CASE WHEN 'uri' = ANY(:fields::text[]) THEN :uri ELSE uri END,
        account_id = CASE WHEN 'account_id' = ANY(:fields::text[]) THEN :account_id ELSE account_id END,
        collection_id = :collection_id, updated_at = :updated_at
      WHERE id = :id AND collection_id = :previous_collection_id RETURNING *
    SQL
    ExpiredCollectionItems = many <<~SQL
      SELECT id, collection_id FROM collection_items
      WHERE id > :after_id AND state = ANY(:states::integer[]) AND updated_at < :cutoff
      ORDER BY id LIMIT :limit
    SQL
    DeleteCollectionItem = exec 'DELETE FROM collection_items WHERE id = :id AND collection_id = :collection_id'
    IncrementCollectionItemCount = exec <<~SQL
      UPDATE collections SET item_count = item_count + :delta WHERE id = :collection_id
    SQL
    CollectionItemMaxPosition = value 'SELECT COALESCE(MAX(position), 0) FROM collection_items WHERE collection_id = :collection_id'
    CollectionItemByAccount = one <<~SQL
      SELECT * FROM collection_items WHERE collection_id = :collection_id AND account_id = :account_id LIMIT 1
    SQL
  end
end
