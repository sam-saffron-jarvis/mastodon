# frozen_string_literal: true

# Replacement for the retired ScheduledStatus ActiveRecord model. It owns the
# same constants, validations, cursor/ID casting, media binding and dependent
# unlink behavior, but every scheduled_statuses read and write is a named
# statement. `REST::ScheduledStatusSerializer` renders `Status` unchanged.
module NativeScheduledStatus
  Queries = NativeScheduledStatusQueries

  TOTAL_LIMIT = 300
  DAILY_LIMIT = 25
  MINIMUM_OFFSET = 5.minutes
  BATCH_SIZE = 1_000

  # The bigint primary key type. `serialize` is the path the retired model's
  # Arel predicates and find statement used: non-numeric strings become NULL
  # and values outside int8 raise ActiveModel::RangeError.
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  # The type the model had for `scheduled_at`: user input is converted to the
  # configured zone and serializers keep the stock precision.
  SCHEDULED_AT_TYPE = if defined?(ActiveRecord::AttributeMethods::TimeZoneConversion::TimeZoneConverter)
                        ActiveRecord::AttributeMethods::TimeZoneConversion::TimeZoneConverter.new(
                          ActiveRecord::Type::DateTime.new
                        )
                      else
                        ActiveModel::Type::DateTime.new
                      end

  class JsonParamType < ActiveModel::Type::Value
    def cast(value)
      return value if value.nil? || value.is_a?(Hash) || value.is_a?(Array)
      return JSON.parse(value) if value.is_a?(String)

      value
    rescue JSON::ParserError
      nil
    end
  end

  # The model's jsonb type cast user input through JSON, so the in-memory
  # params hash has string keys in assignment order before any reload.
  PARAMS_TYPE = defined?(ActiveRecord::Type::Json) ? ActiveRecord::Type::Json.new : JsonParamType.new

  # The readers REST::ScheduledStatusSerializer needs. `media_attachments` is
  # lazy with no explicit order, like the retired has_many association.
  class Status
    extend ActiveModel::Naming

    attr_reader :id, :account_id, :params, :scheduled_at

    def initialize(id:, account_id:, params:, scheduled_at:, media_attachments: nil)
      @id = id
      @account_id = account_id
      @params = params
      @scheduled_at = scheduled_at
      @media_attachments = media_attachments
    end

    def read_attribute_for_serialization(name)
      public_send(name)
    end

    def media_attachments
      @media_attachments ||= MediaAttachment.where(scheduled_status_id: id).to_a
    end

    def persisted?
      !id.nil?
    end

    def with(scheduled_at: @scheduled_at)
      Status.new(id: id, account_id: account_id, params: params, scheduled_at: scheduled_at,
                 media_attachments: @media_attachments)
    end
  end

  # The retired model's three custom validations, with the same messages and
  # the same order. They run against the caller's transaction so their counts
  # see the same snapshot as the write that follows.
  class Draft
    include ActiveModel::Validations

    attr_reader :account_id, :scheduled_at, :params, :media_attachments

    def initialize(account_id:, scheduled_at:, params:, media_attachments: [])
      @account_id = account_id
      @scheduled_at = scheduled_at
      @params = params
      @media_attachments = media_attachments
    end

    # Keep the ActiveRecord locale so RecordInvalid renders the stock text.
    def self.i18n_scope
      :activerecord
    end

    def validate_with(db)
      errors.add(:scheduled_at, I18n.t('scheduled_statuses.too_soon')) if scheduled_at.present? && scheduled_at <= Time.now.utc + MINIMUM_OFFSET

      errors.add(:base, I18n.t('scheduled_statuses.over_total_limit', count: TOTAL_LIMIT)) if Queries::TotalCount.call(db, account_id: account_id) >= TOTAL_LIMIT

      errors.add(:base, I18n.t('scheduled_statuses.over_daily_limit', count: DAILY_LIMIT)) if Queries::DailyCount.call(db, account_id: account_id, scheduled_at: scheduled_at) >= DAILY_LIMIT

      errors
    end

    def validate!
      raise Mastodon::Persistence::RecordInvalid, self unless errors.empty?
    end

    # Convenience for callers and specs outside a transaction. Inside
    # `Qsql.source.transaction` use `validate_with(db)`: the transaction holds
    # the adapter lock, so it cannot open a nested qsql handle.
    def valid?
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| validate_with(db) }
      errors.empty?
    end
  end

  class << self
    # `current_account.scheduled_statuses.find(params[:id])`: missing and
    # foreign rows raise RecordNotFound, and out-of-range ids do too because
    # the retired find statement rescued the bigint range error.
    def find_owned!(account_id, raw_id)
      row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        Queries::OwnedById.call(db, account_id: account_id, id: id_bind!(raw_id))
      end

      raise Mastodon::Persistence::RecordNotFound, not_found_message(raw_id) unless row

      status(row)
    end

    # `ScheduledStatus.find(scheduled_status_id)` from the publisher.
    def find!(raw_id)
      row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        Queries::ById.call(db, id: id_bind!(raw_id))
      end

      raise Mastodon::Persistence::RecordNotFound, not_found_message(raw_id) unless row

      status(row)
    end

    def page(account_id, limit:, options:)
      max_raw = options[:max_id]
      since_raw = options[:since_id]
      min_raw = options[:min_id]

      if min_raw.present?
        args = { account_id: account_id, limit: limit, min_id: ID_TYPE.serialize(min_raw) }
        parts = [:forward]
        if max_raw.present?
          parts << :before
          args[:max_id] = ID_TYPE.serialize(max_raw)
        end

        rows = page_rows(parts, args)
        rows.reverse.map { |row| status(row) }
      else
        args = { account_id: account_id, limit: limit }
        parts = [:backward]
        if max_raw.present?
          parts << :before
          args[:max_id] = ID_TYPE.serialize(max_raw)
        end
        if since_raw.present?
          parts << :since
          args[:since_id] = ID_TYPE.serialize(since_raw)
        end

        page_rows(parts, args).map { |row| status(row) }
      end
    end

    # `@account.scheduled_statuses.create!(scheduled_status_attributes)`.
    # The insert, the per-attachment foreign-key update and both limit checks
    # share one Rails-owned transaction, exactly like the retired save.
    def create!(account_id:, scheduled_at:, params:, media_attachments: [])
      scheduled_at = SCHEDULED_AT_TYPE.cast(scheduled_at)
      params = PARAMS_TYPE.cast(params)
      media = Array(media_attachments)
      draft = Draft.new(account_id: account_id, scheduled_at: scheduled_at, params: params, media_attachments: media)

      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _transaction|
        insert_draft!(db, draft)
      end
    end

    # The standalone path accepts no media and cannot enlist in a Rails
    # transaction. If the direct transaction fails, let the error propagate.
    def create_standalone!(account_id:, scheduled_at:, params:)
      draft = Draft.new(account_id: account_id, scheduled_at: SCHEDULED_AT_TYPE.cast(scheduled_at), params: PARAMS_TYPE.cast(params))

      HomeTimelineDatabase.with_scheduled_status_creation_writer do |db|
        db.transaction { insert_draft!(db, draft) }
      end
    end

    # `@status.update!(scheduled_status_params)`. Only a changed cast value
    # writes, but the limit checks run for every update, like `valid?` did.
    def update!(status, attributes)
      attributes = attributes.to_h.symbolize_keys
      provided = attributes.key?(:scheduled_at)
      scheduled_at = provided ? SCHEDULED_AT_TYPE.cast(attributes[:scheduled_at]) : status.scheduled_at
      draft = Draft.new(account_id: status.account_id, scheduled_at: scheduled_at, params: status.params)

      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _transaction|
        draft.validate_with(db)
        draft.validate!

        Queries::Update.call(db, id: status.id, scheduled_at: scheduled_at) if provided && scheduled_at != status.scheduled_at

        status.with(scheduled_at: scheduled_at)
      end
    end

    # `@status.destroy!`: unlink media first, then delete, in one transaction.
    def destroy!(status)
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _transaction|
        Queries::NullifyMedia.call(db, id: status.id)
        Queries::Delete.call(db, id: status.id)
      end

      status
    end

    # Publishing claims the schedule once. The foreign key nullifies any
    # attachment links as part of the same delete.
    def take_for_publication!(raw_id)
      id = id_bind!(raw_id)
      row = Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _transaction|
        Queries::Delete.call(db, id: id)
      end
      raise Mastodon::Persistence::RecordNotFound, not_found_message(raw_id) unless row

      status(row)
    end

    # `DeleteAccountService`'s association purge, batched the same way.
    def delete_all_for_account(account_id)
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        last_id = nil
        loop do
          ids = if last_id
                  Queries::PurgeBatchIds.variant(:after).call(db, account_id:, last_id:, limit: BATCH_SIZE)
                else
                  Queries::PurgeBatchIds.call(db, account_id:, limit: BATCH_SIZE)
                end
          break if ids.empty?

          Queries::DeleteBatch.call(db, account_id:, ids:)
          break if ids.size < BATCH_SIZE

          last_id = ids.last
        end
      end
    end

    # `ScheduledStatus.where(scheduled_at: ..due_at).find_each`, yielding
    # [id, scheduled_at] rows in primary-key order.
    def each_due(due_at, &block)
      last_id = nil

      loop do
        rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
          if last_id
            Queries::Due.variant(:after).call(db, due_at: due_at, last_id: last_id, limit: BATCH_SIZE)
          else
            Queries::Due.call(db, due_at: due_at, limit: BATCH_SIZE)
          end
        end

        rows.each(&block)
        break if rows.size < BATCH_SIZE

        last_id = rows.last.id
      end
    end

    # Stock builds and deletes an unpersisted owner for the silent response.
    # Association assignment clears its inverse only in memory, never in SQL.
    def unsaved(account_id:, scheduled_at:, params:, media_attachments: [])
      scheduled_at = SCHEDULED_AT_TYPE.cast(scheduled_at)
      params = PARAMS_TYPE.cast(params)
      media = Array(media_attachments)
      media.each { |attachment| attachment.scheduled_status_id = nil }

      Status.new(id: nil, account_id: account_id, params: params, scheduled_at: scheduled_at,
                 media_attachments: media)
    end

    private

    def insert_draft!(db, draft)
      draft.validate_with(db)
      draft.validate!

      id = Queries::Insert.call(db, account_id: draft.account_id, params: draft.params, scheduled_at: draft.scheduled_at).id
      draft.media_attachments.each { |attachment| attachment.update!(scheduled_status_id: id) }

      Status.new(id: id, account_id: draft.account_id, params: draft.params, scheduled_at: draft.scheduled_at,
                 media_attachments: draft.media_attachments)
    end

    def page_rows(parts, args)
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        Queries::Page.variant(*parts).call(db, **args)
      end
    end

    def status(row)
      Status.new(id: row.id, account_id: row.account_id, params: row.params,
                 scheduled_at: row.scheduled_at&.in_time_zone)
    end

    # Values use the same bind semantics as the retired Arel predicates. The
    # find statement rescued RangeError, so an out-of-range id is not found.
    def id_bind!(raw_id)
      ID_TYPE.serialize(raw_id)
    rescue RangeError
      raise Mastodon::Persistence::RecordNotFound, not_found_message(raw_id)
    end

    def not_found_message(raw_id)
      "Couldn't find ScheduledStatus with 'id'=#{raw_id.inspect}"
    end
  end
end
