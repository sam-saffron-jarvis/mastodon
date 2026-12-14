# frozen_string_literal: true

class SessionActivation
  include ActiveModel::Model
  include ActiveModel::Attributes

  DEFAULT_SCOPES = %w(read write follow).freeze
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

  class Collection
    include Enumerable

    attr_reader :conditions

    def initialize(rows, conditions = {})
      @rows = rows
      @conditions = conditions
    end

    def each(&b) = @rows.each(&b)
    def to_a = @rows
    def empty? = @rows.empty?
    def any?(*a, &b) = @rows.any?(*a, &b)
    def first = @rows.first
    def last = @rows.last
    def size = @rows.size
    alias length size
    def count = @rows.size
    def find(id)
      @rows.find { |r| r.id == id.to_i } || raise(ActiveRecord::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}")
    end
    def find_by(attributes) = @rows.find { |r| attributes.all? { |k, v| r.public_send(k.to_s) == v } }
    def find_by!(attributes) = find_by(attributes) || raise(ActiveRecord::RecordNotFound, 'Couldn\'t find SessionActivation')
    def order(*) = self
    def includes(*) = self
    def limit(*) = self
    def offset(*) = self
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def active?(id) = !!id && @rows.any? { |r| r.session_id == id }
    def create(attrs = {}) = SessionActivation.create(@conditions.merge(attrs))
    def create!(attrs = {}) = SessionActivation.create!(@conditions.merge(attrs))
    def activate(attrs = {}) = SessionActivation.activate(**@conditions.merge(attrs))
    def exclusive(id) = SessionActivation.exclusive(id, user_id: @conditions[:user_id])
    def destroy_all
      ids = @rows.map(&:id)
      SessionActivation.write { |db| SessionActivationQueries::DeleteByIds.call(db, ids: ids) } if ids.any?
      @rows = []
      0
    end
  end

  class << self
    def table_name = 'session_activations'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'SessionActivation')
    def column_names = COLUMN_NAMES
    def ignored_columns = []

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: SessionActivation, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: SessionActivation, &block) }
    end

    def find(id)
      row = read { |db| SessionActivationQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise ActiveRecord::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      if attrs.key?(:session_id)
        return nil if attrs[:session_id].blank?

        row = read { |db| SessionActivationQueries::FindBySessionId.call(db, session_id: attrs[:session_id]) }
        return row && instantiate(row.attributes)
      end
      if attrs.key?(:id)
        return nil if attrs[:id].nil?

        return find(attrs[:id])
      end
      where(attrs).first
    rescue ActiveRecord::RecordNotFound
      nil
    end

    def find_by!(attributes)
      find_by(attributes) || raise(ActiveRecord::RecordNotFound, 'Couldn\'t find SessionActivation')
    end

    def where(conditions = nil)
      conditions = (conditions || {}).transform_keys(&:to_sym)
      if conditions.key?(:user_id)
        rows = read { |db| SessionActivationQueries::ByUser.call(db, user_id: conditions[:user_id].to_i) }
        return Collection.new(rows.map { |row| instantiate(row.attributes) }, conditions)
      end
      if conditions.key?(:updated_at) && conditions[:updated_at].is_a?(Range)
        cutoff = conditions[:updated_at].end
        rows = read { |db| SessionActivationQueries::ByUser.call(db, user_id: 0) } # no matching user rows
        return Collection.new(rows.map { |row| instantiate(row.attributes) }, conditions)
      end
      Collection.new([], conditions)
    end

    def active?(id)
      return false if id.blank?

      !!read { |db| SessionActivationQueries::ExistsSession.call(db, session_id: id) }
    end

    def activate(**attributes)
      attrs = attributes.transform_keys(&:to_sym)
      user_id = attrs[:user_id]
      unless user_id
        row = read { |db| SessionActivationQueries::FindBySessionId.call(db, session_id: attrs[:session_id]) }
        # creation still proceeds only with an explicit owner in this API
        user_id = row&.attributes&.dig('user_id')
      end
      raise ArgumentError, 'user_id required' if user_id.nil?

      create!(attrs.merge(user_id: user_id)).tap { purge_old(user_id) }
    end

    def deactivate(id)
      return false if id.blank?

      write { |db| SessionActivationQueries::DeleteBySessionId.call(db, session_id: id) }
    end

    def purge_old(user_id)
      limit = Rails.configuration.x.max_session_activations
      rows = read { |db| SessionActivationQueries::Latest.call(db, user_id: user_id, limit: limit, offset: limit) }
      ids = rows.map { |r| instantiate(r.attributes).id }
      write { |db| SessionActivationQueries::DeleteByIds.call(db, ids: ids) } if ids.any?
    end

    def exclusive(session_id, user_id:)
      scope = where(user_id: user_id)
      doomed = scope.to_a.reject { |s| s.session_id == session_id }
      ids = doomed.map(&:id)
      write { |db| SessionActivationQueries::DeleteByIds.call(db, ids: ids) } if ids.any?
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
  end

  validates :session_id, presence: true
  validates :user_id, presence: true

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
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
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def has_changes_to_save? = changed?

  def detection
    @detection ||= Browser.new(user_agent)
  end

  def browser = detection.id
  def platform = detection.platform.id

  def user
    User.find_by(id: user_id)
  end

  def user=(record)
    self.user_id = record&.id
  end

  def access_token
    access_token_id ? Doorkeeper::AccessToken.find_by(id: access_token_id) : nil
  end

  def access_token=(record)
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

  def assign_access_token
    return if access_token_id.present?

    self.access_token = Doorkeeper::AccessToken.create!(
      application_id: Doorkeeper::Application.find_by(superapp: true)&.id,
      resource_owner_id: user_id,
      scopes: DEFAULT_SCOPES.join(' '),
      expires_in: Doorkeeper.configuration.access_token_expires_in,
      use_refresh_token: Doorkeeper.configuration.refresh_token_enabled?
    )
  end

  def save(**options)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    self.user_agent ||= ''
    if @new_record
      self.session_id ||= SecureRandom.hex
      assign_access_token
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? SessionActivationQueries::InsertWithId.call(db, **binds) : SessionActivationQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| SessionActivationQueries::UpdateAll.call(db, **attributes.symbolize_keys.merge(id: id, updated_at: updated_at)) }
      self.updated_at = row&.updated_at || updated_at
    end
    @original_attributes = current_attributes
    true
  end

  def save!(**options)
    raise ActiveRecord::RecordInvalid, self unless save(**options)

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
    self.class.write { |db| SessionActivationQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy
end
