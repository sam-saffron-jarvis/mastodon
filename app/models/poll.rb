# frozen_string_literal: true

# == Schema Information
#
# Table name: polls
#
#  id              :bigint(8)        not null, primary key
#  cached_tallies  :bigint(8)        default([]), not null, is an Array
#  expires_at      :datetime
#  hide_totals     :boolean          default(FALSE), not null
#  last_fetched_at :datetime
#  lock_version    :integer          default(0), not null
#  multiple        :boolean          default(FALSE), not null
#  options         :string           default([]), not null, is an Array
#  voters_count    :bigint(8)
#  votes_count     :bigint(8)        default(0), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  account_id      :bigint(8)        not null
#  status_id       :bigint(8)        not null
#
class Poll
  include StatusGraph::Record

  MAKE_FETCH_HAPPEN = 1.minute

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new
  IA = StatusGraph::Record::IntegerArrayType.new
  SA = StatusGraph::Record::ArrayType.new

  attribute :id, I
  attribute :account_id, I
  attribute :status_id, I
  attribute :cached_tallies, IA, default: []
  attribute :expires_at, T
  attribute :hide_totals, B, default: false
  attribute :last_fetched_at, T
  attribute :lock_version, ActiveModel::Type::Integer.new, default: 0
  attribute :multiple, B, default: false
  attribute :options, SA, default: []
  attribute :voters_count, I
  attribute :votes_count, I, default: 0
  attribute :created_at, T
  attribute :updated_at, T

  validates :options, presence: true
  validates :expires_at, presence: true, if: :local?
  validates_with PollOptionsValidator, if: :local?
  validates_with PollExpirationValidator, if: -> { local? && changes.key?('expires_at') }

  before_validation :prepare_options, if: :local?
  before_validation :prepare_votes_count
  before_validation :prepare_cached_tallies

  def initialize(attributes = nil, account: nil, status: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    expires_in = attrs.delete('expires_in')
    attrs['account_id'] ||= account.id if account&.id
    attrs['status_id'] ||= status.id if status&.id
    @account = account if account
    @status = status if status
    super(attrs)
    self.expires_in = expires_in unless expires_in.nil?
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

  def local?
    account.nil? ? true : account.local?
  end

  def remote?
    !local?
  end

  def multiple?
    !!self[:multiple]
  end

  def hide_totals?
    !!self[:hide_totals]
  end

  def expires_in
    return @expires_in if defined?(@expires_in)
    return if expires_at.nil? || created_at.nil?

    (expires_at - created_at).to_i
  end

  def expires_in=(interval)
    self.expires_at = interval.present? ? interval.to_i.seconds.from_now : nil
    @expires_in = interval
  end

  def expired?
    expires? && expires_at < Time.now.utc
  end

  def expires?
    !expires_at.nil?
  end

  def expire!
    self.expires_at = Time.now.utc
    save(validate: false)
  end

  def loaded_options
    options.map.with_index { |title, key| Option.new(self, key.to_s, title, show_totals_now? ? (cached_tallies[key] || 0) : nil) }
  end

  def possibly_stale?
    remote? && last_fetched_before_expiration? && time_passed_since_last_fetch?
  end

  def voted?(account, source: nil)
    account.id == account_id || vote_exists?(account, source:)
  end

  def own_votes(account, source: nil)
    PollVoteRepository.choices(id, account.id, source:)
  end

  def vote_exists?(account, source: nil)
    PollVoteRepository.voted?(id, account.id, source:)
  end

  def votes_exist?
    id.present? && PollVoteRepository.run(PollVoteQueries::Exists, poll_id: id).present?
  end

  def emojis(source: nil)
    @emojis ||= CustomEmoji.from_text(options.join(' '), emoji_domain, source:)
  end

  class Option < ActiveModelSerializers::Model
    attributes :id, :title, :votes_count, :poll

    def initialize(poll, id, title, votes_count)
      super(poll: poll, id: id, title: title, votes_count: votes_count)
    end
  end

  def reset_votes!
    self.cached_tallies = options.map { 0 }
    self.votes_count = 0
    self.voters_count = 0
    delete_votes unless new_record?
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountPolls.call(db) }
    end

    def expired
      read { |db| StatusGraphQueries::ExpiredPolls.call(db) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindPoll.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Poll with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        row = read { |db| StatusGraphQueries::PollForStatus.call(db, status_id: attrs[:status_id]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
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

    def first_for_account(account_id)
      row = read { |db| StatusGraphQueries::PollsByAccount.call(db, account_id:, limit: 1) }.first
      instantiate(row.to_h) if row
    end

    def each_for_account(account_id)
      return enum_for(__method__, account_id) unless block_given?

      query = StatusGraphQueries::PollsByAccount
      binds = { account_id: account_id, limit: 1000 }
      loop do
        rows = read { |db| query.call(db, **binds) }
        rows.each { |row| yield instantiate(row.to_h) }
        break if rows.size < binds[:limit]

        query = StatusGraphQueries::PollsByAccount.variant(:after)
        binds[:after_id] = rows.last.id
      end
    end
  end

  def save(**save_options)
    validate = save_options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    self.hide_totals = false if self[:hide_totals].nil?
    self.multiple = false if self[:multiple].nil?
    self.options = [] if self[:options].nil?
    self.cached_tallies = [] if self[:cached_tallies].nil?
    self.votes_count = 0 if self[:votes_count].nil?
    self.lock_version = 0 if self[:lock_version].nil?
    return false if validate && !valid?

    self.class.write do |db, transaction|
      author = new_record? ? @account : account
      owner = new_record? ? @status : status
      persist_belongs_to_records!([author, owner])
      self.account_id = author.id if author
      self.status_id = owner.id if owner
      was_new = new_record?
      row = if was_new
              StatusGraphQueries::InsertPoll.call(db, **poll_binds)
            else
              write_poll_columns(db, changes.keys)
            end
      assign_attributes(row.to_h)
      mark_persisted
      transaction.after_commit { reset_parent_cache } unless was_new
      true
    end
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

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

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def update_column(name, value)
    update_columns(name => value)
  end

  def update_columns(attributes)
    raise Mastodon::Persistence::RecordNotSaved, 'Cannot update an unsaved poll' unless persisted?

    columns = attributes.keys.map(&:to_s)
    raise ArgumentError, 'Unsupported poll columns' unless (columns - poll_write_columns).empty?
    return true if columns.empty?

    assign_attributes(attributes)
    row = self.class.write { |db| write_poll_columns(db, columns) }
    (columns + ['lock_version']).each do |column|
      self[column] = row.public_send(column)
      @saved_snapshot[column] = self[column].deep_dup
    end
    reset_association_caches_for_reload
    true
  end

  def destroy
    delete_votes
    self.class.write { |db| StatusGraphQueries::DeletePoll.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  private

  def poll_binds
    {
      account_id: account_id, status_id: status_id, cached_tallies: cached_tallies,
      expires_at: expires_at&.getutc&.floor(6), hide_totals: hide_totals,
      last_fetched_at: last_fetched_at&.getutc&.floor(6), lock_version: lock_version,
      multiple: multiple, options: options, voters_count: voters_count, votes_count: votes_count,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
  end

  def poll_write_columns
    (poll_binds.keys - %i(created_at lock_version)).map(&:to_s)
  end

  def write_poll_columns(db, columns)
    StatusGraphQueries::UpdatePoll.call(
      db, id: id, columns: columns & poll_write_columns,
      **poll_binds.except(:created_at).merge(lock_version: @saved_snapshot.fetch('lock_version'))
    ) || raise(Mastodon::Persistence::StaleObjectError.new(self, 'update'))
  end

  def reset_association_caches_for_reload
    %i(@account @status @expires_in @emojis).each do |variable|
      remove_instance_variable(variable) if instance_variable_defined?(variable)
    end
  end

  def emoji_domain
    account&.domain
  end

  def delete_votes
    PollVoteRepository.run(PollVoteQueries::DeleteForPoll, poll_id: id)
  end

  def prepare_cached_tallies
    self.cached_tallies = options.map { 0 } if cached_tallies.empty?
  end

  def prepare_votes_count
    self.votes_count = cached_tallies.sum unless cached_tallies.empty?
  end

  def prepare_options
    self.options = options.map(&:strip).compact_blank
  end

  def reset_parent_cache
    return if status_id.nil?

    Rails.cache.delete("v3:statuses/#{status_id}")
  end

  def last_fetched_before_expiration?
    last_fetched_at.nil? || expires_at.nil? || last_fetched_at < expires_at
  end

  def time_passed_since_last_fetch?
    last_fetched_at.nil? || last_fetched_at < MAKE_FETCH_HAPPEN.ago
  end

  def show_totals_now?
    expired? || !hide_totals?
  end
end
