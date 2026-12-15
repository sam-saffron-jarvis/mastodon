# frozen_string_literal: true

# == Schema Information
#
# Table name: notifications
#
#  id              :bigint(8)        not null, primary key
#  activity_type   :string           not null
#  filtered        :boolean          default(FALSE), not null
#  group_key       :string
#  type            :string
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  account_id      :bigint(8)        not null
#  activity_id     :bigint(8)        not null
#  from_account_id :bigint(8)        not null
#

class Notification
  include StatusGraph::Record
  include Notification::Groups
  include Redisable

  LEGACY_TYPE_CLASS_MAP = {
    'Mention' => :mention,
    'Status' => :reblog,
    'Follow' => :follow,
    'FollowRequest' => :follow_request,
    'Favourite' => :favourite,
    'Poll' => :poll,
    'Quote' => :quote,
  }.freeze

  PROPERTIES = {
    mention: { filterable: true, baseline: true }.freeze,
    status: { filterable: false, baseline: true }.freeze,
    reblog: { filterable: true, baseline: true }.freeze,
    follow: { filterable: true, baseline: true }.freeze,
    follow_request: { filterable: true, baseline: true }.freeze,
    favourite: { filterable: true, baseline: true }.freeze,
    poll: { filterable: false, baseline: true }.freeze,
    update: { filterable: false, baseline: true }.freeze,
    severed_relationships: { filterable: false, baseline: false }.freeze,
    moderation_warning: { filterable: false, baseline: false }.freeze,
    annual_report: { filterable: false, baseline: true }.freeze,
    'admin.sign_up': { filterable: false, baseline: false }.freeze,
    'admin.report': { filterable: false, baseline: false }.freeze,
    quote: { filterable: true, baseline: true }.freeze,
    quoted_update: { filterable: false, baseline: true }.freeze,
    added_to_collection: { filterable: true, baseline: false }.freeze,
    collection_update: { filterable: false, baseline: false }.freeze,
  }.freeze

  TYPES = PROPERTIES.keys.freeze

  TARGET_STATUS_INCLUDES_BY_TYPE = {
    status: :status,
    reblog: [status: :reblog],
    mention: [mention: :status],
    quote: [quote: :status],
    poll: [poll: :status],
    update: :status,
    quoted_update: :status,
    'admin.report': [report: :target_account],
  }.freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :account_id, I
  attribute :from_account_id, I
  attribute :activity_id, I
  attribute :activity_type, S
  attribute :filtered, B, default: false
  attribute :group_key, S
  attribute :type, S
  attribute :created_at, T
  attribute :updated_at, T

  validates :type, inclusion: { in: TYPES }

  class PreloadedAssociation
    attr_reader :name

    def initialize(name)
      @name = name
      @loaded = false
      @target = nil
    end

    attr_reader :target

    def target=(value)
      @loaded = true
      @target = value
    end

    def loaded? = @loaded
    def reset
      @loaded = false
      @target = nil
    end
  end

  class << self
    def table_name = 'notifications'
    def primary_key = 'id'
    def column_names = %w(id account_id created_at updated_at filtered from_account_id activity_id activity_type group_key type)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil
    def unscoped = all

    def instantiate(attributes = {})
      record = new(attributes || {}, _from_row: true)
      record.send(:mark_persisted)
      record
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| NotificationQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Notification with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      if attrs.key?(:id) && attrs.size == 1
        cast = cast_id(attrs[:id])
        return nil unless cast

        row = read { |db| NotificationQueries::Find.call(db, id: cast) }
        return row && from_row(row)
      end
      where(attrs).first
    end

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Notification")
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
        cast ? !read { |db| NotificationQueries::ExistsById.call(db, id: cast) }.nil? : false
      end
    end

    def count
      read { |db| NotificationQueries::Count.call(db) }
    end

    def all
      Collection.new
    end

    def first(*args)
      args.empty? ? all.first : all.first(*args)
    end

    def last(*args)
      args.empty? ? all.last : all.last(*args)
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def without_suspended
      all.without_suspended
    end

    def browserable(types: [], exclude_types: [], from_account_id: nil, include_filtered: false)
      all.browserable(types: types, exclude_types: exclude_types, from_account_id: from_account_id, include_filtered: include_filtered)
    end

    def from_row(row)
      instantiate(
        id: row.id,
        account_id: row.account_id,
        from_account_id: row.from_account_id,
        activity_id: row.activity_id,
        activity_type: row.activity_type,
        filtered: row.filtered,
        group_key: row.group_key,
        type: row.type,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
    end

    def preload_cache_collection_target_statuses(notifications, &block)
      notifications.group_by(&:type).each do |type, grouped_notifications|
        if type == :favourite
          favourites = FavouriteRepository.preload_statuses(grouped_notifications.map(&:activity_id))
          grouped_notifications.each { |notification| notification.favourite = favourites[notification.activity_id] }
          next
        end

        grouped_notifications.each do |notification|
          case type
          when :status, :update, :quoted_update, :reblog
            notification.association(:status).target = Status.find_by(id: notification.activity_id)
          when :mention
            notification.association(:mention).target = Mention.find_by(id: notification.activity_id)
          when :poll
            notification.association(:poll).target = Poll.find_by(id: notification.activity_id)
          when :quote
            notification.association(:quote).target = Quote.find_by(id: notification.activity_id)
          end
        end
      end

      unique_target_statuses = notifications.filter_map(&:target_status).uniq(&:id)
      cached_statuses_by_id = yield(unique_target_statuses).index_by(&:id)

      notifications.each do |notification|
        next if notification.target_status.nil?

        cached_status = cached_statuses_by_id[notification.target_status.id]

        case notification.type
        when :status, :update, :quoted_update
          notification.preload_status(cached_status)
        when :reblog
          status = notification.status
          if cached_status && status.respond_to?(:preload_reblog)
            status.preload_reblog(cached_status)
          elsif cached_status && status
            status.reblog = cached_status
          end
        when :favourite
          notification.favourite.status = cached_status if cached_status
        when :mention
          notification.mention.preload_status(cached_status) if cached_status && notification.mention.respond_to?(:preload_status)
        when :poll
          notification.poll.preload_status(cached_status) if cached_status && notification.poll.respond_to?(:preload_status)
        when :quote
          notification.quote.preload_status(cached_status) if cached_status && notification.quote.respond_to?(:preload_status)
        end
      end

      notifications
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @without_suspended = false
      @order = :desc
      @limit = nil
      @offset = 0
      @grouped_types = nil
      @grouped = false
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :account, :account_id
          @filters[:account_id] = resolve_account_id(value)
        when :from_account, :from_account_id
          resolved = resolve_account_value(value)
          if resolved.is_a?(Array)
            @filters[:from_account_ids] = resolved
          else
            @filters[:from_account_id] = resolved
          end
        when :id
          if value.is_a?(Array)
            @filters[:ids] = value.map(&:to_i)
          else
            @filters[:id] = value.to_i
          end
        when :type
          types = Array(value).map(&:to_s)
          if types.empty?
            @filters[:no_types] = true
            @filters.delete(:types)
          else
            @filters[:types] = types
            @filters.delete(:no_types)
          end
        when :filtered
          @filters[:filtered] = !!value
        when :group_key
          @filters[:group_key] = value
        when :activity_type
          @filters[:activity_type] = value.to_s
        when :activity_id
          @filters[:activity_id] = value.to_i
        when :activity
          if value.respond_to?(:id) && value.id
            @filters[:activity_type] = notification_activity_type(value)
            @filters[:activity_id] = value.id
          end
        else
          raise ArgumentError, "Unsupported Notification condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def browserable(types: [], exclude_types: [], from_account_id: nil, include_filtered: false)
      requested_types = if types.empty?
                          TYPES
                        else
                          types.map(&:to_sym) & TYPES
                        end
      requested_types -= exclude_types.map(&:to_sym)

      copy = dup
      copy.apply_where(filtered: false) unless include_filtered || from_account_id.present?
      copy.apply_where(from_account_id: from_account_id) if from_account_id.present?
      copy.apply_where(type: requested_types) unless requested_types.size == TYPES.size
      copy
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
    alias references includes
    alias preload includes

    def order(value)
      copy = dup
      direction = value.is_a?(Hash) ? value[:id] || value['id'] : value
      copy.instance_variable_set(:@order, direction.to_s == 'asc' ? :asc : :desc)
      copy.instance_variable_set(:@loaded, nil)
      copy
    end
    alias reorder order

    def limit(value)
      dup.tap { |c| c.instance_variable_set(:@limit, value) }
    end

    def offset(value)
      dup.tap { |c| c.instance_variable_set(:@offset, value) }
    end

    def by_group_key(group_key)
      if group_key&.start_with?('ungrouped-')
        where(id: group_key.delete_prefix('ungrouped-').to_i)
      else
        where(group_key: group_key)
      end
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

    def paginate_groups(limit, pagination_order, grouped_types: nil)
      raise ArgumentError unless %i(asc desc).include?(pagination_order)

      scoped = dup
      scoped.instance_variable_set(:@order, pagination_order)
      scoped.instance_variable_set(:@grouped_types, grouped_types)
      scoped.instance_variable_set(:@grouped, true)
      scoped.instance_variable_set(:@limit, limit)
      scoped.instance_variable_set(:@offset, 0)
      scoped.instance_variable_set(:@loaded, nil)
      scoped
    end

    def paginate_groups_by_max_id(limit, max_id: nil, since_id: nil, grouped_types: nil)
      with_bounds(max_id: max_id, since_id: since_id)
        .paginate_groups(limit, :desc, grouped_types: grouped_types)
    end

    def paginate_groups_by_min_id(limit, max_id: nil, min_id: nil, grouped_types: nil)
      with_bounds(max_id: max_id, since_id: min_id)
        .paginate_groups(limit, :asc, grouped_types: grouped_types)
    end

    def to_a_grouped_paginated_by_id(limit, options = {})
      if options[:min_id].present?
        paginate_groups_by_min_id(limit, min_id: options[:min_id], max_id: options[:max_id], grouped_types: options[:grouped_types]).to_a.reverse
      else
        paginate_groups_by_max_id(limit, max_id: options[:max_id], since_id: options[:since_id], grouped_types: options[:grouped_types]).to_a
      end
    end

    def with_bounds(max_id: nil, since_id: nil)
      copy = dup
      copy.instance_variable_set(:@max_id, max_id.to_i) if max_id.present?
      copy.instance_variable_set(:@since_id, since_id.to_i) if since_id.present?
      copy.instance_variable_set(:@loaded, nil)
      copy
    end

    def to_a
      return @loaded if @loaded

      query, binds = query_parts
      binds[:limit] = @limit || 100_000
      binds[:offset] = @offset || 0
      rows = Notification.read { |db| query.call(db, **binds) }
      @loaded = rows.map { |row| Notification.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def exists? = !to_a.empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = args.empty? ? to_a.first : to_a.first(*args)
    def second = to_a.second
    def last(*args) = args.empty? ? to_a.last : to_a.last(*args)
    def take(n = 1) = to_a.take(n)
    def take! = first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Notification")
    def find(id)
      where(id: id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Notification with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Notification")
    end

    def find_each(&block) = to_a.each(&block)
    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def in_batches(of: 1000)
      return self unless block_given?

      to_a.each_slice(of) { |slice| yield self.class.new.tap { |c| c.load_rows(slice) } }
      self
    end
    def pluck(*columns)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end
    def map(&block) = to_a.map(&block)
    def reject(&block) = to_a.reject(&block)
    def select(&block) = to_a.select(&block)
    def filter_map(&block) = to_a.filter_map(&block)
    def group_by(&block) = to_a.group_by(&block)
    def index_by(&block) = to_a.index_by(&block)
    def uniq(&block) = block ? to_a.uniq(&block) : to_a.uniq
    def reverse = to_a.reverse
    def [](index) = to_a[index]
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    def load_rows(rows)
      @loaded = rows
      self
    end

    def destroy_all
      to_a.each(&:destroy)
      self
    end

    def delete_all
      parts, binds = delete_parts
      statement = parts.empty? ? NotificationQueries::DeleteWhere : NotificationQueries::DeleteWhere.variant(*parts)
      count = Notification.write { |db| statement.call(db, **binds) }
      @loaded = []
      count
    end

    def delete_all_in_batches
      delete_all
    end

    private

    def notification_activity_type(record)
      case record
      when FavouriteEntry
        FavouriteEntry::ACTIVITY_TYPE
      when FollowRequests::Request
        FollowRequests::ACTIVITY_TYPE
      else
        record.class.name
      end
    end

    def resolve_account_id(value)
      resolved = resolve_account_value(value)
      resolved.is_a?(Array) ? resolved.first : resolved
    end

    def resolve_account_value(value)
      case value
      when Array
        value.flat_map { |v| Array(resolve_account_value(v)) }
      when String, Integer
        value.to_i
      when NilClass
        nil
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
      binds = {
        account_id: @filters[:account_id]&.to_i,
        from_account_id: @filters[:from_account_id]&.to_i,
        from_account_ids: @filters[:from_account_ids] || [],
        id: @filters[:id]&.to_i,
        ids: @filters[:ids] || [],
        filtered: @filters.key?(:filtered) ? @filters[:filtered] : nil,
        types: @filters[:types] || [],
        no_types: @filters[:no_types] == true,
        group_key: @grouped ? nil : @filters[:group_key],
        activity_type: @filters[:activity_type],
        activity_id: @filters[:activity_id]&.to_i,
        max_id: @max_id || @filters[:max_id],
        since_id: @since_id || @filters[:since_id],
        without_suspended: @without_suspended,
      }
      binds[:grouped_types] = Array(@grouped_types) if @grouped
      query = if @grouped
                @order == :asc ? NotificationQueries::GroupsAsc : NotificationQueries::GroupsDesc
              else
                @order == :asc ? NotificationQueries::RowsAsc : NotificationQueries::RowsDesc
              end
      [query, binds]
    end

    def delete_parts
      parts = []
      binds = {}
      if @filters.key?(:account_id) && @filters[:account_id]
        parts << :account_id
        binds[:account_id] = @filters[:account_id].to_i
      end
      if @filters.key?(:from_account_id) && @filters[:from_account_id]
        parts << :from_account_id
        binds[:from_account_id] = @filters[:from_account_id].to_i
      end
      if @filters.key?(:from_account_ids)
        parts << :from_account_ids
        binds[:from_account_ids] = @filters[:from_account_ids].map(&:to_i)
      end
      if @filters.key?(:id)
        parts << :id
        binds[:id] = @filters[:id].to_i
      end
      if @filters.key?(:ids)
        parts << :ids
        binds[:ids] = @filters[:ids].map(&:to_i)
      end
      [parts, binds]
    end

    def dup
      copy = self.class.new(@filters.dup)
      copy.instance_variable_set(:@without_suspended, @without_suspended)
      copy.instance_variable_set(:@order, @order)
      copy.instance_variable_set(:@limit, @limit)
      copy.instance_variable_set(:@offset, @offset)
      copy.instance_variable_set(:@grouped_types, @grouped_types)
      copy.instance_variable_set(:@grouped, @grouped)
      copy.instance_variable_set(:@max_id, @max_id)
      copy.instance_variable_set(:@since_id, @since_id)
      copy
    end
  end

  def initialize(attributes = nil, _from_row: false, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account = attrs.delete('account')
    from_account = attrs.delete('from_account')
    activity = attrs.delete('activity')
    super(attrs)
    self.account = account if account
    self.from_account = from_account if from_account
    self.activity = activity if activity
    set_from_account unless _from_row || !new_record?
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def from_account=(value)
    @from_account = value
    self.from_account_id = value&.id
  end

  def type
    @type_sym ||= begin
      value = @stored_type.presence || LEGACY_TYPE_CLASS_MAP[activity_type]
      value&.to_sym
    end
  end

  def type=(value)
    @stored_type = value.nil? ? nil : value.to_s
    @type_sym = nil
  end

  def stored_type = @stored_type

  def filtered? = !!filtered

  def association(name)
    @preloaded ||= {}
    @preloaded[name.to_sym] ||= PreloadedAssociation.new(name)
  end

  def preload_association(name, target)
    association(name).target = target
  end

  def preload_status(record)
    @preloaded_status = record
    association(:status).target = record
    self
  end

  def account
    return @account if defined?(@account)
    return association(:account).target if association(:account).loaded?

    @account = account_id && Account.find_by(id: account_id)
    association(:account).target = @account
    @account
  end

  def from_account
    return @from_account if defined?(@from_account)
    return association(:from_account).target if association(:from_account).loaded?

    set_from_account if new_record? && from_account_id.nil?
    @from_account = from_account_id && Account.find_by(id: from_account_id)
    association(:from_account).target = @from_account
    @from_account
  end

  def activity
    return @activity_record if defined?(@activity_record)
    return favourite if activity_type == FavouriteEntry::ACTIVITY_TYPE
    if activity_type == FollowRequests::ACTIVITY_TYPE
      return @pending_follow_activity if @pending_follow_activity && @pending_follow_activity.id == activity_id

      @activity_record = FollowRequests.find(activity_id)
      return @activity_record
    end

    return @activity_record = load_account_relationship_severance_event if activity_type == 'AccountRelationshipSeveranceEvent'
    return @activity_record = load_account_warning if activity_type == 'AccountWarning'

    klass = activity_class
    @activity_record = klass && klass.respond_to?(:find_by) ? klass.find_by(id: activity_id) : nil
  end

  def activity=(record)
    @pending_follow_activity = nil
    if record.is_a?(FavouriteEntry)
      @type_sym = nil
      self.activity_type = FavouriteEntry::ACTIVITY_TYPE
      self.activity_id = record.id
      self.favourite = record
      @activity_record = record
    elsif record.is_a?(FollowRequests::Request)
      association(:activity).reset
      @pending_follow_activity = record
      self.activity_type = FollowRequests::ACTIVITY_TYPE
      self.activity_id = record.id
      self.from_account_id = record.account_id
      @activity_record = record
    else
      @activity_record = record
      return if record.nil?

      self.activity_type = activity_discriminator(record)
      self.activity_id = record.respond_to?(:id) ? record.id : nil
    end
  end

  def favourite
    return @favourite if @favourite_id == activity_id && defined?(@favourite)

    @favourite_id = activity_id
    @favourite = FavouriteRepository.fetch_entry(activity_id)
  end

  def favourite=(entry)
    @favourite_id = activity_id
    @favourite = entry
  end

  def reload
    @pending_follow_activity = nil
    row = self.class.read { |db| NotificationQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Notification with 'id'=#{id.inspect}" unless row

    assign_row(row)
    %i[@activity_record @favourite @favourite_id @from_account @page_target_status].each do |name|
      remove_instance_variable(name) if instance_variable_defined?(name)
    end
    @pending_follow_activity = nil
    @preloaded = nil
    mark_persisted
    self
  end

  def target_status
    return @page_target_status if defined?(@page_target_status)

    case type
    when :status, :update, :quoted_update
      status
    when :reblog
      status&.reblog
    when :favourite
      favourite&.status
    when :mention
      mention&.status
    when :quote
      quote&.status
    when :poll
      poll&.status
    end
  end

  def preload_page_target_status(status)
    @page_target_status = status
  end

  def target_collection
    case type
    when :added_to_collection
      collection_item&.collection
    when :collection_update
      collection
    end
  end

  %i(
    mention status follow poll report account_relationship_severance_event
    account_warning generated_annual_report quote collection_item collection
  ).each do |name|
    define_method(name) do
      association(name)
      return association(name).target if association(name).loaded?

      target = send(:"load_#{name}")
      association(name).target = target
      target
    end
  end

  def preload_mention(record) = preload_association(:mention, record)
  def preload_follow(record) = preload_association(:follow, record)
  def preload_poll(record) = preload_association(:poll, record)
  def preload_report(record) = preload_association(:report, record)
  def preload_quote(record) = preload_association(:quote, record)
  def preload_collection(record) = preload_association(:collection, record)
  def preload_collection_item(record) = preload_association(:collection_item, record)
  def preload_account_relationship_severance_event(record) = preload_association(:account_relationship_severance_event, record)
  def preload_account_warning(record) = preload_association(:account_warning, record)
  def preload_generated_annual_report(record) = preload_association(:generated_annual_report, record)

  def status=(record)
    preload_status(record)
  end

  def save(validate: true)
    set_from_account
    save_built_associations!
    return false if validate && !valid?

    @new_record ? insert_record : update_record
    true
  end

  def save!
    save || raise(Mastodon::Persistence::RecordInvalid, self)
    true
  end

  def update!(attributes = {})
    attributes.each { |key, value| public_send(:"#{key}=", value) }
    save! && self
  end

  # A legacy notification has a null type and derives its public type from
  # activity_type. Do not save a stale copy of the other columns or touch it.
  def update_column(name, value)
    raise ArgumentError, "unsupported notification column #{name}" unless name.to_s == 'type'
    raise Mastodon::Persistence::RecordNotSaved, 'Cannot update an unsaved notification' unless persisted?

    row = write { |db| NotificationQueries::UpdateType.call(db, id:, type: value&.to_s) }
    return false unless row

    self.type = row.type
    true
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    self.updated_at = Time.current.floor(6)
    save(validate: false) || raise(Mastodon::Persistence::RecordNotSaved.new('Failed to save the record', self))
    true
  end

  def destroy
    return self unless persisted?

    write do |db|
      NotificationQueries::Delete.call(db, id: id)
      remove_from_notification_request
    end
    mark_destroyed
    self
  rescue PG::Error => e
    self.class.translate_errors { raise e }
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed.new('Failed to destroy Notification', self))
  end

  private

  def save_built_associations!
    if @account && @account.respond_to?(:new_record?) && @account.new_record? && account_id.nil?
      @account.save!
      self.account_id = @account.id
    end
    if @from_account && @from_account.respond_to?(:new_record?) && @from_account.new_record? && from_account_id.nil?
      @from_account.save!
      self.from_account_id = @from_account.id
    end
  end

  def activity_class
    case activity_type
    when 'Status' then Status
    when 'Mention' then Mention
    when 'Follow' then Follow
    when 'Poll' then Poll
    when 'Report' then Report
    when 'Quote' then Quote
    when 'Collection' then Collection
    when 'CollectionItem' then CollectionItem
    when 'Account' then Account
    when 'AccountRelationshipSeveranceEvent' then AccountRelationshipSeveranceEvent
    when 'AccountWarning' then AccountWarning
    when 'GeneratedAnnualReport' then GeneratedAnnualReport
    end
  end

  def activity_discriminator(record)
    case record
    when FavouriteEntry then FavouriteEntry::ACTIVITY_TYPE
    when FollowRequests::Request then FollowRequests::ACTIVITY_TYPE
    else record.class.name
    end
  end

  def load_mention = Mention.find_by(id: activity_id)
  def load_status = Status.find_by(id: activity_id)
  def load_follow = Follow.find_by(id: activity_id)
  def load_poll = Poll.find_by(id: activity_id)
  def load_report = Report.lookup(activity_id)
  def load_account_relationship_severance_event = AccountRelationshipSeveranceEvent.lookup(activity_id)
  def load_account_warning = AccountWarning.lookup(activity_id)
  def load_generated_annual_report = GeneratedAnnualReport.find_by(id: activity_id)
  def load_quote = Quote.find_by(id: activity_id)
  def load_collection_item = CollectionItem.find_by(id: activity_id)
  def load_collection = ::Collection.find_by(id: activity_id)

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.from_account_id = row.from_account_id
    self.activity_id = row.activity_id
    self.activity_type = row.activity_type
    self.filtered = row.filtered
    self.group_key = row.group_key
    self.type = row.type
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def insert_record
    now = Time.current.floor(6)
    set_from_account
    self.created_at ||= now
    self.updated_at = now
    row = write do |db|
      NotificationQueries::Insert.call(
        db,
        account_id: account_id,
        from_account_id: from_account_id,
        activity_type: activity_type,
        activity_id: activity_id,
        type: @stored_type,
        filtered: filtered?,
        group_key: group_key,
        created_at: created_at,
        updated_at: updated_at
      )
    end
    assign_row(row)
    mark_persisted
    self
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = write do |db|
      NotificationQueries::Update.call(
        db,
        id: id,
        from_account_id: from_account_id,
        activity_type: activity_type,
        activity_id: activity_id,
        type: @stored_type,
        filtered: filtered?,
        group_key: group_key,
        updated_at: updated_at
      )
    end
    assign_row(row) if row
    self
  end

  def set_from_account
    return unless new_record?
    return if activity_type.blank? && !defined?(@activity_record)

    case activity_type
    when 'Status'
      if type == :quoted_update
        quote = activity.is_a?(Status) && activity.id ? Quote.find_by(status_id: activity.id) : nil
        self.from_account_id = quote&.quoted_account_id
      else
        self.from_account_id = activity&.account_id
      end
    when FollowRequests::ACTIVITY_TYPE
      self.from_account_id ||= activity&.account_id
    when 'Follow', 'Favourite', 'Poll', 'Report', 'Quote', 'Collection'
      self.from_account_id = activity&.account_id
    when 'CollectionItem'
      self.from_account_id = activity&.collection&.account_id
    when 'Mention'
      self.from_account_id = activity&.status&.account_id
    when 'Account'
      self.from_account_id = activity&.id
    when 'AccountRelationshipSeveranceEvent', 'AccountWarning', 'GeneratedAnnualReport'
      self.from_account_id = account_id
    end
  end

  def remove_from_notification_request
    notification_request = NotificationRequest.find_by(account_id: account_id, from_account_id: from_account_id)
    notification_request&.reconsider_existence!
  end

  private

  def write(&block)
    self.class.write(&block)
  end
end
