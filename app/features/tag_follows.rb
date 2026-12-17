# frozen_string_literal: true

# Repository for tag_follows. TagFollow is a value record; every read and write
# goes through the statements in TagFollows::Queries.
#
# The stock model's behaviour is kept explicit here instead of in ActiveRecord
# callbacks: the follows rate limit is recorded only when a row is actually
# inserted (and compensated if that transaction rolls back), unfollows are
# caller-scoped, pages keep `Paginable` cursor semantics, fan-out keeps
# `find_in_batches` membership and boundaries, account merging skips a tag the
# destination already follows, and account deletion removes the account's own
# rows.
module TagFollows

  # ActiveRecord's find_in_batches default, kept so fan-out batches the same way.
  BATCH_SIZE = 1_000
  CURSOR_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  module_function

  # ---------------------------------------------------------------- reads

  # Followed-tags index. Mirrors `Paginable#to_a_paginated_by_id(limit, max_id:
  # since_id: min_id:)`: a present min_id wins (ascending, then reversed;
  # since_id ignored, max_id still an upper bound), otherwise descending with
  # max_id/since_id. A present malformed cursor binds NULL (an empty page),
  # rather than being omitted or cast to zero. Serialize only bounds used by
  # the chosen branch, in the same order as Paginable.
  def page_for(account, limit:, max_id: nil, since_id: nil, min_id: nil, db: nil)
    parts = []
    binds = { account_id: account.id, limit: }
    forward = min_id.present?

    if forward
      if cursor_present?(min_id)
        parts << :after
        binds[:min_id] = CURSOR_TYPE.serialize(min_id)
      end
      if cursor_present?(max_id)
        parts << :before
        binds[:max_id] = CURSOR_TYPE.serialize(max_id)
      end
      query = Queries::PageForward.variant(*parts)
    else
      if cursor_present?(max_id)
        parts << :before
        binds[:max_id] = CURSOR_TYPE.serialize(max_id)
      end
      if cursor_present?(since_id)
        parts << :since
        binds[:since_id] = CURSOR_TYPE.serialize(since_id)
      end
      query = Queries::Page.variant(*parts)
    end

    rows = if db
             query.call(db.unprepared, **binds)
           else
             Qsql.with { |connection| query.call(connection.unprepared, **binds) }
           end
    rows = rows.reverse if forward
    rows.map { |row| build(row, account:) }
  end

  def find_by_account_and_tag(account_id:, tag_id:)
    row = Qsql.with { |db| Queries::ByAccountAndTag.call(db.unprepared, account_id: account_id.to_i, tag_id: tag_id.to_i) }
    build(row) if row
  end

  def exists?(account_id:, tag_id:)
    return false if tag_id.nil?

    Qsql.with { |db| Queries::Exists.call(db.unprepared, account_id: account_id.to_i, tag_id: tag_id.to_i) }
  end

  # FeedManager#unmerge_tag_from_home: every tag this account follows.
  def tag_ids_for(account)
    Qsql.with { |db| Queries::TagIdsForAccount.call(db.unprepared, account_id: account.id) }
  end

  # TagRelationshipsPresenter: the subset of the given tags this account follows.
  def tag_ids_for_tags(account_id:, tag_ids:, db: nil)
    tag_ids = Array(tag_ids).map(&:to_i)
    return [] if tag_ids.empty?
    return Queries::TagIdsForTags.call(db.unprepared, account_id: account_id.to_i, tag_ids:) if db

    Qsql.with { |connection| Queries::TagIdsForTags.call(connection.unprepared, account_id: account_id.to_i, tag_ids:) }
  end

  # --------------------------------------------------------------- writes

  # Rails attempts the insert in a savepoint and retries a unique violation
  # after rollback. When the caller owns a transaction, the retry locks the
  # winner; if it has disappeared, the finder raises RecordNotFound.
  def find_or_create!(account:, tag:, rate_limit: false)
    if tag.persisted?
      existing = existing_row(account_id: account.id, tag_id: tag.id)
      return build(existing, account:, tag:) if existing
    end

    Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
      tag.save! if tag.new_record?
      row = Queries::Insert.call(db.unprepared, account_id: account.id, tag_id: tag.id, now: Time.current.floor(6))
      record_follows_rate_limit!(account, transaction) if rate_limit
      build(row, account:, tag:)
    end
  rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
    find_conflict_winner!(account, tag)
  rescue PG::ForeignKeyViolation => e
    raise Mastodon::Persistence::InvalidForeignKey, e.message
  end

  # Delete the row selected by the lookup, not a replacement inserted for the
  # same pair after the lookup. The caller still enqueues TagUnmergeWorker.
  def delete_for(account, tag)
    return 0 unless tag.persisted?

    Qsql.with do |db|
      db = db.unprepared
      id = Queries::IdForAccountAndTag.call(db, account_id: account.id, tag_id: tag.id)
      id ? Queries::DeleteById.call(db, id:) : 0
    end
  end

  # Keep find_each's primary-key batches and update each row independently so
  # a duplicate (including one committed after selection) skips just that row.
  def merge_to!(from:, into:)
    return if from.id == into.id

    each_account_id_batch(from.id) do |db, ids|
      ids.each do |id|
        reassign(db, id, from.id, into.id)
      rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
        next
      end
    end
  end

  # DeleteAccountService's scoped in_batches.delete_all deletes only the
  # selected IDs and keeps a separate statement for each batch.
  def destroy_for_account(account)
    total = 0
    each_account_id_batch(account.id) do |db, ids|
      total += Queries::DeleteAccountBatch.call(db, account_id: account.id, ids:)
    end
    total
  end

  # Keep the former dependent: :destroy callbacks ahead of the parent delete.
  # The FK still covers rows added after this snapshot.
  def destroy_dependents(account_id: nil, tag_id: nil)
    Qsql.with do |db|
      db = db.unprepared
      ids = if tag_id
              Queries::IdsForTag.call(db, tag_id:)
            else
              Queries::IdsForAccount.call(db, account_id:)
            end
      ids.each { |id| Queries::DeleteById.call(db, id:) }
    end
  end

  # --------------------------------------------------------------- fan-out

  # Yields arrays of `{id, account_id}` rows in primary-key order, at most
  # `batch_size` at a time, exactly like `find_in_batches(1000)` over the stock
  # `for_local_distribution` relation: accounts with a user signed in within
  # User::ACTIVE_DURATION (inner joins, so accounts without a user are absent),
  # restricted to the given tags. An empty tag list yields nothing, as an empty
  # `where(tag_id: [])` matched nothing.
  def each_local_distribution_batch(tag_ids, batch_size: BATCH_SIZE)
    return enum_for(__method__, tag_ids, batch_size:) unless block_given?

    tag_ids = Array(tag_ids).map(&:to_i)
    return if tag_ids.empty?

    active_since = User::ACTIVE_DURATION.ago.floor(6)
    binds = { active_since:, tag_ids:, limit: batch_size }
    parts = []

    loop do
      batch = Qsql.with do |db|
        Queries::Distribution.variant(*parts).call(db.unprepared, **binds)
      end
      break if batch.empty?

      yield batch
      break if batch.size < batch_size

      parts = [:after]
      binds[:after_id] = batch.last.id
    end
  end

  # -------------------------------------------------------------- helpers

  def existing_row(account_id:, tag_id:)
    Qsql.with { |db| Queries::ByAccountAndTag.call(db.unprepared, account_id:, tag_id:) }
  end

  def find_conflict_winner!(account, tag)
    if tag.persisted?
      row = Qsql.with do |db|
        parts = db.pg.transaction_status == PG::PQTRANS_INTRANS ? [:lock] : []
        Queries::ByAccountAndTag.variant(*parts).call(db.unprepared, account_id: account.id, tag_id: tag.id)
      end
    end
    build(row, account:, tag:) || raise(Mastodon::Persistence::RecordNotFound.new("Couldn't find TagFollow with the requested account and tag", 'TagFollow'))
  end

  def reassign(db, id, from_id, account_id)
    # A duplicate must roll back its own statement, not poison the caller's
    # transaction. Outside a transaction PostgreSQL already does that for us.
    update = ->(writer, *) { Queries::ReassignById.call(writer.unprepared, id:, from_id:, account_id:, now: Time.current.floor(6)) }
    if db.pg.transaction_status == PG::PQTRANS_IDLE
      update.call(db)
    else
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true, &update)
    end
  rescue PG::ForeignKeyViolation => e
    raise Mastodon::Persistence::InvalidForeignKey, e.message
  end

  def each_account_id_batch(account_id)
    Qsql.with do |db|
      db = db.unprepared
      parts = []
      binds = { account_id:, limit: BATCH_SIZE }
      loop do
        ids = Queries::AccountBatchIds.variant(*parts).call(db, **binds)
        break if ids.empty?

        yield db, ids
        break if ids.size < BATCH_SIZE

        parts = [:after]
        binds[:after_id] = ids.last
      end
    end
  end

  def cursor_present?(value)
    # HTTP strong parameters only pass scalars. Ignore container bounds from
    # direct callers after choosing the pagination branch.
    value.present? && !value.is_a?(Array) && !value.is_a?(Hash)
  end

  def build(row, account: nil, tag: nil)
    return if row.nil?

    tag ||= Tag.instantiate(row.tag_attributes) if row.respond_to?(:tag_attributes)
    TagFollow.new(id: row.id, account_id: row.account_id, tag_id: row.tag_id,
                  created_at: row.created_at, updated_at: row.updated_at, account:, tag:)
  end

  # RateLimiter#record! raises Mastodon::RateLimitExceededError before it
  # increments when the account is already at the limit, so no compensation is
  # registered in that case; the insert has already run and is rolled back by
  # the raise, which is the stock after_create ordering.
  def record_follows_rate_limit!(account, transaction)
    return unless account.local?

    limiter = RateLimiter.new(account, family: :follows)
    limiter.record!
    transaction.after_rollback { limiter.rollback! }
    nil
  end
end
