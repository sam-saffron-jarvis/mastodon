# frozen_string_literal: true

module FollowRecommendationMutes
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  INSERT_GRANTS = %w(FollowRecommendationMuteQueries::Insert).freeze
  private_constant :ID_TYPE, :INSERT_GRANTS

  # AccountSuggestions#remove uses non-bang create: a rejected dismissal is
  # not an exception. Keep its validation result without an AR model.
  class Dismissal
    include ActiveModel::Model

    attr_accessor :id, :account_id, :target_account_id

    def persisted? = !id.nil?
    def self.i18n_scope = :activerecord

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'FollowRecommendationMute')
    end

    def read_attribute_for_validation(attribute)
      return if [:account, :target_account].include?(attribute)

      super
    end
  end

  # Enroll alongside AR records, not after all their callbacks. Rails moves
  # this registration to the parent on savepoint release and drops it on
  # rollback. Only an inserted row ever registers a cache deletion.
  class CacheInvalidation
    def initialize(dismissal)
      @dismissal = dismissal
      @account_id = dismissal.account_id
    end

    def trigger_transactional_callbacks? = true
    def before_committed!; end

    def rolledback!(**)
      @dismissal.id = nil
    end

    def committed!(should_run_callbacks: true)
      Rails.cache.delete("follow_recommendations/#{@account_id}") if should_run_callbacks
    end
  end
  private_constant :CacheInvalidation

  module_function

  def dismiss(account_id:, target_account_id:)
    dismissal = Dismissal.new(account_id: ID_TYPE.cast(account_id), target_account_id: ID_TYPE.cast(target_account_id))

    ApplicationRecord.with_connection do |connection|
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, _transaction|
        validate_pair(db, dismissal)
        raise Mastodon::Persistence::Rollback if dismissal.errors.any?

        dismissal.id = insert(db, dismissal)
        connection.add_transaction_record(CacheInvalidation.new(dismissal))
      end
    end

    dismissal
  # A validation hit is a no-op, but a race at INSERT still raises as stock
  # did. In particular do not use ON CONFLICT or reinterpret a failed FK.
  rescue PG::UniqueViolation => e
    raise Mastodon::Persistence::RecordNotUnique, "#{e.class}: #{e.message}"
  rescue PG::ForeignKeyViolation => e
    raise Mastodon::Persistence::InvalidForeignKey, "#{e.class}: #{e.message}"
  rescue PG::TRSerializationFailure => e
    raise Mastodon::Persistence::SerializationFailure, "#{e.class}: #{e.message}"
  rescue PG::TRDeadlockDetected => e
    raise Mastodon::Persistence::Deadlocked, "#{e.class}: #{e.message}"
  end

  def insert(db, dismissal)
    # Rails truncates sub-microsecond precision; PostgreSQL rounds it.
    binds = { account_id: dismissal.account_id, target_account_id: dismissal.target_account_id, now: Time.now.utc.floor(6) }
    query = FollowRecommendationMuteQueries::Insert
    return query.call(db, **binds) unless Mastodon::QsqlRuntime.ar_free?

    # Scope only the existing transaction's connection, and only for the insert.
    Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: INSERT_GRANTS) do |writer|
      query.call(writer, **binds)
    end
  end
  private_class_method :insert

  def validate_pair(db, dismissal)
    account_id = dismissal.account_id if ID_TYPE.serializable?(dismissal.account_id)
    target_account_id = dismissal.target_account_id if ID_TYPE.serializable?(dismissal.target_account_id)
    checks = FollowRecommendationMuteQueries::ValidatePair.call(db, account_id:, target_account_id:)
    dismissal.errors.add(:account, :blank, message: :required) unless checks.account_exists
    dismissal.errors.add(:target_account, :blank, message: :required) unless checks.target_exists
    dismissal.errors.add(:target_account_id, :taken, value: dismissal.target_account_id) if checks.duplicate
  end
  private_class_method :validate_pair
end
