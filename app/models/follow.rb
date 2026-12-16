# frozen_string_literal: true

class Follow
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  Queries = Relationships::Follows::Queries
  private_constant :Queries

  COLUMN_NAMES = %w(id languages notify show_reblogs uri created_at updated_at account_id target_account_id).freeze
  ACTIVE_DURATION = 7.days
  PAIR_INDEX = 'index_follows_on_account_id_and_target_account_id'
  class PairConflict < Mastodon::Persistence::RecordNotUnique; end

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

  class << self
    def table_name = 'follows'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Follow')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def transaction(**options, &block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, **options, &block) }
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Follow with 'id'=#{id.inspect}")
    end

    def lookup(id)
      cast = Account.cast_id(id)
      return unless cast

      instantiate(read { |db| Queries::Find.call(db, id: cast) })
    end

    def find_pair(account, target_account)
      find_pair_by_ids(account.id, target_account.id)&.tap do |follow|
        follow.account = account
        follow.target_account = target_account
      end
    end

    def find_pair_by_ids(account_id, target_account_id)
      return unless account_id && target_account_id

      instantiate(read { |db| Queries::FindPair.call(db, account_id:, target_account_id:) })
    end

    def find_outgoing_by_uri(account_id, uri)
      instantiate(read { |db| Queries::FindOutgoingByUri.call(db, account_id:, uri:) })
    end

    def find_incoming_by_uri(account_id, uri)
      instantiate(read { |db| Queries::FindIncomingByUri.call(db, account_id:, uri:) })
    end

    def incoming_count(account_id)
      read { |db| Queries::IncomingEdgeCount.call(db, account_id:) }
    end

    def has_followers?(account_id)
      read { |db| Queries::HasIncomingEdge.call(db, account_id:) }
    end

    def followed_account_ids(account_id)
      read { |db| Queries::FollowedAccountIds.call(db, account_id:) }
    end

    def followed_ids_in(account_id, ids)
      read { |db| Queries::FollowedIdsIn.call(db, account_id:, ids: cast_account_ids(ids)) }
    end

    def languages_for_targets(account_id, ids)
      read { |db| Queries::LanguagesForTargets.call(db, account_id:, ids: cast_account_ids(ids)) }.to_h
    end

    def targets_with_hidden_reblogs(account_id, ids)
      read { |db| Queries::TargetsWithHiddenReblogs.call(db, account_id:, ids: cast_account_ids(ids)) }
    end

    def edges_between_viewer_and_targets(account_id, ids)
      read { |db| Queries::EdgesBetweenViewerAndTargets.call(db, account_id:, ids: cast_account_ids(ids)) }
    end

    def followed_by_any?(account_id, sources)
      ids = cast_account_ids(sources)
      return false if ids.empty?

      read { |db| Queries::HasIncomingEdgeFrom.call(db, account_id:, ids:) }
    end

    def outgoing_batches(account_id)
      edge_batches(AccountPurgeQueries::OutgoingFollows, account_id:)
    end

    def incoming_batches(account_id)
      edge_batches(AccountPurgeQueries::IncomingFollows, account_id:)
    end

    def each_outgoing(account_id, &block)
      return enum_for(__method__, account_id) unless block

      outgoing_batches(account_id).each { |edges| edges.each(&block) }
    end

    def each_incoming(account_id, &block)
      return enum_for(__method__, account_id) unless block

      incoming_batches(account_id).each { |edges| edges.each(&block) }
    end

    def each_incoming_from(account_id, sources)
      ids = cast_account_ids(sources)
      return if ids.empty?

      edge_batches(Queries::SelectedIncomingBatch, account_id:, ids:).each do |edges|
        edges.each { |edge| yield edge }
      end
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

    private

    def cast_account_ids(ids)
      Array(ids).filter_map { |id| Account.cast_id(id.is_a?(Account) ? id.id : id) }.uniq
    end

    def edge_batches(query, **binds)
      Enumerator.new do |batches|
        args = binds.merge(limit: 1000)
        loop do
          statement = args.key?(:after_id) ? query.variant(:after) : query
          rows = read { |db| statement.call(db, **args) }
          break if rows.empty?

          batches << rows.map { |row| instantiate(row) }
          break if rows.size < args[:limit]

          args[:after_id] = rows.last.id
        end
      end
    end
  end

  validates :account, presence: { message: :required }
  validates :target_account, presence: { message: :required }
  validates_with FollowLimitValidator, on: :create, unless: :bypass_follow_limit?
  validate :validate_uniqueness
  validates :languages, language: true

  def valid?(context = nil)
    super(context || (new_record? ? :create : :update))
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    assign_attributes(attributes) if attributes
    changes_applied
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    changes_applied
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
    @original_attributes = current_attributes.deep_dup
  end

  def changed?
    COLUMN_NAMES.any? { |name| attribute_changed?(name) }
  end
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
    query = Queries::ExistsPair
    if persisted?
      binds[:id] = id
      query = query.variant(:except_id)
    end
    duplicate = self.class.read { |db| query.call(db, **binds) }
    errors.add(:account_id, :taken) if duplicate
  end

  def set_uri
    self.uri = ActivityPub::TagManager.instance.generate_uri_for(self) if uri.nil?
  end

  def local? = false

  def account
    assigned = assigned_association(:account)
    return assigned if assigned && assigned.id == account_id

    Account.find_by(id: account_id) if account_id
  end

  def target_account
    assigned = assigned_association(:target_account)
    return assigned if assigned && assigned.id == target_account_id

    Account.find_by(id: target_account_id) if target_account_id
  end

  def account=(value)
    remember_association(:account, value)
    self.account_id = value&.id
  end

  def target_account=(value)
    remember_association(:target_account, value)
    self.target_account_id = value&.id
  end

  def save(validate: true, recover_pair_conflict: false)
    return false if destroyed?

    self.class.transaction(requires_new: recover_pair_conflict) do |db, transaction|
      persist_assigned_association(:account, :account_id)
      persist_assigned_association(:target_account, :target_account_id)
      set_uri if new_record? && uri.nil?
      next false if validate && !valid?

      if new_record?
        insert_record(db, transaction, recover_pair_conflict:)
      else
        update_record(db, transaction)
        @previously_new_record = false
      end
      changes_applied
      true
    end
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
    row = self.class.read { |db| Queries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Follow with 'id'=#{id.inspect}" unless row

    @assigned_associations = nil
    @previously_new_record = false
    init_from_row(row.to_h.stringify_keys)
  end

  def delete
    self.class.write { |db| Queries::Delete.call(db, id: id) } if persisted?
    @destroyed = true
    self
  end

  def destroy(&after_commit)
    destroy_row(&after_commit)
  end
  alias destroy! destroy

  def revoke_request!
    self.class.transaction do |db|
      # A concurrent inbound Follow can replace the activity URI without
      # replacing the edge. Do not revoke the replacement on a stale Undo.
      next unless Queries::LockForRevocation.call(db, id:, account_id:, target_account_id:, uri:)

      FollowRequests.create!(account:, target_account:, show_reblogs:, notify:, languages:, uri:)
      destroy!
    end
  end

  private

  def attribute_changed?(name)
    @original_attributes&.[](name) != self[name]
  end

  def update_record(db, transaction)
    changed = COLUMN_NAMES.select { |name| attribute_changed?(name) }
    return if changed.empty?

    unless changed.include?('updated_at')
      self.updated_at = Time.current.floor(6)
      changed << 'updated_at' if attribute_changed?('updated_at')
    end
    raise ArgumentError, 'cannot change the ID of a persisted follow' if changed.include?('id')

    row = Queries::UpdateAll.call(db, **attributes_for_db.except(:created_at), changed:,
                                      original_account_id: @original_attributes.fetch('account_id'),
                                      original_target_account_id: @original_attributes.fetch('target_account_id'))
    return unless row

    self.updated_at = row.updated_at
    transaction.after_commit { invalidate_caches }
  end

  def attributes_for_db
    {
      id: id,
      languages: languages,
      notify: notify.nil? ? false : notify,
      show_reblogs: show_reblogs.nil? ? true : show_reblogs,
      uri: uri,
      created_at: created_at&.to_time&.floor(6),
      updated_at: updated_at&.to_time&.floor(6),
      account_id: account_id,
      target_account_id: target_account_id,
    }
  end

  def insert_record(db, transaction, recover_pair_conflict:)
    original_id = id
    original_attributes = @original_attributes
    self.notify = false if notify.nil?
    self.show_reblogs = true if show_reblogs.nil?
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = attributes_for_db
    begin
      row = original_id ? Queries::InsertWithId.call(db, **binds) : Queries::Insert.call(db, **binds.except(:id))
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
    rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique => e
      violation = e.is_a?(PG::UniqueViolation) ? e : e.cause
      raise unless recover_pair_conflict && violation.is_a?(PG::UniqueViolation) &&
                   violation.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == PAIR_INDEX

      raise PairConflict, e.message
    end

    @new_record = false
    @previously_new_record = true
    limiter = RateLimiter.new(account, family: :follows) if rate_limit? && account&.local?
    charged = ready_to_commit = false
    transaction.after_rollback do
      self.id = original_id
      @new_record = true
      @previously_new_record = false
      @original_attributes = original_attributes
      limiter.rollback! if charged && !(ready_to_commit && uncertain_commit?($!))
    end

    limiter&.record!
    charged = !limiter.nil?
    account&.increment_count!(:following_count)
    target_account&.increment_count!(:followers_count)
    transaction.after_commit { invalidate_caches }
    ready_to_commit = true
  end

  def uncertain_commit?(error)
    # A lost acknowledgement is not proof of rollback. Leave the charge in
    # place on a connection loss rather than permitting a duplicate charge/use.
    return true if error.is_a?(Mastodon::Persistence::ConnectionFailed)

    pg_error = error.is_a?(PG::Error) ? error : error&.cause
    return false unless pg_error.is_a?(PG::Error)

    sqlstate = pg_error.result&.error_field(PG::Result::PG_DIAG_SQLSTATE)
    pg_error.is_a?(PG::ConnectionBad) || sqlstate&.start_with?('08') || sqlstate == '40003'
  end

  def destroy_row(&after_commit)
    return self if destroyed?

    self.class.transaction do |db, transaction|
      Notification.for_activity(self)&.destroy
      affected = Queries::Delete.call(db, id:)
      if affected.positive?
        AccountPin.delete_after_unfollow(db, account_id:, target_account_id:)
        account&.decrement_count!(:following_count)
        target_account&.decrement_count!(:followers_count)
        transaction.after_commit { invalidate_caches }
        transaction.after_commit(&after_commit) if after_commit
      end
      @destroyed = true
      transaction.after_rollback { @destroyed = false }
    end if persisted?
    @destroyed = true
    self
  end

  def invalidate_caches
    Rails.cache.delete(['relationships', account_id, target_account_id])
    Rails.cache.delete(['relationships', target_account_id, account_id])
    Rails.cache.delete("follow_recommendations/#{account_id}")
    source = account
    target = target_account
    if source && target && !(source.local? && target.local?)
      Rails.cache.delete("followers_hash:#{target_account_id}:#{source.synchronization_uri_prefix}")
    end
  end
end
