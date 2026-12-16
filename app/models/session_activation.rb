# frozen_string_literal: true

class SessionActivation
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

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

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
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

    def active?(id)
      return nil if id.blank?

      !!read { |db| SessionActivationQueries::ExistsSession.call(db, session_id: id) }
    end

    def count
      read { |db| SessionActivationQueries::Count.call(db) }
    end
  end

  validates :session_id, presence: true
  validates :user_id, presence: true

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @assigned_associations = nil
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    @original_attributes = current_attributes
    self
  end
  private :init_from_row

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end
  def current_attributes = COLUMN_NAMES.index_with { |n| self[n] }
  def attributes = current_attributes
  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def has_changes_to_save? = changed?

  def detection
    @detection ||= Browser.new(user_agent)
  end

  def browser = detection.id
  def platform = detection.platform.id

  def user
    assigned_association(:user) || User.find_by(id: user_id)
  end

  def user=(record)
    remember_association(:user, record)
    self.user_id = record&.id
  end

  def access_token
    assigned = assigned_association(:access_token)
    return assigned if assigned && assigned.id == access_token_id

    Doorkeeper::AccessToken.find_by(id: access_token_id) if access_token_id
  end

  def access_token=(record)
    remember_association(:access_token, record)
    self.access_token_id = record&.id
  end

  def token
    access_token&.token
  end

  def web_push_subscription
    web_push_subscription_id ? Web::PushSubscription.find_by(id: web_push_subscription_id) : nil
  end

  def web_push_subscription=(record)
    self.web_push_subscription_id = record&.id
  end

  def record_activity!
    persist_activity
  end

  def record_observed_ip!(ip)
    persist_activity(ip:, replace_ip: true)
  end

  def replace_push_subscription!(endpoint:, key_auth:, key_p256dh:, standard:, data:)
    subscription, activity_time = Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
      session = SessionActivationQueries::LockForPushReplacement.call(db, id:, user_id:)
      raise Mastodon::Persistence::RecordNotFound unless session&.access_token_id

      # Lock the session before the subscription's foreign key can lock the
      # access token. Session revocation takes those locks in the same order.
      created = Web::PushSubscription.create!(user_id:, access_token_id: session.access_token_id, endpoint:, key_auth:, key_p256dh:, standard:, data:)
      result = SessionActivationQueries::SetPushSubscription.call(db, id:, user_id:, access_token_id: session.access_token_id, subscription_id: created.id, attached_at: Time.current.floor(6))
      raise Mastodon::Persistence::RecordNotFound unless result

      if session.web_push_subscription_id
        SessionActivationQueries::DestroyOwnedSubscription.call(db, subscription_id: session.web_push_subscription_id, user_id:)
      end
      [created, result.updated_at]
    end

    self.web_push_subscription_id = subscription.id
    self.updated_at = activity_time
    @original_attributes.merge!(current_attributes.slice('web_push_subscription_id', 'updated_at'))
    subscription
  end

  def assign_access_token
    return if access_token_id.present?

    self.access_token = BrowserSessions.issue_token!(user_id)
  end

  def reload
    row = self.class.read { |db| SessionActivationQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    errors.clear
    self
  end

  def save(**options)
    persist_assigned_association(:user, :user_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    self.user_agent ||= ''
    if @new_record
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        original_id = id
        generated_token = access_token_id.nil?
        transaction.after_rollback do
          self.id = original_id
          self.access_token = nil if generated_token
          @new_record = true
        end

        self.session_id ||= SecureRandom.hex
        assign_access_token
        self.created_at ||= Time.current.floor(6)
        self.updated_at ||= Time.current.floor(6)
        binds = attributes.symbolize_keys
        row = Mastodon::Persistence.with_pg_errors do
          id.present? ? SessionActivationQueries::InsertWithId.call(db, **binds) : SessionActivationQueries::Insert.call(db, **binds.except(:id))
        end
        self.id = row.id
        self.created_at = row.created_at
        self.updated_at = row.updated_at
        @new_record = false
      end
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| SessionActivationQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at).merge(id: id, updated_at: updated_at)) }
      self.updated_at = row&.updated_at || updated_at
    end
    @original_attributes = current_attributes
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attrs = {})
    assign_attributes(attrs)
    save
  end

  def update!(attrs = {})
    assign_attributes(attrs)
    save!
  end

  def destroy
    BrowserSessions.revoke_owned(user_id, id) if persisted?
    @destroyed = true
    self
  end
  alias destroy! destroy

  private

  def persist_activity(ip: nil, replace_ip: false)
    row = self.class.write do |db|
      SessionActivationQueries::RecordActivity.call(db, id:, user_id:, ip:, replace_ip:, observed_at: Time.current.floor(6))
    end
    return false unless row

    self.ip = row.ip
    self.updated_at = row.updated_at
    @original_attributes.merge!(current_attributes.slice('ip', 'updated_at'))
    true
  end
end
