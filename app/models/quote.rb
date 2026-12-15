# frozen_string_literal: true

# == Schema Information
#
# Table name: quotes
#
#  id                :bigint(8)        not null, primary key
#  activity_uri      :string
#  approval_uri      :string
#  legacy            :boolean          default(FALSE), not null
#  state             :integer          default("pending"), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  quoted_account_id :bigint(8)
#  quoted_status_id  :bigint(8)
#  status_id         :bigint(8)        not null
#
class Quote
  include StatusGraph::Record

  STATES = %w(pending accepted rejected revoked deleted).freeze
  BACKGROUND_REFRESH_INTERVAL = 1.week
  REFRESH_DEADLINE = 6.hours

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new

  attribute :id, I
  attribute :account_id, I
  attribute :quoted_account_id, I
  attribute :quoted_status_id, I
  attribute :status_id, I
  attribute :activity_uri, ActiveModel::Type::String.new
  attribute :approval_uri, ActiveModel::Type::String.new
  attribute :legacy, B, default: false
  attribute :state, ActiveModel::Type::Integer.new, default: 0
  attribute :created_at, T
  attribute :updated_at, T

  alias_method :state_value, :state
  alias_method :state_value=, :state=

  before_validation :set_accounts
  before_validation :set_activity_uri, on: :create, if: -> { account&.local? && quoted_account&.remote? }
  validates :state, inclusion: { in: STATES }
  validates :status, :account, presence: true
  validates :activity_uri, presence: true, if: -> { account&.local? && quoted_account&.remote? }
  validates :approval_uri, absence: true, if: -> { quoted_account&.local? }
  validate :validate_visibility
  validate :validate_original_quoted_status

  def initialize(attributes = nil, status: nil, quoted_status: nil, account: nil, quoted_account: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    attrs['status_id'] ||= status.id if status&.id
    attrs['quoted_status_id'] ||= quoted_status.id if quoted_status&.id
    attrs['account_id'] ||= (account || status&.account)&.id
    attrs['quoted_account_id'] ||= (quoted_account || quoted_status&.account)&.id
    @status = status if status
    @quoted_status = quoted_status if quoted_status
    @account = account if account
    @quoted_account = quoted_account if quoted_account
    super(attrs)
  end

  def state
    STATES[state_value] if state_value && state_value >= 0
  end

  def state=(value)
    self.state_value = if value.is_a?(String) || value.is_a?(Symbol)
                         STATES.index(value.to_s)
                       else
                         value
                       end
  end

  STATES.each_with_index do |name, _index|
    define_method(:"#{name}?") { state == name }
  end

  def status
    return @status if defined?(@status) && matches_foreign_key?(@status, :status_id)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def quoted_status
    return @quoted_status if defined?(@quoted_status) && matches_foreign_key?(@quoted_status, :quoted_status_id)

    @quoted_status = quoted_status_id && Status.find_by(id: quoted_status_id)
  end

  def preload_quoted_status(record)
    @quoted_status = record
    self
  end

  def quoted_status=(record)
    @quoted_status = record
    self.quoted_status_id = record&.id
  end

  def account
    return @account if defined?(@account) && matches_foreign_key?(@account, :account_id)

    @account = account_id && Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def quoted_account
    return @quoted_account if defined?(@quoted_account) && matches_foreign_key?(@quoted_account, :quoted_account_id)

    @quoted_account = quoted_account_id && Account.find_by(id: quoted_account_id)
  end

  def preload_quoted_account(record)
    @quoted_account = record
    self
  end

  def quoted_account=(record)
    @quoted_account = record
    self.quoted_account_id = record&.id
  end

  def legacy?
    !!self[:legacy]
  end

  def acceptable?
    accepted? || !legacy?
  end

  def accept!(approval_uri: nil, native_sql: false)
    if approval_uri.present?
      update!(state: :accepted, approval_uri: approval_uri)
    else
      update!(state: :accepted)
    end
    self
  end

  def state_previously_changed?
    !@state_before_last_save.nil? && @state_before_last_save != @saved_snapshot['state']
  end

  def reject!
    if accepted?
      update!(state: :revoked, approval_uri: nil)
    elsif !revoked?
      update!(state: :rejected, approval_uri: nil)
    end
    self
  end

  def ensure_quoted_access(native_sql: false)
    return unless persisted?

    row = self.class.write { |db| StatusGraphQueries::GrantQuotedAccountAccess.call(db, quote_id: id) }
    parent = status
    parent&.reset_mentions
    Mention.instantiate(row.to_h).preload_status(parent) if row
  end

  def schedule_refresh_if_stale!
    return unless quoted_status_id.present? && approval_uri.present? && updated_at && updated_at <= BACKGROUND_REFRESH_INTERVAL.ago

    ActivityPub::QuoteRefreshWorker.perform_in(rand(REFRESH_DEADLINE), id)
  end

  def sign?
    true
  end

  class Collection
    include Enumerable

    def initialize(quoted_status_id, accepted: false)
      @quoted_status_id = quoted_status_id
      @accepted = accepted
    end

    def accepted
      Collection.new(@quoted_status_id, accepted: true)
    end

    def to_a
      @to_a ||= begin
        query = @accepted ? StatusGraphQueries::AcceptedQuotesForQuotedStatus : StatusGraphQueries::QuotesForQuotedStatus
        Quote.read { |db| query.call(db, quoted_status_id: @quoted_status_id) }
          .map { |row| Quote.instantiate(row.to_h.stringify_keys) }
      end
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    def count(*args, &block) = args.any? || block ? to_a.count(*args, &block) : to_a.size
    def exists?(*args, &block) = args.empty? && !block ? !empty? : to_a.any?(*args, &block)
    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end
    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def pluck(*columns)
      to_a.map { |record| columns.size == 1 ? record.public_send(columns.first) : columns.map { |c| record.public_send(c) } }
    end
    def includes(*) = self
    def preload(*) = self
    def references(*) = self
    def reorder(*) = self
    def find_by!(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        id = Status.cast_id(attrs[:status_id])
        query = StatusGraphQueries::QuoteByQuotedStatusAndStatus
        query = query.variant(:accepted) if @accepted
        row = id && Quote.read { |db| query.call(db, quoted_status_id: @quoted_status_id, status_id: id) }
        return Quote.instantiate(row.to_h.stringify_keys) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Quote with #{attributes.inspect}"
      end

      to_a.find { |quote| attrs.all? { |key, value| quote.public_send(key) == value } } ||
        raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Quote with #{attributes.inspect}")
    end
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountQuotes.call(db) }
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      query = case attrs.keys.sort
              when [:status_id]
                StatusGraphQueries::QuoteForStatus
              when [:account_id, :quoted_status_id]
                StatusGraphQueries::QuoteByAccountAndQuotedStatus
              else
                return super
              end
      row = read { |db| query.call(db, **attrs) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def where(attributes)
      attrs = attributes.to_h.symbolize_keys
      keys = attrs.keys.sort
      allowed = %i(account_id id quoted_account_id quoted_status_id status_id)
      raise ArgumentError, "Unsupported Quote condition: #{attributes.inspect}" if keys.empty? || (keys - allowed).any?

      binds = attrs.transform_values { |value| cast_id(value) }
      Status::Collection.new do
        next [] if binds.value?(nil)

        read { |db| StatusGraphQueries::QuoteSelection.variant(*keys).call(db, **binds) }.map { |row| instantiate(row.to_h) }
      end
    end

    def find_accepted_authorization!(id, quoted_account_id:)
      cast = cast_id(id)
      row = cast && read do |db|
        StatusGraphQueries::FindAcceptedQuoteAuthorization.call(db, id: cast, quoted_account_id: quoted_account_id)
      end
      return instantiate(row.to_h) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find accepted Quote with 'id'=#{id.inspect}"
    end

    def find_request(activity_uri, quoted_account_id:)
      row = read do |db|
        StatusGraphQueries::QuoteRequestByActivityUri.call(db, activity_uri: activity_uri, quoted_account_id: quoted_account_id)
      end
      row && instantiate(row.to_h.stringify_keys)
    end

    def find_revocable_approval(approval_uri, quoted_account_id:)
      row = read do |db|
        StatusGraphQueries::RevocableQuoteByApprovalUri.call(db, approval_uri: approval_uri, quoted_account_id: quoted_account_id)
      end
      row && instantiate(row.to_h.stringify_keys)
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindQuote.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Quote with 'id'=#{id.inspect}"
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
  end

  def valid?(context = nil)
    super(context || (new_record? ? :create : :update))
  end

  def save(validate: true)
    return false if validate && !valid?

    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now if updated_at.nil? || (persisted? && changed? && !changes.key?('updated_at'))

    self.class.write do |db, transaction|
      previous = persisted? ? StatusGraphQueries::LockQuote.call(db, id: id) : nil
      next false if persisted? && previous.nil?

      # Hold the associated objects while autosave assigns their new IDs. A
      # lookup using the old foreign keys would otherwise discard those objects.
      author, quoted_author, parent, target = account, quoted_account, status, quoted_status
      parent.preload_quote(self) if parent&.new_record?
      persist_belongs_to_records!([author, quoted_author, parent, target])
      self.account_id = author.id if author
      self.quoted_account_id = quoted_author.id if quoted_author
      self.status_id = parent.id if parent
      self.quoted_status_id = target.id if target
      binds = quote_binds
      row = if new_record?
              StatusGraphQueries::InsertQuote.call(db, **binds)
            else
              attrs = binds.except(:created_at)
              attrs.each_key do |key|
                next if @saved_snapshot[key.to_s] != self[key]

                attrs[key] = previous.public_send(key)
              end
              StatusGraphQueries::UpdateQuote.call(db, id: id, **attrs)
            end
      assign_attributes(row.to_h)
      @state_before_last_save = previous&.state
      mark_persisted
      parent.preload_quote(self) if parent && parent.id == status_id
      update_quote_counts(db, previous, row) unless previous && legacy?
      if previous ? previous.state != state_value || previous.quoted_status_id != quoted_status_id : accepted?
        transaction.after_commit { reset_parent_cache! }
      end
      true
    end
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def refresh_from_snapshot!(snapshot)
    raise ArgumentError, 'The quote snapshot belongs to a different record' unless persisted? && snapshot.id == id

    assign_attributes(snapshot.attributes)
    reset_association_caches_for_reload
    mark_persisted
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def touch
    return false unless persisted?

    row = self.class.write do |db|
      StatusGraphQueries::TouchQuote.call(db, id: id, updated_at: Time.current.getutc.floor(6))
    end
    return false unless row

    self.updated_at = row.updated_at
    @saved_snapshot['updated_at'] = updated_at
    true
  end

  def destroy
    if persisted?
      self.class.write do |db, transaction|
        previous = StatusGraphQueries::LockQuote.call(db, id: id)
        if previous
          StatusGraphQueries::DeleteQuote.call(db, id: id)
          update_quote_counts(db, previous, nil)
          transaction.after_commit { reset_parent_cache! }
        end
      end
    end
    mark_destroyed
    self
  end

  private

  def quote_binds
    {
      account_id: account_id, quoted_account_id: quoted_account_id, quoted_status_id: quoted_status_id, status_id: status_id,
      activity_uri: activity_uri, approval_uri: approval_uri, legacy: legacy?, state: state_value,
      created_at: created_at.getutc.floor(6), updated_at: updated_at.getutc.floor(6),
    }
  end

  def update_quote_counts(db, previous, current)
    accepted_state = STATES.index('accepted')
    previous_target = previous.quoted_status_id if previous&.state == accepted_state
    current_target = current.quoted_status_id if current&.state == accepted_state
    return if previous_target == current_target

    StatusGraphQueries::DecrementQuoteCount.call(db, status_id: previous_target) if previous_target
    StatusGraphQueries::IncrementQuoteCount.call(db, status_id: current_target) if current_target
    @quoted_status&.reset_status_stat
  end

  def reset_association_caches_for_reload
    %i(@status @account @quoted_status @quoted_account @state_before_last_save).each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end

  def set_accounts
    parent = status
    target = quoted_status
    self.account = parent.account if parent && (account_id.nil? || account_id != parent.account_id)
    self.quoted_account = target.account if target && (quoted_account_id.nil? || quoted_account_id != target.account_id)
  end

  def validate_visibility
    return if quoted_status.nil? || quoted_status.distributable? || (account && account == quoted_account)

    errors.add(:quoted_status_id, :visibility_mismatch)
  end

  def validate_original_quoted_status
    errors.add(:quoted_status_id, :reblog_unallowed) if quoted_status&.reblog?
  end

  def set_activity_uri
    return if activity_uri.present?

    self.activity_uri = [ActivityPub::TagManager.instance.uri_for(account), '/quote_requests/', SecureRandom.uuid].join
  end

  def reset_parent_cache!
    return if status_id.nil?

    Rails.cache.delete("v3:statuses/#{status_id}")
    Rails.cache.delete("statuses/show:v3:statuses/#{status_id}")
  end
end
