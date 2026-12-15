# frozen_string_literal: true

class Follow
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id languages notify show_reblogs uri created_at updated_at account_id target_account_id).freeze
  ACTIVE_DURATION = 7.days

  class ArrayType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value if value.is_a?(Array)

      str = value.to_s
      if str.start_with?('{') && str.end_with?('}')
        PG::TextDecoder::Array.new.decode(str)
      else
        str.split(',').map(&:strip).reject(&:empty?)
      end
    rescue StandardError
      []
    end
  end

  attribute :id, :integer, limit: 8
  attribute :languages, ArrayType.new
  attribute :notify, :boolean, default: false
  attribute :show_reblogs, :boolean, default: true
  attribute :uri, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8
  attribute :rate_limit, :boolean, default: false
  attribute :bypass_follow_limit, :boolean, default: false

  attr_accessor :on_native_insert
  attr_reader :standalone_pair_validation, :standalone_pair_read_db

  class Collection
    include Enumerable
    attr_reader :conditions, :parts, :binds

    def initialize(rows = nil, conditions = {}, parts = [], binds = {}, loader = nil, create_with = {})
      @rows = rows
      @conditions = conditions.dup
      @parts = parts.dup
      @binds = binds.dup
      @loader = loader
      @create_with = create_with
    end

    def each(&b) = to_a.each(&b)
    def to_a
      @rows ||= @loader ? @loader.call(self) : []
    end
    alias to_ary to_a
    def empty? = to_a.empty?
    def any?(*a, &b) = to_a.any?(*a, &b)
    def first = to_a.first
    def last = to_a.last
    def size = to_a.size
    alias length size
    def count(*a, &b)
      return to_a.count(*a, &b) if a.any? || b
      @rows = nil if @loader

      to_a.size
    end
    def exists?(conditions = nil)
      return any? if conditions.nil?

      where(conditions).any?
    end
    def find_by(conditions)
      where(conditions).first
    end
    def find_by!(conditions)
      find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Follow')
    end
    def find(id)
      to_a.find { |r| r.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Follow with 'id'=#{id.inspect}")
    end
    def find_each(&b) = to_a.each(&b)
    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end
    def in_batches(of: 1000, &block)
      return enum_for(:in_batches, of:) unless block

      to_a.each_slice(of.to_i) { |batch| yield Collection.new(batch) }
    end
    def pluck(*cols) = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def ids = pluck(:id)
    def to_h(&block) = to_a.to_h(&block)
    def includes(*)
      self
    end
    def preload(*)
      self
    end
    def references(*)
      self
    end
    def recent = reorder(id: :desc)

    def page(number)
      return Kaminari.paginate_array(to_a).page(number) unless @loader

      per_page = Follow.default_per_page
      PagedCollection.new(nil, @conditions, @parts, @binds, @loader, @create_with)
        .limit(per_page).offset(([number.to_i, 1].max - 1) * per_page)
    end

    def reorder(ordering = nil)
      return self if ordering.nil?

      if ordering == :id || ordering == 'id' || (ordering.is_a?(Hash) && ordering.keys.map(&:to_s) == ['id'])
        dir = ordering.is_a?(Hash) ? ordering.values.first.to_s : 'asc'
        dup_collection.tap do |scope|
          scope.parts.reject! { |part| %i(latest ascending).include?(part) }
          scope.parts << (dir == 'desc' ? :latest : :ascending)
        end
      else
        self
      end
    end
    def order(ordering)
      reorder(ordering)
    end
    def limit(value)
      dup_collection.tap { |c| c.send(:parts) << :limit; c.send(:binds)[:limit] = value.to_i }
    end
    def offset(value)
      dup_collection.tap { |c| c.send(:parts) << :offset; c.send(:binds)[:offset] = value.to_i }
    end
    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      c = recent
      if max_id.present?
        c.send(:parts) << :id_lt
        c.send(:binds)[:max_id] = max_id.to_i
      end
      if since_id.present?
        c.send(:parts) << :id_gt
        c.send(:binds)[:since_id] = since_id.to_i
      end
      c.limit(limit)
    end
    def joins(*)
      raise NotImplementedError, 'Follow joins require an explicit query'
    end
    def merge(*)
      raise NotImplementedError, 'Follow merge requires an explicit query'
    end
    def or(other)
      Collection.new(to_a + (other.respond_to?(:to_a) ? other.to_a : [])).uniq_by_id
    end
    def uniq_by_id
      Collection.new(to_a.uniq(&:id))
    end
    def where(conditions = nil, *args)
      if (conditions.respond_to?(:to_sql) || conditions.is_a?(String))
        sql = conditions.respond_to?(:to_sql) ? conditions.to_sql : conditions
        if sql.to_s.include?("DATE_PART('year'") && sql.to_s.include?('created_at')
          return dup_collection.tap do |c|
            c.send(:parts) << :created_year
            c.send(:binds)[:year] = args.first.to_i
          end
        end
        raise NotImplementedError, 'unsupported Follow SQL condition'
      end
      return self if conditions.nil?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end
    def not(conditions)
      dup_collection.tap do |scope|
        conditions.each do |key, value|
          unless %i(account_id target_account_id).include?(key.to_sym)
            raise NotImplementedError, "unsupported negated Follow filter #{key}"
          end

          ids = Array(value).filter_map { |id| Account.cast_id(id) }
          next if ids.empty?

          if @loader
            part = :"except_#{key}s"
            scope.parts << part
            scope.binds[part] = (Array(scope.binds[part]) + ids).uniq
          else
            filtered = scope.to_a.reject { |follow| ids.include?(follow.public_send(key)) }
            scope.instance_variable_set(:@rows, filtered)
          end
        end
      end
    end

    def create_with(attrs)
      dup_collection.tap { |c| c.instance_variable_set(:@create_with, attrs) }
    end
    def find_or_create_by(conditions, &block)
      existing = find_by(conditions)
      return existing if existing

      record = build_record(conditions)
      yield record if block
      record.save
      record
    end
    def find_or_create_by!(conditions, &block)
      existing = find_by(conditions)
      return existing if existing

      record = build_record(conditions)
      yield record if block
      record.save!
      record
    end
    def build(attrs = {})
      Follow.new(normalize_attributes(@create_with.merge(attrs).merge(@conditions)))
    end
    def create(attrs = {}, &block)
      record = build(attrs)
      yield record if block
      record.save
      record
    end
    def create!(attrs = {}, &block)
      record = build(attrs)
      yield record if block
      record.save!
      record
    end
    def destroy_all
      to_a.each(&:destroy)
      0
    end
    def delete_all
      to_a.each(&:destroy)
      0
    end
    def select(*)
      self
    end
    def unscoped = self
    def current_scope = nil

    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    protected

    attr_reader :loader

    def dup_collection
      self.class.new(@loader ? nil : @rows, @conditions, @parts, @binds, @loader, @create_with)
    end

    private

    def build_record(conditions)
      build(conditions)
    end

    def normalize_attributes(attrs)
      attrs.transform_keys(&:to_sym).each_with_object({}) do |(k, v), out|
        if %i(account target_account).include?(k)
          out[:"#{k}_id"] = v.respond_to?(:id) ? v.id : v
        else
          out[k] = v
        end
      end
    end

    def apply_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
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
        when :account_id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :account_ids
            binds[:account_ids] = value.map(&:to_i)
          else
            parts << :account_id
            binds[:account_id] = value.to_i
          end
        when :target_account_id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :target_account_ids
            binds[:target_account_ids] = value.map(&:to_i)
          else
            parts << :target_account_id
            binds[:target_account_id] = value.to_i
          end
        when :account
          if value.nil?
            parts << :id_null
          else
            parts << :account_id
            binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :target_account
          if value.nil?
            parts << :id_null
          else
            parts << :target_account_id
            binds[:target_account_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :uri
          parts << :uri
          binds[:uri] = value
        when :notify
          parts << :notify
          binds[:notify] = ActiveModel::Type::Boolean.new.cast(value)
        when :show_reblogs
          raise NotImplementedError unless value == false

          parts << :show_reblogs_false
        else
          raise NotImplementedError, "unsupported Follow filter #{key}"
        end
      end
      @rows = nil
    end
  end

  class PagedCollection < Collection
    include Kaminari::PageScopeMethods

    def default_per_page = Follow.default_per_page
    def max_per_page = Kaminari.config.max_per_page
    def max_pages = Kaminari.config.max_pages
    def limit_value = binds[:limit]
    def offset_value = binds[:offset]

    def total_count
      filters = parts.uniq - %i(latest ascending limit offset)
      Follow.read { |db| FollowQueries::CountCollection.variant(*filters).call(db, **binds.except(:limit, :offset)) }
    end
  end

  class << self
    def table_name = 'follows'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Follow')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false

    def reflect_on_association(name)
      case name.to_sym
      when :account
        User::AssociationReflection.new(name: :account, macro: :belongs_to, options: { class_name: 'Account', active_record: self, required: true, optional: false })
      when :target_account
        User::AssociationReflection.new(name: :target_account, macro: :belongs_to, options: { class_name: 'Account', active_record: self, required: true, optional: false })
      end
    end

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

    def transaction(&block)
      Qsql.source.transaction(connection_owner: ApplicationRecord, &block)
    end

    def find(id)
      cast = Account.cast_id(id)
      row = cast && read { |db| FollowQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Follow with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      return find(attributes) unless attributes.is_a?(Hash)

      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1 && attrs.key?(:id)
        return nil if attrs[:id].nil?

        return find(attrs[:id])
      end
      where(attrs).first
    rescue Mastodon::Persistence::RecordNotFound
      nil
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Follow')
    end

    def recent
      where.reorder(id: :desc)
    end

    def where(conditions = nil)
      normalized = (conditions || {}).transform_keys(&:to_sym)
      base = Collection.new(nil, normalized, [], {}, method(:load_collection))
      base = base.where(conditions) if conditions && !conditions.empty?
      base
    end

    def exists?(conditions = {})
      where(conditions).exists?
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

    def normalize_condition_keys(attributes)
      return attributes unless attributes.is_a?(Hash)

      attributes.transform_keys(&:to_sym).each_with_object({}) do |(k, v), out|
        if %i(account target_account).include?(k)
          out[:"#{k}_id"] = v.respond_to?(:id) ? v.id : v
        else
          out[k] = v
        end
      end
    end

    def load_collection(collection)
      parts = collection.send(:parts).uniq
      binds = collection.send(:binds)
      rows = if parts.empty?
               read { |db| FollowQueries::Collection.call(db) }
             else
               read { |db| FollowQueries::Collection.variant(*parts).call(db, **binds) }
             end
      rows.map { |row| instantiate(row.attributes) }
    end
  end

  validates :account, presence: { message: :required }
  validates :target_account, presence: { message: :required }
  validates :languages, language: true
  validate :validate_uniqueness
  validates_with FollowLimitValidator, on: :create, unless: :bypass_follow_limit?

  def valid?(context = nil)
    super(context || (new_record? ? :create : :update))
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    super()
    assign_attributes(Follow.normalize_condition_keys(attributes)) if attributes
    @original_attributes = current_attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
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
  alias changes_to_save changes

  def changes_applied
    @original_attributes = current_attributes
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
  def previously_new_record? = @previously_new_record || false

  def show_reblogs? = !!self[:show_reblogs]
  def notify? = !!self[:notify]
  def rate_limit? = !!self[:rate_limit]
  def bypass_follow_limit? = !!self[:bypass_follow_limit]

  def validate_uniqueness
    return if account_id.blank? || target_account_id.blank?

    binds = { account_id: account_id, target_account_id: target_account_id }
    query = FollowQueries::ExistsPair
    if persisted?
      binds[:id] = id
      query = query.variant(:except_id)
    end
    duplicate = if standalone_pair_read_db
                  query.call(standalone_pair_read_db, **binds)
                else
                  self.class.read { |db| query.call(db, **binds) }
                end
    errors.add(:account_id, :taken) if duplicate
  end

  def validate_follow_limit
    return if bypass_follow_limit?

    limit = account&.following&.count
    return if limit.nil? || limit < FollowLimitValidator::LIMIT

    errors.add(:base, :too_many_follows)
  rescue StandardError
    nil
  end

  def valid_for_standalone_write?(typed_pair: false, pair_read_db: nil)
    previous = @standalone_pair_validation
    previous_db = @standalone_pair_read_db
    @standalone_pair_validation = typed_pair ? :typed : :stock
    @standalone_pair_read_db = pair_read_db
    set_uri
    valid?
  ensure
    @standalone_pair_validation = previous
    @standalone_pair_read_db = previous_db
  end

  def set_uri
    self.uri = ActivityPub::TagManager.instance.generate_uri_for(self) if uri.nil?
  end

  def local? = false

  def account
    loaded = @preloaded[:account]
    return loaded.target if loaded&.loaded?

    Account.find_by(id: account_id)
  end

  def target_account
    loaded = @preloaded[:target_account]
    return loaded.target if loaded&.loaded?

    Account.find_by(id: target_account_id)
  end

  def account=(value)
    remember_association(:account, value)
    association(:account).target = value
    self.account_id = value&.id
  end

  def target_account=(value)
    remember_association(:target_account, value)
    association(:target_account).target = value
    self.target_account_id = value&.id
  end

  def association(name)
    @preloaded[name.to_sym] ||= Account::PreloadedAssociation.new(name)
  end

  def save(**options)
    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:target_account, :target_account_id)
    set_uri if new_record? && uri.nil?
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.notify = false if notify.nil?
      self.show_reblogs = true if show_reblogs.nil?
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes_for_db
      row = self.class.write do |db|
        id.present? ? FollowQueries::InsertWithId.call(db, **binds) : FollowQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
      @previously_new_record = true
      run_after_create
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| FollowQueries::UpdateAll.call(db, **attributes_for_db.except(:created_at).merge(id: id, updated_at: updated_at)) }
      self.updated_at = row&.updated_at || updated_at
      @previously_new_record = false
      invalidate_caches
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

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save
  end

  def touch(*names)
    now = Time.now.utc
    attrs = {}
    names.each { |n| attrs[n] = now if has_attribute?(n) }
    attrs[:updated_at] = now
    update!(attrs)
  end

  def reload
    row = self.class.read { |db| FollowQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Follow with 'id'=#{id.inspect}" unless row

    @assigned_associations = nil
    @previously_new_record = false
    init_from_row(row.attributes.to_h.stringify_keys)
  end

  def complete_standalone_insert!
    @previously_new_record = true
    invalidate_caches
  end

  def delete
    self.class.write { |db| FollowQueries::Delete.call(db, id: id) } if persisted?
    @destroyed = true
    self
  end

  def destroy
    return false if @destroyed

    AccountPin.where(target_account_id: target_account_id, account_id: account_id).delete_all if defined?(AccountPin) && AccountPin.respond_to?(:where)
    self.class.write { |db| FollowQueries::Delete.call(db, id: id) }
    @destroyed = true
    decrement_counters
    invalidate_caches
    true
  end
  alias destroy! destroy

  def destroy_with_native_delete!
    destroy!
  end

  def revoke_request!
    FollowRequests.create!(account: account, target_account: target_account, show_reblogs: show_reblogs, notify: notify, languages: languages, uri: uri)
    destroy!
  end

  private

  def attributes_for_db
    {
      id: id,
      languages: languages,
      notify: notify.nil? ? false : notify,
      show_reblogs: show_reblogs.nil? ? true : show_reblogs,
      uri: uri,
      created_at: created_at&.floor(6),
      updated_at: updated_at&.floor(6),
      account_id: account_id,
      target_account_id: target_account_id,
    }
  end

  def run_after_create
    if rate_limit? && account&.local?
      begin
        RateLimiter.new(account, family: :follows).record!
        @rate_limit_recorded = true
      rescue StandardError
        nil
      end
    end
    account&.increment_count!(:following_count)
    target_account&.increment_count!(:followers_count)
    invalidate_caches
  end

  def decrement_counters
    account&.decrement_count!(:following_count)
    target_account&.decrement_count!(:followers_count)
  rescue StandardError => e
    Rails.logger.warn("follow counter decrement failed: #{e.class}: #{e.message}")
  end

  def invalidate_caches
    Rails.cache.delete(['relationships', account_id, target_account_id])
    Rails.cache.delete(['relationships', target_account_id, account_id])
    Rails.cache.delete("follow_recommendations/#{account_id}")
    if account && target_account && !(account.local? && target_account.local?)
      Rails.cache.delete("followers_hash:#{target_account_id}:#{account.synchronization_uri_prefix}")
    end
  rescue StandardError
    nil
  end
end
