# frozen_string_literal: true

class AccountWarning
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  include PlainModelAssociations

  ACTIONS = {
    'none' => 0,
    'disable' => 1_000,
    'mark_statuses_as_sensitive' => 1_250,
    'delete_statuses' => 1_500,
    'sensitive' => 2_000,
    'silence' => 3_000,
    'suspend' => 4_000,
  }.freeze
  APPEAL_WINDOW = 20.days
  RECENT_PERIOD = 3.months.freeze
  COLUMN_NAMES = %w(id action include_rule_violations overruled_at status_ids text created_at updated_at account_id report_id target_account_id).freeze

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
  attribute :action, :integer, default: 0
  attribute :include_rule_violations, :boolean, default: true
  attribute :overruled_at, :datetime
  attribute :status_ids, ArrayType.new
  attribute :text, :string, default: ''
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :account_id, :integer, limit: 8
  attribute :report_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8

  class << self
    def table_name = 'account_warnings'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountWarning')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def normalize_value_for(name, value)
      raise ArgumentError, "unsupported warning field: #{name}" unless name.to_sym == :text

      value.to_s
    end

    def actions = ACTIONS

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: AccountWarning, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: AccountWarning, &block) }
    end

    def count = read { |db| AccountWarningQueries::Count.call(db) }

    def last
      row = read { |db| AccountWarningQueries::Latest.call(db) }
      row && instantiate(row.attributes)
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountWarning with 'id'=#{id.inspect}")
    end

    def lookup(id)
      row = read { |db| AccountWarningQueries::Find.call(db, id: id.to_i) }
      row && instantiate(row.attributes)
    end

    def find_for_target!(id, target_account_id)
      row = read { |db| AccountWarningQueries::FindForTarget.call(db, id: id.to_i, target_account_id:) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountWarning with 'id'=#{id.inspect}"
    end

    def exists_for_target?(target_account_id)
      read { |db| AccountWarningQueries::ExistsForTarget.call(db, target_account_id:) }
    end

    def for_account_review(target, recent: false, custom: false)
      parts = []
      binds = { target_account_id: target.id }
      if recent
        parts << :recent
        binds[:since] = RECENT_PERIOD.ago
      end
      parts << :custom if custom

      read { |db| AccountWarningQueries::ReviewForTarget.variant(*parts).call(db, **binds) }.map do |row|
        warning = instantiate(row.warning)
        warning.preload_actor(Account.instantiate(row.actor))
        warning.preload_recipient(target)
        warning.preload_appeal(row.appeal && Appeal.instantiate(row.appeal))
      end
    end

    def issued_by(account_id)
      read { |db| AccountWarningQueries::IssuedBy.call(db, account_id:) }.map { |row| instantiate(row.attributes) }
    end

    def targeting_account(account_id)
      read { |db| AccountWarningQueries::Targeting.call(db, account_id:) }.map { |row| instantiate(row.attributes) }
    end

    def unoverruled_count(target_account_id)
      read { |db| AccountWarningQueries::UnoverruledCount.call(db, target_account_id:) }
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
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    if attributes
      attrs = attributes.respond_to?(:to_h) ? attributes.to_h.transform_keys(&:to_sym) : attributes
      if attrs.is_a?(Hash) && attrs.key?(:action)
        attrs = attrs.merge(action: cast_action(attrs[:action]))
      end
      assign_attributes(attrs)
    end
  end

  def init_from_row(attributes)
    initialize(attributes.slice(*COLUMN_NAMES))
    @new_record = false
    self
  end
  private :init_from_row

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end
  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def attributes = COLUMN_NAMES.index_with { |n| n == 'action' ? self[:action] : self[n] }
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed

  def cast_action(value)
    return value if value.is_a?(Integer)
    return nil if value.nil?

    ACTIONS[value.to_s]
  end

  def text=(value)
    self[:text] = self.class.normalize_value_for(:text, value)
  end

  def reload
    row = self.class.read { |db| AccountWarningQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound unless row

    @assigned_associations = {}
    %i[@actor @recipient @appeal].each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
    init_from_row(row.attributes)
  end

  def action
    ACTIONS.key(self[:action]) || self[:action]
  end

  def action=(value)
    self[:action] = cast_action(value)
  end

  ACTIONS.each_key do |name|
    define_method(:"#{name}_action?") { self[:action] == ACTIONS[name] }
  end

  def preload_actor(record)
    @actor = record
    self
  end

  def account
    return @actor if defined?(@actor) && @actor&.id == account_id

    assigned = assigned_association(:account)
    return assigned if assigned && assigned.id == account_id

    Account.find_by(id: account_id) if account_id
  end

  def preload_recipient(record)
    @recipient = record
    self
  end

  def target_account
    return @recipient if defined?(@recipient) && @recipient&.id == target_account_id

    assigned = assigned_association(:target_account)
    return assigned if assigned && assigned.id == target_account_id

    Account.find_by(id: target_account_id) if target_account_id
  end

  def report = Report.lookup(report_id)
  def account=(value)
    remember_association(:account, value)
    self.account_id = value&.id
  end
  def target_account=(value)
    remember_association(:target_account, value)
    self.target_account_id = value&.id
  end
  def report=(value)
    self.report_id = value&.id
  end

  def preload_appeal(record)
    @appeal = record
    self
  end

  def appeal
    return @appeal if defined?(@appeal)

    Appeal.for_strike(id)
  end

  def build_appeal(attributes = {})
    Appeal.new(attributes.merge(strike_id: id))
  end

  def statuses_for_review
    Report.review_status_evidence(Array(status_ids))
  end

  def kept_statuses_for_restoration
    ids = Array(status_ids).filter_map { |id| Status.cast_id(id) }.uniq
    return [] if ids.empty?

    Status.read do |db|
      statuses = StatusGraphQueries::FindStatuses.call(db, ids:).map { |row| Status.instantiate(row.to_h) }
      attachments = StatusGraphQueries::MediaForStatusIds.call(db, ids: statuses.map(&:id)).group_by(&:status_id)
      statuses.sort_by(&:id).each do |status|
        media = Array(attachments[status.id]).map { |row| MediaAttachment.instantiate(row.to_h).preload_status(status) }
        status.preload_media_attachments(media)
      end
    end
  end

  def overrule!
    now = Time.current.floor(6)
    changed = self.class.write { |db| AccountWarningQueries::Overrule.call(db, id:, now:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountWarning with 'id'=#{id.inspect}" if changed.zero?

    self.overruled_at = now
    self.updated_at = now
    self
  end

  def include_rule_violations? = include_rule_violations == true
  def overruled? = overruled_at.present?
  def appeal_eligible? = created_at.present? && created_at >= APPEAL_WINDOW.ago
  def to_log_human_identifier = target_account&.acct

  def save(**options)
    self.text = text.to_s if text.nil?
    self.include_rule_violations = true if include_rule_violations.nil?
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:target_account, :target_account_id)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys.except(:action).merge(action_value: self[:action])
      row = self.class.write do |db|
        id.present? ? AccountWarningQueries::InsertWithId.call(db, **binds) : AccountWarningQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      binds = attributes.symbolize_keys.except(:action, :created_at).merge(action_value: self[:action])
      row = self.class.write { |db| AccountWarningQueries::UpdateAll.call(db, **binds) }
      self.updated_at = row&.updated_at || updated_at
    end
    true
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

  def destroy
    self.class.write { |db| AccountWarningQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy
end
