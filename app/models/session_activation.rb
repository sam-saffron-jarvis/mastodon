# frozen_string_literal: true

class SessionActivation
  extend PlainModelTransaction
  extend Redisable
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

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

  class BatchEnumerator
    include Enumerable

    def initialize(collection, batch_size)
      @collection = collection
      @batch_size = batch_size
    end

    def each
      return enum_for(:each) unless block_given?

      @collection.to_a.each_slice(@batch_size) { |slice| yield Collection.new(slice) }
    end

    def destroy_all = each.sum(&:destroy_all)
    def update_all(attributes) = each.sum { |batch| batch.update_all(attributes) }
  end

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
    def first(*) = @rows.first(*)
    def last(*) = @rows.last(*)
    def size = @rows.size
    alias length size
    def count(*a, &b)
      return @rows.count(*a, &b) if a.any? || b
      return @rows.size if @conditions.empty?

      SessionActivation.where(@conditions).to_a.size
    end
    def find(id)
      cast = Integer(id.to_s, 10)
      @rows.find { |r| r.id == cast } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}")
    rescue ArgumentError, TypeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}"
    end
    def find_by(attributes) = where(attributes).first
    def find_by!(attributes) = find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find SessionActivation')
    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      filtered = @rows.select { |r| conditions.all? { |k, v| r.public_send(k.to_s) == v } }
      Collection.new(filtered, @conditions.merge(conditions.transform_keys(&:to_sym)))
    end
    def order(ordering)
      h = ordering.is_a?(Hash) ? ordering : { ordering => :asc }
      column, direction = h.first
      sorted = @rows.sort_by { |r| r.public_send(column.to_s) || Time.at(0) }
      sorted.reverse! if direction.to_s.downcase == 'desc'
      Collection.new(sorted, @conditions)
    end
    def includes(*) = self
    def limit(value) = Collection.new(@rows.first(value.to_i), @conditions)
    def offset(value) = Collection.new(@rows.drop(value.to_i), @conditions)
    def find_each(&b) = @rows.each(&b)
    def find_in_batches(batch_size: 1000)
      @rows.each_slice(batch_size.to_i) { |batch| yield batch }
    end
    def in_batches(of: 1000, &block)
      return BatchEnumerator.new(self, of.to_i) unless block

      @rows.each_slice(of.to_i) { |slice| yield Collection.new(slice) }
      self
    end
    def ids = @rows.map(&:id)
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def active?(id) = !!id && @rows.any? { |r| r.session_id == id }
    def create(attrs = {}) = SessionActivation.create(@conditions.merge(attrs))
    def create!(attrs = {}) = SessionActivation.create!(@conditions.merge(attrs))
    def activate(attrs = {}) = SessionActivation.activate(**@conditions.merge(attrs))
    def exclusive(id) = SessionActivation.exclusive(id, user_id: @conditions.fetch(:user_id))
    def destroy_all
      SessionActivation.destroy_selected(@rows).tap { @rows = [] }
    end
    def update_all(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      ids = self.ids
      return 0 if ids.empty?
      raise NotImplementedError, "unsupported SessionActivation update_all #{attrs.keys.inspect}" unless attrs.keys == [:ip] && attrs[:ip].nil?

      SessionActivation.write { |db| SessionActivationQueries::UpdateIpNullByIds.call(db, ids: ids) }
      ids.size
    end
    def ==(other) = @rows == (other.respond_to?(:to_a) ? other.to_a : other)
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
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def find(id)
      row = read { |db| SessionActivationQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1
        key, value = attrs.first
        case key
        when :session_id
          return nil if value.blank?

          row = read { |db| SessionActivationQueries::FindBySessionId.call(db, session_id: value) }
          return row && instantiate(row.attributes)
        when :web_push_subscription_id
          return nil if value.nil?

          row = read { |db| SessionActivationQueries::FindByWebPushSubscriptionId.call(db, web_push_subscription_id: value.to_i) }
          return row && instantiate(row.attributes)
        when :id
          return nil if value.nil?

          return find(value)
        end
      end
      where(attrs).first
    rescue Mastodon::Persistence::RecordNotFound
      nil
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find SessionActivation')
    end

    def where(conditions = nil)
      normalized = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      normalized.each do |key, value|
        case key
        when :id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :ids
            binds[:ids] = value.map(&:to_i)
          else
            parts << :id
            binds[:id] = value.to_i
          end
        when :user_id
          parts << :user_id
          binds[:user_id] = value.to_i
        when :session_id
          parts << :session_id
          binds[:session_id] = value.to_s
        when :web_push_subscription_id
          parts << :web_push_subscription_id
          binds[:web_push_subscription_id] = value.to_i
        when :updated_at
          if value.is_a?(Range)
            if value.begin
              parts << :updated_after
              binds[:after_cutoff] = value.begin
            end
            if value.end
              parts << :updated_before
              binds[:before_cutoff] = value.end
            end
          else
            raise NotImplementedError, 'SessionActivation updated_at equality is not supported'
          end
        else
          raise NotImplementedError, "unsupported SessionActivation filter #{key}"
        end
      end
      rows = if parts.empty?
               read { |db| SessionActivationQueries::Collection.call(db) }
             else
               read { |db| SessionActivationQueries::Collection.variant(*parts.uniq).call(db, **binds) }
             end
      Collection.new(rows.map { |row| instantiate(row.attributes) }, normalized)
    end

    def active?(id)
      return nil if id.blank?

      !!read { |db| SessionActivationQueries::ExistsSession.call(db, session_id: id) }
    end

    def activate(**attributes)
      attrs = attributes.transform_keys(&:to_sym)
      user = attrs.delete(:user)
      user_id = attrs[:user_id] || (user.respond_to?(:id) ? user.id : user)
      unless user_id
        row = read { |db| SessionActivationQueries::FindBySessionId.call(db, session_id: attrs[:session_id]) }
        # creation still proceeds only with an explicit owner in this API
        user_id = row&.attributes&.dig('user_id')
      end
      raise ArgumentError, 'user_id required' if user_id.nil?

      create!(attrs.merge(user_id: user_id)).tap { purge_old(user_id) }
    end

    def count
      read { |db| SessionActivationQueries::Count.call(db) }
    end

    def deactivate(id)
      return if id.blank?

      find_by(session_id: id)&.destroy
    end

    def purge_old(user_id = nil)
      limit = Rails.configuration.x.max_session_activations
      rows = if user_id
               read { |db| SessionActivationQueries::Latest.call(db, user_id: user_id, limit: limit, offset: limit) }
             else
               read { |db| SessionActivationQueries::LatestGlobal.call(db, limit: limit, offset: limit) }
             end
      destroy_selected(rows.map { |row| instantiate(row.attributes) })
    end

    def exclusive(session_id, user_id: nil)
      rows = if user_id
               read { |db| SessionActivationQueries::Exclusive.call(db, user_id: user_id, session_id: session_id) }
             else
               read { |db| SessionActivationQueries::ExclusiveAll.call(db, session_id: session_id) }
             end
      destroy_selected(rows.map { |row| instantiate(row.attributes) })
    end

    def destroy_selected(records)
      activations = records.select(&:persisted?)
      return 0 if activations.empty?

      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        rows = SessionActivationQueries::DestroySelected.call(db, ids: activations.map(&:id), user_ids: activations.map(&:user_id))
        token_ids = rows.filter_map do |row|
          if row.web_push_subscription_id
            SessionActivationQueries::DestroyOwnedSubscription.call(db, subscription_id: row.web_push_subscription_id, user_id: row.user_id)
          end
          if row.access_token_id
            SessionActivationQueries::DestroyOwnedToken.call(db, token_id: row.access_token_id, user_id: row.user_id)
          end
        end

        transaction.after_commit do
          payload = { event: :kill }.to_json
          token_ids.each { |token_id| redis.publish("timeline:access_token:#{token_id}", payload) }
        end if token_ids.any?
        rows.size
      end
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
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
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
        row = Account.translate_errors do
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
    self.class.destroy_selected([self])
    @destroyed = true
    self
  end
  alias destroy! destroy
end
