# frozen_string_literal: true

module FollowRequests
  ACTIVITY_TYPE = 'FollowRequest'
  PAIR_INDEX = 'index_follow_requests_on_account_id_and_target_account_id'
  BOOLEAN_TYPE = ActiveModel::Type::Boolean.new
  STRING_TYPE = ActiveModel::Type::String.new
  Approval = Data.define(:request, :follow_id)
  class PairConflict < Mastodon::Persistence::RecordNotUnique; end
  private_constant :PAIR_INDEX, :PairConflict

  # The database row, not a relation or a polymorphic AR model. Unsaved values
  # are also used to serialize protocol replies to requests we never persisted.
  class Request
    include ActiveModel::Model
    include ActiveModel::Serialization

    attr_accessor :id, :account_id, :target_account_id, :show_reblogs, :notify, :languages, :uri, :bypass_follow_limit
    attr_writer :account, :target_account

    validates_with FollowLimitValidator, on: :create, unless: :bypass_follow_limit
    validates :account, :target_account, presence: true
    validate :validate_pair_uniqueness, on: :create
    validates :languages, language: true

    def valid_for_insert?(&duplicate_pair)
      @duplicate_pair = duplicate_pair
      valid?(:create)
    ensure
      @duplicate_pair = nil
    end

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, FollowRequests::ACTIVITY_TYPE)
    end

    def self.i18n_scope
      :activerecord
    end

    alias show_reblogs? show_reblogs
    alias notify? notify

    def account
      return @account if defined?(@account) && @account

      @account = Account.find_by(id: account_id)
    end

    def target_account
      return @target_account if defined?(@target_account) && @target_account

      @target_account = Account.find_by(id: target_account_id)
    end

    def local?
      false
    end

    private

    def validate_pair_uniqueness
      errors.add(:account_id, :taken) if @duplicate_pair&.call
    end
  end

  # Enroll at the write, alongside AR's Follow/Account records. Rails defers
  # these callbacks to the enclosing commit, deduplicates by request ID, and
  # promotes committed savepoints in order. Public transaction after_commit
  # blocks instead run *after all AR records*, even if registered earlier.
  class TransactionEffect
    attr_reader :id
    attr_accessor :_new_record_before_last_commit

    def self.run_commit_callbacks_on_first_saved_instances_in_transaction
      false
    end

    def initialize(request, limiter:, destroyed:)
      @id = request.id
      @account_id = request.account_id
      @target_account_id = request.target_account_id
      @limiter = limiter
      @destroyed = destroyed
    end

    def eql?(other)
      other.is_a?(TransactionEffect) && id == other.id
    end
    alias == eql?

    def hash
      [self.class, id].hash
    end

    def destroyed?
      @destroyed
    end

    def trigger_transactional_callbacks?
      true
    end

    def before_committed!(*, **); end

    def committed!(should_run_callbacks: true)
      return unless should_run_callbacks

      Rails.cache.delete(['relationships', @account_id, @target_account_id])
      Rails.cache.delete(['relationships', @target_account_id, @account_id])
      Rails.cache.delete("follow_recommendations/#{@account_id}")
    end

    def rolledback!(**)
      @limiter&.rollback!
      @limiter = nil
    end
  end
  private_constant :TransactionEffect

  module_function

  def build(account:, target_account:, uri: nil, show_reblogs: true, notify: false, languages: nil, bypass_follow_limit: false)
    Request.new(account:, target_account:, account_id: account&.id, target_account_id: target_account&.id,
                uri: STRING_TYPE.cast(uri), show_reblogs: BOOLEAN_TYPE.cast(show_reblogs), notify: BOOLEAN_TYPE.cast(notify),
                languages: cast_languages(languages), bypass_follow_limit:)
  end

  def find(id)
    from_row(run(FollowRequestQueries::ById, id:)) if id
  end

  def find_pair(account_id, target_account_id, lock: false)
    return unless account_id && target_account_id

    query = lock ? FollowRequestQueries::ByPair.variant(:locked) : FollowRequestQueries::ByPair
    from_row(run(query, account_id:, target_account_id:))
  end

  def find_pair!(account, target_account)
    find_pair(account.id, target_account.id) || raise(Mastodon::Persistence::RecordNotFound)
  end

  def find_by_uri(uri, account_id: nil, target_account_id: nil)
    if account_id
      from_row(run(FollowRequestQueries::ByUri.variant(:sender), uri:, account_id:))
    else
      from_row(run(FollowRequestQueries::ByUri.variant(:recipient), uri:, target_account_id:))
    end
  end

  def requested?(account_id, target_account_id)
    !!(account_id && target_account_id && run(FollowRequestQueries::Exists, account_id:, target_account_id:))
  end

  def outgoing(account_id, target_ids)
    return [] if target_ids.empty?

    run(FollowRequestQueries::Outgoing, account_id:, target_ids:).map { |row| from_row(row) }
  end

  def incoming(target_account_id, account_ids: nil)
    rows = if account_ids
             return [] if account_ids.empty?

             run(FollowRequestQueries::Incoming.variant(:senders), target_account_id:, account_ids:)
           else
             run(FollowRequestQueries::Incoming, target_account_id:)
           end
    rows.map { |row| from_row(row) }
  end

  def eligible_senders(target_account_id)
    run(FollowRequestQueries::EligibleSenders, target_account_id:)
  end

  def capped_count(target_account_id)
    run(NativePolledReadQueries::FollowRequests, account_id: target_account_id)
  end

  def create!(account:, target_account:, rate_limit: false, recover_pair_conflict: false, **attributes)
    request = build(account:, target_account:, **attributes)
    request.uri ||= ActivityPub::TagManager.instance.generate_uri_for(request).to_s

    Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: recover_pair_conflict) do |db, transaction|
      valid = request.valid_for_insert? do
        account&.id && target_account&.id && FollowRequestQueries::Exists.call(db, account_id: account.id, target_account_id: target_account.id)
      end
      raise Mastodon::Persistence::RecordInvalid, request unless valid

      row = insert_request(db, request, recover_pair_conflict:)
      saved = from_row(row, account:, target_account:)
      limiter = RateLimiter.new(account, family: :follows) if rate_limit && account.local?
      limiter&.record!
      enroll(saved, limiter:)
      transaction.after_commit { yield saved } if block_given?
      saved
    end
  end

  def insert_request(db, request, recover_pair_conflict:)
    FollowRequestQueries::Insert.call(
      db,
      account_id: request.account_id, target_account_id: request.target_account_id,
      show_reblogs: request.show_reblogs, notify: request.notify,
      languages: request.languages, uri: request.uri, now: Time.current.floor(6)
    )
  rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique => e
    violation = e.is_a?(PG::UniqueViolation) ? e : e.cause
    if recover_pair_conflict && violation.is_a?(PG::UniqueViolation) && violation.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == PAIR_INDEX
      raise PairConflict, e.message
    end

    raise if e.is_a?(Mastodon::Persistence::RecordNotUnique)

    raise Mastodon::Persistence::RecordNotUnique, e.message
  end
  private_class_method :insert_request

  def request!(account, target_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false, &on_create)
    request = find_pair(account.id, target_account.id)
    unless request
      begin
        return create!(account:, target_account:, uri:, show_reblogs: reblogs.nil? || reblogs, notify: notify || false,
                       languages:, rate_limit:, bypass_follow_limit: bypass_limit, recover_pair_conflict: true, &on_create)
      rescue PairConflict
        lock = ApplicationRecord.current_transaction.open?
        request = find_pair(account.id, target_account.id, lock:) || raise(Mastodon::Persistence::RecordNotFound)
      end
    end
    attach_accounts(request, account, target_account)
    update!(request, **{ show_reblogs: reblogs, notify:, languages: }.compact)
  end

  def update!(request, save_unchanged: false, **options)
    options[:uri] = STRING_TYPE.cast(options[:uri]) if options.key?(:uri)
    options[:languages] = cast_languages(options[:languages]) if options.key?(:languages)
    %i(show_reblogs notify).each { |key| options[key] = BOOLEAN_TYPE.cast(options[key]) if options.key?(key) }
    changes = options.reject { |key, value| request.public_send(key) == value }
    return request if changes.empty? && !save_unchanged

    if changes.empty?
      # Stock inbound Follow saves even when the URI is unchanged. Enroll in
      # Rails' transaction without forcing the lazy transaction to issue SQL.
      Account.transaction { enroll(request) }
      return request
    end

    validation = Request.new(account: request.account, target_account: request.target_account,
                             languages: changes.fetch(:languages, request.languages))
    raise Mastodon::Persistence::RecordInvalid, validation unless validation.valid?

    Qsql.source.transaction do |db|
      options = { show_reblogs: nil, notify: nil, languages: nil, uri: nil }.merge(changes)
      row = FollowRequestQueries::UpdateOptions.call(db, **identity_binds(request), now: Time.current.floor(6), changed: changes.keys.map(&:to_s), **options)
      next request unless row

      saved = from_row(row, account: request.account, target_account: request.target_account)
      enroll(saved)
      saved
    end
  end

  def authorize!(request)
    Qsql.source.transaction do |db, transaction|
      # Only the request that was inspected can be accepted. A reject or a new
      # request replacing it must not turn a stale approval into a new follow.
      row = FollowRequestQueries::LockForAuthorization.call(db, **identity_binds(request), uri: request.uri)
      next unless row

      locked = from_row(row, account: request.account, target_account: request.target_account)
      follow = locked.account.follow!(locked.target_account, reblogs: locked.show_reblogs, notify: locked.notify,
                                     languages: locked.languages, uri: locked.uri, bypass_limit: true)

      if locked.account.local?
        FollowRequestQueries::TransferListMemberships.call(db, id: locked.id, follow_id: follow.id)
        transaction.after_commit { merge_into_feeds(locked) }
      end

      removed = destroy!(locked) || raise(Mastodon::Persistence::RecordNotFound)
      Approval.new(request: removed, follow_id: follow.id)
    end
  end

  def destroy!(request)
    Qsql.source.transaction do |db, transaction|
      next unless FollowRequestQueries::Delete.call(db, **identity_binds(request), uri: request.uri).positive?

      Notification.for_activity(request)&.destroy
      enroll(request, destroyed: true)
      transaction.after_commit { yield request } if block_given?
      request
    end
  end

  def identity_binds(request)
    { id: request.id, account_id: request.account_id, target_account_id: request.target_account_id }
  end
  private_class_method :identity_binds

  def merge_into_feeds(request)
    MergeWorker.perform_async(request.target_account_id, request.account_id, 'home')
    MergeWorker.push_bulk(run(FollowRequestQueries::AffectedLists, account_id: request.account_id, target_account_id: request.target_account_id)) do |list_id|
      [request.target_account_id, list_id, 'list']
    end
  end
  private_class_method :merge_into_feeds

  def destroy_outgoing!(account_id)
    each_batch(FollowRequestQueries::BatchOutgoing, account_id:) { |request| destroy!(request) }
  end

  def purge_outgoing!(account_id)
    # Match in_batches.delete_all: preserve the exact FK cascade/commit groups,
    # and don't destroy requests inserted between selecting and deleting a page.
    Qsql.with do |db|
      db = db.unprepared
      after_id = nil
      loop do
        ids = if after_id
                FollowRequestQueries::PurgeIds.variant(:after).call(db, account_id:, after_id:)
              else
                FollowRequestQueries::PurgeIds.call(db, account_id:)
              end
        break if ids.empty?

        FollowRequestQueries::DeleteOutgoing.call(db, account_id:, ids:)
        break if ids.size < 1_000

        after_id = ids.last
      end
    end
  end

  def each_for_domain(target_account_id, domain, &block)
    each_batch(FollowRequestQueries::ForDomain, target_account_id:, domain:, preload_senders: true, &block)
  end

  def each_for_move(target_account_id, previous_target_id, &block)
    each_batch(FollowRequestQueries::ForMove, target_account_id:, previous_target_id:, &block)
  end

  def reassign!(previous_id, new_id, direction)
    batch, update = direction == :outgoing ? [FollowRequestQueries::BatchOutgoing, FollowRequestQueries::ReassignOutgoing] : [FollowRequestQueries::BatchIncoming, FollowRequestQueries::ReassignIncoming]
    each_batch(batch, account_id: previous_id) do |request|
      Qsql.source.transaction(requires_new: true) do |db|
        next unless update.call(db, id: request.id, account_id: new_id, previous_id:, now: Time.current.floor(6))

        direction == :outgoing ? request.account_id = new_id : request.target_account_id = new_id
        enroll(request)
      end
    rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
      next
    end
  end

  # Both relationship tables use the same PostgreSQL varchar[] column contract.
  def cast_languages(languages)
    Follow.type_for_attribute('languages').cast(languages)
  end
  private_class_method :cast_languages

  def run(query, **binds)
    Qsql.with { |db| query.call(db, **binds) }
  end
  private_class_method :run

  def each_batch(query, preload_senders: false, **binds)
    after_id = 0
    loop do
      rows = run(query, after_id:, **binds)
      break if rows.empty?

      accounts = preload_senders ? Account.by_ids(rows.map(&:account_id)).index_by(&:id) : {}
      rows.each { |row| yield from_row(row, account: accounts[row.account_id]) }
      break if rows.size < 1_000

      after_id = rows.last.id
    end
  end
  private_class_method :each_batch

  def from_row(row, account: nil, target_account: nil)
    return if row.nil?

    Request.new(id: row.id, account_id: row.account_id, target_account_id: row.target_account_id, show_reblogs: row.show_reblogs,
                notify: row.notify, languages: row.languages, uri: row.uri, account:, target_account:)
  end
  private_class_method :from_row

  def attach_accounts(request, account, target_account)
    request.account = account
    request.target_account = target_account
    request
  end
  private_class_method :attach_accounts

  def enroll(request, limiter: nil, destroyed: false)
    Account.with_connection do |connection|
      connection.add_transaction_record(TransactionEffect.new(request, limiter:, destroyed:))
    end
  end
  private_class_method :enroll
end
