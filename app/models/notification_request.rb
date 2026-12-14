# frozen_string_literal: true

# == Schema Information
#
# Table name: notification_requests
#
#  id                  :bigint(8)        not null, primary key
#  notifications_count :bigint(8)        default(0), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  account_id          :bigint(8)        not null
#  from_account_id     :bigint(8)        not null
#  last_status_id      :bigint(8)
#

class NotificationRequest
  include StatusGraph::Record

  MAX_MEANINGFUL_COUNT = 100

  I = ActiveModel::Type::Integer.new(limit: 8)

  attribute :id, I
  attribute :notifications_count, I, default: 0
  attribute :created_at, StatusGraph::Record::TimeType.new
  attribute :updated_at, StatusGraph::Record::TimeType.new
  attribute :account_id, I
  attribute :from_account_id, I
  attribute :last_status_id, I

  validate :associated_records_present

  class << self
    def table_name = 'notification_requests'
    def primary_key = 'id'
    def column_names = %w(id notifications_count created_at updated_at account_id from_account_id last_status_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil
    def unscoped = all

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| NotificationRequestQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      if attrs.key?(:id)
        return nil if attrs[:id].nil?

        find_by_id(attrs[:id])
      end
      where(attrs).first
    end

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest")
    end

    def find_or_initialize_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      find_by(attrs) || new(attrs)
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end

    def exists?(attributes = nil)
      case attributes
      when Hash, Array
        where(attributes).exists?
      when NilClass
        all.exists?
      else
        cast = cast_id(attributes)
        cast ? !read { |db| NotificationRequestQueries::Exists.call(db, id: cast) }.nil? : false
      end
    end

    def count
      all.count
    end

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def without_suspended
      all.tap { |c| c.without_suspended! }
    end

    def insert_all!(rows)
      now = Time.now.utc
      rows.each do |attrs|
        attrs = attrs.to_h.symbolize_keys
        read do |db|
          NotificationRequestQueries::Insert.call(
            db,
            notifications_count: attrs.fetch(:notifications_count, 0),
            created_at: attrs.fetch(:created_at, now),
            updated_at: attrs.fetch(:updated_at, now),
            account_id: attrs.fetch(:account_id),
            from_account_id: attrs.fetch(:from_account_id),
            last_status_id: attrs[:last_status_id]
          )
        end
      end
      rows
    end

    def from_row(row)
      instantiate(
        id: row.id,
        notifications_count: row.notifications_count,
        created_at: row.created_at,
        updated_at: row.updated_at,
        account_id: row.account_id,
        from_account_id: row.from_account_id,
        last_status_id: row.last_status_id
      )
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @limit = nil
      @offset = 0
      @without_suspended = false
      @order = :desc
      @loaded = nil
      @loaded_ids = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :account, :account_id
          id = resolve_id(value, :account)
          @filters[:account_id] = id
        when :from_account, :from_account_id
          value = resolve_account_value(value)
          if value.is_a?(Array)
            @filters[:from_account_ids] = value
          else
            @filters[:from_account_id] = value
          end
        when :id
          if value.is_a?(Range)
            raise NotImplementedError, 'NotificationRequest id ranges are not supported'
          else
            @filters[:id] = value.is_a?(Array) ? value : value.to_i
          end
        else
          raise ArgumentError, "Unsupported NotificationRequest condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def without_suspended!
      @without_suspended = true
      @loaded = nil
      self
    end

    def without_suspended
      dup.tap(&:without_suspended!)
    end

    def includes(*)
      self
    end

    def limit(value)
      dup.tap { |c| c.instance_variable_set(:@limit, value) }
    end

    def offset(value)
      dup.tap { |c| c.instance_variable_set(:@offset, value) }
    end

    def to_a
      return @loaded if @loaded

      query, parts, binds = query_parts
      binds[:limit] = @limit || 100_000
      binds[:offset] = @offset || 0
      statement = parts.empty? ? query : query.variant(*parts)
      rows = NotificationRequest.read { |db| statement.call(db, **binds) }
      @loaded = rows.map { |row| NotificationRequest.from_row(row) }
    end

    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      scoped = with_bounds(max_id: max_id, since_id: since_id)
      scoped.instance_variable_set(:@order, :desc)
      scoped.instance_variable_set(:@limit, limit)
      scoped
    end

    def paginate_by_min_id(limit, min_id = nil, max_id = nil)
      scoped = with_bounds(max_id: max_id, since_id: min_id)
      scoped.instance_variable_set(:@order, :asc)
      scoped.instance_variable_set(:@limit, limit)
      scoped
    end

    def to_a_paginated_by_id(limit, options = {})
      if options[:min_id].present?
        paginate_by_min_id(limit, options[:min_id], options[:max_id]).to_a.reverse
      else
        paginate_by_max_id(limit, options[:max_id], options[:since_id]).to_a
      end
    end

    def with_bounds(max_id: nil, since_id: nil)
      dup.tap do |c|
        filters = c.instance_variable_get(:@filters).dup
        filters[:max_id] = max_id.to_i if max_id.present?
        filters[:since_id] = since_id.to_i if since_id.present?
        c.instance_variable_set(:@filters, filters)
        c.instance_variable_set(:@loaded, nil)
      end
    end

    def find(id)
      scoped = where(id: id)
      scoped.to_a.first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest with 'id'=#{id.inspect}")
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).to_a.first
    end

    def first(*args)
      list = to_a
      args.empty? ? list.first : list.first(*args)
    end

    def last(*args)
      list = to_a
      args.empty? ? list.last : list.last(*args)
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def map(&block) = to_a.map(&block)
    def reject(&block) = to_a.reject(&block)
    def select(&block) = to_a.select(&block)
    def filter_map(&block) = to_a.filter_map(&block)
    def [](index) = to_a[index]
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    def destroy_all
      to_a.each(&:destroy)
      self
    end

    def delete_all
      parts, binds = delete_parts
      statement = parts.empty? ? NotificationRequestQueries::DeleteWhere : NotificationRequestQueries::DeleteWhere.variant(*parts)
      NotificationRequest.write { |db| statement.call(db, **binds) }
      @loaded = []
      self
    end

    def in_batches(of: 1000)
      return enum_for(:in_batches, of: of) unless block_given?

      yield self
      self
    end

    def delete_all_in_batches
      delete_all
    end

    private

    def resolve_id(value, _name)
      return value.id if value.respond_to?(:id) && !value.is_a?(Class)
      return value.to_i if value.is_a?(String) || value.is_a?(Integer)

      value
    end

    def resolve_account_value(value)
      case value
      when Array
        value.flat_map { |v| Array(resolve_account_value(v)) }
      when String, Integer
        value.to_i
      else
        if value.respond_to?(:pluck)
          value.pluck(:id).map(&:to_i)
        elsif value.respond_to?(:id)
          value.id
        else
          value
        end
      end
    end

    def query_parts
      parts = []
      binds = {}
      if @filters.key?(:account_id)
        parts << :account_id
        binds[:account_id] = @filters[:account_id].to_i
      end
      if @filters.key?(:from_account_id)
        parts << :from_account_id
        binds[:from_account_id] = @filters[:from_account_id].to_i
      end
      if @filters.key?(:from_account_ids)
        parts << :from_account_ids
        binds[:from_account_ids] = @filters[:from_account_ids].map(&:to_i)
      end
      if @filters.key?(:id)
        if @filters[:id].is_a?(Array)
          parts << :ids
          binds[:ids] = @filters[:id].map(&:to_i)
        else
          parts << :id
          binds[:id] = @filters[:id].to_i
        end
      end
      parts << :max_id if @filters.key?(:max_id)
      binds[:max_id] = @filters[:max_id] if @filters.key?(:max_id)
      parts << :since_id if @filters.key?(:since_id)
      binds[:since_id] = @filters[:since_id] if @filters.key?(:since_id)
      parts << :without_suspended if @without_suspended
      query = @order == :asc ? NotificationRequestQueries::RowsAsc : NotificationRequestQueries::RowsDesc
      [query, parts, binds]
    end

    def delete_parts
      parts = []
      binds = {}
      if @filters.key?(:account_id)
        parts << :account_id
        binds[:account_id] = @filters[:account_id].to_i
      end
      if @filters.key?(:from_account_id)
        parts << :from_account_id
        binds[:from_account_id] = @filters[:from_account_id].to_i
      end
      if @filters.key?(:from_account_ids)
        parts << :from_account_ids
        binds[:from_account_ids] = @filters[:from_account_ids].map(&:to_i)
      end
      if @filters.key?(:id)
        if @filters[:id].is_a?(Array)
          parts << :ids
          binds[:ids] = @filters[:id].map(&:to_i)
        else
          parts << :id
          binds[:id] = @filters[:id].to_i
        end
      end
      [parts, binds]
    end

    def dup
      copy = self.class.new(@filters.dup)
      copy.instance_variable_set(:@limit, @limit)
      copy.instance_variable_set(:@offset, @offset)
      copy.instance_variable_set(:@without_suspended, @without_suspended)
      copy.instance_variable_set(:@order, @order)
      copy
    end
  end

  def self.preload_cache_collection(requests)
    cached_statuses_by_id = yield(requests.filter_map(&:last_status)).index_by(&:id)

    requests.each do |request|
      request.last_status = cached_statuses_by_id[request.last_status_id] unless request.last_status_id.nil?
    end
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def from_account=(value)
    @from_account = value
    self.from_account_id = value&.id
  end

  def last_status=(value)
    @last_status = value
    self.last_status_id = value&.id
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def from_account
    return @from_account if defined?(@from_account)

    @from_account = from_account_id && Account.find_by(id: from_account_id)
  end

  def last_status
    return @last_status if defined?(@last_status)

    @last_status = last_status_id && Status.find_by(id: last_status_id)
  end

  def reconsider_existence!
    prepare_notifications_count

    if notifications_count.positive?
      save
    else
      destroy
    end
  end

  def save(validate: true)
    save_associated_records!
    prepare_notifications_count
    return false if validate && !valid?

    @new_record ? insert_record : update_record
    true
  end

  def save!
    save || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def update!(attributes = {})
    attributes.each { |key, value| public_send(:"#{key}=", value) }
    save!
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    self.updated_at = Time.current.floor(6)
    save(validate: false) || raise(Mastodon::Persistence::RecordNotSaved.new('Failed to save the record', self))
    true
  end

  def reload
    row = self.class.read { |db| NotificationRequestQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest with 'id'=#{id.inspect}" unless row

    assign_row(row)
    %i[@account @from_account @last_status].each do |name|
      remove_instance_variable(name) if instance_variable_defined?(name)
    end
    mark_persisted
    self
  end

  def destroy
    return true if destroyed?

    write { |db| NotificationRequestQueries::Delete.call(db, id: id) }
    mark_destroyed
    true
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed.new('Failed to destroy NotificationRequest', self))
  end

  private

  def save_associated_records!
    { account: :account_id, from_account: :from_account_id, last_status: :last_status_id }.each do |name, foreign_key|
      record = instance_variable_get(:"@#{name}")
      next if record.nil? || !record.respond_to?(:new_record?) || !record.new_record?

      record.save!
      public_send(:"#{foreign_key}=", record.id)
    end
  end

  def associated_records_present
    errors.add(:account, :blank) if account_id.nil? && !defined?(@account)
    errors.add(:from_account, :blank) if from_account_id.nil? && !defined?(@from_account)
    errors.add(:last_status, :blank) if last_status_id.nil? && !defined?(@last_status)
  end

  def prepare_notifications_count
    self.notifications_count = Notification.where(
      account: account || account_id,
      from_account: from_account || from_account_id,
      type: [:mention, :quote],
      filtered: true
    ).limit(MAX_MEANINGFUL_COUNT).count
  end

  def insert_record
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    row = write do |db|
        NotificationRequestQueries::Insert.call(
          db,
          notifications_count: notifications_count || 0,
          created_at: created_at,
          updated_at: updated_at,
          account_id: account_id,
          from_account_id: from_account_id,
          last_status_id: last_status_id
        )
    end
    assign_row(row)
    mark_persisted
  end

  def update_record
    now = Time.now.utc
    self.updated_at = now
    row = write do |db|
        NotificationRequestQueries::Update.call(
          db,
          notifications_count: notifications_count || 0,
          last_status_id: last_status_id,
          updated_at: updated_at,
          id: id
        )
    end
    assign_row(row) if row
  end

  def assign_row(row)
    self.id = row.id
    self.notifications_count = row.notifications_count
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.account_id = row.account_id
    self.from_account_id = row.from_account_id
    self.last_status_id = row.last_status_id
  end

  private

  def write(&block)
    self.class.write(&block)
  end
end
