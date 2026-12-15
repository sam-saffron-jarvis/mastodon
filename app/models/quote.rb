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

  def accept!(approval_uri: nil)
    attributes = { state: :accepted }
    attributes[:approval_uri] = approval_uri if approval_uri.present?
    update!(attributes)
    Quotes::Lifecycle.invalidate_parent_cache(status_id) if state_previously_changed?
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

  def ensure_quoted_access
    Quotes::Access.grant(self)
  end

  def schedule_refresh_if_stale!
    return unless quoted_status_id.present? && approval_uri.present? && updated_at && updated_at <= BACKGROUND_REFRESH_INTERVAL.ago

    ActivityPub::QuoteRefreshWorker.perform_in(rand(REFRESH_DEADLINE), id)
  end

  def sign?
    true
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
    return false if destroyed?

    self.class.write do |db, transaction|
      # Hold the associated objects while autosave assigns their new IDs. A
      # lookup using the old foreign keys would otherwise discard those objects.
      author, quoted_author, parent, target = account, quoted_account, status, quoted_status
      parent.preload_quote(self) if parent&.new_record?
      persist_belongs_to_records!([author, quoted_author, parent, target])
      self.account_id = author.id if author
      self.quoted_account_id = quoted_author.id if quoted_author
      self.status_id = parent.id if parent
      self.quoted_status_id = target.id if target

      created = new_record?
      set_write_timestamps
      columns = changes.keys - ['id']
      previous_state = @saved_snapshot&.fetch('state')

      track_confirmed_rollback(db, transaction)
      written = if created
                  assign_attributes(Quotes::Persistence.insert(db, self).to_h)
                  true
                elsif columns.any?
                  Quotes::Persistence.update(db, self, columns: columns)
                end

      @state_before_last_save = previous_state
      mark_persisted
      parent.preload_quote(self) if parent && parent.id == status_id
      Quotes::Lifecycle.saved(transaction, self, previous_state:, created:) if written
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

    self.class.write do |db, transaction|
      row = Quotes::Persistence.touch(db, self)
      next false unless row

      track_confirmed_rollback(db, transaction)
      self.updated_at = row.updated_at
      @saved_snapshot = @saved_snapshot.merge('updated_at' => updated_at)
      @state_before_last_save = state_value
      true
    end
  end

  def destroy
    if persisted?
      self.class.write do |db, transaction|
        deleted = Quotes::Persistence.delete(db, self)
        track_confirmed_rollback(db, transaction)
        mark_destroyed
        Quotes::Lifecycle.destroyed(transaction, self) if deleted
      end
    else
      mark_destroyed
    end
    self
  end

  private

  def track_confirmed_rollback(db, transaction)
    before = [id, new_record?, destroyed?, @saved_snapshot, @state_before_last_save]
    sequence = @write_sequence || 0
    @write_sequence = sequence + 1
    transaction.after_rollback do
      # The oldest write rolled back by this transaction restores the baseline.
      # Do not treat a dead connection and an unknown COMMIT as a rollback.
      next if sequence >= @write_sequence || db.pg.finished? || db.pg.status == PG::CONNECTION_BAD

      prior_id, @new_record, @destroyed, @saved_snapshot, @state_before_last_save = before
      self.id = prior_id
      @write_sequence = sequence
    end
  end

  def set_write_timestamps
    now = Time.current.getutc.floor(6)
    self.created_at ||= now
    self.updated_at = now if updated_at.nil? || (persisted? && changed? && !changes.key?('updated_at'))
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
end
