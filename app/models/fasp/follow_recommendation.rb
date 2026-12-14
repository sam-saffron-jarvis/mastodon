# frozen_string_literal: true

# == Schema Information
#
# Table name: fasp_follow_recommendations
#
#  id                     :bigint(8)        not null, primary key
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  recommended_account_id :bigint(8)        not null
#  requesting_account_id  :bigint(8)        not null
#
module Fasp
  # Replacement for the retired Fasp::FollowRecommendation ActiveRecord model.
  # Reads and writes are named statements in FaspFollowRecommendationQueries.
  class FollowRecommendation
    include ActiveModel::Model
    include ActiveModel::Attributes

    MAX_AGE = 1.day.freeze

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
    attribute :requesting_account_id, :integer, limit: 8
    attribute :recommended_account_id, :integer, limit: 8
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    attr_writer :requesting_account, :recommended_account

    validates :requesting_account_id, :recommended_account_id, presence: true

    def initialize(attributes = nil)
      @new_record = true
      @destroyed = false
      super(attributes || {})
    end

    class << self
      def i18n_scope = :activerecord

      def model_name
        @model_name ||= ActiveModel::Name.new(self, nil, 'Fasp::FollowRecommendation')
      end

      def for_account(account)
        account_id = account.respond_to?(:id) ? account.id : account
        Collection.new(account_id)
      end

      def recommended_account_ids(account_id)
        read { |db| FaspFollowRecommendationQueries::RecommendedAccountIds.call(db, account_id: account_id.respond_to?(:id) ? account_id.id : account_id) }
      end

      def outdated
        Collection.new(nil, outdated: true)
      end

      def count
        read { |db| FaspFollowRecommendationQueries::Count.call(db) }
      end

      def find(id)
        cast_id = cast_id_value(id)
        row = cast_id && ID_RANGE.cover?(cast_id) ? read { |db| FaspFollowRecommendationQueries::Find.call(db, id: cast_id) } : nil
        return from_row(row) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::FollowRecommendation with 'id'=#{id.inspect}"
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

      def find_or_create_by(attributes = nil, **keywords)
        attrs = (attributes || {}).merge(keywords).symbolize_keys
        requesting_account = attrs[:requesting_account]
        recommended_account = attrs[:recommended_account]
        requesting_id = attrs[:requesting_account_id] || requesting_account&.id
        recommended_id = attrs[:recommended_account_id] || recommended_account&.id

        row = read do |db|
          FaspFollowRecommendationQueries::FindPair.call(db, requesting_account_id: requesting_id, recommended_account_id: recommended_id)
        end
        return from_row(row) if row

        create!(requesting_account:, recommended_account:)
      end

      def from_row(row)
        record = new(
          id: row.id,
          requesting_account_id: row.requesting_account_id,
          recommended_account_id: row.recommended_account_id,
          created_at: row.created_at,
          updated_at: row.updated_at
        )
        record.send(:mark_persisted)
        record
      end

      def cast_id_value(value)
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

      def initialize(account_id, outdated: false)
        @account_id = account_id
        @outdated = outdated
      end

      def newest_first
        self
      end

      def select(*)
        to_a
      end

      def delete_all
        return 0 unless @outdated

        Fasp::FollowRecommendation.write do |db|
          FaspFollowRecommendationQueries::DeleteOutdated.call(db, cutoff: MAX_AGE.ago)
        end
      end

      def each(&block)
        return to_a.each unless block

        to_a.each(&block)
      end

      def to_a
        @to_a ||= if @outdated
                    []
                  else
                    rows = Fasp::FollowRecommendation.read do |db|
                      FaspFollowRecommendationQueries::ForAccountNewest.call(db, account_id: @account_id)
                    end
                    rows.map { |row| Fasp::FollowRecommendation.from_row(row) }
                  end
      end
      alias to_ary to_a

      def empty? = to_a.empty?
      def size = to_a.size
      alias length size
      def count = to_a.size
      def any?(&block) = block ? to_a.any?(&block) : to_a.any?

      def ==(other)
        to_a == (other.respond_to?(:to_a) ? other.to_a : other)
      end
      alias eql? ==

      def hash = to_a.hash
      def inspect = to_a.inspect
    end

    def requesting_account
      return @requesting_account if defined?(@requesting_account) && @requesting_account
      return nil if requesting_account_id.nil?

      @requesting_account = Account.find_by(id: requesting_account_id)
    end

    def requesting_account=(value)
      @requesting_account = value
      self.requesting_account_id = value&.id
    end

    def recommended_account
      return @recommended_account if defined?(@recommended_account) && @recommended_account
      return nil if recommended_account_id.nil?

      @recommended_account = Account.find_by(id: recommended_account_id)
    end

    def recommended_account=(value)
      @recommended_account = value
      self.recommended_account_id = value&.id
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

    def to_param
      id&.to_s
    end

    def save
      @requesting_account.save! if @requesting_account&.new_record?
      @recommended_account.save! if @recommended_account&.new_record?
      self.requesting_account_id ||= @requesting_account&.id
      self.recommended_account_id ||= @recommended_account&.id
      return false unless valid?

      now = Time.current.floor(6)
      self.created_at ||= now
      self.updated_at ||= now
      row = self.class.transaction do |db|
        FaspFollowRecommendationQueries::Insert.call(
          db,
          requesting_account_id: requesting_account_id,
          recommended_account_id: recommended_account_id,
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
        self.class.transaction { |db| FaspFollowRecommendationQueries::Delete.call(db, id: id) }
      end
      @destroyed = true
      @new_record = false
      self
    end

    def destroy!
      destroy
    end

    def reload
      row = self.class.read { |db| FaspFollowRecommendationQueries::Find.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::FollowRecommendation with 'id'=#{id.inspect}" unless row

      assign_row(row)
      @new_record = false
      @destroyed = false
      self
    end

    private

    def assign_row(row)
      self.id = row.id
      self.requesting_account_id = row.requesting_account_id
      self.recommended_account_id = row.recommended_account_id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
    end

    def mark_persisted
      @new_record = false
      @destroyed = false
    end
  end
end
