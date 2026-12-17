# frozen_string_literal: true

class LoginActivity
  include ActiveModel::Model
  include ActiveModel::Attributes

  COLUMN_NAMES = %w(id authentication_method failure_reason ip provider success user_agent created_at user_id).freeze
  METHODS = %w(password otp webauthn sign_in_token omniauth).freeze

  attribute :id, :integer, limit: 8
  attribute :authentication_method, :string
  attribute :failure_reason, :string
  attribute :ip, :string
  attribute :provider, :string
  attribute :success, :boolean
  attribute :user_agent, :string
  attribute :created_at, :datetime
  attribute :user_id, :integer, limit: 8

  class << self
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'LoginActivity')
    def authentication_methods = METHODS.index_by(&:itself)

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      new(attrs.stringify_keys.slice(*COLUMN_NAMES))
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    # Login history is append-only; invalid attempts are returned with their
    # validation errors instead of being persisted.
    def record_attempt(user_id:, authentication_method:, success:, ip:, user_agent:, provider: nil, failure_reason: nil)
      record = new(
        user_id:, authentication_method:, success:, ip:, user_agent:,
        provider:, failure_reason:
      )
      return record unless record.valid?(:create)

      created_at = record.created_at || Time.current.floor(6)
      record.user_agent ||= ''
      row = write do |db|
        LoginActivityQueries::Insert.call(
          db,
          authentication_method: record.authentication_method,
          failure_reason: record.failure_reason,
          ip: record.ip,
          provider: record.provider,
          success: record.success,
          user_agent: record.user_agent,
          created_at:,
          user_id: record.user_id
        )
      end
      record.id = row.id
      record.created_at = row.created_at
      record
    end

    def recent_page_for(user_id, page:, limit: Kaminari.config.default_per_page)
      offset = ([page.to_i, 1].max - 1) * limit
      total, rows = read do |db|
        count = LoginActivityQueries::CountForUser.call(db, user_id:)
        page_rows = offset < count ? LoginActivityQueries::RecentPageForUser.call(db, user_id:, limit:, offset:) : []
        [count, page_rows]
      end
      entries = rows.map { |row| instantiate(row.attributes) }
      Kaminari.paginate_array(entries, total_count: total, limit:, offset:)
    end

    def count
      read { |db| LoginActivityQueries::Count.call(db) }
    end

    def count_for_user(user_id)
      return 0 unless user_id

      read { |db| LoginActivityQueries::CountForUser.call(db, user_id:) }
    end

    def count_for_outcome(user_id, success:)
      return 0 unless user_id

      read { |db| LoginActivityQueries::CountForUserByOutcome.call(db, user_id:, success:) }
    end

    def delete_expired(before:)
      max_id = (2**63) - 1
      loop do
        ids = write do |db|
          batch = LoginActivityQueries::ExpiredBatch.call(db, cutoff: before, max_id:).map(&:id)
          LoginActivityQueries::DeleteByIds.call(db, ids: batch, cutoff: before) if batch.any?
          batch
        end
        break if ids.empty?

        max_id = ids.last - 1
      end
    end
  end

  validates :authentication_method, inclusion: { in: METHODS }
  validates :user_id, presence: true

  def persisted? = id.present?
  def new_record? = !persisted?

  def success? = !!success

  METHODS.each do |name|
    define_method(:"#{name}?") { authentication_method == name }
  end

  def detection
    @detection = Browser.new(user_agent.to_s) if !defined?(@detection) || @detected_user_agent != user_agent
    @detected_user_agent = user_agent
    @detection
  end

  def browser = detection.id
  def platform = detection.platform.id

  def ==(other)
    return true if equal?(other)

    other.is_a?(LoginActivity) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [LoginActivity, id].hash
  end
end
