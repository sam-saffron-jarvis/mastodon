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

# Value object for a notification occurrence. Reads and writes are named
# operations in Notifications and NotificationInbox.
class Notification
  include ActiveModel::Model
  include ActiveModel::Attributes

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
  GROUPABLE_NOTIFICATION_TYPES = %i(favourite reblog follow admin.sign_up).freeze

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

  class << self
    def type_for(stored_type, activity_type)
      stored_type.presence&.to_sym || LEGACY_TYPE_CLASS_MAP[activity_type]
    end

    def activity_type_for(activity)
      case activity
      when FavouriteEntry then FavouriteEntry::ACTIVITY_TYPE
      when FollowRequests::Request then FollowRequests::ACTIVITY_TYPE
      else activity.class.name
      end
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
            notification.preload_status(Status.find_by(id: notification.activity_id))
          when :mention
            notification.preload_mention(Mention.find_by(id: notification.activity_id))
          when :poll
            notification.preload_poll(Poll.find_by(id: notification.activity_id))
          when :quote
            notification.preload_quote(Quote.find_by(id: notification.activity_id))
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

  def initialize(attributes = nil, hydrated: false, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account = attrs.delete('account')
    from_account = attrs.delete('from_account')
    activity = attrs.delete('activity')
    super(attrs.transform_keys(&:to_sym).slice(*self.class.attribute_names.map(&:to_sym)))
    self.account = account if account
    self.from_account = from_account if from_account
    self.activity = activity if activity
    set_from_account unless hydrated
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
    @type_sym ||= self.class.type_for(@stored_type, activity_type)
  end

  def type=(value)
    @stored_type = value.nil? ? nil : value.to_s
    @type_sym = nil
  end

  def stored_type = @stored_type

  def display_group_key
    group_key.presence if GROUPABLE_NOTIFICATION_TYPES.include?(type)
  end

  def filtered? = !!filtered

  def preload_status(record)
    @status = record
    self
  end

  def preload_from_account(record)
    @from_account = record
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def from_account
    return @from_account if defined?(@from_account)

    set_from_account if from_account_id.nil? && activity_type.present?
    @from_account = from_account_id && Account.find_by(id: from_account_id)
  end

  def activity
    return @activity_record if defined?(@activity_record)
    return favourite if activity_type == FavouriteEntry::ACTIVITY_TYPE
    if activity_type == FollowRequests::ACTIVITY_TYPE
      @activity_record = FollowRequests.find(activity_id)
      return @activity_record
    end

    return @activity_record = AccountRelationshipSeveranceEvent.lookup(activity_id) if activity_type == 'AccountRelationshipSeveranceEvent'
    return @activity_record = AccountWarning.lookup(activity_id) if activity_type == 'AccountWarning'
    return @activity_record = GeneratedAnnualReport.lookup(activity_id) if activity_type == 'GeneratedAnnualReport'
    return @activity_record = follow if activity_type == 'Follow'

    klass = activity_class
    @activity_record = klass && klass.respond_to?(:find_by) ? klass.find_by(id: activity_id) : nil
  end

  def activity=(record)
    @activity_record = record
    return if record.nil?

    self.activity_type = self.class.activity_type_for(record)
    self.activity_id = record.respond_to?(:id) ? record.id : nil
    @type_sym = nil
    self.favourite = record if record.is_a?(FavouriteEntry)
    self.from_account_id = record.account_id if record.is_a?(FollowRequests::Request)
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

  def target_status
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

  def target_collection
    case type
    when :added_to_collection
      collection_item&.collection
    when :collection_update
      collection
    end
  end

  def mention
    return @mention if defined?(@mention)

    @mention = Mention.find_by(id: activity_id)
  end

  def status
    return @status if defined?(@status)

    @status = Status.find_by(id: activity_id)
  end

  def follow
    return @follow if defined?(@follow)

    @follow = Follow.lookup(activity_id)
  end

  def poll
    return @poll if defined?(@poll)

    @poll = Poll.find_by(id: activity_id)
  end

  def report
    return @report if defined?(@report)

    @report = Report.lookup(activity_id)
  end

  def account_relationship_severance_event
    return @account_relationship_severance_event if defined?(@account_relationship_severance_event)

    @account_relationship_severance_event = AccountRelationshipSeveranceEvent.lookup(activity_id)
  end

  def account_warning
    return @account_warning if defined?(@account_warning)

    @account_warning = AccountWarning.lookup(activity_id)
  end

  def generated_annual_report
    return @generated_annual_report if defined?(@generated_annual_report)

    @generated_annual_report = GeneratedAnnualReport.lookup(activity_id)
  end

  def quote
    return @quote if defined?(@quote)

    @quote = Quote.find_by(id: activity_id)
  end

  def collection_item
    return @collection_item if defined?(@collection_item)

    @collection_item = CollectionItem.find_by(id: activity_id)
  end

  def collection
    return @collection if defined?(@collection)

    @collection = ::Collection.find_by(id: activity_id)
  end

  def preload_mention(record)
    @mention = record
  end

  def preload_poll(record)
    @poll = record
  end

  def preload_quote(record)
    @quote = record
  end

  def status=(record)
    preload_status(record)
  end

  def set_from_account
    return if activity_type.blank? && !defined?(@activity_record)

    case activity_type
    when 'Status'
      if type == :quoted_update
        self.from_account_id = quoted_update_sender_id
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

  def read_attribute_for_serialization(attribute)
    public_send(attribute)
  end

  def [](attribute)
    public_send(attribute)
  end

  def persisted? = !id.nil?

  def to_param
    id&.to_s
  end

  def ==(other)
    return true if equal?(other)
    return false unless other.is_a?(Notification)
    return false if id.nil?

    other.id == id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [Notification, id].hash
  end

  private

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

  def quoted_update_sender_id
    return unless activity.is_a?(Status) && activity.id

    Notifications.read { |db| NotificationDelivery::Queries::QuotedUpdateSenderId.call(db, status_id: activity.id) }
  end
end
