# frozen_string_literal: true

# Replacement for the retired Mute ActiveRecord model. It owns the mute row's
# readers, the Expireable rules and the `after_commit` cache invalidation the
# model performed; every read and write is a named statement.
module NativeMute
  Queries = MuteQueries

  # The retired model's table, for the two places that need an Active Record
  # relation instead of a statement (Account#muting, `tootctl accounts prune`).
  TABLE = Arel::Table.new(:mutes) if defined?(Arel::Table)

  # The bigint attribute type the model used, so id binds and cursor casts keep
  # Active Record's coercion and range errors.
  ID = ActiveModel::Type::Integer.new(limit: 8)

  # One mutes row with the readers the controllers, serializers, services and
  # workers used. `account`/`target_account` keep the belongs_to contract: nil
  # when the row is gone, never a raise.
  class Mute
    include ActiveModel::Validations

    def self.i18n_scope = :activerecord
    def self.model_name = (@model_name ||= ActiveModel::Name.new(self, nil, 'Mute'))

    attr_accessor :id, :account_id, :target_account_id, :hide_notifications
    attr_reader :expires_at, :created_at, :updated_at
    attr_writer :account, :target_account

    def initialize(row = nil, account: nil, target_account: nil)
      if row
        @id = read(row, :id)
        @account_id = read(row, :account_id)
        @target_account_id = read(row, :target_account_id)
        @hide_notifications = read(row, :hide_notifications)
        @expires_at = NativeMute.zone(read(row, :expires_at))
        @created_at = NativeMute.zone(read(row, :created_at))
        @updated_at = NativeMute.zone(read(row, :updated_at))
      end

      @account = account
      @target_account = target_account
    end

    def expires_at=(value)
      @expires_at = NativeMute.zone(value)
    end

    def account
      @account ||= Account.find_by(id: account_id)
    end

    def target_account
      @target_account ||= Account.find_by(id: target_account_id)
    end

    def hide_notifications?
      !!hide_notifications
    end

    def expires?
      !expires_at.nil?
    end

    def expired?
      expires? && expires_at < Time.now.utc
    end

    def destroyed?
      @destroyed
    end

    def destroyed!
      @destroyed = true
      freeze
    end

    private

    def read(row, name)
      row.public_send(name) if row.respond_to?(name)
    end
  end

  # A transaction record, not an Active Record model. Rails deduplicates these
  # by mute row ID, promotes them on savepoint release, and drops them on rollback.
  class CacheInvalidation
    attr_reader :id
    attr_accessor :_new_record_before_last_commit

    def initialize(id, account_id, target_account_id, destroyed:, created:)
      @id = id
      @account_id = account_id
      @target_account_id = target_account_id
      @destroyed = destroyed
      @_new_record_before_last_commit = created
    end

    def self.run_commit_callbacks_on_first_saved_instances_in_transaction
      ApplicationRecord.run_commit_callbacks_on_first_saved_instances_in_transaction
    end

    def self.expire(account_id, target_account_id)
      Rails.cache.delete(['relationships', account_id, target_account_id])
      Rails.cache.delete(['relationships', target_account_id, account_id])
      Rails.cache.delete("exclude_account_ids_for:#{account_id}")
      Rails.cache.delete("follow_recommendations/#{account_id}")
    end

    def eql?(other)
      other.instance_of?(self.class) && id == other.id
    end

    def hash = [self.class, id].hash
    def destroyed? = @destroyed
    def trigger_transactional_callbacks? = true
    def before_committed!(*, **); end
    def rolledback!(**); end

    def committed!(should_run_callbacks: true)
      self.class.expire(@account_id, @target_account_id) if should_run_callbacks
    end
  end
  private_constant :CacheInvalidation

  class << self
    # The retired `Account#mute!`: find the pair, refresh the expiry, insert when
    # missing, then fix `hide_notifications` only when it actually differs.
    def mute!(account, target_account, notifications: nil, duration: 0)
      notifications = true if notifications.nil?
      expires_at = duration.zero? ? nil : duration.to_i.seconds.from_now
      account_id = account.id
      target_account_id = target_account.id
      row = run(Queries::Find, account_id:, target_account_id:)

      if row
        refresh(row, notifications, expires_at)
      else
        insert!(account:, target_account:, hide_notifications: notifications, expires_at:)
      end
    rescue PG::UniqueViolation => e
      raise Mastodon::Persistence::RecordNotUnique, "#{e.class}: #{e.message}"
    end

    # The retired `Account#unmute!`: nil when there is nothing to destroy,
    # otherwise the destroyed row (the service ignores the return value).
    def unmute!(account, target_account)
      account_id = account.id
      target_account_id = target_account.id
      row = run(Queries::Find, account_id:, target_account_id:)
      return nil unless row

      affected = with_cache_invalidation(account_id, target_account_id, id: row.id, destroyed: true) do
        run(Queries::Delete, id: row.id, account_id:, target_account_id:)
      end
      Mute.new(row).destroyed! if affected.positive?
    end

    def with_expired_mute(id)
      id = id.first if id.is_a?(Array) && id.size == 1
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db|
        # An old scheduled job must not delete a renewed mute or a new
        # replacement row. Hold its expiry predicate through service removal.
        row = Queries::ExpiredForUpdate.call(db, id: bigint(id), cutoff: Time.now.utc.floor(6))
        yield Mute.new(row) if row
      end
    end

    def muting?(account_id, other_account)
      target_exists?(account_id, other_account, Queries::Muting, Queries::Any)
    end

    def muting_notifications?(account_id, other_account)
      target_exists?(account_id, other_account, Queries::Notifying, Queries::NotifyingAny)
    end

    def muting_any?(account_id, target_account_ids)
      ids = id_list(target_account_ids)
      return false if ids.empty?

      run(Queries::Any, account_id:, target_account_ids: ids)
    end

    def notifying_any?(account_id, target_account_ids)
      ids = id_list(target_account_ids)
      return false if ids.empty?

      run(Queries::NotifyingAny, account_id:, target_account_ids: ids)
    end

    # Account.muting_map: raw expiry, expired rows included, same hash shape.
    def muting_map(account_id, target_account_ids)
      ids = id_list(target_account_ids)
      return {} if ids.empty?

      run(Queries::MutingMap, account_id:, target_account_ids: ids).to_h do |row|
        [row.target_account_id, { notifications: row.hide_notifications, expires_at: zone(row.expires_at) }]
      end
    end

    def excluded_ids(account_id)
      run(Queries::ExcludedIds, account_id:)
    end

    def crutch_ids(account_id, target_account_ids)
      ids = id_list(target_account_ids)
      return [] if ids.empty?

      run(Queries::CrutchIds, account_id:, target_account_ids: ids)
    end

    # One page of the mutes index, in `mutes.id DESC` order. Cursor values keep
    # Active Record's type cast for max_id/since_id, including range errors.
    def page(account_id, limit, max_id, since_id)
      rows = run(
        Queries::Page,
        account_id:, limit:,
        has_max: max_id.present?, max_id: cursor(max_id, max_id.present?),
        has_since: since_id.present?, since_id: cursor(since_id, since_id.present?)
      )
      rows.map { |row| Mute.new(row) }
    end

    # REST::MutedAccountSerializer's per-row lookup: the value stock returned,
    # which is nil for a missing row and for an expired mute.
    def live_expires_at(account_id, target_account_id)
      expires_at = zone(run(Queries::ExpiresAt, account_id:, target_account_id:))
      expires_at unless expires_at.nil? || expires_at < Time.now.utc
    end

    def find(id)
      # Stock's equality lookup treats a singleton job argument as its scalar ID.
      id = id.first if id.is_a?(Array) && id.size == 1
      row = run(Queries::ById, id: bigint(id))
      Mute.new(row) if row
    end

    def lookup(account_id, target_account_id)
      row = run(Queries::Find, account_id:, target_account_id:)
      Mute.new(row) if row
    end

    def create!(account:, target_account:, hide_notifications: nil, expires_at: nil)
      insert!(account:, target_account:, hide_notifications:, expires_at:)
    end

    # Match the two dependent destroys in their existing Account callback slot.
    # Load incoming rows after deleting outgoing ones, so a self-edge is only
    # destroyed once. Enlist each row alongside the other dependent records.
    def destroy_for_account(account)
      run(Queries::DependentByOwner, account_id: account.id).each { |row| destroy_dependent(row) }
      run(Queries::DependentByTarget, target_account_id: account.id).each { |row| destroy_dependent(row) }
    end

    # DeleteAccountService purges each direction without callbacks.
    def purge_owner(account_id)
      purge_batches(Queries::PurgeOwnerIds, Queries::PurgeOwner, account_id)
    end

    def purge_target(account_id)
      purge_batches(Queries::PurgeTargetIds, Queries::PurgeTarget, account_id)
    end

    # Account::Merging moved each row with `update_attribute`, skipping the rows
    # whose reattribution would break the unique pair.
    def reattribute(attribute, from_account_id, account_id)
      rows =
        if attribute == :account_id
          run(Queries::ByOwner, account_id: from_account_id)
        else
          run(Queries::ByTarget, target_account_id: from_account_id)
        end

      rows.each do |row|
        ApplicationRecord.transaction(requires_new: true) do
          statement, binds =
            if attribute == :account_id
              [Queries::ReattributeAccount, { id: row.id, account_id:, previous_id: from_account_id, now: Time.current.floor(6) }]
            else
              [Queries::ReattributeTarget, { id: row.id, target_account_id: account_id, previous_id: from_account_id, now: Time.current.floor(6) }]
            end
          next if run(statement, **binds).zero?
        end

        if attribute == :account_id
          invalidate(account_id, row.target_account_id)
        else
          invalidate(row.account_id, account_id)
        end
      rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
        next
      end
    end

    def each_muted_by_local(target_account_id, limit: 1000)
      after_id = nil
      loop do
        rows = run(
          Queries::MutedByLocalBatch,
          target_account_id:, limit:,
          has_after: !after_id.nil?, after_id:
        )
        break if rows.empty?

        rows.each { |row| yield Mute.new(row, account: account_from(row, id: row.account_id)) }
        break if rows.size < limit

        after_id = rows.last.id
      end
    end

    def exported_targets(account_id)
      run(Queries::ExportedTargets, account_id:).map do |row|
        [account_from(row), row.hide_notifications]
      end
    end

    # A partial Account for the callers that only need identity and locale; the
    # `user` association still loads on demand, like the belongs_to it replaced.
    def account_from(row, id: row.id)
      Account.instantiate('id' => id, 'username' => row.username, 'domain' => row.domain)
    end

    def zone(value)
      return if value.nil?
      return value if value.is_a?(ActiveSupport::TimeWithZone)

      value.in_time_zone
    end

    private

    def purge_batches(select_ids, delete_batch, account_id)
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        # Like scoped in_batches.delete_all: delete exactly the IDs selected,
        # without opening a transaction across pages or preparing one-off DML.
        db = db.unprepared
        after_id = nil
        loop do
          ids = if after_id
                  select_ids.variant(:after).call(db, account_id:, after_id:)
                else
                  select_ids.call(db, account_id:)
                end
          break if ids.empty?

          delete_batch.call(db, account_id:, ids:)
          break if ids.size < Queries::PURGE_BATCH_SIZE

          after_id = ids.last
        end
      end
    end

    def run(statement, **binds)
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| statement.call(db, **binds) }
    end

    def target_exists?(account_id, target, scalar_query, array_query)
      if target.is_a?(Array)
        ids = id_list(target)
        return false if ids.empty?

        run(array_query, account_id:, target_account_ids: ids)
      else
        id = equality_id(target)
        return false if id.nil?

        run(scalar_query, account_id:, target_account_id: id)
      end
    end

    # A `target_account_ids` list as the stock bigint foreign key read it:
    # `where(target_account_id: values)` bound a record as its ID, ignored nil
    # (a NOT NULL column can never match), and matched nothing for an empty
    # list. Callers do pass live records: the mention filter checks
    # `status.in_reply_to_account`, not only its ID.
    def id_list(values)
      Array.wrap(values).filter_map { |value| equality_id(value) }
    end

    # Like an equality predicate on the stock bigint foreign key, ignore IDs
    # that cannot match. Cursor and worker coercion are separate contracts.
    def equality_id(value)
      value = value.id if value.respond_to?(:id)
      ID.serialize(value) if ID.serializable?(value)
    end

    def bigint(value)
      return value.id if value.is_a?(Account)

      ID.serialize(value)
    end

    def cursor(value, present)
      present ? ID.serialize(value) : nil
    end

    def same_instant?(left, right)
      return right.nil? if left.nil?
      return false if right.nil?

      left.to_time == right.to_time
    end

    def insert!(account:, target_account:, hide_notifications:, expires_at:)
      account_id = account.id
      target_account_id = target_account.id
      hide_notifications = true if hide_notifications.nil?
      row = with_cache_invalidation(account_id, target_account_id) do
        if run(Queries::Muting, account_id:, target_account_id:)
          # Validate before INSERT so a known duplicate never consumes nextval.
          mute = Mute.new(account:, target_account:)
          mute.account_id = account_id
          mute.target_account_id = target_account_id
          mute.hide_notifications = hide_notifications
          mute.expires_at = expires_at
          mute.errors.add(:account_id, :taken, value: account_id)
          raise Mastodon::Persistence::RecordInvalid, mute
        end

        run(Queries::Insert, account_id:, target_account_id:, hide_notifications:, expires_at: zone(expires_at)&.floor(6), now: Time.current.floor(6))
      end
      Mute.new(row).tap { |mute| mute.expires_at = expires_at }
    rescue PG::UniqueViolation => e
      raise Mastodon::Persistence::RecordNotUnique, "#{e.class}: #{e.message}"
    end

    def refresh(row, notifications, expires_at)
      # Stock saves expiry first (even an unchanged save runs after_commit),
      # then saves a changed notification preference in its own transaction.
      pair = { id: row.id, account_id: row.account_id, target_account_id: row.target_account_id }
      expiry_updated = with_cache_invalidation(row.account_id, row.target_account_id, id: row.id) do
        run(Queries::UpdateExpiry, **pair, expires_at: expires_at&.floor(6), now: Time.current.floor(6)) unless same_instant?(row.expires_at, expires_at)
      end
      return if expiry_updated == 0

      if row.hide_notifications != notifications
        notifications_updated = with_cache_invalidation(row.account_id, row.target_account_id, id: row.id) do
          run(Queries::UpdateNotifications, **pair, hide_notifications: notifications, now: Time.current.floor(6))
        end
        return if notifications_updated.zero?
      end

      Mute.new(row).tap do |mute|
        mute.hide_notifications = notifications
        mute.expires_at = expires_at
      end
    end

    def with_cache_invalidation(account_id, target_account_id, id: nil, destroyed: false)
      ApplicationRecord.with_connection do |connection|
        connection.transaction do
          result = yield
          next result if result.is_a?(Integer) && result.zero?

          connection.add_transaction_record(CacheInvalidation.new(id || result.id, account_id, target_account_id, destroyed:, created: id.nil?))
          result
        end
      end
    end

    def destroy_dependent(row)
      with_cache_invalidation(row.account_id, row.target_account_id, id: row.id, destroyed: true) do
        run(Queries::Delete, id: row.id, account_id: row.account_id, target_account_id: row.target_account_id)
      end
    end

    # Keep the existing callback path for reattribution.
    def invalidate(account_id, target_account_id)
      ApplicationRecord.current_transaction.after_commit do
        CacheInvalidation.expire(account_id, target_account_id)
      end
    end
  end
end
