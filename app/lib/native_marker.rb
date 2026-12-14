# frozen_string_literal: true

# Replacement for the retired Marker ActiveRecord model. It owns the same
# timeline whitelist, last_read_id casting/validation and optimistic
# lock_version contract, but every read and write is a named statement.
module NativeMarker
  TIMELINES = %w(home notifications).freeze
  Queries = NativeMarkerQueries

  # The bigint attribute type the model used. Keeping the same type preserves
  # casting, dirty tracking and range errors, including the cases where Active
  # Record wrote a row even though the cast value did not change.
  LAST_READ_ID = ActiveModel::Type::Integer.new(limit: 8)

  # The readers REST::MarkerSerializer needs, plus the two Active Model hooks
  # that serializers call on an ActiveRecord model they render.
  Marker = Data.define(:id, :last_read_id, :lock_version, :updated_at) do
    extend ActiveModel::Naming

    def read_attribute_for_serialization(name)
      public_send(name)
    end
  end

  # One timeline's permitted last_read_id change.
  class Change
    include ActiveModel::Validations

    attr_reader :last_read_id, :raw_last_read_id

    def initialize(raw_last_read_id)
      @raw_last_read_id = raw_last_read_id
      @last_read_id = LAST_READ_ID.serialize(LAST_READ_ID.cast(raw_last_read_id))
    end

    validates :last_read_id, presence: true

    # Keep the ActiveRecord locale so RecordInvalid renders the stock text
    # ("Validation failed: Last read can't be blank").
    def self.i18n_scope
      :activerecord
    end

    def validate!
      raise Mastodon::Persistence::RecordInvalid, self if invalid?
    end

    # Active Record also updated when only the pre-cast value differed, e.g.
    # assigning "abc" (which casts to 0) to a freshly created default-zero row.
    def changed_from?(stored)
      LAST_READ_ID.changed?(stored, last_read_id, raw_last_read_id)
    end
  end

  class << self
    # Stock accepted scalars in the timeline list and raised TypeError while
    # quoting a nested structure; both shapes are reproduced here. An empty
    # bind list never reached SQL (`where(timeline: [])` is a false relation).
    def index(user, timelines, direct: false)
      binds = timelines.map { |value| timeline_bind(value) }
      return {} if binds.empty?

      read = ->(db) { Queries::Index.call(db, user_id: user.id, timelines: binds) }
      rows = HomeTimelineDatabase.read_status_creation(ApplicationRecord, &read) if direct
      rows ||= Qsql.source.with(connection_owner: ApplicationRecord, &read)

      rows.to_h { |row| [row.timeline, record(row)] }
    end

    def notification_last_read_id(user)
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        Queries::Notification.call(db, user_id: user.id)
      end
    end

    # Returns { timeline => Marker }. Runs inside the Rails-owned transaction
    # (via ApplicationRecord, the retired model's connection owner) so a caller's
    # rollback, a savepoint, and failure of a later timeline cover earlier ones.
    def update(user, attributes)
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _transaction|
        attributes.each_pair.with_object({}) do |(timeline, changes), markers|
          markers[timeline] = write(db, user.id, timeline, changes)
        end
      end
    end

    private

    # Stock ordered the work as: lookup, create the default row when missing,
    # then validate the change on update!. A failed change therefore rolls the
    # row back but still burns markers_id_seq, and the change is validated only
    # after the row exists.
    def write(db, user_id, timeline, changes)
      row = Queries::Owned.call(db, user_id:, timeline:)
      inserted_at = nil
      row, inserted_at = insert_row(db, user_id, timeline) unless row

      unless changes.respond_to?(:each_pair)
        raise ArgumentError, "When assigning attributes, you must pass a hash as an argument, #{changes.class} passed."
      end

      changes = changes.to_h.symbolize_keys
      changes.each_key do |attribute|
        raise ActiveModel::UnknownAttributeError.new(record(row), attribute) unless attribute == :last_read_id
      end
      change = Change.new(changes[:last_read_id]) if changes.key?(:last_read_id)
      change&.validate!

      return update_row(db, row, change) if change&.changed_from?(row.last_read_id)
      return record(row, updated_at: inserted_at) if inserted_at

      record(row)
    end

    # create_or_find_by runs the INSERT in its own savepoint and, on a unique
    # violation inside the transaction, re-reads the winner FOR UPDATE. A
    # rolled-back INSERT keeps its nextval, so the sequence burn matches stock.
    def insert_row(db, user_id, timeline)
      insert_now = Time.current.floor(6)
      row = Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |nested_db, _transaction|
        Queries::Insert.call(nested_db, user_id:, timeline:, now: insert_now)
      end

      [row, insert_now]
    rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
      locked = Queries::LockedOwned.call(db, user_id:, timeline:)
      raise Mastodon::Persistence::RecordNotFound, 'marker row disappeared after a unique violation' unless locked

      [locked, nil]
    end

    def update_row(db, row, change)
      update_now = Time.current.floor(6)
      updated = Queries::Update.call(
        db,
        id: row.id, lock_version: row.lock_version, last_read_id: change.last_read_id, now: update_now
      )
      raise Mastodon::Persistence::StaleObjectError.new(record(row), 'update') unless updated

      Marker.new(id: row.id, last_read_id: change.last_read_id, lock_version: updated.lock_version, updated_at: update_now)
    end

    def record(row, updated_at: row.updated_at)
      updated_at = updated_at.in_time_zone unless updated_at.is_a?(ActiveSupport::TimeWithZone)
      Marker.new(id: row.id, last_read_id: row.last_read_id, lock_version: row.lock_version, updated_at:)
    end

    def timeline_bind(value)
      case value
      when nil, String, Numeric, Symbol then value&.to_s
      when true then 'TRUE'
      when false then 'FALSE'
      else raise TypeError, "can't cast #{value.class.name}"
      end
    end
  end
end
