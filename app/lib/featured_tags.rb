# frozen_string_literal: true

# Repository for featured_tags. FeaturedTag is a value record; every read and
# write goes through the statements in NativeFeaturedTagQueries.
#
# The stock model's behaviour is kept explicit here instead of in ActiveRecord
# callbacks and validations: name normalisation, the tag lookup/creation, the
# unique (account_id, tag_id) check, the ten-tag limit, the status recount on
# create, and the increment/decrement federation stats rules.
module FeaturedTags
  Queries = NativeFeaturedTagQueries
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  module_function

  # ---------------------------------------------------------------- reads

  def for_account(account, order: nil)
    account_id = account.id
    parts = []
    binds = { account_id: }
    parts << :order_statuses_count if order == :statuses_count
    rows = Qsql.with { |db| Queries::ForAccount.variant(*parts).call(db, **binds) }
    hydrate(rows, account:)
  end

  def for_tag_ids(account, tag_ids)
    return [] if tag_ids.empty?

    rows = Qsql.with do |db|
      Queries::ForAccount.variant(:tag_ids, :order_id).call(db, account_id: account.id, tag_ids: tag_ids)
    end
    hydrate(rows, account:)
  end

  def for_tag_names(account, tag_names, order: nil)
    return [] if tag_names.empty?

    query = order == :id ? Queries::ForAccountAndTagNames.variant(:order_id) : Queries::ForAccountAndTagNames
    rows = Qsql.with { |db| query.call(db, account_id: account.id, tag_names: normalized_tag_names(tag_names)) }
    hydrate(rows, account:)
  end

  def find!(account, id)
    find(id, account:) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find FeaturedTag with 'id'=#{id}")
  end

  def find(id, account: nil)
    value = ID_TYPE.serialize(id)
    return if value.nil?

    row = Qsql.with do |db|
      if account
        Queries::ById.variant(:owned).call(db, id: value, account_id: account.id)
      else
        Queries::ById.call(db, id: value)
      end
    end
    build(row, account:) if row
  rescue ActiveModel::RangeError
    nil
  end

  def find_by_name(account, name)
    row = Qsql.with { |db| Queries::ByAccountAndName.call(db, account_id: account.id, name: normalize_name(name)) }
    build(row, account:) if row
  end

  def find_for_account_and_tag(account, tag)
    row = Qsql.with do |db|
      Queries::ForAccount.variant(:tag_ids).call(db, account_id: account.id, tag_ids: [tag.id])
    end.first
    build(row, account:, tag:) if row
  end

  # RemoveFeaturedTagService: a FeaturedTag is used as given, a Tag is looked up.
  def find_for(account, featured_tag_or_tag)
    case featured_tag_or_tag
    when FeaturedTag then featured_tag_or_tag
    when Tag then find_for_account_and_tag(account, featured_tag_or_tag)
    else find_by_name(account, featured_tag_or_tag)
    end
  end

  def find_by_tag_name(account, name)
    for_tag_names(account, [name.to_s]).first
  end

  def exists?(account_id:, tag_id:)
    Qsql.with { |db| Queries::Exists.call(db, account_id: account_id.to_i, tag_id: tag_id.to_i) }
  end

  def count(account)
    Qsql.with { |db| Queries::CountForAccount.call(db, account_id: account.id) }.to_i
  end

  def tag_ids_for(account)
    Qsql.with { |db| Queries::TagIdsForAccount.call(db, account_id: account.id) }
  end

  def tag_ids_for_tags(account_id:, tag_ids:, db: nil)
    return [] if tag_ids.empty?
    return Queries::TagIdsForTags.call(db, account_id: account_id.to_i, tag_ids: tag_ids.map(&:to_i)) if db

    Qsql.with { |connection| Queries::TagIdsForTags.call(connection, account_id: account_id.to_i, tag_ids: tag_ids.map(&:to_i)) }
  end

  def names_for(account)
    Qsql.with { |db| Queries::NamesForAccount.call(db, account_id: account.id) }
  end

  # --------------------------------------------------------------- writes

  # Mirrors FeaturedTag.create!: normalise, find/create the Tag, validate, then
  # persist with the stock status recount, keeping its typed error contract.
  def create!(account, name_or_tag)
    name = name_or_tag.is_a?(Tag) ? nil : normalize_name(name_or_tag)
    # Stock validates inside its save transaction, including tag creation in
    # before_validation. Failed feature attempts must not commit a new tag.
    Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
      tag = name_or_tag.is_a?(Tag) ? save_tag(name_or_tag) : Tag.find_or_create_by_names(name)&.first
      validate!(account, tag, name)

      statuses_count = Queries::VisibleStatusCount.call(db, account_id: account.id, tag_id: tag.id).to_i
      last_status_at = Queries::VisibleLatestCreatedAt.call(db, account_id: account.id, tag_id: tag.id)
      row = Queries::Insert.call(db, account_id: account.id, tag_id: tag.id, name:, statuses_count:, last_status_at:, now: Time.now.utc)
      build(row, account:, tag:)
    end
  rescue PG::UniqueViolation => e
    raise Mastodon::Persistence::RecordNotUnique, e.message
  end

  # CreateFeaturedTagService used find_or_initialize_by + save!. Returns the
  # record and whether this call created it (the caller distributes only then).
  def find_or_create!(account, name_or_tag)
    existing = find_for(account, name_or_tag)
    return [existing, false] if existing

    [create!(account, name_or_tag), true]
  end

  def update_name!(record, name)
    name = normalize_name(name)
    return record if record.name == name

    row = Qsql.with { |db| Queries::UpdateName.call(db, id: record.id, name:, now: Time.now.utc) }
    build(row, account: record.account, tag: record.tag)
  end

  def destroy!(record)
    return if record.id.nil?

    Qsql.with { |db| Queries::Destroy.call(db, id: record.id) }
    nil
  end

  # Apply one write per featured row in stock primary-key order. Use the
  # counts observed in the selection, matching stock for a concurrent read.
  def increment_for(account, tag_ids, timestamp)
    tag_ids = Array(tag_ids).map(&:to_i)
    return 0 if tag_ids.empty?

    Qsql.with do |db|
      targets = Queries::IncrementTargets.call(db, account_id: account.id, tag_ids:)
      targets.sum do |target|
        Queries::IncrementFor.call(db, account_id: account.id, id: target.id, statuses_count: target.statuses_count + 1,
                                    last_status_at: timestamp, now: Time.now.utc)
      end
    end
  end

  # FeaturedTag#decrement, with the same three branches. The 1µs epsilon keeps
  # PostgreSQL's microsecond rounding of the stored timestamp from turning an
  # equal (in-memory) comparison into "deleted status is older" and skipping the
  # recount; a genuinely older status differs by seconds.
  def decrement(record, deleted_status)
    return record if record.statuses_count.zero? && record.last_status_at.nil?

    binds = { id: record.id, account_id: record.account_id }
    row =
      if record.statuses_count <= 1
        Qsql.with { |db| Queries::DecrementCountAndClearLastStatus.call(db, **binds, now: Time.now.utc) }
      elsif record.last_status_at.present? && (record.last_status_at - deleted_status.created_at) > 0.000001
        Qsql.with { |db| Queries::DecrementCount.call(db, **binds, statuses_count: record.statuses_count - 1, now: Time.now.utc) }
      else
        latest = Qsql.with do |db|
          Queries::VisibleLatestCreatedAtBefore.call(
            db, account_id: record.account_id, tag_id: record.tag_id, before_status_id: deleted_status.id
          )
        end
        Qsql.with do |db|
          Queries::DecrementCountAndSetLastStatus.call(db, **binds, statuses_count: record.statuses_count - 1, last_status_at: latest, now: Time.now.utc)
        end
      end
    build(row, account: record.account, tag: record.tag) if row
  end

  # FetchFeaturedCollectionService: remove named tags only.
  def destroy_for_tag_names(account, tag_names)
    tag_names = normalized_tag_names(tag_names)
    return 0 if tag_names.empty?

    Qsql.with { |db| Queries::DestroyForAccountAndTagNames.call(db, account_id: account.id, tag_names:) }
  end

  # FetchFeaturedTagsCollectionService: remove every tag that is not in the set.
  # An empty set deletes nothing, as the stock `NOT (name IN (NULL))` did.
  def destroy_excluding_tag_names(account, tag_names)
    tag_names = normalized_tag_names(tag_names)
    return 0 if tag_names.empty?

    Qsql.with { |db| Queries::DestroyForAccountExcludingTagNames.call(db, account_id: account.id, tag_names:) }
  end

  def destroy_for_account(account)
    Qsql.with do |db|
      binds = { account_id: account.id }
      part = []
      total = 0
      loop do
        ids = Queries::PurgeBatchIds.variant(*part).call(db, **binds)
        break total if ids.empty?

        total += Queries::DestroyForAccount.call(db, ids:, account_id: account.id)
        break total if ids.size < 1000

        part = [:after]
        binds[:after_id] = ids.last
      end
    end
  end

  def insert_all!(account_id:, tag_ids:)
    tag_ids = Array(tag_ids).map(&:to_i)
    return 0 if tag_ids.empty?

    Qsql.with do |db|
      Queries::InsertAll.call(db, account_ids: Array.new(tag_ids.size, account_id.to_i), tag_ids:, now: Time.now.utc)
    end
  end

  # -------------------------------------------------------------- helpers

  def normalize_name(name)
    return if name.nil?

    name.to_s.strip.delete_prefix('#')
  end

  def normalized_tag_names(values)
    Array(values).map { |name| Tag.normalize_value_for(:name, name) }
  end

  def hydrate(rows, account: nil)
    rows.map { |row| build(row, account:) }
  end

  def build(row, account: nil, tag: nil)
    attributes = row.attributes
    tag ||= Tag.instantiate(row.tag_attributes) if row.respond_to?(:tag_attributes) && row.tag_attributes
    account ||= Account.find_by(id: attributes['account_id']) if attributes['account_id']
    FeaturedTag.new(attributes, account:, tag:)
  end

  def save_tag(tag)
    tag.save! if tag.new_record?
    tag
  end

  # Preserve validation order and report all failures, not just the first.
  def validate!(account, tag, name)
    record = FeaturedTag.new(name:, account:, tag:)
    record.errors.add(:name, :blank) if name.blank? && tag.nil?
    record.errors.add(:name, :invalid) if name.present? && !Tag::HASHTAG_NAME_RE.match?(name)
    record.errors.add(:tag_id, :taken) if tag && exists?(account_id: account.id, tag_id: tag.id)
    record.errors.add(:base, I18n.t('featured_tags.errors.limit')) if account.local? && count(account) >= FeaturedTag::LIMIT
    raise Mastodon::Persistence::RecordInvalid, record if record.errors.any?
  end
end
