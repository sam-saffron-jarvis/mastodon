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
  CLEANUP_BATCH_SIZE = 1_000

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

    def instantiate(attributes = {})
      record = new(attributes || {}, _from_row: true)
      record.send(:mark_persisted)
      record
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| NotificationQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Notification with 'id'=#{id.inspect}"
    end

    def for_activity(activity)
      return unless activity&.id

      row = read { |db| NotificationQueries::LatestForActivity.call(db, activity_id: activity.id, activity_type: activity_type_for(activity)) }
      from_row(row) if row
    end

    def latest_quote_notification
      row = read { |db| NotificationQueries::LatestQuote.call(db) }
      from_row(row) if row
    end

    def destroy_for_activity(activity)
      each_cleanup_batch(NotificationQueries::ActivityBatch, activity_id: activity.id, activity_type: activity_type_for(activity)) do |rows|
        rows.each { |row| from_row(row).destroy }
      end
    end

    def destroy_received_by(account_id)
      each_cleanup_batch(NotificationQueries::RecipientBatch, account_id:) do |rows|
        rows.each { |row| from_row(row).destroy }
      end
    end

    def destroy_sent_by(from_account_id)
      each_sent_by(from_account_id, &:destroy)
    end

    def each_sent_by(from_account_id)
      return enum_for(__method__, from_account_id) unless block_given?

      each_cleanup_batch(NotificationQueries::SenderBatch, from_account_id:) do |rows|
        rows.each { |row| yield from_row(row) }
      end
    end

    def activity_type_for(activity)
      case activity
      when FavouriteEntry then FavouriteEntry::ACTIVITY_TYPE
      when FollowRequests::Request then FollowRequests::ACTIVITY_TYPE
      else activity.class.name
      end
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

    def exists?(id)
      cast = cast_id(id)
      cast ? !read { |db| NotificationQueries::ExistsById.call(db, id: cast) }.nil? : false
    end

    def count
      read { |db| NotificationQueries::Count.call(db) }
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

    private

    def each_cleanup_batch(query, **scope)
      before_id = nil
      loop do
        statement = before_id ? query.variant(:before) : query
        binds = before_id ? scope.merge(before_id:) : scope
        rows = read { |db| statement.call(db, **binds, limit: CLEANUP_BATCH_SIZE) }
        break if rows.empty?

        yield rows
        break if rows.size < CLEANUP_BATCH_SIZE

        before_id = rows.last.id
      end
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
    return @activity_record = load_generated_annual_report if activity_type == 'GeneratedAnnualReport'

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

      self.activity_type = self.class.activity_type_for(record)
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

  def reassign_sender!(sender_id)
    self.from_account_id = sender_id
    save(validate: false) || raise(Mastodon::Persistence::RecordNotSaved, 'Failed to reassign the notification sender')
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
    when 'Collection' then ::Collection
    when 'CollectionItem' then CollectionItem
    when 'Account' then Account
    when 'AccountRelationshipSeveranceEvent' then AccountRelationshipSeveranceEvent
    when 'AccountWarning' then AccountWarning
    end
  end

  def load_mention = Mention.find_by(id: activity_id)
  def load_status = Status.find_by(id: activity_id)
  def load_follow = Follow.find_by(id: activity_id)
  def load_poll = Poll.find_by(id: activity_id)
  def load_report = Report.lookup(activity_id)
  def load_account_relationship_severance_event = AccountRelationshipSeveranceEvent.lookup(activity_id)
  def load_account_warning = AccountWarning.lookup(activity_id)
  def load_generated_annual_report = GeneratedAnnualReport.lookup(activity_id)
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
    notification_request = NotificationRequests.from_sender(account_id, from_account_id)
    notification_request&.reconsider_existence!
  end

  private

  def write(&block)
    self.class.write(&block)
  end
end
