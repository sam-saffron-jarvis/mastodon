# frozen_string_literal: true

# == Schema Information
#
# Table name: fasp_subscriptions
#
#  id                  :bigint(8)        not null, primary key
#  category            :string           not null
#  max_batch_size      :integer          not null
#  subscription_type   :string           not null
#  threshold_likes     :integer
#  threshold_replies   :integer
#  threshold_shares    :integer
#  threshold_timeframe :integer
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  fasp_provider_id    :bigint(8)        not null
#
module Fasp
  # Replacement for the retired Fasp::Subscription ActiveRecord model. Reads
  # and writes are named statements in FaspSubscriptionQueries.
  class Subscription
    include ActiveModel::Model
    include ActiveModel::Attributes

    TYPES = %w(lifecycle trends).freeze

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
    attribute :subscription_type, :string
    attribute :max_batch_size, :integer
    attribute :threshold_likes, :integer
    attribute :threshold_replies, :integer
    attribute :threshold_shares, :integer
    attribute :threshold_timeframe, :integer
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    attr_writer :fasp_provider

    validates :fasp_provider_id, presence: true
    validates :category, presence: true, inclusion: Fasp::DATA_CATEGORIES
    validates :subscription_type, presence: true, inclusion: TYPES

    def initialize(attributes = nil)
      @new_record = true
      @destroyed = false
      super(attributes || {})
    end

    class << self
      def i18n_scope = :activerecord

      def model_name
        @model_name ||= ActiveModel::Name.new(self, nil, 'Fasp::Subscription')
      end

      def count = read { |db| FaspSubscriptionQueries::Count.call(db) }

      def includes(*)
        Collection.new.tap { |c| c.preload_provider! }
      end

      def where(attributes = {})
        Collection.new.tap { |c| c.apply_where(attributes) }
      end

      def active
        Collection.new.tap(&:active!)
      end

      def category_content
        Collection.new.tap { |c| c.category!('content') }
      end

      def category_account
        Collection.new.tap { |c| c.category!('account') }
      end

      def lifecycle
        Collection.new.tap { |c| c.subscription_type!('lifecycle') }
      end

      def trends
        Collection.new.tap { |c| c.subscription_type!('trends') }
      end

      def find(id)
        cast = cast_id(id)
        row = cast && ID_RANGE.cover?(cast) ? read { |db| FaspSubscriptionQueries::Find.call(db, id: cast) } : nil
        return from_row(row) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Subscription with 'id'=#{id.inspect}"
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
        write { |db| FaspSubscriptionQueries::DeleteForProvider.call(db, fasp_provider_id: provider_id) }
      end

      def from_row(row)
        record = new(
          id: row.id,
          fasp_provider_id: row.fasp_provider_id,
          category: row.category,
          subscription_type: row.subscription_type,
          max_batch_size: row.max_batch_size,
          threshold_likes: row.threshold_likes,
          threshold_replies: row.threshold_replies,
          threshold_shares: row.threshold_shares,
          threshold_timeframe: row.threshold_timeframe,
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
        @category = nil
        @subscription_type = nil
        @active = false
        @preload_provider = false
      end

      def apply_where(attributes)
        attrs = attributes.to_h.symbolize_keys
        if attrs.key?(:fasp_provider_id)
          @provider_id = attrs[:fasp_provider_id]
        elsif attrs[:fasp_provider].respond_to?(:id)
          @provider_id = attrs[:fasp_provider].id
        end
        @category = attrs[:category] if attrs.key?(:category)
        @subscription_type = attrs[:subscription_type] if attrs.key?(:subscription_type)
        self
      end

      def active!
        @active = true
        self
      end

      def active
        @active = true
        self
      end

      def category!(category)
        @category = category
        self
      end

      def category_content
        @category = 'content'
        self
      end

      def category_account
        @category = 'account'
        self
      end

      def subscription_type!(type)
        @subscription_type = type
        self
      end

      def lifecycle
        @subscription_type = 'lifecycle'
        self
      end

      def trends
        @subscription_type = 'trends'
        self
      end

      def includes(*names)
        @preload_provider = true if names.map(&:to_sym).include?(:fasp_provider)
        self
      end

      def preload_provider!
        @preload_provider = true
        self
      end

      def where(attributes = {})
        apply_where(attributes) unless attributes.empty?
        self
      end

      def new(attributes = nil)
        attrs = (attributes || {}).to_h.symbolize_keys
        attrs[:fasp_provider_id] ||= @provider_id
        Fasp::Subscription.new(attrs)
      end

      def create!(attributes = nil)
        record = new(attributes)
        record.save!
        record
      end

      def find(id)
        cast = Fasp::Subscription.cast_id(id)
        row = if cast && ID_RANGE.cover?(cast)
                Fasp::Subscription.read do |db|
                  FaspSubscriptionQueries::FindOwned.call(db, id: cast, fasp_provider_id: @provider_id)
                end
              end
        return Fasp::Subscription.from_row(row) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Subscription with 'id'=#{id.inspect}"
      end

      def each(&block)
        return to_a.each unless block

        to_a.each(&block)
      end

      def to_a
        @loaded ||= begin
          parts = []
          binds = {}
          if @category
            parts << :category
            binds[:category] = @category
          end
          if @subscription_type
            parts << :subscription_type
            binds[:subscription_type] = @subscription_type
          end
          parts << :active if @active
          rows = Fasp::Subscription.read { |db| FaspSubscriptionQueries::Rows.variant(*parts).call(db, **binds) }
          records = rows.map { |row| Fasp::Subscription.from_row(row) }
          if @preload_provider && records.any?
            providers = records.map(&:fasp_provider_id).uniq.filter_map { |id| Fasp::Provider.find_by(id: id) }.index_by(&:id)
            records.each { |record| record.send(:assign_provider, providers[record.fasp_provider_id]) }
          end
          records = records.select { |record| @provider_id.nil? || record.fasp_provider_id == @provider_id } unless @provider_id.nil?
          records
        end
      end
      alias to_ary to_a

      def empty? = to_a.empty?
      def any?(&block) = block ? to_a.any?(&block) : to_a.any?
      def size = to_a.size
      alias length size
      def count = to_a.size

      def ==(other)
        to_a == (other.respond_to?(:to_a) ? other.to_a : other)
      end
      alias eql? ==

      def hash = to_a.hash
      def inspect = to_a.inspect
    end

    def threshold=(threshold)
      self.threshold_timeframe = threshold['timeframe'] || 15
      self.threshold_shares    = threshold['shares'] || 3
      self.threshold_likes     = threshold['likes'] || 3
      self.threshold_replies   = threshold['replies'] || 3
    end

    def timeframe_start
      threshold_timeframe.minutes.ago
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
      row = self.class.transaction do |db|
        FaspSubscriptionQueries::Insert.call(
          db,
          fasp_provider_id: fasp_provider_id,
          category: category,
          subscription_type: subscription_type,
          max_batch_size: max_batch_size,
          threshold_likes: threshold_likes,
          threshold_replies: threshold_replies,
          threshold_shares: threshold_shares,
          threshold_timeframe: threshold_timeframe,
          created_at: created_at&.floor(6),
          updated_at: updated_at&.floor(6)
        )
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

    def destroy
      if persisted?
        self.class.transaction { |db| FaspSubscriptionQueries::Delete.call(db, id: id) }
      end
      @destroyed = true
      @new_record = false
      self
    end

    def destroy!
      destroy
    end

    private

    def assign_provider(value)
      @fasp_provider = value
    end

    def assign_row(row)
      self.id = row.id
      self.fasp_provider_id = row.fasp_provider_id
      self.category = row.category
      self.subscription_type = row.subscription_type
      self.max_batch_size = row.max_batch_size
      self.threshold_likes = row.threshold_likes
      self.threshold_replies = row.threshold_replies
      self.threshold_shares = row.threshold_shares
      self.threshold_timeframe = row.threshold_timeframe
      self.created_at = row.created_at
      self.updated_at = row.updated_at
    end

    def mark_persisted
      @new_record = false
      @destroyed = false
    end
  end
end
