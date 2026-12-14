# frozen_string_literal: true

# == Schema Information
#
# Table name: fasp_backfill_requests
#
#  id               :bigint(8)        not null, primary key
#  category         :string           not null
#  cursor           :string
#  fulfilled        :boolean          default(FALSE), not null
#  max_count        :integer          default(100), not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  fasp_provider_id :bigint(8)        not null
#
module Fasp
  # Replacement for the retired Fasp::BackfillRequest ActiveRecord model.
  # Reads and writes are named statements in FaspBackfillRequestQueries.
  class BackfillRequest
    include ActiveModel::Model
    include ActiveModel::Attributes

    ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
    ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

    PG_ERRORS = {
      PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
      PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
      PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
      PG::CheckViolation => Mastodon::Persistence::CheckViolation,
      PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
      PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
      PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
      PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
      PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
      PG::QueryCanceled => Mastodon::Persistence::QueryCanceled,
    }.freeze

    attribute :id, :integer, limit: 8
    attribute :fasp_provider_id, :integer, limit: 8
    attribute :category, :string
    attribute :cursor, :string
    attribute :fulfilled, :boolean, default: false
    attribute :max_count, :integer, default: 100
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    attr_writer :fasp_provider

    validates :category, presence: true, inclusion: Fasp::DATA_CATEGORIES
    validates :max_count, presence: true, numericality: { only_integer: true }

    def initialize(attributes = nil)
      @new_record = true
      @destroyed = false
      super(attributes || {})
    end

    class << self
      def i18n_scope = :activerecord

      def model_name
        @model_name ||= ActiveModel::Name.new(self, nil, 'Fasp::BackfillRequest')
      end

      def where(attributes = {})
        Collection.new.tap { |c| c.apply_where(attributes) }
      end

      def find(id)
        cast = cast_id(id)
        row = cast && ID_RANGE.cover?(cast) ? read { |db| FaspBackfillRequestQueries::Find.call(db, id: cast) } : nil
        return from_row(row) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::BackfillRequest with 'id'=#{id.inspect}"
      end

      def find_by(attributes = nil, **keywords)
        attrs = (attributes || {}).merge(keywords).symbolize_keys
        return find(attrs[:id]) if attrs.key?(:id)

        where(attrs).first
      end

      def create(attributes = nil)
        record = new(attributes)
        record.save
        record
      end

      def create!(attributes = nil)
        record = new(attributes)
        record.save!
        record
      end

      def delete_for_provider(provider_id)
        write { |db| FaspBackfillRequestQueries::DeleteForProvider.call(db, fasp_provider_id: provider_id) }
      end

      def count
        read { |db| FaspBackfillRequestQueries::Count.call(db) }
      end

      def from_row(row)
        record = new(
          id: row.id,
          fasp_provider_id: row.fasp_provider_id,
          category: row.category,
          cursor: row.cursor,
          fulfilled: row.fulfilled,
          max_count: row.max_count,
          created_at: row.created_at,
          updated_at: row.updated_at
        )
        record.send(:mark_persisted)
        record
      end

      def cast_id(value)
        ID_TYPE.cast(value)
      rescue ActiveModel::RangeError
        nil
      end

      def read(&block)
        translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
      end

      def write(&block)
        translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
      end

      def transaction(&block)
        translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
      end

      def translate_errors
        yield
      rescue PG::Error => e
        target = PG_ERRORS.find { |pg_class, _| pg_class === e }&.last
        raise unless target

        raise target, "#{e.class}: #{e.message}"
      end
    end

    class Collection
      include Enumerable

      def initialize
        @provider_id = nil
      end

      def apply_where(attributes)
        attrs = attributes.to_h.symbolize_keys
        if attrs.key?(:fasp_provider_id)
          @provider_id = attrs[:fasp_provider_id]
        elsif attrs[:fasp_provider].respond_to?(:id)
          @provider_id = attrs[:fasp_provider].id
        end
        self
      end

      def new(attributes = nil)
        attrs = (attributes || {}).to_h.symbolize_keys
        attrs[:fasp_provider_id] ||= @provider_id
        Fasp::BackfillRequest.new(attrs)
      end

      def create!(attributes = nil)
        record = new(attributes)
        record.save!
        record
      end

      def find(id)
        cast = Fasp::BackfillRequest.cast_id(id)
        row = if cast && ID_RANGE.cover?(cast)
                Fasp::BackfillRequest.read do |db|
                  FaspBackfillRequestQueries::FindOwned.call(db, id: cast, fasp_provider_id: @provider_id)
                end
              end
        return Fasp::BackfillRequest.from_row(row) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::BackfillRequest with 'id'=#{id.inspect}"
      end
    end

    def fasp_provider
      return @fasp_provider if defined?(@fasp_provider) && @fasp_provider
      return nil if fasp_provider_id.nil?

      @fasp_provider = Fasp::Provider.find_by(id: fasp_provider_id)
    end

    def fasp_provider=(value)
      @fasp_provider = value
      self.fasp_provider_id = value&.id
    end

    def persisted?
      !(@new_record || @destroyed)
    end

    def new_record?
      @new_record
    end

    def destroyed?
      @destroyed
    end

    def save
      @fasp_provider.save! if @fasp_provider&.new_record?
      self.fasp_provider_id ||= @fasp_provider&.id
      return false unless valid?

      now = Time.current.floor(6)
      self.created_at ||= now
      self.updated_at ||= now
      row = self.class.transaction do |db, transaction|
        inserted = FaspBackfillRequestQueries::Insert.call(
          db,
          fasp_provider_id: fasp_provider_id,
          category: category,
          cursor: cursor,
          fulfilled: !!fulfilled,
          max_count: max_count,
          created_at: created_at&.floor(6),
          updated_at: updated_at&.floor(6)
        )
        transaction.after_commit { Fasp::BackfillWorker.perform_async(inserted.id) }
        inserted
      end
      assign_row(row)
      @new_record = false
      @destroyed = false
      true
    end

    def save!
      raise Mastodon::Persistence::RecordInvalid, self unless save

      true
    end

    def update(attributes = {})
      assign_attributes(attributes)
      save
    end

    def update!(attributes = {})
      assign_attributes(attributes)
      self.updated_at = Time.current.floor(6)
      row = self.class.transaction do |db|
        FaspBackfillRequestQueries::Update.call(
          db,
          id: id,
          category: category,
          cursor: cursor,
          fulfilled: !!fulfilled,
          max_count: max_count,
          updated_at: updated_at&.floor(6)
        )
      end
      assign_row(row)
      true
    end

    def next_objects
      @next_objects ||= base_objects
    end

    def next_uris
      next_objects.map { |o| ActivityPub::TagManager.instance.uri_for(o) }
    end

    def more_objects_available?
      return false if next_objects.empty?

      before_id = next_objects.last.id
      if category == 'account'
        !Account.read { |db| FaspBackfillQueries::AccountExistsBefore.call(db, before_id: before_id) }.nil?
      else
        !Status.read { |db| FaspBackfillQueries::ContentExistsBefore.call(db, before_id: before_id) }.nil?
      end
    end

    def advance!
      if more_objects_available?
        update!(cursor: next_objects.last.id)
      else
        update!(fulfilled: true)
      end
    end

    private

    def base_objects
      before_id = cursor.present? ? (Integer(cursor.to_s, 10) rescue 0) : nil
      if category == 'account'
        query = FaspBackfillQueries::AccountObjects
        binds = { limit: max_count }
        if before_id
          query = query.variant(:before)
          binds[:before_id] = before_id
        end
        rows = Account.read { |db| query.call(db, **binds) }
        rows.map { |row| Account.instantiate(row.account_attributes) }
      else
        query = FaspBackfillQueries::ContentObjects
        binds = { limit: max_count }
        if before_id
          query = query.variant(:before)
          binds[:before_id] = before_id
        end
        rows = Status.read { |db| query.call(db, **binds) }
        rows.map { |row| Status.instantiate(row.to_h.stringify_keys) }
      end
    end

    def assign_row(row)
      self.id = row.id
      self.fasp_provider_id = row.fasp_provider_id
      self.category = row.category
      self.cursor = row.cursor
      self.fulfilled = row.fulfilled
      self.max_count = row.max_count
      self.created_at = row.created_at
      self.updated_at = row.updated_at
    end

    def mark_persisted
      @new_record = false
      @destroyed = false
    end
  end
end
