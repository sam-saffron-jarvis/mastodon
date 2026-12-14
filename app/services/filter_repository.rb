# frozen_string_literal: true

class FilterRepository
  Queries = FilterQueries
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  CATEGORY_EDITABLE = %w(title context action expires_at).freeze

  def initialize(account)
    @account = account
    @account_id = account.id
  end

  def categories(ordered: false, direct: false)
    load = lambda do |db|
      query = ordered ? Queries::Categories.variant(:order) : Queries::Categories
      categories = query.call(db, account_id: @account_id).map { |row| category_from(row) }
      load_rules(db, categories)
    end
    categories = HomeTimelineDatabase.read_status_creation(ApplicationRecord, &load) if direct
    categories || read(&load)
  end

  def count
    read { |db| Queries::CategoryCount.call(db, account_id: @account_id) }
  end

  def find(id, rules: true)
    read do |db|
      category = find_category(db, id)
      load_rules(db, [category]) if rules
      category
    end
  end

  def legacy_keywords(id: nil)
    read do |db|
      query = id.nil? ? Queries::LegacyKeywords : Queries::LegacyKeywords.variant(:id)
      binds = id.nil? ? {} : { id: id!(id) }
      query.call(db, account_id: @account_id, **binds).map do |row|
        category = Filters::Category.new(id: row.custom_filter_id, account_id: @account_id, title: row.category_title,
                                         context: row.context, expires_at: row.expires_at, action: FilterCache::ACTIONS[row.action])
        keyword_from(row, category)
      end
    end
  end

  def legacy_keyword(id)
    legacy_keywords(id: id).first || raise(Mastodon::Persistence::RecordNotFound)
  end

  def keywords(id)
    read do |db|
      category = find_category(db, id)
      load_keywords(db, category)
    end
  end

  def keyword(id)
    read { |db| keyword_from(owned_rule!(db, Queries::Keyword, id)) }
  end

  def status_rules(id)
    read do |db|
      category = find_category(db, id)
      Queries::StatusRules.call(db, ids: [category.id]).fetch(category.id, []).map { |row| status_from(row) }
    end
  end

  def status_rule(id)
    read { |db| status_from(owned_rule!(db, Queries::StatusRule, id)) }
  end

  def status_page(id, page:, per:)
    read do |db|
      page = [page.respond_to?(:to_i) ? page.to_i : 1, 1].max
      offset = (page - 1) * per
      pagination = { limit: per, offset: }
      target = { id: id!(id), account_id: @account_id }
      total = Queries::StatusRuleCount.call(db, **target)
      rows = offset < total ? Queries::PaginatedStatusRules.call(db, **target, **pagination) : []
      rules = attach_statuses(rows.map { |row| status_from(row) })
      Kaminari.paginate_array(rules, total_count: total, **pagination)
    end
  end

  def attach_statuses(rules)
    statuses = Status.where(id: rules.map(&:status_id)).index_by(&:id)
    rules.each { |rule| rule.status = statuses[rule.status_id] }
  end

  def create!(category)
    transaction do |db, tx|
      category.account_id = @account_id
      validate!(category)
      insert_category(db, category)
      save_nested_keywords(db, category, {})
      invalidate(tx)
      category
    end
  end

  def update!(id, attributes)
    id = id!(id)
    # An unchanged form can linearize at its owned snapshot without taking a
    # row lock. Anything that might write is recomputed after the parent lock.
    unless ApplicationRecord.current_transaction.open? || attributes.key?(:keywords_attributes) || attributes.key?('keywords_attributes')
      category = read { |db| category_snapshot(db, id) }
      before = category.attributes
      category.assign_attributes(attributes)
      if category.attributes == before
        category.remember_keywords
        validate!(category)
        FilterCache.invalidate!(@account_id)
        return category
      end
    end

    transaction do |db, tx|
      owned_rule!(db, Queries::Category.variant(:lock), id)
      category = category_snapshot(db, id)
      before = category.attributes
      keywords_before = category.remember_keywords
      category.assign_attributes(attributes)
      validate!(category)
      update_category(db, category) if category.attributes != before
      save_nested_keywords(db, category, keywords_before)
      invalidate(tx)
      category
    end
  end

  def destroy!(id)
    transaction do |db, tx|
      category = owned_rule!(db, Queries::Category.variant(:lock), id)
      # Take the lock in a separate command so the deletes see rules committed
      # while it was waiting. Pipeline sync batches the wire turn, not the SQL:
      # PostgreSQL executes each command (and its immediate triggers) in order.
      db.pipeline do |batch|
        batch.call(Queries::DeleteCategoryKeywords, id: category.id)
        batch.call(Queries::DeleteCategoryStatusRules, id: category.id)
        batch.call(Queries::DeleteCategory, id: category.id, account_id: @account_id)
      end
      invalidate(tx)
    end
  rescue Qsql::PipelineError => e
    raise Mastodon::Persistence::NotNullViolation, e.cause.message if e.cause.is_a?(PG::NotNullViolation)
    raise Mastodon::Persistence::InvalidForeignKey, e.cause.message if e.cause.is_a?(PG::ForeignKeyViolation)

    raise
  end

  def create_legacy!(category_attributes, keyword_attributes)
    transaction do |db, tx|
      category = Filters::Category.new(category_attributes.merge(account_id: @account_id))
      validate!(category)
      insert_category(db, category)
      keyword = Filters::Keyword.new(keyword_attributes)
      validate!(keyword)
      invalidate(tx)
      store_keyword(db, category, keyword, Queries::InsertKeyword)
    end
  end

  def update_legacy!(id, category_attributes, keyword_attributes)
    id = id!(id)
    snapshot = legacy_keyword(id) unless ApplicationRecord.current_transaction.open?
    if snapshot
      category = snapshot.custom_filter
      before = category.attributes.slice(*CATEGORY_EDITABLE)
      category.assign_attributes(category_attributes)
      if category.attributes.slice(*CATEGORY_EDITABLE) != before
        return update_legacy_category_from_snapshot!(id, snapshot, before, category_attributes, keyword_attributes) do |db|
          edit_legacy_locked(db, id, category_attributes, keyword_attributes)
        end
      end
    end

    update_keyword_from_snapshot!(id, snapshot, keyword_attributes, legacy_category: snapshot&.custom_filter) do |db|
      edit_legacy_locked(db, id, category_attributes, keyword_attributes)
    end
  end

  def create_keyword!(category_id, attributes)
    transaction do |db, tx|
      category = find_category(db, category_id, lock: true)
      keyword = Filters::Keyword.new(attributes)
      validate!(keyword)
      invalidate(tx)
      store_keyword(db, category, keyword, Queries::InsertKeyword)
    end
  end

  def update_keyword!(id, attributes)
    id = id!(id)
    snapshot = keyword(id) unless ApplicationRecord.current_transaction.open?
    update_keyword_from_snapshot!(id, snapshot, attributes) do |db|
      category, keyword = lock_keyword(db, id)
      before = keyword.attributes
      keyword.assign_attributes(attributes)
      validate!(keyword)
      store_keyword(db, category, keyword, Queries::UpdateKeyword) if keyword.attributes != before
      keyword
    end
  end

  def destroy_keyword!(id)
    destroy_rule!(Queries::DeleteOwnedKeyword, id)
  end

  def create_status_rule!(category_id, attributes)
    transaction do |db, tx|
      category = find_category(db, category_id, lock: true)
      rule = Filters::StatusRule.new(attributes)
      row = insert_status_rule(db, category.id, rule)
      invalidate(tx)
      row
    end
  end

  def destroy_status_rule!(id)
    destroy_rule!(Queries::DeleteOwnedStatusRule, id)
  end

  def destroy_status_rules!(category_id, ids)
    selected = read do |db|
      category = find_category(db, category_id)
      Queries::SelectedStatusRuleIds.call(db, category_id: category.id, ids: ids.filter_map { |id| cast_id(id) })
    end
    # The settings batch previously destroyed each matching rule separately,
    # publishing after each commit. A concurrently removed rule has no effect.
    selected.each do |id|
      destroy_status_rule!(id)
    rescue Mastodon::Persistence::RecordNotFound
      next
    end
  end

  def destroy_all!
    # The former destroy_all committed each category independently.
    read { |db| Queries::CategoryIds.call(db, account_id: @account_id) }.each do |id|
      destroy!(id)
    rescue Mastodon::Persistence::RecordNotFound
      # The filter was already deleted; there is nothing to invalidate.
      next
    end
  end

  def purge!
    loop do
      # Deliberately silent (as with the previous delete_all purge).
      break if read { |db| Queries::PurgeCategories.call(db, account_id: @account_id) }.zero?
    end
  end

  # Import rows historically commit category creation, keyword replacement,
  # status replacement, then final metadata separately. Preserve those job
  # effects (including what is left behind when a later stage is invalid).
  def import!(data)
    category = create!(Filters::Category.new(title: data['title'], context: data['context']))
    replace_import_keywords!(category.id, data['keywords_attributes'])
    action = data['action'].to_sym
    status_ids = Status.where(uri: data['statuses']).ids
    add_import_statuses!(category.id, status_ids) if status_ids.any?
    update!(category.id, action:, expires_at: data['expires_at'])
  end

  private

  def read(&block)
    Qsql.source.with(connection_owner: ApplicationRecord, &block)
  end

  def transaction(&block)
    Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true, &block)
  rescue PG::NotNullViolation => e
    raise Mastodon::Persistence::NotNullViolation, e.message
  rescue PG::ForeignKeyViolation => e
    raise Mastodon::Persistence::InvalidForeignKey, e.message
  end

  def id!(id)
    cast_id(id) || raise(Mastodon::Persistence::RecordNotFound)
  end

  def cast_id(id)
    ID_TYPE.serialize(id)
  rescue ActiveModel::RangeError
    nil
  end

  def invalidate(transaction)
    transaction.after_commit { FilterCache.invalidate!(@account_id) }
  end

  def validate!(record)
    raise Mastodon::Persistence::RecordInvalid, record unless record.valid?
  end

  def find_category(db, id, lock: false)
    query = lock ? Queries::Category.variant(:lock) : Queries::Category
    category_from(query.call(db, id: id!(id), account_id: @account_id) || raise(Mastodon::Persistence::RecordNotFound))
  end

  def owned_rule!(db, query, id)
    query.call(db, id: id!(id), account_id: @account_id) || raise(Mastodon::Persistence::RecordNotFound)
  end

  def lock_keyword(db, id, siblings: false)
    # Re-read after acquiring the parent lock: a waiting SELECT can still see
    # a pre-lock snapshot of the joined child. Every filter mutation uses this
    # same parent-first order, including nested changes and deletion.
    category = category_from(owned_rule!(db, Queries::LockKeywordCategory, id))
    query = siblings ? Queries::LegacyKeywordForUpdate : Queries::Keyword
    row = owned_rule!(db, query, id)
    [category, keyword_from(row, category), siblings && row.has_siblings]
  end

  def category_snapshot(db, id)
    row = Queries::CategorySnapshot.call(db, id:, account_id: @account_id) || raise(Mastodon::Persistence::RecordNotFound)
    category = category_from(row)
    category.keywords = Array(row.keywords).map { |rule| Filters::Keyword.new(rule.merge('custom_filter' => category)) }
    category.statuses = Array(row.statuses).map { |rule| Filters::StatusRule.new(rule) }
    category
  end

  def update_keyword_from_snapshot!(id, snapshot, attributes, legacy_category: nil)
    if snapshot
      previous = snapshot.attributes
      snapshot.assign_attributes(attributes)
      if snapshot.valid? && (!legacy_category || legacy_category.valid?)
        if snapshot.attributes == previous
          FilterCache.invalidate!(@account_id)
          return snapshot
        end

        binds = { id:, category_id: snapshot.custom_filter_id, account_id: @account_id, now: Time.now.utc,
                  **keyword_snapshot_binds(snapshot, previous) }
        query = Queries::UpdateKeywordFromSnapshot
        if legacy_category
          query = query.variant(:legacy_guard)
          binds.merge!(category_binds(legacy_category).except(:now))
        end
      end
    end

    transaction do |db, tx|
      row = query&.call(db, **binds)
      updated = row ? keyword_from(row, legacy_category) : yield(db)
      invalidate(tx)
      updated
    end
  end

  def keyword_snapshot_binds(snapshot, previous)
    { keyword: snapshot.keyword, whole_word: snapshot.whole_word, previous_keyword: previous.fetch('keyword'),
      previous_whole_word: previous.fetch('whole_word'), previous_updated_at: previous.fetch('updated_at') }
  end

  def update_legacy_category_from_snapshot!(id, snapshot, category_before, category_attributes, keyword_attributes)
    category = snapshot.custom_filter
    keyword_before = snapshot.attributes
    snapshot.assign_attributes(keyword_attributes)

    transaction do |db, tx|
      row = if snapshot.valid? && !snapshot.whole_word.nil? && category.valid?
              locked = find_category(db, category.id, lock: true)
              if locked.attributes.slice(*CATEGORY_EDITABLE) == category_before
                # Relative expiry is evaluated after the parent lock, as in the locked edit.
                category.assign_attributes(category_attributes)
                Queries::UpdateLegacyCategoryFromSnapshot.call(
                  db,
                  id: category.id,
                  keyword_id: id,
                  keyword_now: Time.now.utc,
                  **keyword_snapshot_binds(snapshot, keyword_before),
                  **category_binds(category)
                )
              end
            end
      if row
        category.assign_attributes(expires_at: row.expires_at, updated_at: row.updated_at)
        snapshot.updated_at = row.keyword_updated_at
      end
      updated = row ? snapshot : yield(db)
      invalidate(tx)
      updated
    end
  end

  def edit_legacy_locked(db, id, category_attributes, keyword_attributes)
    category, keyword, has_siblings = lock_keyword(db, id, siblings: true)
    before = keyword.attributes
    keyword.assign_attributes(keyword_attributes)
    validate!(keyword)
    store_keyword(db, category, keyword, Queries::UpdateKeyword) if keyword.attributes != before

    before = category.attributes
    category.assign_attributes(category_attributes)
    changed = category.attributes != before
    raise Mastodon::ValidationError, I18n.t('filters.errors.deprecated_api_multiple_keywords') if changed && has_siblings

    validate!(category)
    update_category(db, category) if changed
    keyword
  end

  def destroy_rule!(query, id)
    id = id!(id)
    transaction do |db, tx|
      deleted = query.call(db, id:, account_id: @account_id)
      raise Mastodon::Persistence::RecordNotFound if deleted.zero?

      invalidate(tx)
    end
  end

  def category_from(row)
    attributes = row.to_h.except(:phrase, :action, :keywords, :statuses).merge(title: row.phrase, action: FilterCache::ACTIONS[row.action])
    Filters::Category.new(attributes)
  end

  def keyword_from(row, category = nil)
    Filters::Keyword.new(row.to_h.slice(:id, :custom_filter_id, :keyword, :whole_word, :created_at, :updated_at).merge(custom_filter: category))
  end

  def status_from(row)
    Filters::StatusRule.new(row.to_h)
  end

  def load_rules(db, categories)
    return categories if categories.empty?

    ids = categories.map(&:id)
    keywords, statuses = db.pipeline do |batch|
      [batch.call(Queries::Keywords, ids:), batch.call(Queries::StatusRules, ids:)]
    end.map(&:value)
    categories.each do |category|
      category.keywords = keywords.fetch(category.id, []).map { |row| keyword_from(row, category) }
      category.statuses = statuses.fetch(category.id, []).map { |row| status_from(row) }
    end
  end

  def load_keywords(db, category)
    Queries::Keywords.call(db, ids: [category.id]).fetch(category.id, []).map { |row| keyword_from(row, category) }
  end

  def category_binds(category)
    { account_id: @account_id, title: category.title, context: category.context, action: Filters::Category::ACTIONS.fetch(category.action),
      expires_at: category.expires_at, now: Time.now.utc }
  end

  def insert_category(db, category)
    row = Queries::InsertCategory.call(db, **category_binds(category))
    category.assign_attributes(category_from(row).attributes)
  end

  def update_category(db, category)
    row = Queries::UpdateCategory.call(db, id: category.id, **category_binds(category))
    category.assign_attributes(category_from(row).attributes)
  end

  def save_nested_keywords(db, category, before)
    # Rails autosave destroys marked children before saving the survivors.
    removed, retained = (category.assigned_keywords || category.keywords).partition(&:marked_for_destruction?)
    removed.each do |keyword|
      Queries::DeleteKeyword.call(db, id: keyword.id, category_id: category.id) if keyword.persisted?
    end
    retained.each do |keyword|
      if !keyword.persisted?
        store_keyword(db, category, keyword, Queries::InsertKeyword)
      elsif keyword.attributes != before[keyword.id]
        store_keyword(db, category, keyword, Queries::UpdateKeyword)
      end
    end
    category.keywords.reject!(&:marked_for_destruction?)
  end

  def store_keyword(db, category, keyword, query)
    binds = { category_id: category.id, keyword: keyword.keyword, whole_word: keyword.whole_word, now: Time.now.utc }
    binds[:id] = keyword.id if keyword.persisted?
    row = query.call(db, **binds)
    keyword.assign_attributes(keyword_from(row, category).attributes)
    keyword.custom_filter = category
    keyword
  end

  def insert_status_rule(db, category_id, rule)
    rule.account = @account
    rule.status_id = cast_id(rule.status_id)
    rule.status = Status.find_by(id: rule.status_id)
    rule.duplicate = Queries::DuplicateStatusRule.call(db, status_id: rule.status_id, category_id:)
    validate!(rule)

    row = Queries::InsertStatusRule.call(db, category_id:, status_id: rule.status_id, now: Time.now.utc)
    return status_from(row) if row

    # The unique index remains authoritative, including writers outside this
    # process. ON CONFLICT leaves the transaction usable for the API error.
    rule.errors.add(:status_id, :taken)
    raise Mastodon::Persistence::RecordInvalid, rule
  end

  def replace_import_keywords!(id, keywords)
    transaction do |db, tx|
      category = find_category(db, id, lock: true)
      keywords.each do |attributes|
        keyword = Filters::Keyword.new(attributes.slice('keyword', 'whole_word'))
        raise Mastodon::Persistence::RecordNotSaved unless keyword.valid?

        store_keyword(db, category, keyword, Queries::InsertKeyword)
      end
      invalidate(tx) if keywords.any?
    end
  end

  def add_import_statuses!(id, status_ids)
    transaction do |db, tx|
      category = find_category(db, id, lock: true)
      status_ids.each { |status_id| insert_status_rule(db, category.id, Filters::StatusRule.new(status_id:)) }
      invalidate(tx)
    end
  rescue Mastodon::Persistence::RecordInvalid
    raise Mastodon::Persistence::RecordNotSaved
  end
end
