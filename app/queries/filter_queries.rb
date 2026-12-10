# frozen_string_literal: true

module FilterQueries
  extend Qsql::Queries

  fragment :owned_category, 'id = :id AND account_id = :account_id'
  fragment :owned_rule, 'f.id = r.custom_filter_id AND f.account_id = :account_id'

  Categories = many <<~SQL.squish
    SELECT * FROM custom_filters WHERE account_id = :account_id /*order*/
  SQL
  Categories.optional(:order, 'ORDER BY phrase ASC')

  Category = one <<~SQL.squish
    SELECT * FROM custom_filters WHERE {owned_category} /*lock*/
  SQL
  Category.optional(:lock, 'FOR UPDATE')

  CategorySnapshot = one <<~SQL.squish
    SELECT f.*,
           (SELECT jsonb_agg(k) FROM custom_filter_keywords k WHERE k.custom_filter_id = f.id) AS keywords,
           (SELECT jsonb_agg(s) FROM custom_filter_statuses s WHERE s.custom_filter_id = f.id) AS statuses
    FROM custom_filters f WHERE {owned_category}
  SQL

  CategoryIds = column 'SELECT id FROM custom_filters WHERE account_id = :account_id'
  CategoryCount = value 'SELECT COUNT(*) FROM custom_filters WHERE account_id = :account_id'

  # V1 returns the matching keywords, not categories. Keep a joined read with
  # the same ownership constraint and rule scan as the old endpoint.
  LegacyKeywords = many <<~SQL.squish
    SELECT r.*, f.phrase AS category_title, f.context, f.expires_at, f.action
    FROM custom_filter_keywords r JOIN custom_filters f ON {owned_rule}
    WHERE TRUE /*id*/
  SQL
  LegacyKeywords.optional(:id, 'AND r.id = :id')

  Keywords = many 'SELECT * FROM custom_filter_keywords WHERE custom_filter_id = ANY(:ids)'
  Keywords.group_by(:custom_filter_id)
  StatusRules = many 'SELECT * FROM custom_filter_statuses WHERE custom_filter_id = ANY(:ids)'
  StatusRules.group_by(:custom_filter_id)

  PaginatedStatusRules = many <<~SQL.squish
    SELECT r.* FROM custom_filter_statuses r JOIN custom_filters f ON {owned_rule}
    WHERE f.id = :id LIMIT :limit OFFSET :offset
  SQL
  StatusRuleCount = value <<~SQL.squish
    SELECT COUNT(*) FROM custom_filter_statuses r JOIN custom_filters f ON {owned_rule} WHERE f.id = :id
  SQL

  Keyword = one <<~SQL.squish
    SELECT r.* FROM custom_filter_keywords r JOIN custom_filters f ON {owned_rule} WHERE r.id = :id
  SQL
  LegacyKeywordForUpdate = one <<~SQL.squish
    SELECT r.*, EXISTS (SELECT 1 FROM custom_filter_keywords sibling WHERE sibling.custom_filter_id = f.id AND sibling.id <> r.id) AS has_siblings
    FROM custom_filter_keywords r JOIN custom_filters f ON {owned_rule} WHERE r.id = :id
  SQL
  StatusRule = one <<~SQL.squish
    SELECT r.* FROM custom_filter_statuses r JOIN custom_filters f ON {owned_rule} WHERE r.id = :id
  SQL

  LockKeywordCategory = one <<~SQL.squish
    SELECT f.* FROM custom_filter_keywords r JOIN custom_filters f ON {owned_rule} WHERE r.id = :id FOR UPDATE OF f
  SQL

  InsertCategory = one <<~SQL.squish
    INSERT INTO custom_filters (account_id, phrase, context, action, expires_at, created_at, updated_at)
    VALUES (:account_id, :title, :context, :action, :expires_at, :now, :now)
    RETURNING *
  SQL
  UpdateCategory = one <<~SQL.squish
    UPDATE custom_filters SET phrase = :title, context = :context, action = :action, expires_at = :expires_at, updated_at = :now
    WHERE {owned_category} RETURNING *
  SQL
  # Category destruction deletes each dependent table explicitly after taking
  # the owner-qualified parent lock; the FK cascade remains for silent purge.
  DeleteCategoryKeywords = exec 'DELETE FROM custom_filter_keywords WHERE custom_filter_id = :id'
  DeleteCategoryStatusRules = exec 'DELETE FROM custom_filter_statuses WHERE custom_filter_id = :id'
  DeleteCategory = exec 'DELETE FROM custom_filters WHERE {owned_category}'

  # Account purge deliberately skips filter effects and lets PostgreSQL cascade.
  PurgeCategories = exec <<~SQL.squish
    DELETE FROM custom_filters WHERE id IN (
      SELECT id FROM custom_filters WHERE account_id = :account_id ORDER BY id LIMIT 1000 FOR UPDATE
    )
  SQL

  InsertKeyword = one <<~SQL.squish
    INSERT INTO custom_filter_keywords (custom_filter_id, keyword, whole_word, created_at, updated_at)
    VALUES (:category_id, :keyword, :whole_word, :now, :now)
    RETURNING *
  SQL
  UpdateKeyword = one <<~SQL.squish
    UPDATE custom_filter_keywords SET keyword = :keyword, whole_word = :whole_word, updated_at = :now
    WHERE custom_filter_id = :category_id AND id = :id RETURNING *
  SQL
  DeleteKeyword = exec 'DELETE FROM custom_filter_keywords WHERE custom_filter_id = :category_id AND id = :id'

  # Lock the parent before acting on a snapshot validated by the repository.
  # Parent predicates are rechecked by FOR UPDATE after a wait; UPDATE
  # rechecks the target keyword. A miss must be replanned under the lock.
  UpdateKeywordFromSnapshot = one <<~SQL.squish
    WITH locked AS MATERIALIZED (
      SELECT f.id FROM custom_filters f WHERE id = :category_id AND account_id = :account_id
        /*legacy_guard*/ FOR UPDATE
    )
    UPDATE custom_filter_keywords r SET keyword = :keyword, whole_word = :whole_word, updated_at = :now
    FROM locked WHERE r.custom_filter_id = locked.id AND r.id = :id
      AND r.updated_at = :previous_updated_at
      AND r.keyword IS NOT DISTINCT FROM :previous_keyword AND r.whole_word IS NOT DISTINCT FROM :previous_whole_word
    RETURNING r.*
  SQL
  UpdateKeywordFromSnapshot.optional(:legacy_guard, <<~SQL.squish)
    AND phrase IS NOT DISTINCT FROM :title AND context IS NOT DISTINCT FROM :context
    AND action IS NOT DISTINCT FROM :action AND expires_at IS NOT DISTINCT FROM :expires_at
  SQL

  # The caller already holds the parent lock. The target's fresh snapshot
  # must still match the validated keyword and confirm it has no siblings.
  UpdateLegacyCategoryFromSnapshot = one <<~SQL.squish
    WITH target AS MATERIALIZED (
      SELECT r.id, r.keyword, r.whole_word, r.updated_at
      FROM custom_filter_keywords r WHERE r.custom_filter_id = :id AND r.id = :keyword_id
        AND r.updated_at = :previous_updated_at
        AND r.keyword IS NOT DISTINCT FROM :previous_keyword AND r.whole_word IS NOT DISTINCT FROM :previous_whole_word
        AND NOT EXISTS (SELECT 1 FROM custom_filter_keywords sibling WHERE sibling.custom_filter_id = :id AND sibling.id <> r.id)
      FOR UPDATE
    ), keyword AS (
      UPDATE custom_filter_keywords r SET keyword = :keyword, whole_word = :whole_word, updated_at = :keyword_now
      FROM target WHERE r.id = target.id
        AND (target.keyword IS DISTINCT FROM :keyword OR target.whole_word IS DISTINCT FROM :whole_word)
      RETURNING r.id, r.updated_at
    ), category AS (
      UPDATE custom_filters SET phrase = :title, context = :context, action = :action, expires_at = :expires_at, updated_at = :now
      WHERE {owned_category} AND EXISTS (SELECT 1 FROM target) RETURNING expires_at, updated_at
    )
    SELECT COALESCE(keyword.updated_at, target.updated_at) AS keyword_updated_at,
           category.expires_at, category.updated_at FROM target LEFT JOIN keyword USING (id) CROSS JOIN category
  SQL

  # As with UPDATE above, the parent lock is taken before the DELETE; the
  # target scan cannot delete a rule that disappeared while the lock waited.
  DeleteOwnedKeyword = exec <<~SQL.squish
    WITH locked AS MATERIALIZED (
      SELECT f.id FROM custom_filter_keywords r JOIN custom_filters f ON {owned_rule} WHERE r.id = :id FOR UPDATE OF f
    )
    DELETE FROM custom_filter_keywords r USING locked WHERE r.custom_filter_id = locked.id AND r.id = :id
  SQL
  DeleteOwnedStatusRule = exec <<~SQL.squish
    WITH locked AS MATERIALIZED (
      SELECT f.id FROM custom_filter_statuses r JOIN custom_filters f ON {owned_rule} WHERE r.id = :id FOR UPDATE OF f
    )
    DELETE FROM custom_filter_statuses r USING locked WHERE r.custom_filter_id = locked.id AND r.id = :id
  SQL

  DuplicateStatusRule = value <<~SQL.squish
    SELECT EXISTS (SELECT 1 FROM custom_filter_statuses WHERE status_id = :status_id AND custom_filter_id = :category_id)
  SQL
  InsertStatusRule = one <<~SQL.squish
    INSERT INTO custom_filter_statuses (custom_filter_id, status_id, created_at, updated_at)
    VALUES (:category_id, :status_id, :now, :now)
    ON CONFLICT (status_id, custom_filter_id) DO NOTHING
    RETURNING *
  SQL
  SelectedStatusRuleIds = column 'SELECT id FROM custom_filter_statuses WHERE custom_filter_id = :category_id AND id = ANY(:ids)'
end
