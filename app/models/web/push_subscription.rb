# frozen_string_literal: true

# == Schema Information
#
# Table name: web_push_subscriptions
#
#  id              :bigint(8)        not null, primary key
#  data            :json
#  endpoint        :string           not null
#  key_auth        :string           not null
#  key_p256dh      :string           not null
#  standard        :boolean          default(FALSE), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  access_token_id :bigint(8)        not null
#  user_id         :bigint(8)        not null
#
class Web::PushSubscription
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  class JsonValueType < ActiveModel::Type::Value
    def cast(value)
      return value unless value.is_a?(String)

      JSON.parse(value)
    rescue JSON::ParserError
      value
    end
  end

  attribute :id, I
  attribute :data, JsonValueType.new
  attribute :endpoint, S
  attribute :key_auth, S
  attribute :key_p256dh, S
  attribute :standard, B, default: false
  attribute :created_at, T
  attribute :updated_at, T
  attribute :access_token_id, I
  attribute :user_id, I

  validates :endpoint, presence: true, url: true
  validates :key_p256dh, presence: true
  validates :key_auth, presence: true
  validates_with WebPushKeyValidator

  class << self
    def table_name = 'web_push_subscriptions'
    def primary_key = 'id'
    def column_names = %w(id data endpoint key_auth key_p256dh standard created_at updated_at access_token_id user_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, data: row.data, endpoint: row.endpoint, key_auth: row.key_auth,
        key_p256dh: row.key_p256dh, standard: row.standard,
        created_at: row.created_at, updated_at: row.updated_at,
        access_token_id: row.access_token_id, user_id: row.user_id
      )
    end

    def for_user(user_id)
      rows = read { |db| WebPushSubscriptionQueries::ForUser.call(db, user_id:) }
      rows.map { |row| from_row(row) }
    end

    def for_token(token_id)
      rows = read { |db| WebPushSubscriptionQueries::ForToken.call(db, token_id:) }
      rows.map { |row| from_row(row) }
    end

    def delete_for_tokens(token_ids)
      return 0 if token_ids.empty?

      write { |db| WebPushSubscriptionQueries::DeleteForTokens.call(db, token_ids:) }
    end

    def find(id)
      find_by(id:) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Web::PushSubscription with 'id'=#{id.inspect}")
    end

    def find_for_user!(user_id, id)
      cast = cast_id(id)
      row = read { |db| WebPushSubscriptionQueries::FindOwnedById.call(db, user_id:, id: cast) } if cast
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Web::PushSubscription with 'id'=#{id.inspect}"
    end

    def find_by(id:)
      return unless (cast = cast_id(id))

      row = read { |db| WebPushSubscriptionQueries::Find.call(db, id: cast) }
      from_row(row) if row
    end

    def count
      read { |db| WebPushSubscriptionQueries::Count.call(db) }
    end

    def create(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end

    def find_by_token_for(purpose, token)
      return nil unless purpose.to_s == 'unsubscribe'

      payload = verifier.verified(token.to_s)
      return nil unless payload.is_a?(Hash) && payload['purpose'] == 'unsubscribe'

      find_by(id: payload['id'])
    end

    def unsubscribe_for(application_id, resource_owner)
      return 0 unless (id = cast_id(application_id))

      write do |db|
        WebPushSubscriptionQueries::DeleteForApplication.call(db, application_id: id, owner_id: resource_owner.id)
      end
    end

    def verifier
      Rails.application.message_verifier(:web_push_subscription_unsubscribe)
    end
  end

  def user=(value)
    @user = value
    self.user_id = value&.id
  end

  def access_token=(value)
    @access_token = value
    self.access_token_id = value&.id
  end

  def user
    return @user if defined?(@user) && @user
    return nil if user_id.nil?

    @user = User.find_by(id: user_id)
  end

  def access_token
    return @access_token if defined?(@access_token) && @access_token
    return nil if access_token_id.nil?

    @access_token = Doorkeeper::AccessToken.find_by(id: access_token_id)
  end

  def session_activation
    SessionActivation.for_push_subscription(id)
  end

  def locale
    user&.locale
  end

  def associated_access_token
    access_token&.token
  end

  def standard? = !!standard

  def generate_token_for(purpose, expires_in: nil)
    raise ArgumentError, 'unsupported token purpose' unless purpose.to_s == 'unsubscribe'

    self.class.verifier.generate({ 'id' => id, 'purpose' => 'unsubscribe' }, expires_in: expires_in || Web::PushNotificationWorker::TTL)
  end

  def pushable?(notification)
    policy_allows_notification?(notification) && alert_enabled_for_notification_type?(notification)
  end

  def save(validate: true)
    persist_built_associations
    return false if validate && !valid?

    @new_record ? insert_record : update_record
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
    save!
    true
  end

  def destroy
    if persisted?
      self.class.write { |db| WebPushSubscriptionQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| WebPushSubscriptionQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Web::PushSubscription with 'id'=#{id.inspect}" unless row

    assign_row(row)
    mark_persisted
    self
  end

  private

  def persist_built_associations
    if defined?(@user) && @user
      @user.save! if @user.respond_to?(:new_record?) && @user.new_record?
      self.user_id ||= @user.id
    end
    return unless defined?(@access_token) && @access_token

    @access_token.save! if @access_token.respond_to?(:new_record?) && @access_token.new_record?
    self.access_token_id ||= @access_token.id
  end

  def alert_enabled_for_notification_type?(notification)
    truthy?(data_payload.dig('alerts', notification.type.to_s))
  end

  def policy_allows_notification?(notification)
    case data_payload['policy']
    when nil, 'all'
      true
    when 'none'
      false
    when 'followed'
      notification.account.following?(notification.from_account)
    when 'follower'
      notification.from_account.following?(notification.account)
    else
      false
    end
  end

  def data_payload
    (data || {}).with_indifferent_access
  end

  def truthy?(val)
    !!ActiveModel::Type::Boolean.new.cast(val)
  end

  def json_value(value)
    value.nil? ? nil : JSON.generate(value)
  end

  def assign_row(row)
    self.id = row.id
    self.data = row.data
    self.endpoint = row.endpoint
    self.key_auth = row.key_auth
    self.key_p256dh = row.key_p256dh
    self.standard = row.standard
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.access_token_id = row.access_token_id
    self.user_id = row.user_id
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      WebPushSubscriptionQueries::Insert.call(
        db, data: json_value(data), endpoint: endpoint, key_auth: key_auth,
            key_p256dh: key_p256dh, standard: standard?, created_at: created_at,
            updated_at: updated_at, access_token_id: access_token_id, user_id: user_id
      )
    end
    assign_row(row)
    mark_persisted
    self
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      WebPushSubscriptionQueries::Update.call(
        db, id: id, data: json_value(data), endpoint: endpoint, key_auth: key_auth,
            key_p256dh: key_p256dh, standard: standard?, access_token_id: access_token_id,
            user_id: user_id, updated_at: updated_at
      )
    end
    assign_row(row) if row
    self
  end
end
