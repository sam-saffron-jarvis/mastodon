# frozen_string_literal: true

# == Schema Information
#
# Table name: appeals
#
#  id                     :bigint(8)        not null, primary key
#  approved_at            :datetime
#  rejected_at            :datetime
#  text                   :text             default(""), not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  account_id             :bigint(8)        not null
#  account_warning_id     :bigint(8)        not null
#  approved_by_account_id :bigint(8)
#  rejected_by_account_id :bigint(8)
#
# Plain ActiveModel replacement for the retired Appeal ActiveRecord model.
# All SQL is in AppealQueries.
class Appeal
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  include ActiveModel::Validations::Callbacks
  extend ActiveModel::Naming

  TEXT_LENGTH_LIMIT = 2_000

  INSERT_LABEL = 'AppealQueries::Insert'.freeze
  APPROVE_LABEL = 'AppealQueries::Approve'.freeze
  REJECT_LABEL = 'AppealQueries::Reject'.freeze
  REASSIGN_ACCOUNT_LABEL = 'AppealQueries::ReassignAccountId'.freeze
  DELETE_LABEL = 'AppealQueries::Delete'.freeze
  DELETE_BY_WARNING_LABEL = 'AppealQueries::DeleteByAccountWarningId'.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :account_warning_id, :integer, limit: 8
  attribute :approved_at, ActiveModel::Type::DateTime.new
  attribute :approved_by_account_id, :integer, limit: 8
  attribute :rejected_at, ActiveModel::Type::DateTime.new
  attribute :rejected_by_account_id, :integer, limit: 8
  attribute :text, :string, default: ''
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :text, presence: true, length: { maximum: TEXT_LENGTH_LIMIT }
  validates :account_warning_id, :account_id, presence: true
  validate :validate_time_frame, on: :create
  validate :validate_account_warning_uniqueness

  class Collection
    include Enumerable

    def initialize(conditions: {}, order_dir: :asc)
      @conditions = conditions
      @order_dir = order_dir
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      attrs[:account_warning_id] ||= attrs.delete(:strike_id) if attrs.key?(:strike_id)
      unknown = attrs.keys - %i[account_warning_id account_id]
      raise ArgumentError, "unsupported Appeal conditions #{unknown.inspect}" unless unknown.empty?

      Collection.new(conditions: @conditions.merge(attrs), order_dir: @order_dir)
    end
    def merge(other)
      raise ArgumentError, 'expected an appeal selection' unless other.is_a?(Collection)

      self.class.new(conditions: @conditions.merge(other.conditions), order_dir: @order_dir)
    end

    protected attr_reader :conditions

    def approved = where_status(:approved)
    def rejected = where_status(:rejected)
    def pending = where_status(:pending)

    def order(ordering = {})
      desc = ordering.is_a?(Hash) ? ordering.values.first.to_s == 'desc' : ordering.to_s == 'desc'
      Collection.new(conditions: @conditions, order_dir: desc ? :desc : :asc)
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self
    def reorder(*) = self

    def find(id)
      record = Appeal.find(id)
      matches_conditions?(record) ? record : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Appeal with 'id'=#{id.inspect}")
    end

    def count(*args, &block)
      args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    end

    def async_count = count

    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def to_a
      rows = if @conditions[:account_warning_id].is_a?(Array)
               []
             elsif @conditions.key?(:account_warning_id)
               Appeal.read { |db| AppealQueries::ByAccountWarningId.call(db, account_warning_id: @conditions[:account_warning_id]) }
             else
               Appeal.read { |db| AppealQueries::All.call(db) }
             end
      records = rows.map { |row| Appeal.from_row(row) }.select { |r| matches_conditions?(r) }
      records.reverse! if @order_dir == :desc
      records
    end
    alias to_ary to_a
    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def exists? = !to_a.empty?

    private

    def where_status(status)
      Collection.new(conditions: @conditions.merge(status:), order_dir: @order_dir)
    end

    def matches_conditions?(record)
      @conditions.all? do |key, value|
        case key
        when :status
          case value
          when :approved then record.approved?
          when :rejected then record.rejected?
          when :pending then record.pending?
          else false
          end
        else
          record.public_send(key) == value
        end
      end
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def where(conditions = {})
      Collection.new(conditions: conditions.to_h.symbolize_keys)
    end

    def approved = in_state(:approved)
    def rejected = in_state(:rejected)
    def pending = in_state(:pending)

    def pending_count
      read { |db| AppealQueries::Count.variant(:pending).call(db) }
    end

    def filed_by_account(account_id)
      read { |db| AppealQueries::FiledByAccount.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def for_strike(account_warning_id)
      return if account_warning_id.nil?

      row = read { |db| AppealQueries::FindByAccountWarningId.call(db, account_warning_id:) }
      row && from_row(row)
    end

    def for_display(db, rows)
      return [] if rows.empty?

      warnings = AccountWarningQueries::ForAppealPage.call(db, ids: rows.map(&:account_warning_id).uniq)
        .transform_values { |row| AccountWarning.instantiate(row.attributes) }
      ids = (rows.map(&:account_id) + warnings.values.map(&:account_id)).compact.uniq
      accounts = AccountQueries::FindMany.call(db, ids:).to_h do |row|
        account = Account.instantiate(row.account_attributes)
        [account.id, account]
      end
      warnings.each_value { |warning| warning.preload_actor(accounts[warning.account_id]) }
      rows.map do |row|
        from_row(row).tap do |appeal|
          appeal.preload_strike(warnings[row.account_warning_id])
          appeal.preload_appellant(accounts[row.account_id])
        end
      end
    end

    def find(id)
      row = read { |db| AppealQueries::Find.call(db, id: id) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Appeal with 'id'=#{id.inspect}")
    end

    def first
      row = read { |db| AppealQueries::First.call(db) }
      row && from_row(row)
    end

    def last
      row = read { |db| AppealQueries::Last.call(db) }
      row && from_row(row)
    end

    def count
      read { |db| AppealQueries::Count.call(db) }
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    private

    def in_state(state)
      read { |db| AppealQueries::InState.variant(state).call(db) }.map { |row| from_row(row) }
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    attrs = attributes.respond_to?(:to_h) ? attributes.to_h.symbolize_keys : (attributes || {})
    attrs[:account_warning_id] ||= attrs.delete(:strike_id) if attrs.key?(:strike_id)
    super(attrs)
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    remove_instance_variable(:@account) if instance_variable_defined?(:@account)
    remove_instance_variable(:@strike) if instance_variable_defined?(:@strike)
    self
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def text=(value)
    self[:text] = value.to_s
  end

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def preload_appellant(record)
    @account = record
    self
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def strike
    return @strike if defined?(@strike) && @strike
    return nil if account_warning_id.nil?

    @strike = AccountWarning.find_by(id: account_warning_id)
  end

  def preload_strike(record)
    @strike = record
    self
  end

  def strike=(value)
    @strike = value
    self.account_warning_id = value&.id
  end

  def strike_id
    account_warning_id
  end

  def strike_id=(value)
    self.account_warning_id = value
  end

  def approved_by_account
    Account.find_by(id: approved_by_account_id) if approved_by_account_id
  end

  def rejected_by_account
    Account.find_by(id: rejected_by_account_id) if rejected_by_account_id
  end

  def approved? = approved_at.present?
  def rejected? = rejected_at.present?
  def pending? = !approved? && !rejected?

  def approve!(current_account)
    now = Time.current.floor(6)
    decided = self.class.write(APPROVE_LABEL) do |db|
      AppealQueries::Approve.call(db, id:, approved_at: now, approved_by_account_id: current_account.id, updated_at: now)
    end
    raise Mastodon::NotPermittedError if decided.zero?

    self.approved_at = now
    self.approved_by_account_id = current_account.id
    self.updated_at = now
    self
  end

  def reject!(current_account)
    now = Time.current.floor(6)
    decided = self.class.write(REJECT_LABEL) do |db|
      AppealQueries::Reject.call(db, id:, rejected_at: now, rejected_by_account_id: current_account.id, updated_at: now)
    end
    raise Mastodon::NotPermittedError if decided.zero?

    self.rejected_at = now
    self.rejected_by_account_id = current_account.id
    self.updated_at = now
    self
  end

  def update_attribute(attribute, value)
    raise ArgumentError, "unsupported Appeal attribute #{attribute.inspect}" unless attribute.to_sym == :account_id

    reassign_account!(value)
  end

  def reassign_account!(account_id)
    now = Time.now.utc
    changed = self.class.write(REASSIGN_ACCOUNT_LABEL) do |db|
      AppealQueries::ReassignAccountId.call(db, id:, value: account_id, updated_at: now)
    end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Appeal with 'id'=#{id.inspect}" if changed.zero?

    self.account_id = account_id
    self.updated_at = now
    remove_instance_variable(:@account) if instance_variable_defined?(:@account)
    self
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordNotSaved.new('Appeals are submitted only once', self) unless new_record?
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?(:create)

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      AppealQueries::Insert.call(
        db,
        account_id:, account_warning_id:,
        approved_at:, approved_by_account_id:, rejected_at:, rejected_by_account_id:,
        text: text.to_s, created_at: created_at || now, updated_at: now
      )
    end
    unless row
      errors.add(:account_warning_id, :taken)
      raise Mastodon::Persistence::RecordInvalid.new(self)
    end

    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AppealQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'Appeal was not destroyed')
  end

  def to_log_human_identifier
    account.acct
  end

  def to_log_route_param
    account_warning_id
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def validate_time_frame
    return if strike&.appeal_eligible?

    errors.add(:base, I18n.t('strikes.errors.too_late'))
  end

  def validate_account_warning_uniqueness
    return if account_warning_id.nil?

    row = Appeal.read { |db| AppealQueries::FindByAccountWarningId.call(db, account_warning_id:) }
    errors.add(:account_warning_id, :taken) if row && row.id != id
  end
end
