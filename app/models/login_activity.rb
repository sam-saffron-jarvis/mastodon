# frozen_string_literal: true

class LoginActivity
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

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
    def delete_all = each.sum(&:delete_all)
  end

  class Collection
    include Enumerable

    attr_accessor :conditions

    def initialize(rows = [], conditions = {}, query_backed: false)
      @rows = rows
      @conditions = conditions
      @query_backed = query_backed
    end

    def each(&b) = to_a.each(&b)
    def to_a = @rows
    def empty? = @rows.empty?
    def first(*) = @rows.first(*)
    def last(*) = @rows.last(*)
    def size = @rows.size
    alias length size
    def count(*args, &block)
      return @rows.count(*args, &block) if args.any? || block

      @query_backed ? LoginActivity.count(@conditions) : @rows.size
    end
    def any?(*a, &b) = @rows.any?(*a, &b)
    def find_each(&b) = @rows.each(&b)
    def find_in_batches(batch_size: 1000)
      @rows.each_slice(batch_size.to_i) { |batch| yield batch }
    end
    def in_batches(of: 1000, &block)
      return BatchEnumerator.new(self, of.to_i) unless block

      @rows.each_slice(of.to_i) { |slice| yield Collection.new(slice) }
      self
    end
    def find(id)
      cast = Integer(id.to_s, 10)
      @rows.find { |r| r.id == cast } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find LoginActivity with 'id'=#{id.inspect}")
    rescue ArgumentError, TypeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find LoginActivity with 'id'=#{id.inspect}"
    end
    def find_by(conditions) = where(conditions).first
    def find_by!(conditions) = find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find LoginActivity")
    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      conditions = conditions.symbolize_keys
      if @query_backed && !@conditions.keys.intersect?(conditions.keys)
        return LoginActivity.where(@conditions.merge(conditions))
      end

      filtered = @rows.select { |r| conditions.all? { |k, v| r.public_send(k) == v } }
      Collection.new(filtered, @conditions.merge(conditions))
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
    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end
    def ids = @rows.map(&:id)
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def destroy_all
      ids = self.ids
      return 0 if ids.empty?

      LoginActivity.write { |db| LoginActivityQueries::DeleteByIds.call(db, ids: ids) }
      @rows = []
      ids.size
    end
    alias delete_all destroy_all
    def create(attributes = {})
      LoginActivity.create(@conditions.merge(attributes))
    end
    def create!(attributes = {})
      LoginActivity.create!(@conditions.merge(attributes))
    end
    def ==(other) = @rows == (other.respond_to?(:to_a) ? other.to_a : other)
  end

  class << self
    def table_name = 'login_activities'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'LoginActivity')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def authentication_methods = METHODS.index_by(&:itself)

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
      row = read { |db| LoginActivityQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find LoginActivity with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      where(attrs).first
    end

    def where(conditions = nil)
      conditions = (conditions || {}).symbolize_keys
      rows = query_with_filters(LoginActivityQueries::Collection, conditions)
      Collection.new(rows.map { |row| instantiate(row.attributes) }, conditions, query_backed: true)
    end

    def count(conditions = {})
      query_with_filters(LoginActivityQueries::Count, conditions.symbolize_keys)
    end

    def query_with_filters(query, conditions)
      parts = []
      binds = {}
      conditions.each do |key, value|
        case key
        when :user_id
          if value.nil?
            parts << :user_id_null
          else
            parts << :user_id
            binds[:user_id] = value.to_i
          end
        when :id
          if value.nil?
            parts << :id_null
          else
            parts << :id
            binds[:id] = value.to_i
          end
        when :success
          parts << :success
          binds[:success] = value
        when :authentication_method
          parts << :authentication_method
          binds[:authentication_method] = value
        when :provider
          parts << :provider
          binds[:provider] = value
        when :created_at
          if value.is_a?(Range)
            if value.begin
              parts << :created_at_after
              binds[:after_cutoff] = value.begin
            end
            if value.end
              parts << :created_at_before
              binds[:before_cutoff] = value.end
            end
          else
            raise NotImplementedError, 'LoginActivity created_at equality is not supported'
          end
        else
          raise NotImplementedError, "unsupported LoginActivity filter #{key}"
        end
      end
      read { |db| query.variant(*parts).call(db, **binds) }
    end
    private :query_with_filters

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

    def delete_for_user(user_id)
      write { |db| LoginActivityQueries::DeleteByUser.call(db, user_id: user_id) }
    end
  end

  validates :authentication_method, inclusion: { in: METHODS }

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
  def read_attribute_for_serialization(name)
    public_send(name)
  end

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
  def changed? = true

  def save(**options)
    persist_assigned_association(:user, :user_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    self.created_at ||= Time.current.floor(6)
    self.user_agent ||= ''
    binds = attributes.symbolize_keys
    row = self.class.write do |db|
      id.present? ? LoginActivityQueries::InsertWithId.call(db, **binds) : LoginActivityQueries::Insert.call(db, **binds.except(:id))
    end
    self.id = row.id
    self.created_at = row.created_at
    @new_record = false
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def reload
    row = self.class.read { |db| LoginActivityQueries::Find.call(db, id: id.to_i) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find LoginActivity with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def update(attrs = {})
    assign_attributes(attrs)
    save
  end

  def update!(attrs = {})
    assign_attributes(attrs)
    save!
  end

  def user
    assigned_association(:user) || User.find_by(id: user_id)
  end
  def user=(record)
    remember_association(:user, record)
    self.user_id = record&.id
  end
  def destroy
    self.class.write { |db| LoginActivityQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  def destroy_all
    self.class.where(user_id: user_id).to_a.each(&:destroy)
  end
end
