# frozen_string_literal: true

class SessionActivation
  include ActiveModel::Model
  include ActiveModel::Attributes

  COLUMN_NAMES = %w(id ip user_agent created_at updated_at access_token_id session_id user_id web_push_subscription_id).freeze

  attribute :id, :integer, limit: 8
  attribute :ip, :string
  attribute :user_agent, :string, default: ''
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :access_token_id, :integer, limit: 8
  attribute :session_id, :string
  attribute :user_id, :integer, limit: 8
  attribute :web_push_subscription_id, :integer, limit: 8

  class << self
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'SessionActivation')
    def ignored_columns = []

    def instantiate(attributes)
      return if attributes.nil?

      new(attributes.to_h.slice(*COLUMN_NAMES))
    end

    def find(id)
      row = read { |db| SessionActivationQueries::Find.call(db, id:) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}"
    end

    def recent_for_user(user_id)
      return [] unless user_id

      read { |db| SessionActivationQueries::RecentForUser.call(db, user_id:) }.map { |row| instantiate(row.attributes) }
    end

    def for_cookie(session_id)
      return if session_id.blank?

      row = read { |db| SessionActivationQueries::FindBySessionId.call(db, session_id:) }
      instantiate(row&.attributes)
    end

    def owned_for_cookie(user_id, session_id)
      return if session_id.blank?

      row = read { |db| SessionActivationQueries::FindOwnedBySessionId.call(db, user_id:, session_id:) }
      instantiate(row&.attributes)
    end

    def owns_cookie?(user_id, session_id)
      return false if session_id.blank?

      !!read { |db| SessionActivationQueries::ExistsOwnedSession.call(db, user_id:, session_id:) }
    end

    def for_push_subscription(subscription_id)
      return unless subscription_id

      row = read { |db| SessionActivationQueries::FindByWebPushSubscriptionId.call(db, web_push_subscription_id: subscription_id) }
      instantiate(row&.attributes)
    end

    def count
      read { |db| SessionActivationQueries::Count.call(db) }
    end

    private

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end
  end

  validates :session_id, :user_id, presence: true

  def persisted? = id.present?

  def ==(other)
    equal?(other) || (other.is_a?(SessionActivation) && persisted? && id == other.id)
  end
  alias eql? ==

  def hash
    persisted? ? [SessionActivation, id].hash : object_id.hash
  end

  def detection
    @detection ||= Browser.new(user_agent)
  end

  def browser = detection.id
  def platform = detection.platform.id

  def access_token
    Doorkeeper::AccessToken.find_by(id: access_token_id) if access_token_id
  end

  def token
    access_token&.token
  end

  def web_push_subscription
    web_push_subscription_id ? Web::PushSubscription.find_by(id: web_push_subscription_id) : nil
  end

  def reload
    assign_attributes(self.class.find(id).attributes)
    @detection = nil
    errors.clear
    self
  end
end
